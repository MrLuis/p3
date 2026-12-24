// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Verify.cpp - p3 verify ---------------------------------------------===//
//
// See Verify.h. The solver (z3 or cvc5) is a child process, given a script in
// a file. A failed check is run again for the values: a solver only has them
// after "sat". The report is the same from the self-hosted compiler.
//
//===----------------------------------------------------------------------===//

#include "p3/Driver/Verify.h"
#include "Runner.h"

#include "p3/Basic/Diagnostics.h"
#include "p3/Basic/SourceManager.h"
#include "p3/Driver/Driver.h"
#include "p3/Verify/Verify.h"

#include "llvm/ADT/StringExtras.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/JSON.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/Path.h"
#include "llvm/Support/Program.h"
#include "llvm/Support/raw_ostream.h"

#include <map>
#include <optional>
#include <set>

using namespace p3;

namespace {

struct Options {
  std::string Solver;
  unsigned Seconds = 0; ///< per check (0: the project's, else 5)
  bool ChecksOnly = false, Json = false, NoCache = false;
  std::string WriteProofs; ///< --write-proofs=FILE
  std::string WriteElision; ///< --write-elision=FILE
  std::vector<std::string> IncludeDirs, Inputs;
  std::optional<LangMode> Mode;
};

void usage(llvm::raw_ostream &OS) {
  OS << "usage: p3 verify [--checks-only] [--json] [--solver=PATH] "
        "[--timeout=SECONDS]\n"
        "                 [--mode=MODE] [-I dir]... <file|directory>...\n"
        "  Proves, with an SMT solver, that the routines cannot fail a check\n"
        "  (overflow, division by zero, ranges, Assert) and that their ensures\n"
        "  hold where their requires do.\n"
        "  --checks-only      what can fail, without the ensures\n"
        "  --json             write the result as JSON\n"
        "  --solver=PATH      z3 or cvc5 (the one found on the PATH)\n"
        "  --timeout=SECONDS  for each check (5)\n"
        "  --no-cache         ask the solver again, keeping no answers\n"
        "  --write-proofs=FILE  write the checks proved, for p3 --audit-proofs\n"
        "  --write-elision=FILE  prove more strictly, and write the routines\n"
        "                     proved, for p3 --felide-proved-checks\n"
        "  --mode=MODE        iso, tp or objfpc (objfpc, or the project's)\n"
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

  /// The lines the solver wrote for Script; false if it could not run.
  bool run(const std::string &Script, std::vector<std::string> &Lines) const {
    llvm::SmallString<128> In, Out;
    int FD;
    if (llvm::sys::fs::createTemporaryFile("p3verify", "smt2", FD, In))
      return false;
    {
      llvm::raw_fd_ostream OS(FD, /*shouldClose=*/true);
      OS << Script;
    }
    if (llvm::sys::fs::createTemporaryFile("p3verify", "out", Out)) {
      llvm::sys::fs::remove(In);
      return false;
    }
    std::vector<std::string> Args{Path};
    if (Cvc5) {
      Args.push_back("--incremental");
      Args.push_back("--lang=smt2");
      Args.push_back("--tlimit-per=" + std::to_string(Seconds * 1000));
    } else {
      Args.push_back("-smt2");
      Args.push_back("-t:" + std::to_string(Seconds * 1000));
    }
    Args.push_back(std::string(In));
    std::vector<llvm::StringRef> Refs(Args.begin(), Args.end());
    std::optional<llvm::StringRef> Redirects[] = {
        std::nullopt, llvm::StringRef(Out), llvm::StringRef(Out)};
    std::string Error;
    bool Failed = false;
    llvm::sys::ExecuteAndWait(Path, Refs, std::nullopt, Redirects, 0, 0,
                              &Error, &Failed);
    if (auto Buf = llvm::MemoryBuffer::getFile(Out)) {
      llvm::SmallVector<llvm::StringRef, 0> Split;
      (*Buf)->getBuffer().split(Split, '\n', -1, /*KeepEmpty=*/false);
      for (llvm::StringRef L : Split)
        Lines.push_back(L.rtrim('\r').str());
    }
    llvm::sys::fs::remove(In);
    llvm::sys::fs::remove(Out);
    return !Failed;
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

/// (fp sign exponent mantissa) of a Double, as its bits: "0x3FF8000000000000"
/// (a decimal text could differ between the two compilers; the zeros, the
/// infinities and NaNs are named).
std::string doubleText(const std::string &Sign, const std::string &Exp,
                       const std::string &Mant) {
  uint64_t S, E, M;
  unsigned WS, WE, WM;
  if (!bitsOf(Sign, S, WS) || !bitsOf(Exp, E, WE) || !bitsOf(Mant, M, WM) ||
      WE != 11 || WM != 52)
    return "?";
  if (E == 2047)
    return M ? "NaN" : (S ? "-Infinity" : "Infinity");
  uint64_t Bits = (S << 63) | (E << 52) | M;
  if (!(Bits << 1))
    return S ? "-0.0" : "0.0";
  static const char Digits[] = "0123456789ABCDEF";
  std::string Text = "0x";
  for (int I = 15; I >= 0; --I)
    Text += Digits[(Bits >> (4 * I)) & 15];
  return Text;
}

/// The values in the reply to (get-value ...): "((a 1) (b (- 2)))".
std::map<std::string, std::string> values(llvm::StringRef Text) {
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
  std::map<std::string, std::string> Out;
  for (size_t I = 0; I + 1 < Tokens.size(); ++I) {
    if (Tokens[I] != "(" || Tokens[I + 1] == "(" || Tokens[I + 1] == "-")
      continue;
    const std::string &Name = Tokens[I + 1];
    if (I + 2 >= Tokens.size())
      break;
    if (Tokens[I + 2] != "(")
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

/// R's script with only the check of Obligation Index, asking for its values.
std::string modelScript(const verify::Routine &R, unsigned Index) {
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
  // the values, asked before the (pop) that ends the check
  size_t Pop = Script.rfind("(pop 1)");
  std::string Ask = "(get-value (";
  for (size_t I = 0; I < R.Obligations[Index].Inputs.size(); ++I)
    Ask += (I ? " " : "") + R.Obligations[Index].Inputs[I].second;
  Ask += "))\n";
  if (Pop != std::string::npos)
    Script.insert(Pop, Ask);
  return Script;
}

/// The answers of earlier runs, one file for each check, named after a hash
/// of all the solver is told up to it: an "unsat" or a "sat" (with the values
/// it gave) holds for the same text whatever the source around it says now.
/// ("unknown" depends on the time given, so it is asked again.)
struct Cache {
  std::string Dir; ///< empty: none

  bool load(const std::string &Key, std::string &Answer,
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
        (Lines[0] != "sat" && Lines[0] != "unsat"))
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

  Script(const verify::Routine &R, const std::string &Solver) {
    std::string Text;
    llvm::raw_string_ostream OS(Text);
    verify::printSmtLib(R, OS);
    llvm::SmallVector<llvm::StringRef, 0> Split;
    llvm::StringRef(Text).split(Split, '\n', -1, /*KeepEmpty=*/false);
    for (llvm::StringRef L : Split)
      Lines.push_back(L.str());

    // Two FNV-1a of different seeds, of what is said so far.
    uint64_t H1 = 14695981039346656037ull, H2 = 7809847782465536322ull;
    auto Feed = [](uint64_t &H, llvm::StringRef S) {
      for (unsigned char C : S)
        H = (H ^ C) * 1099511628211ull;
      H = (H ^ '\n') * 1099511628211ull;
    };
    Feed(H1, Solver);
    Feed(H2, Solver);
    std::string Values;
    for (size_t I = 0; I < Lines.size(); ++I) {
      llvm::StringRef L = Lines[I];
      if (L.starts_with("; values:")) {
        Values = Lines[I];
      } else if (L == "(push 1)" && I + 4 < Lines.size()) {
        // (not the echo: the line numbers may move)
        uint64_t K1 = H1, K2 = H2;
        for (const std::string *S : {&Values, &Lines[I + 2]}) {
          Feed(K1, *S);
          Feed(K2, *S);
        }
        Checks.push_back({I, llvm::utohexstr(K1, /*LowerCase=*/true, 16) +
                                 llvm::utohexstr(K2, true, 16)});
        Values.clear();
        I += 4;
      } else if (L.starts_with(Weaker)) {
        HasWeaker = true;
      } else if (!L.starts_with(";")) {
        Feed(H1, L);
        Feed(H2, L);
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

struct Totals {
  unsigned Proved = 0, Failed = 0, Unknown = 0;
  bool Json = false;
  llvm::json::Array Routines; ///< (--json)
  /// The checks proved, "path:line:col kind" (--write-proofs).
  std::set<std::string> Proofs;
  bool Strict = false;            ///< --write-elision
  std::set<std::string> Elidable; ///< the script's hash and the name

  llvm::raw_ostream &text() { return Json ? llvm::nulls() : llvm::outs(); }
};

/// Proves the routines of one file and reports them. False if the solver
/// could not be used.
bool report(const std::vector<verify::Routine> &Routines,
            const std::string &File, const Solver &S, const Cache &C,
            Totals &T, std::set<std::string> &Assumed) {
  for (const verify::Routine &R : Routines) {
    std::string Where = File + ":" + std::to_string(R.Line) + ": ";
    llvm::json::Object Entry{{"name", R.Name},
                             {"file", File},
                             {"line", static_cast<int64_t>(R.Line)}};
    if (!R.Unsupported.empty()) {
      T.text() << Where << "unknown  " << R.Name << ": " << R.Unsupported
               << '\n';
      ++T.Unknown;
      Entry["status"] = "unknown";
      Entry["reason"] = R.Unsupported;
      T.Routines.push_back(std::move(Entry));
      continue;
    }
    size_t Count = R.Obligations.size();
    std::vector<std::string> Answers(Count), Replies(Count);
    std::vector<bool> Cached(Count, false);
    std::optional<Script> Sc;
    size_t Missing = 0;
    if (Count) {
      Sc.emplace(R, S.Id);
      for (size_t I = 0; I < Count && I < Sc->Checks.size(); ++I) {
        Cached[I] = C.load(Sc->Checks[I].Key, Answers[I], Replies[I]);
        Missing += !Cached[I];
      }
    }
    // First without the exact meaning of operations on bits, which can keep a
    // solver from what does not need it. Only "unsat" counts then: it knows
    // less than is true, so it proves nothing false, but a "sat" may be.
    for (bool Weak : {true, false}) {
      if (!Missing || (Weak && !Sc->HasWeaker))
        continue;
      std::vector<std::string> Lines, Said;
      if (!S.run(Sc->without(Answers, Weak), Lines)) {
        llvm::errs() << "p3: error: cannot run '" << S.Path << "'\n";
        return false;
      }
      for (const std::string &L : Lines) {
        if (llvm::StringRef(L).starts_with("(error")) {
          llvm::errs() << "p3: error: the solver rejected what p3 wrote for "
                       << R.Name << ": " << L << '\n';
          return false;
        }
        if (isAnswer(L))
          Said.push_back(L);
      }
      if (Said.size() != Missing) {
        llvm::errs() << "p3: error: the solver answered " << Said.size()
                     << " of " << Missing << " checks of " << R.Name
                     << (Lines.empty() ? "" : ": " + Lines.front()) << '\n';
        return false;
      }
      size_t Next = 0;
      for (size_t I = 0; I < Count; ++I) {
        if (!Answers[I].empty())
          continue;
        const std::string &Answer = Said[Next++];
        if (Weak && Answer != "unsat")
          continue;
        Answers[I] = Answer;
        --Missing;
        if (Answer == "unsat")
          C.store(Sc->Checks[I].Key, Answer, "");
      }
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
        Failure["status"] = "unknown";
        Failures.push_back(std::move(Failure));
        continue;
      }
      ++Bad;
      T.text() << At << "failed   " << R.Name << ": " << O.Message << '\n';
      Failure["status"] = "failed";
      std::string Text = Replies[I];
      bool Have = Cached[I];
      if (!Have && !O.Inputs.empty()) {
        std::vector<std::string> Model;
        Have = S.run(modelScript(R, static_cast<unsigned>(I)), Model);
        bool After = false;
        for (const std::string &L : Model) {
          if (After)
            Text += L + " ";
          After |= isAnswer(L);
        }
      }
      if (!Cached[I] && (Have || O.Inputs.empty()))
        C.store(Sc->Checks[I].Key, Answers[I], Text);
      if (!O.Inputs.empty() && Have) {
        std::map<std::string, std::string> V = values(Text);
        std::string When;
        llvm::json::Object Values;
        for (const auto &[Name, Constant] : O.Inputs)
          if (V.count(Constant)) {
            When += (When.empty() ? "" : ", ") + Name + " = " + V[Constant];
            Values[Name] = V[Constant];
          }
        if (!When.empty()) {
          T.text() << "    when " << When << '\n';
          Failure["values"] = std::move(Values);
        }
      }
      Failures.push_back(std::move(Failure));
    }
    const char *Status = "proved";
    if (Bad) {
      ++T.Failed;
      Status = "failed";
    } else if (Open) {
      ++T.Unknown;
      Status = "unknown";
    } else {
      ++T.Proved;
      T.text() << Where << "proved   " << R.Name << " ("
               << R.Obligations.size()
               << (R.Obligations.size() == 1 ? " check" : " checks") << ")";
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
        if (R.NotElidable.empty()) {
          T.text() << "; its checks can be removed";
          T.Elidable.insert(verify::scriptHash(R) + " " + R.Name);
        } else {
          T.text() << "; keeps its checks: " << R.NotElidable;
          Entry["keepsChecks"] = R.NotElidable;
        }
      }
      T.text() << '\n';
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
    else if (A.consume_front("--write-proofs="))
      O.WriteProofs = A.str();
    else if (A.consume_front("--write-elision="))
      O.WriteElision = A.str();
    else if (A.consume_front("--solver="))
      O.Solver = A.str();
    else if (A.consume_front("--timeout=")) {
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
  std::vector<std::string> Files;
  bool OK = runner::expandInputs(O.Inputs, Files);
  Totals T;
  T.Json = O.Json;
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
    for (const std::string &A : Assumed)
      llvm::outs() << "assumed: " << A << '\n';
    llvm::outs() << "p3 verify: " << T.Proved << " proved, " << T.Failed
                 << " failed, " << T.Unknown << " unknown\n";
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
  return OK && !T.Failed ? 0 : 1;
}
