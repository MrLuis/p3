// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Verify.cpp - p3 verify ---------------------------------------------===//
//
// See Verify.h. The solver (z3 or cvc5) is a child process, given a script in
// a file, and those of a file's routines run at the same time. A failed check
// is run again for the values: a solver only has them after "sat". The report
// is the same from the self-hosted compiler.
//
//===----------------------------------------------------------------------===//

#include "p3/Driver/Verify.h"
#include "Runner.h"

#include "p3/Basic/Diagnostics.h"
#include "p3/Basic/SourceManager.h"
#include "p3/Driver/Driver.h"
#include "p3/Support/RunJobs.h"
#include "p3/Verify/Verify.h"

#include "llvm/ADT/StringExtras.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/Format.h"
#include "llvm/Support/JSON.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/Path.h"
#include "llvm/Support/Program.h"
#include "llvm/Support/raw_ostream.h"

#include <algorithm>
#include <functional>
#include <map>
#include <optional>
#include <set>

using namespace p3;

namespace {

struct Options {
  std::string Solver;
  unsigned Seconds = 0; ///< per check (0: the project's, else 5)
  int Jobs = 0;         ///< solvers at once (0: the processors, up to 16)
  bool ChecksOnly = false, Json = false, NoCache = false, WhyUnknown = false;
  std::string WriteProofs; ///< --write-proofs=FILE
  std::string WriteElision; ///< --write-elision=FILE
  std::vector<std::string> IncludeDirs, Inputs;
  std::optional<LangMode> Mode;
};

void usage(llvm::raw_ostream &OS) {
  OS << "usage: p3 verify [--checks-only] [--json] [--solver=PATH] "
        "[--timeout=SECONDS]\n"
        "                 [--why-unknown] [--mode=MODE] [-I dir]... "
        "<file|directory>...\n"
        "  Proves, with an SMT solver, that the routines cannot fail a check\n"
        "  (overflow, division by zero, ranges, Assert) and that their ensures\n"
        "  hold where their requires do.\n"
        "  --checks-only      what can fail, without the ensures\n"
        "  --json             write the result as JSON\n"
        "  --why-unknown      all that is not understood in each routine, and how\n"
        "                     many routines each kind of it keeps unknown\n"
        "  --solver=PATH      z3 or cvc5 (the one found on the PATH)\n"
        "  --timeout=SECONDS  for each check (5)\n"
        "  --jobs=N           solvers at once (the processors, up to 16)\n"
        "  --no-cache         ask the solver again, keeping no answers\n"
        "  --write-proofs=FILE  write the checks proved, for p3 --audit-proofs\n"
        "  --write-elision=FILE  prove more strictly, and write the routines\n"
        "                     proved, for p3 --felide-proved-checks\n"
        "  --mode=MODE        iso, tp, objfpc or delphi (objfpc, or the project's)\n"
        "  -I dir             where to look for units, besides the project's\n"
        "  The project file's \"verify\" gives solver, timeout and checksOnly.\n";
}

struct Solver {
  std::string Path;
  bool Cvc5 = false;
  unsigned Seconds = 5;
  /// What an answer was given by: the solver's path, what `--version` says
  /// and the version of the cache's files. Empty when the version cannot be
  /// read: no answer is kept or trusted then.
  std::string Id;

  int Jobs = 0;

  /// What z3 may use (in megabytes), and how it exits when it needs more: what
  /// it was not asked by then has no answer.
  static constexpr const char *Memory = "-memory:4096";
  static constexpr int OutOfMemory = 101;

  /// The lines the solver wrote for each of Scripts, and how it exited; false
  /// if it could not run.
  bool run(const std::vector<std::string> &Scripts,
           std::vector<std::vector<std::string>> &Lines,
           std::vector<int> &Status) const {
    Status.assign(Scripts.size(), 0);
    std::vector<std::string> Ins, Outs;
    bool OK = true;
    for (const std::string &Script : Scripts) {
      llvm::SmallString<128> In, Out;
      int FD;
      if (llvm::sys::fs::createTemporaryFile("p3verify", "smt2", FD, In)) {
        OK = false;
        break;
      }
      Ins.push_back(std::string(In));
      llvm::raw_fd_ostream OS(FD, /*shouldClose=*/true);
      OS << Script;
      if (llvm::sys::fs::createTemporaryFile("p3verify", "out", Out)) {
        OK = false;
        break;
      }
      Outs.push_back(std::string(Out));
    }
    std::string Limit =
        (Cvc5 ? "--tlimit-per=" : "-t:") + std::to_string(Seconds * 1000);
    std::vector<const char *> Args;
    for (size_t I = 0; OK && I < Scripts.size(); ++I) {
      Args.push_back(Outs[I].c_str());
      Args.push_back(Path.c_str());
      if (Cvc5) {
        Args.push_back("--incremental");
        Args.push_back("--lang=smt2");
      } else {
        Args.push_back("-smt2");
        Args.push_back(Memory);
      }
      Args.push_back(Limit.c_str());
      Args.push_back(Ins[I].c_str());
      Args.push_back(nullptr);
    }
    OK = OK && p3_run_to_files(Args.data(), static_cast<int>(Scripts.size()),
                               Jobs, Status.data()) < 0;
    Lines.assign(Scripts.size(), {});
    for (size_t I = 0; I < Outs.size(); ++I) {
      if (auto Buf = llvm::MemoryBuffer::getFile(Outs[I])) {
        llvm::SmallVector<llvm::StringRef, 0> Split;
        (*Buf)->getBuffer().split(Split, '\n', -1, /*KeepEmpty=*/false);
        for (llvm::StringRef L : Split)
          Lines[I].push_back(L.rtrim('\r').str());
      }
      llvm::sys::fs::remove(Outs[I]);
    }
    for (const std::string &In : Ins)
      llvm::sys::fs::remove(In);
    return OK;
  }
};

bool isAnswer(llvm::StringRef L) {
  return L == "sat" || L == "unsat" || L == "unknown";
}

/// The bits of a number as a literal of the reply: "#b0101", "#x1f".
bool bitsOf(const std::string &Lit, uint64_t &V, unsigned &Width) {
  V = 0;
  if (Lit.size() > 2 && Lit.compare(0, 2, "#b") == 0) {
    Width = static_cast<unsigned>(Lit.size() - 2);
    for (size_t I = 2; I < Lit.size(); ++I)
      V = V * 2 + static_cast<uint64_t>(Lit[I] - '0');
    return Width <= 64;
  }
  if (Lit.size() > 2 && Lit.compare(0, 2, "#x") == 0) {
    Width = static_cast<unsigned>(4 * (Lit.size() - 2));
    for (size_t I = 2; I < Lit.size(); ++I) {
      char C = Lit[I];
      V = V * 16 + static_cast<uint64_t>(C <= '9' ? C - '0' : (C | 32) - 'a' + 10);
    }
    return Width <= 64;
  }
  return false;
}

/// (fp sign exponent mantissa) of a Double, as its bits: "0x3FF8000000000000", or
/// of a Single ("0x3FC00000")
/// (a decimal text could differ between the two compilers; the zeros, the
/// infinities and NaNs are named).
std::string doubleText(const std::string &Sign, const std::string &Exp,
                       const std::string &Mant) {
  uint64_t S, E, M;
  unsigned WS, WE, WM;
  if (!bitsOf(Sign, S, WS) || !bitsOf(Exp, E, WE) || !bitsOf(Mant, M, WM) ||
      !((WE == 11 && WM == 52) || (WE == 8 && WM == 23)))
    return "?";
  if (E == (WE == 11 ? 2047 : 255))
    return M ? "NaN" : (S ? "-Infinity" : "Infinity");
  uint64_t Bits = (E << WM) | M;
  if (!Bits)
    return S ? "-0.0" : "0.0";
  Bits |= S << (WE + WM);
  static const char Digits[] = "0123456789ABCDEF";
  std::string Text = "0x";
  for (int I = WE == 11 ? 15 : 7; I >= 0; --I)
    Text += Digits[(Bits >> (4 * I)) & 15];
  return Text;
}

/// The values in the reply to (get-value ...): "((a 1) (b (- 2)))".
std::vector<std::string> tokensOf(llvm::StringRef Text) {
  std::vector<std::string> Tokens;
  for (size_t I = 0; I < Text.size();) {
    char C = Text[I];
    if (C == '(' || C == ')') {
      Tokens.push_back(std::string(1, C));
      ++I;
    } else if (C == ' ' || C == '\n') {
      ++I;
    } else {
      size_t J = I;
      while (J < Text.size() && Text[J] != ' ' && Text[J] != '(' &&
             Text[J] != ')' && Text[J] != '\n')
        ++J;
      Tokens.push_back(Text.slice(I, J).str());
      I = J;
    }
  }
  return Tokens;
}

std::map<std::string, std::string> values(llvm::StringRef Text) {
  std::vector<std::string> Tokens = tokensOf(Text);
  std::map<std::string, std::string> Out;
  // (the name of a pointer's constant has a '^': only nil is a known one)
  auto Pointer = [](const std::string &Name) {
    return Name.find('^') != std::string::npos;
  };
  for (size_t I = 0; I + 1 < Tokens.size(); ++I) {
    if (Tokens[I] != "(" || Tokens[I + 1] == "(" || Tokens[I + 1] == "-")
      continue;
    const std::string &Name = Tokens[I + 1];
    if (I + 2 >= Tokens.size())
      break;
    if (Pointer(Name))
      Out[Name] = Tokens[I + 2] == "0" ? "nil" : "not nil";
    else if (Tokens[I + 2] != "(")
      Out[Name] = Tokens[I + 2];
    else if (I + 4 < Tokens.size() && Tokens[I + 3] == "-")
      Out[Name] = "-" + Tokens[I + 4];
    else if (I + 7 < Tokens.size() && Tokens[I + 3] == "fp")
      Out[Name] = doubleText(Tokens[I + 4], Tokens[I + 5], Tokens[I + 6]);
    else if (I + 4 < Tokens.size() && Tokens[I + 3] == "_")
      Out[Name] = Tokens[I + 4] == "+zero"  ? "0.0"
                  : Tokens[I + 4] == "-zero" ? "-0.0"
                  : Tokens[I + 4] == "+oo"   ? "Infinity"
                  : Tokens[I + 4] == "-oo"   ? "-Infinity"
                                             : "NaN";
  }
  return Out;
}

/// What a loop or a call before a check gave any value that is known of it
/// (see verify::Command::Chosen), as far as the check depends on it.
struct Choice {
  std::string Line, What, When;
  std::vector<std::pair<std::string, std::string>> Vars;
  std::set<std::string> Free;
  bool Text = false; ///< a call's result has a length (a static array has none)
};

/// Those of the check whose "(push 1)" is Lines[First].
std::vector<Choice> choicesOf(const std::vector<std::string> &Lines,
                              size_t First) {
  constexpr llvm::StringLiteral Mark = "; chosen ";
  auto Words = [](llvm::StringRef L) {
    llvm::SmallVector<llvm::StringRef, 32> Out;
    llvm::SplitString(L, Out, " ()");
    return Out;
  };
  // The constant that an assertion says the value of: "(assert (= C ...))", or
  // "(assert (=> path (= C ...)))".
  auto Defined = [](llvm::StringRef L) -> llvm::StringRef {
    if (L.consume_front("(=> ")) {
      size_t Depth = 0, I = 0;
      for (; I < L.size() && (Depth || L[I] != ' '); ++I)
        Depth += L[I] == '(' ? 1 : L[I] == ')' ? -1 : 0;
      L = L.drop_front(std::min(I + 1, L.size()));
    }
    if (!L.consume_front("(= "))
      return "";
    return L.take_until([](char C) { return C == ' ' || C == ')'; });
  };
  // The constants the check depends on: those in it, and in what is said of
  // the value of one of them.
  std::set<std::string> Need;
  auto Add = [&](llvm::ArrayRef<llvm::StringRef> Ws) {
    for (llvm::StringRef W : Ws)
      if (W.contains('.'))
        Need.insert(W.str());
  };
  Add(Words(Lines[First + 2]));
  std::vector<Choice> Out;
  for (size_t I = First; I-- > 0;) {
    llvm::StringRef L = Lines[I];
    if (L == "(pop 1)") { // (another check)
      I -= 4;
    } else if (L.consume_front(Mark)) {
      Choice C;
      auto [Head, When] = L.split("; when: ");
      auto [Chosen, Free] = Head.split("; free:");
      auto [What, Vars] = Chosen.split(':');
      C.Line = What.split(' ').first.str();
      C.What = What.split(' ').second.str();
      C.When = When.str();
      for (llvm::StringRef W : llvm::split(Free, ' '))
        C.Free.insert(W.str());
      for (llvm::StringRef W : llvm::split(Vars, ' '))
        if (!W.empty())
          C.Vars.push_back({W.split('=').first.str(), W.split('=').second.str()});
      for (const auto &V : C.Vars)
        C.Text |= llvm::StringRef(C.What).starts_with("call ") &&
                  V.first == "Length(" + C.What.substr(5) + ")";
      Out.push_back(std::move(C));
    } else if (L.consume_front("(assert ")) {
      if (Need.count(Defined(L).str()))
        Add(Words(L));
    }
  }
  std::reverse(Out.begin(), Out.end());
  for (Choice &C : Out)
    llvm::erase_if(C.Vars, [&](const auto &V) { return !Need.count(V.second); });
  llvm::erase_if(Out, [](const Choice &C) { return C.Vars.empty(); });
  return Out;
}

/// The terms whose values tell what the choices were.
std::vector<std::string> asksOf(const std::vector<Choice> &Choices) {
  std::vector<std::string> Out;
  for (const Choice &C : Choices) {
    for (const auto &[Name, Constant] : C.Vars)
      if (!llvm::StringRef(Name).ends_with("[]"))
        Out.push_back(Constant);
    if (C.When != "true")
      Out.push_back(C.When);
  }
  return Out;
}

/// What the solver chose, in words and for --json. Values: those in Reply.
struct Told {
  std::string When, Why;
  llvm::json::Array Json;
};
Told tellChoices(std::vector<Choice> Choices, const std::string &Reply,
                 std::map<std::string, std::string> &Values) {
  auto Spaced = [](llvm::StringRef Text) {
    std::string S;
    for (const std::string &T : tokensOf(Text))
      S += T + " ";
    return S;
  };
  std::string All = Spaced(Reply);
  // (one on a way that was not taken says nothing)
  llvm::erase_if(Choices, [&](const Choice &C) {
    return C.When != "true" &&
           All.find("( " + Spaced(C.When) + "true )") == std::string::npos;
  });
  // Of the same loop or call met twice, the last counts.
  std::set<std::string> Seen;
  for (size_t K = Choices.size(); K-- > 0;)
    llvm::erase_if(Choices[K].Vars, [&](const auto &V) {
      return !Seen.insert(Choices[K].Line + " " + Choices[K].What + " " +
                          V.first)
                  .second;
    });
  Told T;
  std::vector<std::string> Whys;
  for (const Choice &C : Choices) {
    if (C.Vars.empty())
      continue;
    llvm::StringRef Name = C.What;
    if (Name.consume_front("raise ")) { // (an exception that a try saw)
      int64_t Line = 0;
      llvm::StringRef(C.Line).getAsInteger(10, Line);
      T.When += (T.When.empty() ? "" : ", and ") +
                ("an exception from " + Name.str() + " at line " + C.Line);
      T.Json.push_back(llvm::json::Object{
          {"at", "raise"}, {"line", Line}, {"name", Name.str()}});
      continue;
    }
    bool Call = Name.consume_front("call ");
    std::string List, Free;
    bool Real = true; // (a for's counter, or a result that was looked into)
    llvm::json::Object Json{{"at", Call ? "call" : "loop"}};
    int64_t Line = 0;
    llvm::StringRef(C.Line).getAsInteger(10, Line);
    Json["line"] = Line;
    if (Call)
      Json["name"] = Name.str(); // (a StringRef would not be copied)
    llvm::json::Object Chosen;
    llvm::json::Array Unknown;
    for (const auto &[Written, Constant] : C.Vars) {
      llvm::StringRef Var = Written;
      bool Counter = Var.consume_back(":"), Array = Var.consume_back("[]");
      Real &= Counter;
      if (C.Free.count(Var.str())) {
        Free += (Free.empty() ? "" : ", ") +
                (!Call || Var != Name ? Var.str()
                 : Array && C.Text    ? "the text of its result"
                 : Array              ? "the elements of its result"
                                      : "its result");
        Unknown.push_back(Var.str());
      }
      if (Array || !Values.count(Constant))
        continue;
      List += (List.empty() ? "" : ", ") + Var.str() + " = " + Values[Constant];
      Chosen[Var.str()] = Values[Constant];
    }
    if (!List.empty())
      T.When += (T.When.empty() ? "" : ", and ") +
                (Call ? "after " + Name.str() + " at line " : "in the loop at line ") +
                C.Line + " " + List;
    if (!Unknown.empty())
      Json["unknown"] = std::move(Unknown);
    Json["values"] = std::move(Chosen);
    T.Json.push_back(std::move(Json));
    if (Real)
      continue;
    std::string Why;
    if (Call)
      Why = Free.empty() ? "of " + Name.str() + " only what it ensures is known"
                         : Name.str() + " ensures nothing about " + Free;
    else
      Why = "the loop at line " + C.Line +
            (Free.empty() ? " allows it by its invariants"
                          : " has no invariant about " + Free);
    if (!llvm::is_contained(Whys, Why))
      Whys.push_back(Why);
  }
  T.Why = llvm::join(Whys, "; ");
  return T;
}

/// A line "; guess N asked: T" or "; guess N given: T" of a script.
struct GuessLine {
  size_t Index = 0;
  bool Asked = false;
  llvm::StringRef Claim;

  static std::optional<GuessLine> read(llvm::StringRef L) {
    GuessLine G;
    if (!L.consume_front("; guess ") || L.consumeInteger(10, G.Index))
      return std::nullopt;
    G.Asked = L.consume_front(" asked: ");
    if (!G.Asked && !L.consume_front(" given: "))
      return std::nullopt;
    G.Claim = L;
    return G;
  }
};

/// A script where the guesses in Found are invariants that hold: what was
/// asked of them was proved.
std::string withGuesses(llvm::StringRef Text, const std::set<size_t> &Found) {
  std::string Out;
  while (!Text.empty()) {
    auto [L, Rest] = Text.split('\n');
    Text = Rest;
    if (auto G = GuessLine::read(L); G && Found.count(G->Index))
      Out += ("(assert " + G->Claim + ")\n").str();
    else
      Out += (L + "\n").str();
  }
  return Out;
}

/// R's script with only the check of Obligation Index, asking for its values
/// and those of Asks.
std::string modelScript(const verify::Routine &R, unsigned Index,
                        const std::vector<std::string> &Asks,
                        const std::set<size_t> &Found) {
  verify::Routine One = R;
  One.Commands.clear();
  for (const verify::Command &C : R.Commands) {
    if (C.K != verify::Command::Check)
      One.Commands.push_back(C);
    else if (C.Index == Index) {
      One.Commands.push_back(C);
      break;
    }
  }
  std::string Script;
  llvm::raw_string_ostream OS(Script);
  verify::printSmtLib(One, OS);
  if (!Found.empty())
    Script = withGuesses(Script, Found);
  // the values, asked before the (pop) that ends the check
  size_t Pop = Script.rfind("(pop 1)");
  std::string Ask = "(get-value (";
  for (size_t I = 0; I < R.Obligations[Index].Inputs.size(); ++I)
    Ask += (I ? " " : "") + R.Obligations[Index].Inputs[I].second;
  for (const std::string &A : Asks)
    Ask += (Ask.back() == '(' ? "" : " ") + A;
  Ask += "))\n";
  if (Pop != std::string::npos)
    Script.insert(Pop, Ask);
  return Script;
}

/// The answers of earlier runs, one file for each check, named after a hash
/// of all the solver is told up to it: an "unsat" or a "sat" (with the values
/// it gave) holds for the same text whatever the source around it says now.
/// An "unknown" is kept with the seconds that were given: it answers a run
/// that gives no more.
struct Cache {
  std::string Dir; ///< empty: none

  bool load(const std::string &Key, unsigned Seconds, std::string &Answer,
            std::string &Reply) const {
    if (Dir.empty())
      return false;
    auto Buf = llvm::MemoryBuffer::getFile(Dir + "/" + Key);
    if (!Buf)
      return false;
    llvm::SmallVector<llvm::StringRef, 4> Lines;
    (*Buf)->getBuffer().split(Lines, '\n', -1, /*KeepEmpty=*/true);
    // (a file that is not whole ends without the dot)
    if (Lines.size() != 4 || Lines[2] != "." || !Lines[3].empty() ||
        !isAnswer(Lines[0]))
      return false;
    if (unsigned Given; Lines[0] == "unknown" &&
                        (Lines[1].getAsInteger(10, Given) || Given < Seconds))
      return false;
    Answer = Lines[0].str();
    Reply = Lines[1].str();
    return true;
  }

  void store(const std::string &Key, const std::string &Answer,
             const std::string &Reply) const {
    if (Dir.empty() || llvm::sys::fs::create_directories(Dir))
      return;
    std::error_code EC;
    llvm::raw_fd_ostream OS(Dir + "/" + Key, EC);
    if (!EC)
      OS << Answer << '\n' << Reply << "\n.\n";
  }

  static std::string directory() {
    auto Env = [](const char *Name) {
      const char *V = std::getenv(Name);
      return std::string(V ? V : "");
    };
    if (std::string D = Env("P3_CACHE_DIR"); !D.empty())
      return D + "/verify";
    if (std::string D = Env("XDG_CACHE_HOME"); !D.empty())
      return D + "/p3/verify";
    if (std::string D = Env("HOME"); !D.empty())
      return D + "/.cache/p3/verify";
    if (std::string D = Env("LOCALAPPDATA"); !D.empty())
      return D + "/p3/verify";
    return "";
  }
};

/// A script as its lines, and which of them are each check's.
struct Script {
  struct Check {
    size_t First; ///< its "(push 1)"; the block is five lines
    std::string Key;
  };
  static constexpr llvm::StringLiteral Weaker = "; weaker: ";
  std::vector<std::string> Lines;
  std::vector<Check> Checks;
  bool HasWeaker = false; ///< it has a weaker form (Command::Define)
  bool HasBits = false;   ///< it is worth asking in bit vectors

  /// A key is two FNV-1a of different seeds, of what is said so far.
  static constexpr uint64_t Seed1 = 14695981039346656037ull,
                            Seed2 = 7809847782465536322ull;
  static void feed(uint64_t &H, llvm::StringRef S) {
    for (unsigned char C : S)
      H = (H ^ C) * 1099511628211ull;
    H = (H ^ '\n') * 1099511628211ull;
  }
  static std::string keyOf(uint64_t K1, uint64_t K2) {
    return llvm::utohexstr(K1, /*LowerCase=*/true, 16) +
           llvm::utohexstr(K2, /*LowerCase=*/true, 16);
  }

  static std::vector<std::string> linesOf(const verify::Routine &R) {
    std::string Text;
    llvm::raw_string_ostream OS(Text);
    verify::printSmtLib(R, OS);
    llvm::SmallVector<llvm::StringRef, 0> Split;
    llvm::StringRef(Text).split(Split, '\n', -1, /*KeepEmpty=*/false);
    std::vector<std::string> Out;
    for (llvm::StringRef L : Split)
      Out.push_back(L.str());
    return Out;
  }

  Script(const verify::Routine &R, const std::string &Solver)
      : Script(linesOf(R), Solver) {}

  Script(std::vector<std::string> Text, const std::string &Solver)
      : Lines(std::move(Text)) {
    HasBits = verify::hasBits(Lines);
    uint64_t H1 = Seed1, H2 = Seed2;
    feed(H1, Solver);
    feed(H2, Solver);
    if (HasBits) { // (an "unknown" of a p3 that did not ask in bit vectors)
      feed(H1, "bits");
      feed(H2, "bits");
    }
    std::string Values;
    for (size_t I = 0; I < Lines.size(); ++I) {
      llvm::StringRef L = Lines[I];
      if (L.starts_with("; values:")) {
        Values = Lines[I];
      } else if (L == "(push 1)" && I + 4 < Lines.size()) {
        // (not the echo: the line numbers may move)
        uint64_t K1 = H1, K2 = H2;
        for (const std::string *S : {&Values, &Lines[I + 2]}) {
          feed(K1, *S);
          feed(K2, *S);
        }
        Checks.push_back({I, keyOf(K1, K2)});
        Values.clear();
        I += 4;
      } else if (L.starts_with(Weaker)) {
        HasWeaker = true;
      } else if (L.consume_front("; chosen ")) {
        // (the answer to a check that fails has the values; not the line)
        feed(H1, L.split(' ').second);
        feed(H2, L.split(' ').second);
      } else if (!L.starts_with(";")) {
        feed(H1, L);
        feed(H2, L);
      }
    }
  }

  /// The script without the checks that need no answer; if Weak, its weaker
  /// form.
  std::string without(const std::vector<std::string> &Answers,
                      bool Weak) const {
    std::string Out;
    size_t Next = 0;
    for (size_t I = 0; I < Lines.size(); ++I) {
      if (Next < Checks.size() && I == Checks[Next].First &&
          !Answers[Next++].empty()) {
        I += 4;
        continue;
      }
      if (Weak && llvm::StringRef(Lines[I]).starts_with(Weaker)) {
        Out += Lines[I].substr(Weaker.size()) + "\n";
        if (!llvm::StringRef(Lines[I + 1]).starts_with(Weaker))
          ++I; // (the definition they stand for)
        continue;
      }
      Out += Lines[I] + "\n";
    }
    return Out;
  }
};

/// A reason why a routine is unknown, without what is only true of that
/// routine: the line and the names of its variables, fields and routines (those
/// of what the language has, as in "a call of 'spancopy'", stay).
std::string kindOfReason(llvm::StringRef Why) {
  if (size_t P = Why.rfind(" (line "); P != llvm::StringRef::npos)
    Why = Why.take_front(P);
  if (!Why.contains("', which") && !Why.contains("': ") &&
      !Why.contains(": '") && !Why.contains("' in a contract") &&
      !Why.contains("type: '") && !Why.starts_with("the field '") &&
      !Why.starts_with("passing "))
    return Why.lower(); // (SetLength and setlength are one)
  std::string Kind;
  bool Quoted = false;
  for (char C : Why) {
    if (C == '\'') {
      Quoted = !Quoted;
      if (Quoted)
        Kind += "'...'";
    } else if (!Quoted) {
      Kind += C;
    }
  }
  return Kind;
}

struct Totals {
  unsigned Proved = 0, Failed = 0, Unknown = 0;
  unsigned NotAsked = 0; ///< checks that an earlier run gave up on
  unsigned Unmet = 0;    ///< routines with [Verified] that are not proved
  bool Json = false;
  llvm::json::Array Routines; ///< (--json)
  /// Of each kind of reason, the routines that have it, and those that have no
  /// other (--why-unknown).
  bool WhyUnknown = false;
  std::map<std::string, std::pair<unsigned, unsigned>> Why;
  /// The checks proved, "path:line:col kind" (--write-proofs).
  std::set<std::string> Proofs;
  bool Strict = false;            ///< --write-elision
  std::set<std::string> Elidable; ///< the script's hash and the name

  llvm::raw_ostream &text() { return Json ? llvm::nulls() : llvm::outs(); }
};

/// What is known of a routine's checks.
struct Work {
  const verify::Routine &R;
  std::optional<Script> Sc;
  std::vector<std::string> Answers, Replies;
  std::vector<bool> Cached;
  std::vector<bool> InBits; ///< the answer is that of a script in bit vectors
  size_t Missing = 0;
  std::set<size_t> Found; ///< the guesses that Sc has as invariants
  explicit Work(const verify::Routine &R) : R(R) {}

  /// Sc is known: looks for the answers of earlier runs.
  void prepare(const Solver &S, const Cache &C) {
    size_t Count = R.Obligations.size();
    Answers.resize(Count);
    Replies.resize(Count);
    Cached.resize(Count);
    InBits.resize(Count);
    for (size_t I = 0; I < Count && I < Sc->Checks.size(); ++I) {
      Cached[I] = C.load(Sc->Checks[I].Key, S.Seconds, Answers[I], Replies[I]);
      Missing += !Cached[I];
    }
  }

  size_t proved() const {
    return static_cast<size_t>(llvm::count(Answers, "unsat"));
  }

  /// All but the routine is that of W, the same one.
  void take(Work &&W) {
    Sc = std::move(W.Sc);
    Answers = std::move(W.Answers);
    Replies = std::move(W.Replies);
    Cached = std::move(W.Cached);
    InBits = std::move(W.InBits);
    Found = std::move(W.Found);
  }
};

/// Asks the solver for the answers that are missing, of all the routines at
/// once. False (reported) if it could not be used.
bool ask(std::vector<Work> &Works, const Solver &S, const Cache &C) {
  // First without the exact meaning of operations on bits, which can keep a
  // solver from what does not need it. Only "unsat" counts then: it knows
  // less than is true, so it proves nothing false, but a "sat" may be. Then
  // those of a routine with such operations in bit vectors only, which solvers
  // are good at, and last as they are.
  enum Form { Weak, Bits, Whole };
  for (Form As : {Weak, Bits, Whole}) {
    std::vector<Work *> Asked;
    std::vector<std::string> Scripts;
    std::vector<std::vector<size_t>> Checks; // what each script asks
    std::vector<std::vector<bool>> Counts;   // a "sat" does
    for (Work &W : Works) {
      if (!W.Missing || (As == Weak && !W.Sc->HasWeaker) ||
          (As == Bits && !W.Sc->HasBits))
        continue;
      if (As == Bits) {
        verify::BitScript B = verify::bitVectors(
            W.Sc->Lines, [&](size_t I) { return W.Answers[I].empty(); }, {});
        if (B.Checks.empty())
          continue;
        Scripts.push_back(std::move(B.Text));
        Checks.push_back(std::move(B.Checks));
        Counts.push_back(std::move(B.Exact));
      } else {
        Scripts.push_back(W.Sc->without(W.Answers, As == Weak));
        Checks.emplace_back();
        for (size_t I = 0; I < W.Answers.size(); ++I)
          if (W.Answers[I].empty())
            Checks.back().push_back(I);
        Counts.emplace_back(Checks.back().size(), As == Whole);
      }
      Asked.push_back(&W);
    }
    std::vector<std::vector<std::string>> Replies;
    std::vector<int> Status;
    if (!Asked.empty() && !S.run(Scripts, Replies, Status)) {
      llvm::errs() << "p3: error: cannot run '" << S.Path << "'\n";
      return false;
    }
    for (size_t K = 0; K < Asked.size(); ++K) {
      Work &W = *Asked[K];
      const std::vector<std::string> &Lines = Replies[K];
      std::vector<std::string> Said;
      // z3's time can end in another command than a check, even in the (push)
      // before one: what it says after that is about something else.
      bool Short = !S.Cvc5 && Status[K] == Solver::OutOfMemory;
      for (const std::string &L : Lines) {
        if (!S.Cvc5 && llvm::StringRef(L).starts_with("(error") &&
            llvm::StringRef(L).ends_with(": canceled\")")) {
          Short = true;
          break;
        }
        if (llvm::StringRef(L).starts_with("(error")) {
          llvm::errs() << "p3: error: the solver rejected what p3 wrote for "
                       << W.R.Name << ": " << L << '\n';
          return false;
        }
        if (isAnswer(L))
          Said.push_back(L);
      }
      size_t Answered = Said.size();
      size_t Want = Checks[K].size();
      if (Short && Answered < Want) // (it gave up on the rest)
        Said.resize(Want, "unknown");
      if (Said.size() != Want) {
        llvm::errs() << "p3: error: the solver answered " << Said.size()
                     << " of " << Want << " checks of " << W.R.Name
                     << (Lines.empty() ? "" : ": " + Lines.front()) << '\n';
        return false;
      }
      for (size_t Next = 0; Next < Want; ++Next) {
        size_t I = Checks[K][Next];
        bool Given = Next < Answered;
        const std::string &Answer = Said[Next];
        if (As != Whole && Answer != "unsat" &&
            (Answer != "sat" || !Counts[K][Next]))
          continue;
        W.Answers[I] = Answer;
        W.InBits[I] = As == Bits;
        --W.Missing;
        if (Answer == "unsat")
          C.store(W.Sc->Checks[I].Key, Answer, "");
        else if (Answer == "unknown" && Given)
          C.store(W.Sc->Checks[I].Key, Answer, std::to_string(S.Seconds));
      }
    }
  }
  // The values of each check that fails.
  std::vector<std::pair<Work *, size_t>> Failed;
  std::vector<std::string> Scripts;
  std::vector<std::vector<std::string>> Named; // (in bit vectors: the terms)
  for (Work &W : Works)
    for (size_t I = 0; I < W.Answers.size(); ++I)
      if (W.Answers[I] == "sat" && !W.Cached[I]) {
        std::vector<std::string> Asks =
            asksOf(choicesOf(W.Sc->Lines, W.Sc->Checks[I].First));
        if (W.R.Obligations[I].Inputs.empty() && Asks.empty()) {
          C.store(W.Sc->Checks[I].Key, "sat", "");
          continue;
        }
        Failed.push_back({&W, I});
        Named.emplace_back();
        if (W.InBits[I]) {
          std::vector<std::string> All;
          for (const auto &[Name, Constant] : W.R.Obligations[I].Inputs)
            All.push_back(Constant);
          All.insert(All.end(), Asks.begin(), Asks.end());
          verify::BitScript B = verify::bitVectors(
              W.Sc->Lines, [&, I = I](size_t N) { return N == I; }, All);
          Scripts.push_back(std::move(B.Text));
          Named.back() = std::move(B.Asked);
          continue;
        }
        Scripts.push_back(modelScript(W.R, static_cast<unsigned>(I), Asks, W.Found));
      }
  std::vector<std::vector<std::string>> Models;
  std::vector<int> Status;
  if (Failed.empty() || !S.run(Scripts, Models, Status))
    return true; // (without the values)
  for (size_t K = 0; K < Failed.size(); ++K) {
    auto [W, I] = Failed[K];
    bool After = false;
    size_t Next = 0;
    for (const std::string &L : Models[K]) {
      if (After && !W->InBits[I]) {
        W->Replies[I] += L + " ";
      } else if (After && Next < Named[K].size()) {
        // (as if it had been asked for numbers)
        if (std::string V = verify::bitValue(L); !V.empty())
          W->Replies[I] += "(" + Named[K][Next] + " " + V + ") ";
        ++Next;
      }
      After |= L == "sat"; // (this time it may give up, and have no values)
    }
    if (After)
      C.store(W->Sc->Checks[I].Key, "sat", W->Replies[I]);
  }
  return true;
}

/// W with the guesses in Found as invariants, and the answers that are known:
/// what was proved without them is.
Work withFound(const Work &W, const std::set<size_t> &Found, const Solver &S,
               const Cache &C) {
  Work New(W.R);
  New.Found = Found;
  std::vector<std::string> Lines;
  for (const std::string &L : W.Sc->Lines) {
    auto G = GuessLine::read(L);
    Lines.push_back(G && Found.count(G->Index)
                        ? ("(assert " + G->Claim + ")").str()
                        : L);
  }
  New.Sc.emplace(std::move(Lines), S.Id);
  New.prepare(S, C);
  for (size_t I = 0; I < New.Answers.size(); ++I)
    if (W.Answers[I] == "unsat" && New.Answers[I] != "unsat") {
      New.Missing -= New.Answers[I].empty();
      New.Answers[I] = "unsat";
      C.store(New.Sc->Checks[I].Key, "unsat", "");
    }
  return New;
}

/// The search for the invariants of the loops of one routine.
struct Search {
  Work *Of;
  std::string Key;           ///< of what was found, in the cache
  std::set<size_t> Set;      ///< the guesses that are left
  std::optional<Work> Tried; ///< the routine with them
  std::set<size_t> Must;     ///< the checks that they have to prove
  std::vector<size_t> Order; ///< which to try without, the next one last
  bool Cached = false, Settled = false;

  /// What asks whether each guess in Set but Without holds where it has to, if
  /// all of them do elsewhere, and the checks in Must. Asked: the guess that
  /// each question is about.
  std::string script(std::optional<size_t> Without,
                     std::vector<std::optional<size_t>> &Asked) const {
    const Script &Sc = *Of->Sc;
    std::string Out;
    size_t Next = 0;
    for (size_t I = 0; I < Sc.Lines.size(); ++I) {
      llvm::StringRef L = Sc.Lines[I];
      if (Next < Sc.Checks.size() && I == Sc.Checks[Next].First) {
        if (Must.count(Next++)) {
          for (size_t K = I; K < I + 5; ++K)
            Out += Sc.Lines[K] + "\n";
          Asked.push_back(std::nullopt);
        }
        I += 4;
      } else if (auto G = GuessLine::read(L)) {
        if (!Set.count(G->Index) || G->Index == Without)
          continue;
        if (G->Asked) {
          Out += ("(push 1)\n(assert (not " + G->Claim +
                  "))\n(check-sat)\n(pop 1)\n")
                     .str();
          Asked.push_back(G->Index);
        }
        Out += ("(assert " + G->Claim + ")\n").str();
      } else if (L.starts_with(Script::Weaker)) {
        Out += L.substr(Script::Weaker.size()).str() + "\n";
        if (!llvm::StringRef(Sc.Lines[I + 1]).starts_with(Script::Weaker))
          ++I; // (as in Script::without)
      } else if (!L.starts_with(";")) {
        Out += Sc.Lines[I] + "\n";
      }
    }
    return Out;
  }
};

/// The answers to Scripts, Count[K] to each (what has no answer is "unknown").
std::vector<std::vector<std::string>>
answersTo(const std::vector<std::string> &Scripts,
          const std::vector<size_t> &Count, const Solver &S) {
  std::vector<std::vector<std::string>> Replies, Out(Scripts.size());
  std::vector<int> Status;
  if (!Scripts.empty() && !S.run(Scripts, Replies, Status))
    Replies.assign(Scripts.size(), {});
  for (size_t K = 0; K < Scripts.size(); ++K) {
    for (const std::string &L : Replies[K]) {
      if (llvm::StringRef(L).starts_with("(error")) // (see ask)
        break;
      if (isAnswer(L))
        Out[K].push_back(L);
    }
    Out[K].resize(Count[K], "unknown");
  }
  return Out;
}

/// Routines that are not proved may lack an invariant: looks for some among
/// the guesses of the encoder. First those that every loop keeps, if they are
/// all taken to hold when an iteration starts: without those that are not kept
/// the others are asked again, until all are. So a routine with them is as good
/// as one where they are written. Then, if more is proved with them, which of
/// them are not needed.
bool findInvariants(std::vector<Work> &Works, const Solver &Given,
                    const Cache &C) {
  Solver S = Given;
  S.Seconds = std::min(S.Seconds, 1u); // (there are many questions, most easy)
  std::vector<Search> All;
  for (Work &W : Works) {
    if (!W.Sc || W.R.Guesses.empty() || W.proved() == W.Answers.size())
      continue;
    Search &F = All.emplace_back();
    F.Of = &W;
    uint64_t H1 = Script::Seed1, H2 = Script::Seed2;
    auto Feed = [&](llvm::StringRef L) {
      Script::feed(H1, L);
      Script::feed(H2, L);
    };
    Feed(S.Id);
    Feed("guesses");
    for (const std::string &L : W.Sc->Lines)
      if (llvm::StringRef(L).starts_with(";") ? GuessLine::read(L).has_value()
                                              : !llvm::StringRef(L).starts_with("(echo "))
        Feed(L); // (not the lines, which may move)
    F.Key = Script::keyOf(H1, H2);
    std::string Answer, Reply;
    F.Cached = C.load(F.Key, Given.Seconds, Answer, Reply);
    for (size_t I = 0; !F.Cached && I < W.R.Guesses.size(); ++I)
      F.Set.insert(I);
    llvm::SmallVector<llvm::StringRef, 0> Numbers;
    if (F.Cached && Answer == "sat")
      llvm::StringRef(Reply).split(Numbers, ' ', -1, /*KeepEmpty=*/false);
    for (llvm::StringRef N : Numbers)
      if (size_t I; !N.getAsInteger(10, I) && I < W.R.Guesses.size())
        F.Set.insert(I);
  }
  // Asks a question about each of those Wanted; Take gets the answers.
  auto Ask = [&](llvm::function_ref<bool(const Search &)> Wanted,
                 llvm::function_ref<
                     void(Search &, const std::vector<std::optional<size_t>> &,
                          const std::vector<std::string> &)>
                     Take) {
    std::vector<Search *> Who;
    std::vector<std::string> Scripts;
    std::vector<std::vector<std::optional<size_t>>> Asked;
    std::vector<size_t> Count;
    for (Search &F : All)
      if (!F.Cached && !F.Set.empty() && Wanted(F)) {
        Who.push_back(&F);
        Asked.emplace_back();
        Scripts.push_back(F.script(F.Order.empty()
                                       ? std::nullopt
                                       : std::optional<size_t>(F.Order.back()),
                                   Asked.back()));
        Count.push_back(Asked.back().size());
      }
    auto Answers = answersTo(Scripts, Count, S);
    for (size_t K = 0; K < Who.size(); ++K)
      Take(*Who[K], Asked[K], Answers[K]);
    return !Who.empty();
  };
  // Proves the routines again, with what is left of their guesses (Cached: with
  // those that an earlier run found, whose answers it kept too).
  auto Again = [&](bool Cached) {
    std::vector<Search *> Who;
    std::vector<Work> Tried;
    for (Search &F : All)
      if (!F.Set.empty() && F.Cached == Cached) {
        Who.push_back(&F);
        Tried.push_back(withFound(*F.Of, F.Set, Given, C));
      }
    if (!ask(Tried, Cached ? Given : S, C))
      return false;
    for (size_t K = 0; K < Who.size(); ++K)
      Who[K]->Tried.emplace(std::move(Tried[K]));
    return true;
  };

  while (Ask([](const Search &F) { return !F.Settled; },
             [](Search &F, const std::vector<std::optional<size_t>> &Asked,
                const std::vector<std::string> &Answers) {
               F.Settled = true;
               for (size_t K = 0; K < Asked.size(); ++K)
                 if (Answers[K] != "unsat") {
                   F.Set.erase(*Asked[K]);
                   F.Settled = false;
                 }
             }))
    ;
  if (!Again(true) || !Again(false))
    return false;
  for (Search &F : All) {
    if (F.Cached || F.Set.empty())
      continue;
    const std::vector<std::string> &Old = F.Of->Answers, &New = F.Tried->Answers;
    for (size_t I = 0; I < New.size(); ++I)
      if (Old[I] != "unsat" && New[I] == "unsat")
        F.Must.insert(I);
    if (F.Must.empty()) {
      F.Set.clear();
      continue;
    }
    // (those in words go before the others, and the later first)
    for (bool Exact : {true, false})
      for (size_t I : F.Set)
        if (F.Of->R.Guesses[I].Exact == Exact)
          F.Order.push_back(I);
  }
  while (Ask([](const Search &F) { return !F.Order.empty(); },
             [](Search &F, const std::vector<std::optional<size_t>> &,
                const std::vector<std::string> &Answers) {
               if (llvm::all_of(Answers, [](const std::string &A) {
                     return A == "unsat";
                   }))
                 F.Set.erase(F.Order.back());
               F.Order.pop_back();
             }))
    ;
  for (Search &F : All) {
    if (!F.Cached) {
      std::string Numbers;
      for (size_t I : F.Set)
        Numbers += (Numbers.empty() ? "" : " ") + std::to_string(I);
      // (nothing: the solver may have given up, and may not with more time)
      if (F.Set.empty())
        C.store(F.Key, "unknown", std::to_string(Given.Seconds));
      else
        C.store(F.Key, "sat", Numbers);
      // Without those that were not needed the answers are the same: the values
      // that make a check fail do so when less is known. (One that the solver
      // gave up on had all its time without them.)
      if (!F.Set.empty()) {
        Work New = withFound(*F.Of, F.Set, Given, C);
        New.Answers = F.Tried->Answers;
        New.Replies = F.Tried->Replies;
        New.InBits = F.Tried->InBits;
        for (size_t I = 0; I < New.Answers.size(); ++I) {
          const std::string &A = New.Answers[I];
          New.Cached[I] = false;
          C.store(New.Sc->Checks[I].Key, A,
                  A == "sat"       ? New.Replies[I]
                  : A == "unknown" ? std::to_string(Given.Seconds)
                                   : "");
        }
        F.Tried.emplace(std::move(New));
      }
    }
    if (!F.Set.empty() && F.Tried->proved() > F.Of->proved())
      F.Of->take(std::move(*F.Tried));
  }
  return true;
}

/// A Reach of a routine: what is asked there, and the answer.
struct Reached {
  std::string At;   ///< line:column
  std::string What; ///< "requires", "before F" or "after F"
  std::string Script, Key, Answer;
};

std::vector<Reached> reaches(const Script &Sc, const std::string &Solver) {
  constexpr llvm::StringLiteral Mark = "; reach ";
  std::vector<Reached> Out;
  std::string Text;
  uint64_t H1 = Script::Seed1, H2 = Script::Seed2;
  Script::feed(H1, Solver);
  Script::feed(H2, Solver);
  for (size_t I = 0; I < Sc.Lines.size(); ++I) {
    llvm::StringRef L = Sc.Lines[I];
    if (L == "(push 1)") { // (a check: what it shows is said again after it)
      I += 4;
    } else if (L.consume_front(Mark)) {
      auto [At, Rest] = L.split(' ');
      auto [What, Term] = Rest.split(": ");
      std::string Ask = ("(assert " + Term + ")\n(check-sat)").str();
      uint64_t K1 = H1, K2 = H2;
      Script::feed(K1, Ask);
      Script::feed(K2, Ask);
      Out.push_back({At.str(), What.str(), Text + Ask + "\n",
                     Script::keyOf(K1, K2), ""});
    } else if (!L.starts_with(";")) {
      Text += Sc.Lines[I] + "\n";
      Script::feed(H1, L);
      Script::feed(H2, L);
    }
  }
  return Out;
}

/// What is proved is of little use where nothing satisfies the requires, or
/// what a routine that is not verified here promises: asks for it, of the
/// routines that are Proved, and gives the warnings of each: where, and what.
std::vector<std::vector<std::pair<std::string, std::string>>>
unreachable(const std::vector<Work> &Works, const std::vector<bool> &Proved,
            const Solver &S, const Cache &C) {
  std::vector<std::vector<Reached>> All(Works.size());
  std::vector<Reached *> Asked;
  std::vector<std::string> Scripts;
  for (size_t N = 0; N < Works.size(); ++N) {
    if (!Proved[N] || !Works[N].Sc)
      continue;
    All[N] = reaches(*Works[N].Sc, S.Id);
    for (Reached &Q : All[N]) {
      std::string Reply;
      if (C.load(Q.Key, S.Seconds, Q.Answer, Reply))
        continue;
      Asked.push_back(&Q);
      Scripts.push_back(Q.Script);
    }
  }
  std::vector<std::vector<std::string>> Replies;
  std::vector<int> Status;
  if (!Asked.empty() && S.run(Scripts, Replies, Status))
    for (size_t K = 0; K < Asked.size(); ++K)
      if (Replies[K].size() == 1 && isAnswer(Replies[K][0])) {
        Asked[K]->Answer = Replies[K][0];
        C.store(Asked[K]->Key, Asked[K]->Answer,
                Asked[K]->Answer == "unknown" ? std::to_string(S.Seconds) : "");
      }
  std::vector<std::vector<std::pair<std::string, std::string>>> Out(
      Works.size());
  for (size_t N = 0; N < Works.size(); ++N) {
    std::string Before;
    for (const Reached &Q : All[N]) {
      llvm::StringRef What = Q.What;
      if (What.starts_with("before "))
        Before = Q.Answer;
      else if (Q.Answer != "unsat")
        continue;
      else if (What == "requires")
        Out[N].push_back({Q.At, "no value satisfies the requires of " +
                                    Works[N].R.Name});
      else if (What.consume_front("after ") && Before == "sat")
        Out[N].push_back(
            {Q.At, ("nothing satisfies what " + What + " ensures here").str()});
    }
  }
  return Out;
}

/// The routines that are not proved among those that the proofs of Works[N]
/// rest on: which, and what became of them. One that is proved may rest on
/// others in turn.
std::vector<std::pair<std::string, std::string>>
restsOn(const std::vector<Work> &Works, const std::vector<std::string> &Status,
        size_t N) {
  std::vector<std::pair<std::string, std::string>> Out;
  std::set<size_t> Seen{N};
  std::function<void(size_t)> Visit = [&](size_t From) {
    for (const std::string &Name : Works[From].R.RestsOn)
      for (size_t K = 0; K < Works.size(); ++K) {
        const verify::Routine &R = Works[K].R;
        if (R.Name + " (line " + std::to_string(R.Line) + ")" != Name)
          continue;
        if (!Seen.insert(K).second)
          break;
        if (Status[K] == "proved")
          Visit(K);
        else
          Out.push_back({R.Name, Status[K]});
        break;
      }
  };
  Visit(N);
  return Out;
}

/// Proves the routines of one file and reports them. False if the solver
/// could not be used.
bool report(const std::vector<verify::Routine> &Routines,
            const std::string &File, const Solver &S, const Cache &C,
            Totals &T, std::set<std::string> &Assumed) {
  std::vector<Work> Works;
  for (const verify::Routine &R : Routines) {
    Work &W = Works.emplace_back(R);
    size_t Count = R.Unsupported.empty() ? R.Obligations.size() : 0;
    if (!Count)
      continue;
    W.Sc.emplace(R, S.Id);
    W.prepare(S, C);
  }
  if (!ask(Works, S, C) || !findInvariants(Works, S, C))
    return false;
  std::vector<std::string> All; // (what became of each)
  std::vector<bool> Proved;
  for (const Work &W : Works) {
    All.push_back(llvm::is_contained(W.Answers, "sat") ? "failed"
                  : !W.R.Unsupported.empty() ||
                          llvm::is_contained(W.Answers, "unknown")
                      ? "unknown"
                      : "proved");
    Proved.push_back(All.back() == "proved");
  }
  auto Warnings = unreachable(Works, Proved, S, C);
  for (size_t N = 0; N < Works.size(); ++N) {
    const Work &W = Works[N];
    const verify::Routine &R = W.R;
    const std::vector<std::string> &Answers = W.Answers;
    std::string Where = File + ":" + std::to_string(R.Line) + ": ";
    llvm::json::Object Entry{{"name", R.Name},
                             {"file", File},
                             {"line", static_cast<int64_t>(R.Line)}};
    // What keeps a routine with [Verified] from being what it asks ("": nothing).
    auto Verified = [&](const std::string &But) {
      if (!R.Verified)
        return;
      Entry["verified"] = But.empty();
      if (But.empty())
        return;
      ++T.Unmet;
      T.text() << Where << "required " << R.Name << ": it is [Verified], but "
               << But << '\n';
    };
    if (!R.Unsupported.empty()) {
      T.text() << Where << "unknown  " << R.Name << ": " << R.Unsupported
               << '\n';
      ++T.Unknown;
      Entry["status"] = "unknown";
      Entry["reason"] = R.Unsupported;
      llvm::json::Array Reasons;
      std::set<std::string> Kinds;
      for (const std::string &Why : R.Reasons) {
        if (T.WhyUnknown && Why != R.Unsupported)
          T.text() << "    and: " << Why << '\n';
        Reasons.push_back(Why);
        Kinds.insert(kindOfReason(Why));
      }
      Entry["reasons"] = std::move(Reasons);
      for (const std::string &Kind : Kinds) {
        ++T.Why[Kind].first;
        T.Why[Kind].second += Kinds.size() == 1;
      }
      Verified("it is unknown");
      T.Routines.push_back(std::move(Entry));
      continue;
    }
    unsigned Bad = 0, Open = 0;
    llvm::json::Array Failures;
    for (size_t I = 0; I < Answers.size(); ++I) {
      const verify::Obligation &O = R.Obligations[I];
      if (Answers[I] == "unsat") {
        if (llvm::StringRef Kind = verify::checkKind(O.Message); !Kind.empty()) {
          llvm::SmallString<256> Abs(File);
          llvm::sys::fs::make_absolute(Abs);
          T.Proofs.insert((Abs + ":" + llvm::Twine(O.Line) + ":" +
                           llvm::Twine(O.Column) + " " + Kind)
                              .str());
        }
        continue;
      }
      std::string At = File + ":" + std::to_string(O.Line) + ":" +
                       std::to_string(O.Column) + ": ";
      llvm::json::Object Failure{{"line", static_cast<int64_t>(O.Line)},
                                 {"column", static_cast<int64_t>(O.Column)},
                                 {"message", O.Message}};
      if (Answers[I] == "unknown") {
        ++Open;
        T.text() << At << "unknown  " << R.Name << ": " << O.Message
                 << " (the solver gave up)\n";
        T.NotAsked += W.Cached[I];
        Failure["status"] = "unknown";
        Failures.push_back(std::move(Failure));
        continue;
      }
      ++Bad;
      T.text() << At << "failed   " << R.Name << ": " << O.Message << '\n';
      Failure["status"] = "failed";
      std::map<std::string, std::string> V = values(W.Replies[I]);
      std::string When;
      llvm::json::Object Values;
      for (const auto &[Name, Constant] : O.Inputs)
        if (V.count(Constant)) {
          When += (When.empty() ? "" : ", ") + Name + " = " + V[Constant];
          Values[Name] = V[Constant];
        }
      if (!When.empty())
        Failure["values"] = std::move(Values);
      // (also without values: a string has none to show)
      Told Chosen = tellChoices(
          choicesOf(W.Sc->Lines, W.Sc->Checks[I].First), W.Replies[I], V);
      if (!Chosen.When.empty())
        When += (When.empty() ? "" : ", and ") + Chosen.When;
      if (!When.empty())
        T.text() << "    when " << When << '\n';
      if (!Chosen.Why.empty())
        T.text() << "    this may never occur: " << Chosen.Why << '\n';
      if (!Chosen.Json.empty())
        Failure["chosen"] = std::move(Chosen.Json);
      Failures.push_back(std::move(Failure));
    }
    const char *Status = "proved";
    if (Bad) {
      ++T.Failed;
      Status = "failed";
      Verified("it failed");
    } else if (Open) {
      ++T.Unknown;
      Status = "unknown";
      Verified("it is unknown");
    } else {
      ++T.Proved;
      T.text() << Where << "proved   " << R.Name << " ("
               << R.Obligations.size()
               << (R.Obligations.size() == 1 ? " check" : " checks") << ")";
      std::string But;
      llvm::json::Array Rests;
      for (const auto &[Name, State] : restsOn(Works, All, N)) {
        T.text() << ", if " << Name << " is right (it "
                 << (State == "failed" ? "failed" : "is unknown") << ")";
        Rests.push_back(llvm::json::Object{{"name", Name}, {"status", State}});
        if (But.empty())
          But = "it relies on " + Name + ", which " +
                (State == "failed" ? "failed" : "is unknown");
      }
      if (!Rests.empty())
        Entry["restsOn"] = std::move(Rests);
      // Whether it ends is another matter than whether a check can fail.
      if (R.Ends == "yes") {
        T.text() << "; ends";
        Entry["ends"] = true;
      } else if (!R.Ends.empty()) {
        T.text() << "; may not end: " << R.Ends;
        Entry["ends"] = false;
        Entry["endsReason"] = R.Ends;
      }
      if (T.Strict) {
        if (!W.Found.empty()) {
          // (the compiler does not know of them)
          const char *Why = "its proof needs an invariant that is not written";
          T.text() << "; keeps its checks: " << Why;
          Entry["keepsChecks"] = Why;
        } else if (R.NotElidable.empty()) {
          T.text() << "; its checks can be removed";
          T.Elidable.insert(verify::scriptHash(R) + " " + R.Name);
        } else {
          T.text() << "; keeps its checks: " << R.NotElidable;
          Entry["keepsChecks"] = R.NotElidable;
        }
      }
      T.text() << '\n';
      llvm::json::Array Warned;
      for (const auto &[At, What] : Warnings[N]) {
        T.text() << File << ":" << At << ": warning  " << R.Name << ": " << What
                 << '\n';
        auto [L, Column] = llvm::StringRef(At).split(':');
        int64_t LineNo = 0, ColumnNo = 0;
        L.getAsInteger(10, LineNo);
        Column.getAsInteger(10, ColumnNo);
        Warned.push_back(llvm::json::Object{
            {"line", LineNo}, {"column", ColumnNo}, {"message", What}});
        if (But.empty())
          But = What;
      }
      Verified(But);
      if (!Warned.empty())
        Entry["warnings"] = std::move(Warned);
    }
    if (!W.Found.empty()) {
      llvm::json::Array Found;
      for (size_t I : W.Found) {
        const verify::Guess &G = R.Guesses[I];
        T.text() << "    found: " << (G.Exact ? "invariant " : "") << G.Text
                 << " (line " << G.Line << ")\n";
        Found.push_back(llvm::json::Object{{"line", static_cast<int64_t>(G.Line)},
                                           {"text", G.Text},
                                           {"exact", G.Exact}});
      }
      Entry["found"] = std::move(Found);
    }
    Entry["status"] = Status;
    Entry["checks"] = static_cast<int64_t>(R.Obligations.size());
    if (!Failures.empty())
      Entry["failures"] = std::move(Failures);
    T.Routines.push_back(std::move(Entry));
    for (const std::string &A : R.Assumptions)
      Assumed.insert(A);
  }
  return true;
}

/// The first line `Path --version` writes (empty if it cannot be run).
std::string solverVersion(const std::string &Path) {
  llvm::SmallString<128> Out;
  if (llvm::sys::fs::createTemporaryFile("p3verify", "ver", Out))
    return "";
  std::vector<llvm::StringRef> Args{Path, "--version"};
  std::optional<llvm::StringRef> Redirects[] = {
      std::nullopt, llvm::StringRef(Out), llvm::StringRef(Out)};
  std::string Version;
  int RC = llvm::sys::ExecuteAndWait(Path, Args, std::nullopt, Redirects, 20);
  if (RC == 0)
    if (auto Buf = llvm::MemoryBuffer::getFile(Out))
      Version = (*Buf)->getBuffer().split('\n').first.rtrim('\r').str();
  llvm::sys::fs::remove(Out);
  return Version;
}

/// The solver Opts name, or the one found. False (reported) without one.
bool findSolver(const CompilerOptions &Opts, Solver &S) {
  S.Seconds = Opts.VerifySeconds ? Opts.VerifySeconds : 5;
  S.Path = Opts.VerifySolver;
  if (!S.Path.empty() && llvm::sys::path::parent_path(S.Path).empty())
    if (auto Found = llvm::sys::findProgramByName(S.Path))
      S.Path = *Found;
  for (const char *Name : {"z3", "cvc5"}) {
    if (!S.Path.empty())
      break;
    if (auto Found = llvm::sys::findProgramByName(Name))
      S.Path = *Found;
  }
  if (S.Path.empty()) {
    llvm::errs() << "p3: error: no SMT solver found: install z3 or cvc5, or "
                    "give --solver=PATH\n";
    return false;
  }
  S.Cvc5 = llvm::sys::path::filename(S.Path).contains("cvc5");
  // (a new solver at the same path may answer otherwise: the key has what it
  // says it is; "1" is the version of the cache's files)
  std::string Version = solverVersion(S.Path);
  if (!Version.empty())
    S.Id = S.Path + "\n" + Version + "\ncache 1";
  return true;
}

} // namespace

int p3::runVerify(llvm::ArrayRef<const char *> Args) {
  Options O;
  for (size_t I = 0; I < Args.size(); ++I) {
    llvm::StringRef A = Args[I];
    if (A == "--checks-only")
      O.ChecksOnly = true;
    else if (A == "--json")
      O.Json = true;
    else if (A == "--no-cache")
      O.NoCache = true;
    else if (A == "--why-unknown")
      O.WhyUnknown = true;
    else if (A.consume_front("--write-proofs="))
      O.WriteProofs = A.str();
    else if (A.consume_front("--write-elision="))
      O.WriteElision = A.str();
    else if (A.consume_front("--solver="))
      O.Solver = A.str();
    else if (A.consume_front("--jobs=")) {
      if (A.getAsInteger(10, O.Jobs) || O.Jobs < 1 || O.Jobs > 256) {
        llvm::errs() << "p3: error: --jobs takes a number from 1 to 256\n";
        return 1;
      }
    } else if (A.consume_front("--timeout=")) {
      if (A.getAsInteger(10, O.Seconds) || O.Seconds == 0 ||
          O.Seconds > 3600) {
        llvm::errs() << "p3: error: --timeout takes seconds, from 1 to 3600\n";
        return 1;
      }
    } else if (A.consume_front("--mode=")) {
      if (A == "iso")
        O.Mode = LangMode::ISO;
      else if (A == "tp")
        O.Mode = LangMode::TP;
      else if (A == "objfpc")
        O.Mode = LangMode::ObjFPC;
      else if (A == "delphi")
        O.Mode = LangMode::Delphi;
      else {
        llvm::errs() << "p3: error: unknown mode '" << A << "'\n";
        return 1;
      }
    } else if (A == "-I" && I + 1 < Args.size())
      O.IncludeDirs.push_back(Args[++I]);
    else if (A.starts_with("-I") && A.size() > 2)
      O.IncludeDirs.push_back(A.drop_front(2).str());
    else if (A == "-h" || A == "--help") {
      usage(llvm::outs());
      return 0;
    } else if (A.starts_with("-")) {
      llvm::errs() << "p3: error: unknown option '" << A << "' for p3 verify\n";
      return 1;
    } else
      O.Inputs.push_back(A.str());
  }
  if (O.Inputs.empty()) {
    usage(llvm::errs());
    return 1;
  }
  if (O.ChecksOnly && !O.WriteElision.empty()) {
    llvm::errs() << "p3: error: --write-elision needs the ensures: it cannot "
                    "be used with --checks-only\n";
    return 1;
  }
  if (const char *V = std::getenv("P3_VERIFY_JOBS"); V && !O.Jobs)
    if (llvm::StringRef(V).getAsInteger(10, O.Jobs) || O.Jobs < 0 ||
        O.Jobs > 256)
      O.Jobs = 0;
  std::vector<std::string> Files;
  bool OK = runner::expandInputs(O.Inputs, Files);
  Totals T;
  T.Json = O.Json;
  T.WhyUnknown = O.WhyUnknown;
  T.Strict = !O.WriteElision.empty();
  Cache C;
  if (!O.NoCache)
    C.Dir = Cache::directory();
  std::set<std::string> Assumed;
  for (const std::string &File : Files) {
    CompilerOptions Opts = runner::baseOptions(O.IncludeDirs);
    Opts.InputFile = File;
    Opts.Act = Action::EmitSMT;
    if (O.Mode) {
      Opts.Mode = *O.Mode;
      Opts.GivenMode = true;
    }
    Opts.VerifySolver = O.Solver;
    Opts.VerifySeconds = O.Seconds;
    Opts.VerifyChecksOnly = O.ChecksOnly;
    Opts.VerifyStrict = T.Strict;
    Driver D(Opts, llvm::errs());
    bool Usable = true;
    D.setVerifyCallback([&](const std::vector<verify::Routine> &Routines) {
      Solver S; // (as the command line and the project file say)
      Cache Use = C;
      Usable = findSolver(D.getOptions(), S);
      S.Jobs = O.Jobs;
      if (S.Id.empty())
        Use.Dir.clear(); // (the solver's version is not known)
      Usable = Usable && report(Routines, File, S, Use, T, Assumed);
    });
    if (D.run() != 0)
      OK = false;
    if (!Usable)
      return 1;
  }
  if (O.Json) {
    llvm::json::Array Assumptions;
    for (const std::string &A : Assumed)
      Assumptions.push_back(A);
    llvm::json::Object Root{{"p3Verify", 1},
                            {"routines", std::move(T.Routines)},
                            {"assumed", std::move(Assumptions)},
                            {"proved", static_cast<int64_t>(T.Proved)},
                            {"failed", static_cast<int64_t>(T.Failed)},
                            {"unknown", static_cast<int64_t>(T.Unknown)}};
    llvm::outs() << llvm::json::Value(std::move(Root)) << "\n";
  } else {
    if (O.WhyUnknown && !T.Why.empty()) {
      // (those that a change would win first)
      std::vector<std::pair<std::string, std::pair<unsigned, unsigned>>> Kinds(
          T.Why.begin(), T.Why.end());
      std::stable_sort(Kinds.begin(), Kinds.end(),
                       [](const auto &A, const auto &B) {
                         return A.second.second != B.second.second
                                    ? A.second.second > B.second.second
                                    : A.second.first > B.second.first;
                       });
      llvm::outs() << "why unknown: the routines that have only this reason, "
                      "and all that have it\n";
      for (const auto &[Kind, Count] : Kinds)
        llvm::outs() << llvm::format("%6u %6u  ", Count.second, Count.first)
                     << Kind << '\n';
    }
    for (const std::string &A : Assumed)
      llvm::outs() << "assumed: " << A << '\n';
    llvm::outs() << "p3 verify: " << T.Proved << " proved, " << T.Failed
                 << " failed, " << T.Unknown << " unknown";
    if (T.Unmet)
      llvm::outs() << "; " << T.Unmet << " [Verified] not proved";
    llvm::outs() << '\n';
  }
  if (T.NotAsked) { // (not in the report: it is the same as the first time)
    llvm::outs().flush();
    llvm::errs() << "p3: note: " << T.NotAsked
                 << (T.NotAsked == 1 ? " check that the solver gave up on earlier"
                                       " was"
                                     : " checks that the solver gave up on "
                                       "earlier were")
                 << " not asked again (--no-cache or a longer --timeout does)\n";
  }
  auto Write = [](const std::string &Path, const std::string &Header,
                  const std::set<std::string> &Lines) {
    std::error_code EC;
    llvm::raw_fd_ostream OS(Path, EC, llvm::sys::fs::OF_Text);
    if (EC) {
      llvm::errs() << "p3: error: cannot write '" << Path
                   << "': " << EC.message() << '\n';
      return false;
    }
    OS << Header;
    for (const std::string &L : Lines)
      OS << L << '\n';
    return true;
  };
  if (!O.WriteProofs.empty() && !Write(O.WriteProofs, "", T.Proofs))
    return 1;
  if (!O.WriteElision.empty() &&
      !Write(O.WriteElision, verify::elisionHeader() + "\n", T.Elidable))
    return 1;
  return OK && !T.Failed && !T.Unmet ? 0 : 1;
}
