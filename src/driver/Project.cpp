// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Project.cpp - p3.json project settings ----------------------------===//
//
// A small JSON reader (strict JSON; strings up to 255 bytes, as in the
// self-hosted compiler, whose selfhost/pcproject.pas this mirrors so both
// report the same diagnostics) and the settings it may hold.
//
//===----------------------------------------------------------------------===//

#include "p3/Driver/Project.h"
#include "p3/Driver/Generators.h"
#include "p3/Basic/ConditionalSymbol.h"
#include "p3/Basic/Diagnostics.h"
#include "p3/Basic/SourceManager.h"

#include "llvm/Support/FileSystem.h"

#include <algorithm>
#include <cctype>

#include <memory>
#include <optional>
#include <string>
#include <vector>

using namespace p3;

namespace {

//===----------------------------------------------------------------------===//
// Paths (lexical, '/'-separated, as the self-hosted compiler does them)
//===----------------------------------------------------------------------===//

/// P with '/' separators: on Windows its backslashes become slashes.
std::string slashes(std::string P) {
#ifdef _WIN32
  for (char &C : P)
    if (C == '\\')
      C = '/';
#endif
  return P;
}

/// The length of P's root: 1 for "/", on Windows 3 for a drive ("C:/");
/// 0 for a relative path.
size_t rootLength(const std::string &P) {
#ifdef _WIN32
  if (P.size() >= 3 && std::isalpha((unsigned char)P[0]) && P[1] == ':' &&
      P[2] == '/')
    return 3;
#endif
  return !P.empty() && P[0] == '/' ? 1 : 0;
}

/// Path made absolute (against the current directory) without "." and
/// ".." components.
std::string absolutePath(const std::string &P) {
  std::string Full = slashes(P);
  if (rootLength(Full) == 0) {
    llvm::SmallString<256> Cwd;
    llvm::sys::fs::current_path(Cwd);
    Full = slashes(std::string(Cwd)) + "/" + Full;
  }
  size_t Root = rootLength(Full);
  std::vector<std::string> Parts;
  size_t I = Root;
  while (I <= Full.size()) {
    size_t J = Full.find('/', I);
    if (J == std::string::npos)
      J = Full.size();
    std::string C = Full.substr(I, J - I);
    if (C == "..") {
      if (!Parts.empty())
        Parts.pop_back();
    } else if (!C.empty() && C != ".") {
      Parts.push_back(C);
    }
    I = J + 1;
  }
  std::string R = Full.substr(0, Root);
  for (size_t K = 0; K < Parts.size(); ++K)
    R += (K ? "/" : "") + Parts[K];
  return R;
}

/// The directory of an absolute path ("/" for "/x", "C:/" for "C:/x"), or
/// "" for a root.
std::string parentDir(const std::string &P) {
  size_t Root = rootLength(P);
  if (P.size() <= Root)
    return "";
  size_t S = P.rfind('/');
  return S == std::string::npos || S < Root ? P.substr(0, Root) : P.substr(0, S);
}

std::string joinPath(const std::string &Dir, const std::string &Name) {
  return Dir.back() == '/' ? Dir + Name : Dir + "/" + Name;
}

bool isRegularFile(const std::string &P) {
  return llvm::sys::fs::is_regular_file(P);
}

//===----------------------------------------------------------------------===//
// JSON
//===----------------------------------------------------------------------===//

struct JValue {
  enum Kind { Object, Array, String, Number, Bool, Null } K = Null;
  size_t Begin = 0, End = 0; ///< offsets in the file
  std::string Text;          ///< String: the value; Number: as written
  bool B = false;
  struct Member {
    std::string Name;
    size_t NameBegin, NameEnd;
    std::unique_ptr<JValue> Value;
  };
  std::vector<Member> Members;                ///< Object
  std::vector<std::unique_ptr<JValue>> Elems; ///< Array
};

class JSONReader {
  llvm::StringRef Data;
  size_t Pos = 0;
  SourceLocation Start;
  DiagnosticsEngine &Diags;
  unsigned Depth = 0;

  SourceLocation locAt(size_t Off) const {
    return Start.getLocWithOffset(static_cast<int>(Off));
  }
  void error(size_t Off, const llvm::Twine &Msg) { Diags.error(locAt(Off), Msg); }

  void skipSpace() {
    while (Pos < Data.size() && (Data[Pos] == ' ' || Data[Pos] == '\t' ||
                                 Data[Pos] == '\n' || Data[Pos] == '\r'))
      ++Pos;
  }
  char peek() const { return Pos < Data.size() ? Data[Pos] : '\0'; }
  bool atEnd() const { return Pos >= Data.size(); }

  static int hexValue(char C) {
    if (C >= '0' && C <= '9')
      return C - '0';
    if (C >= 'a' && C <= 'f')
      return C - 'a' + 10;
    if (C >= 'A' && C <= 'F')
      return C - 'A' + 10;
    return -1;
  }

  /// A string at Pos (its opening quote): its value in Out.
  bool readString(std::string &Out) {
    size_t Begin = Pos++;
    Out.clear();
    while (true) {
      if (atEnd() || Data[Pos] == '\n') {
        error(Begin, "unterminated string");
        return false;
      }
      char C = Data[Pos];
      if (C == '"') {
        ++Pos;
        break;
      }
      if (static_cast<unsigned char>(C) < 0x20) {
        error(Pos, "control character in a string; write it as an escape "
                   "such as \\t");
        return false;
      }
      if (C != '\\') {
        Out += C;
        ++Pos;
        continue;
      }
      size_t EscBegin = Pos++;
      char E = peek();
      ++Pos;
      switch (E) {
      case '"': Out += '"'; break;
      case '\\': Out += '\\'; break;
      case '/': Out += '/'; break;
      case 'b': Out += '\b'; break;
      case 'f': Out += '\f'; break;
      case 'n': Out += '\n'; break;
      case 'r': Out += '\r'; break;
      case 't': Out += '\t'; break;
      case 'u': {
        unsigned V = 0;
        for (int I = 0; I < 4; ++I) {
          int H = hexValue(peek());
          if (H < 0) {
            error(EscBegin, "invalid escape sequence in a string");
            return false;
          }
          V = V * 16 + static_cast<unsigned>(H);
          ++Pos;
        }
        if (V < 0x80) {
          Out += static_cast<char>(V);
        } else if (V < 0x800) {
          Out += static_cast<char>(0xC0 | (V >> 6));
          Out += static_cast<char>(0x80 | (V & 0x3F));
        } else {
          Out += static_cast<char>(0xE0 | (V >> 12));
          Out += static_cast<char>(0x80 | ((V >> 6) & 0x3F));
          Out += static_cast<char>(0x80 | (V & 0x3F));
        }
        break;
      }
      default:
        error(EscBegin, "invalid escape sequence in a string");
        return false;
      }
    }
    if (Out.size() > 255) {
      error(Begin, "string longer than 255 characters");
      return false;
    }
    return true;
  }

  bool isDigit(char C) const { return C >= '0' && C <= '9'; }

  bool readNumber(JValue &V) {
    size_t Begin = Pos;
    if (peek() == '-')
      ++Pos;
    bool OK = isDigit(peek());
    if (peek() == '0') {
      ++Pos;
    } else {
      while (isDigit(peek()))
        ++Pos;
    }
    if (OK && peek() == '.') {
      ++Pos;
      OK = isDigit(peek());
      while (isDigit(peek()))
        ++Pos;
    }
    if (OK && (peek() == 'e' || peek() == 'E')) {
      ++Pos;
      if (peek() == '+' || peek() == '-')
        ++Pos;
      OK = isDigit(peek());
      while (isDigit(peek()))
        ++Pos;
    }
    if (!OK) {
      error(Begin, "invalid number");
      return false;
    }
    V.K = JValue::Number;
    V.Text = Data.substr(Begin, Pos - Begin).str();
    return true;
  }

  bool readWord(JValue &V) {
    size_t Begin = Pos;
    while (peek() >= 'a' && peek() <= 'z')
      ++Pos;
    llvm::StringRef W = Data.substr(Begin, Pos - Begin);
    if (W == "true" || W == "false") {
      V.K = JValue::Bool;
      V.B = W == "true";
      return true;
    }
    if (W == "null") {
      V.K = JValue::Null;
      return true;
    }
    error(Begin, "expected a value (an object, array, string, number, true, "
                 "false or null)");
    return false;
  }

public:
  JSONReader(llvm::StringRef Data, SourceLocation Start, DiagnosticsEngine &D)
      : Data(Data), Start(Start), Diags(D) {}

  std::unique_ptr<JValue> readValue() {
    skipSpace();
    auto V = std::make_unique<JValue>();
    V->Begin = Pos;
    if (++Depth > 64) {
      error(Pos, "values nested too deeply");
      return nullptr;
    }
    bool OK;
    char C = peek();
    if (C == '{') {
      ++Pos;
      V->K = JValue::Object;
      OK = readMembers(*V);
    } else if (C == '[') {
      ++Pos;
      V->K = JValue::Array;
      OK = readElements(*V);
    } else if (C == '"') {
      V->K = JValue::String;
      OK = readString(V->Text);
    } else if (C == '-' || isDigit(C)) {
      OK = readNumber(*V);
    } else if (C >= 'a' && C <= 'z') {
      OK = readWord(*V);
    } else {
      error(Pos, "expected a value (an object, array, string, number, true, "
                 "false or null)");
      OK = false;
    }
    --Depth;
    V->End = Pos;
    return OK ? std::move(V) : nullptr;
  }

  bool readMembers(JValue &V) {
    skipSpace();
    if (peek() == '}') {
      ++Pos;
      return true;
    }
    while (true) {
      skipSpace();
      if (peek() != '"') {
        error(Pos, "expected a string (the name of a setting)");
        return false;
      }
      JValue::Member M;
      M.NameBegin = Pos;
      if (!readString(M.Name))
        return false;
      M.NameEnd = Pos;
      skipSpace();
      if (peek() != ':') {
        error(Pos, "expected ':' after the name");
        return false;
      }
      ++Pos;
      M.Value = readValue();
      if (!M.Value)
        return false;
      V.Members.push_back(std::move(M));
      skipSpace();
      if (peek() == ',') {
        ++Pos;
        continue;
      }
      if (peek() == '}') {
        ++Pos;
        return true;
      }
      error(Pos, "expected ',' or '}'");
      return false;
    }
  }

  bool readElements(JValue &V) {
    skipSpace();
    if (peek() == ']') {
      ++Pos;
      return true;
    }
    while (true) {
      std::unique_ptr<JValue> E = readValue();
      if (!E)
        return false;
      V.Elems.push_back(std::move(E));
      skipSpace();
      if (peek() == ',') {
        ++Pos;
        continue;
      }
      if (peek() == ']') {
        ++Pos;
        return true;
      }
      error(Pos, "expected ',' or ']'");
      return false;
    }
  }

  /// The whole file: one object.
  std::unique_ptr<JValue> readFile() {
    skipSpace();
    if (peek() != '{') {
      error(Pos, "a project file holds an object: { \"main\": ... }");
      return nullptr;
    }
    std::unique_ptr<JValue> V = readValue();
    if (!V)
      return nullptr;
    skipSpace();
    if (!atEnd()) {
      error(Pos, "unexpected text after the project's settings");
      return nullptr;
    }
    return V;
  }
};

//===----------------------------------------------------------------------===//
// Settings
//===----------------------------------------------------------------------===//

/// The version of the project file's format that this compiler reads: the
/// "formatVersion" setting, 1 when absent. It changes when an existing file
/// would be read differently; "version" is the project's own.
constexpr unsigned ProjectFormat = 1;

/// The settings of a project file, checked.
struct Settings {
  std::optional<std::string> Main, Output, Target, CPU, Features, GeneratedDir;
  std::optional<bool> CodeView; // "debugFormat": "codeview" (true) or "dwarf"
  std::optional<LangMode> Mode;
  std::optional<SafeLevel> Safe;
  std::optional<CompilerOptions::VerboseMode> Verbose, ReportUnsafe;
  std::optional<unsigned> OptLevel, ErrorLimit, GeneratorTimeout;
  std::optional<bool> Debug, SeparateUnits, WholeProgram, Incremental, WarningsAsErrors,
      WarnUnusedVariables, WarnDeprecated, WarnUnsafe, RangeChecks,
      OverflowChecks, Assertions, Contracts, VerifyChecksOnly;
  std::optional<std::string> VerifySolver;
  std::optional<uint64_t> VerifySeconds;
  std::optional<CompilerOptions::MemTrackingMode> MemTracking;
  std::vector<std::string> UnitPaths, Defines, LibraryPaths, Libraries,
      Generators, Tests, Benches;
  std::vector<std::string> Params; ///< "params", split into arguments
};

class SettingsChecker {
  SourceLocation Start;
  DiagnosticsEngine &Diags;

  SourceRange rangeOf(const JValue &V) const {
    return {Start.getLocWithOffset(static_cast<int>(V.Begin)),
            Start.getLocWithOffset(static_cast<int>(V.End))};
  }
  void bad(const JValue &V, const std::string &Name, const llvm::Twine &What) {
    Diags.error(rangeOf(V).getBegin(), "'" + Name + "' must be " + What,
                {rangeOf(V)});
  }

  std::optional<std::string> string(const JValue &V, const std::string &Name) {
    if (V.K == JValue::String)
      return V.Text;
    bad(V, Name, "a string");
    return std::nullopt;
  }
  /// "params": command line options, separated by blanks; a part in single
  /// or double quotes is taken as it is. Not the options that choose the
  /// project file or its task.
  void params(const JValue &V, const std::string &Name, Settings &S) {
    std::optional<std::string> Text = string(V, Name);
    if (!Text)
      return;
    S.Params.clear(); // (in a task: replaces the project's)
    std::string Arg;
    bool InArg = false;
    char Quote = 0;
    for (char C : *Text + " ") {
      if (Quote) {
        if (C == Quote)
          Quote = 0;
        else
          Arg += C;
      } else if (C == '"' || C == '\'') {
        Quote = C;
        InArg = true;
      } else if (C != ' ' && C != '\t' && C != '\n' && C != '\r') {
        Arg += C;
        InArg = true;
      } else if (InArg) {
        llvm::StringRef Option = llvm::StringRef(Arg).split('=').first;
        if (Option.consume_front("-")) {
          Option.consume_front("-");
          if (Option == "project" || Option == "task" || Option == "no-project")
            bad(V, Name, "options other than --project, --task and --no-project");
        }
        S.Params.push_back(Arg);
        Arg.clear();
        InArg = false;
      }
    }
    if (Quote)
      bad(V, Name, "a string with its quotes closed");
  }
  std::optional<bool> boolean(const JValue &V, const std::string &Name) {
    if (V.K == JValue::Bool)
      return V.B;
    bad(V, Name, "true or false");
    return std::nullopt;
  }
  /// An integer from 0 to Max (at most 9 digits).
  std::optional<unsigned> integer(const JValue &V, const std::string &Name,
                                  unsigned Max, const char *What) {
    bool OK = V.K == JValue::Number && !V.Text.empty() && V.Text.size() <= 9;
    unsigned N = 0;
    for (char C : V.Text) {
      if (C < '0' || C > '9') {
        OK = false;
        break;
      }
      N = N * 10 + static_cast<unsigned>(C - '0');
    }
    if (OK && N <= Max)
      return N;
    bad(V, Name, What);
    return std::nullopt;
  }
  bool strings(const JValue &V, const std::string &Name,
               std::vector<std::string> &Out) {
    bool OK = V.K == JValue::Array;
    for (size_t I = 0; OK && I < V.Elems.size(); ++I)
      OK = V.Elems[I]->K == JValue::String;
    if (!OK) {
      bad(V, Name, "an array of strings");
      return false;
    }
    for (const auto &E : V.Elems)
      Out.push_back(E->Text);
    return true;
  }

  /// Reports duplicate names among an object's members. False if any.
  bool checkDuplicates(const JValue &Obj, const std::string &Prefix) {
    bool OK = true;
    for (size_t I = 0; I < Obj.Members.size(); ++I)
      for (size_t J = 0; J < I; ++J)
        if (Obj.Members[I].Name == Obj.Members[J].Name) {
          Diags.error(Start.getLocWithOffset(
                          static_cast<int>(Obj.Members[I].NameBegin)),
                      "duplicate setting '" + Prefix + Obj.Members[I].Name +
                          "'");
          OK = false;
          break;
        }
    return OK;
  }

  void unknown(const JValue::Member &M, const std::string &Prefix) {
    Diags.warning(Start.getLocWithOffset(static_cast<int>(M.NameBegin)),
                  "unknown setting '" + Prefix + M.Name + "'; ignored",
                  {SourceRange(Start.getLocWithOffset(static_cast<int>(M.NameBegin)),
                               Start.getLocWithOffset(static_cast<int>(M.NameEnd)))});
  }

public:
  SettingsChecker(SourceLocation Start, DiagnosticsEngine &D)
      : Start(Start), Diags(D) {}

  /// The project's settings, then its tasks: each one the project's settings
  /// with its own over them (scalars replace, lists replace); S ends as
  /// the selected task's (Task, if not empty).
  void check(const JValue &Root, Settings &S, const std::string &Task) {
    // First: nothing else is read of a format this compiler does not know.
    if (!checkFormat(Root))
      return;
    checkDuplicates(Root, "");
    members(Root, S, "", /*InTask=*/false);
    const JValue *Tasks = nullptr;
    for (const JValue::Member &M : Root.Members)
      if (M.Name == "tasks")
        Tasks = M.Value.get();
    if (!Tasks)
      return;
    if (Tasks->K != JValue::Array) {
      bad(*Tasks, "tasks", "an array of objects");
      return;
    }
    std::vector<std::string> Names;
    for (size_t I = 0; I < Tasks->Elems.size(); ++I) {
      const JValue &T = *Tasks->Elems[I];
      if (T.K != JValue::Object) {
        bad(T, "tasks[" + std::to_string(I) + "]", "an object");
        continue;
      }
      const JValue *NameV = nullptr;
      for (const JValue::Member &M : T.Members)
        if (M.Name == "name")
          NameV = M.Value.get();
      if (!NameV || NameV->K != JValue::String || NameV->Text.empty()) {
        Diags.error(rangeOf(T).getBegin(),
                    "a task needs a \"name\" (a non-empty string)",
                    {rangeOf(T)});
        continue;
      }
      if (std::find(Names.begin(), Names.end(), NameV->Text) != Names.end()) {
        Diags.error(rangeOf(*NameV).getBegin(),
                    "duplicate task '" + NameV->Text + "'", {rangeOf(*NameV)});
        continue;
      }
      Names.push_back(NameV->Text);
      std::string Prefix = "tasks[" + NameV->Text + "].";
      checkDuplicates(T, Prefix);
      Settings Own = S; // the project's, as the task's starting point
      members(T, Own, Prefix, /*InTask=*/true);
      if (NameV->Text == Task)
        S = std::move(Own);
    }
    Known = std::move(Names);
  }

  /// The names of the project's tasks (after check).
  const std::vector<std::string> &taskNames() const { return Known; }

private:
  std::vector<std::string> Known;

  bool checkFormat(const JValue &Root) {
    for (const JValue::Member &M : Root.Members) {
      if (M.Name != "formatVersion")
        continue;
      const JValue &V = *M.Value;
      std::optional<unsigned> N =
          integer(V, M.Name, 999999999, "a positive integer");
      if (!N)
        return false;
      if (*N == 0) {
        bad(V, M.Name, "a positive integer");
        return false;
      }
      if (*N > ProjectFormat) {
        Diags.error(rangeOf(V).getBegin(),
                    "'formatVersion' " + llvm::Twine(*N) +
                        " is newer than this p3 reads (" +
                        llvm::Twine(ProjectFormat) + "); update p3",
                    {rangeOf(V)});
        return false;
      }
      break;
    }
    return true;
  }

  void members(const JValue &Root, Settings &S, const std::string &Where,
               bool InTask) {
    for (const JValue::Member &M : Root.Members) {
      const JValue &V = *M.Value;
      const std::string &N = M.Name;
      if (N == "tasks") {
        if (InTask)
          unknown(M, Where); // no tasks inside a task
        continue;            // (the project's: check() reads it)
      }
      if (InTask && N == "name")
        continue; // the task's own name: check() read it
      if (N == "formatVersion" && !InTask)
        continue; // the file's, not a task's: checkFormat() read it
      if (N == "name" || N == "version" || N == "description") {
        string(V, Where + N); // for people and tools: not used by p3
      } else if (N == "main") {
        S.Main = string(V, Where + N);
      } else if (N == "output") {
        S.Output = string(V, Where + N);
      } else if (N == "target") {
        S.Target = string(V, Where + N);
      } else if (N == "cpu") {
        S.CPU = string(V, Where + N);
      } else if (N == "features") {
        S.Features = string(V, Where + N);
      } else if (N == "mode") {
        if (V.K == JValue::String && V.Text == "iso")
          S.Mode = LangMode::ISO;
        else if (V.K == JValue::String && V.Text == "tp")
          S.Mode = LangMode::TP;
        else if (V.K == JValue::String && V.Text == "objfpc")
          S.Mode = LangMode::ObjFPC;
        else if (V.K == JValue::String && V.Text == "delphi")
          S.Mode = LangMode::Delphi;
        else
          bad(V, Where + N, "\"iso\", \"tp\", \"objfpc\" or \"delphi\"");
      } else if (N == "params") {
        params(V, Where + N, S);
      } else if (N == "optimize") {
        S.OptLevel = integer(V, Where + N, 3, "an integer from 0 to 3");
      } else if (N == "errorLimit") {
        S.ErrorLimit = integer(V, Where + N, 999999999, "an integer (0: no limit)");
      } else if (N == "debug") {
        S.Debug = boolean(V, Where + N);
      } else if (N == "debugFormat") {
        if (V.K == JValue::String && V.Text == "dwarf")
          S.CodeView = false;
        else if (V.K == JValue::String && V.Text == "codeview")
          S.CodeView = true;
        else
          bad(V, Where + N, "\"dwarf\" or \"codeview\"");
      } else if (N == "verbose") {
        // true or "text": a report on the compilation; "json": as JSON
        if (V.K == JValue::Bool || V.K == JValue::String) {
          if (V.K == JValue::String && V.Text == "json")
            S.Verbose = CompilerOptions::VerboseMode::Json;
          else if (V.K == JValue::String && V.Text == "text")
            S.Verbose = CompilerOptions::VerboseMode::Text;
          else if (V.K == JValue::Bool)
            S.Verbose = V.B ? CompilerOptions::VerboseMode::Text
                            : CompilerOptions::VerboseMode::Off;
          else
            bad(V, Where + N, "true, false, \"text\" or \"json\"");
        } else {
          bad(V, Where + N, "true, false, \"text\" or \"json\"");
        }
      } else if (N == "reportUnsafe") {
        // true or "text": what the build relied on; "json": as JSON
        if (V.K == JValue::String && V.Text == "json")
          S.ReportUnsafe = CompilerOptions::VerboseMode::Json;
        else if (V.K == JValue::String && V.Text == "text")
          S.ReportUnsafe = CompilerOptions::VerboseMode::Text;
        else if (V.K == JValue::Bool)
          S.ReportUnsafe = V.B ? CompilerOptions::VerboseMode::Text
                               : CompilerOptions::VerboseMode::Off;
        else
          bad(V, Where + N, "true, false, \"text\" or \"json\"");
      } else if (N == "separateUnits") {
        S.SeparateUnits = boolean(V, Where + N);
      } else if (N == "wholeProgram") {
        S.WholeProgram = boolean(V, Where + N);
      } else if (N == "incremental") {
        S.Incremental = boolean(V, Where + N);
      } else if (N == "unitPaths") {
        S.UnitPaths.clear(); // (in a task: replaces the project's)
        strings(V, Where + N, S.UnitPaths);
      } else if (N == "defines") {
        S.Defines.clear(); // (in a task: replaces the project's)
        strings(V, Where + N, S.Defines);
        if (V.K == JValue::Array)
          for (const auto &E : V.Elems)
            if (E->K == JValue::String && !parseConditionalSymbol(E->Text))
              Diags.error(rangeOf(*E).getBegin(),
                          "'" + Where + N + "' takes NAME or NAME=value, not '" +
                              E->Text + "'",
                          {rangeOf(*E)});
      } else if (N == "libraryPaths") {
        S.LibraryPaths.clear(); // (in a task: replaces the project's)
        strings(V, Where + N, S.LibraryPaths);
      } else if (N == "libraries") {
        S.Libraries.clear(); // (in a task: replaces the project's)
        strings(V, Where + N, S.Libraries);
      } else if (N == "generators") {
        S.Generators.clear(); // (in a task: replaces the project's)
        strings(V, Where + N, S.Generators);
      } else if (N == "tests") {
        S.Tests.clear(); // (in a task: replaces the project's)
        strings(V, Where + N, S.Tests);
      } else if (N == "benches") {
        S.Benches.clear();
        strings(V, Where + N, S.Benches);
      } else if (N == "generatedDir") {
        S.GeneratedDir = string(V, Where + N);
      } else if (N == "generatorTimeout") {
        S.GeneratorTimeout = integer(V, Where + N, 86400, "an integer from 1 to 86400");
        if (S.GeneratorTimeout && *S.GeneratorTimeout == 0) {
          bad(V, Where + N, "an integer from 1 to 86400");
          S.GeneratorTimeout.reset();
        }
      } else if (N == "warnings" || N == "checks" || N == "safety" ||
                 N == "verify") {
        if (V.K != JValue::Object) {
          bad(V, Where + N, "an object");
          continue;
        }
        std::string Prefix = Where + N + ".";
        checkDuplicates(V, Prefix);
        for (const JValue::Member &Sub : V.Members) {
          const JValue &SV = *Sub.Value;
          std::string SN = Prefix + Sub.Name;
          if (N == "warnings" && Sub.Name == "asErrors")
            S.WarningsAsErrors = boolean(SV, SN);
          else if (N == "warnings" && Sub.Name == "unusedVariable")
            S.WarnUnusedVariables = boolean(SV, SN);
          else if (N == "warnings" && Sub.Name == "deprecated")
            S.WarnDeprecated = boolean(SV, SN);
          else if (N == "warnings" && Sub.Name == "unsafe")
            S.WarnUnsafe = boolean(SV, SN);
          else if (N == "verify" && Sub.Name == "solver")
            S.VerifySolver = string(SV, SN);
          else if (N == "verify" && Sub.Name == "checksOnly")
            S.VerifyChecksOnly = boolean(SV, SN);
          else if (N == "verify" && Sub.Name == "timeout") {
            S.VerifySeconds = integer(SV, SN, 3600, "an integer from 1 to 3600");
            if (S.VerifySeconds && *S.VerifySeconds == 0) {
              bad(SV, SN, "an integer from 1 to 3600");
              S.VerifySeconds.reset();
            }
          }
          else if (N == "checks" && Sub.Name == "range")
            S.RangeChecks = boolean(SV, SN);
          else if (N == "checks" && Sub.Name == "overflow")
            S.OverflowChecks = boolean(SV, SN);
          else if (N == "checks" && Sub.Name == "assertions")
            S.Assertions = boolean(SV, SN);
          else if (N == "checks" && Sub.Name == "contracts")
            S.Contracts = boolean(SV, SN);
          else if (N == "checks" && Sub.Name == "memtracking") {
            using Mode = CompilerOptions::MemTrackingMode;
            if (SV.K == JValue::String && SV.Text == "auto")
              S.MemTracking = Mode::Auto;
            else if (SV.K == JValue::String && SV.Text == "on")
              S.MemTracking = Mode::On;
            else if (SV.K == JValue::String && SV.Text == "off")
              S.MemTracking = Mode::Off;
            else
              bad(SV, SN, "\"auto\", \"on\" or \"off\"");
          }
          else if (N == "safety" && Sub.Name == "safe") {
            if (SV.K == JValue::String && SV.Text == "standard")
              S.Safe = SafeLevel::Standard;
            else if (SV.K == JValue::String && SV.Text == "checked")
              S.Safe = SafeLevel::Checked;
            else if (SV.K == JValue::String && SV.Text == "verified")
              S.Safe = SafeLevel::Verified;
            else
              bad(SV, SN, "\"standard\", \"checked\" or \"verified\"");
          } else
            unknown(Sub, Prefix);
        }
      } else {
        unknown(M, Where);
      }
    }
  }
};

/// A path written in the project file: relative to its directory (Base:
/// "" or ending in '/').
std::string projectPath(const std::string &Base, const std::string &P) {
  return rootLength(slashes(P)) > 0 ? P : Base + P;
}

} // namespace

/// Finds and reads Opts' project file (Path) into S, with Base the directory
/// its paths are relative to; S and Path are left empty without one. False
/// after reporting an error.
static bool readProject(const CompilerOptions &Opts, SourceManager &SM,
                        DiagnosticsEngine &Diags, Settings &S,
                        std::string &Path, std::string &Base) {
  if (Opts.NoProject) {
    if (!Opts.Task.empty()) {
      Diags.error("task '" + llvm::Twine(Opts.Task) +
                  "' needs the project file, and --no-project is given");
      return false;
    }
    return true;
  }
  // The file, and the directory its paths are relative to (Base).
  if (!Opts.ProjectFile.empty()) {
    Path = Opts.ProjectFile;
    size_t S = slashes(Path).rfind('/');
    Base = S == std::string::npos ? "" : Path.substr(0, S + 1);
  } else {
    std::string Dir;
    if (Opts.InputFile.empty() || Opts.InputFile == "-")
      Dir = p3::absolutePath(".");
    else
      Dir = parentDir(p3::absolutePath(Opts.InputFile));
    std::string Cwd = p3::absolutePath(".");
    for (; !Dir.empty(); Dir = parentDir(Dir))
      if (isRegularFile(joinPath(Dir, "p3.json"))) {
        Base = Dir == Cwd ? "" : joinPath(Dir, "");
        Path = Base + "p3.json";
        break;
      }
    if (Path.empty()) {
      if (!Opts.Task.empty()) {
        Diags.error("task '" + llvm::Twine(Opts.Task) +
                    "': no project file (p3.json) found");
        return false;
      }
      return true; // no project
    }
  }

  auto FIDOrErr = SM.loadFile(Path);
  if (!FIDOrErr) {
    Diags.error("cannot open project file '" + llvm::Twine(Path) +
                "': " + FIDOrErr.getError().message());
    return false;
  }
  SourceLocation Start = SM.getStartOfFile(*FIDOrErr);
  unsigned ErrorsBefore = Diags.getNumErrors();
  std::unique_ptr<JValue> Root =
      JSONReader(SM.getBufferData(*FIDOrErr), Start, Diags).readFile();
  if (!Root)
    return false;
  SettingsChecker Checker(Start, Diags);
  Checker.check(*Root, S, Opts.Task);
  if (Diags.getNumErrors() != ErrorsBefore)
    return false;
  if (!Opts.Task.empty() &&
      std::find(Checker.taskNames().begin(), Checker.taskNames().end(),
                Opts.Task) == Checker.taskNames().end()) {
    std::string Have;
    for (const std::string &N : Checker.taskNames())
      Have += (Have.empty() ? "" : ", ") + N;
    Diags.error("no task '" + llvm::Twine(Opts.Task) + "' in the project file '" +
                llvm::Twine(Path) + "'" +
                (Have.empty() ? " (it has no tasks)" : " (it has: " + Have + ")"));
    return false;
  }
  return true;
}

std::vector<std::string> p3::projectParams(const CompilerOptions &Opts) {
  // (quietly: applyProjectFile reads the file again, and reports)
  SourceManager SM;
  DiagnosticsEngine Diags(SM, llvm::nulls());
  Settings S;
  std::string Path, Base;
  if (!readProject(Opts, SM, Diags, S, Path, Base))
    return {};
  return S.Params;
}

bool p3::applyProjectFile(CompilerOptions &Opts, SourceManager &SM,
                          DiagnosticsEngine &Diags) {
  Settings S;
  std::string Path, Base;
  if (!readProject(Opts, SM, Diags, S, Path, Base))
    return false;
  if (Path.empty())
    return true; // no project

  // Command-line values win; lists: the command line's first.
  bool BuildsMain = Opts.InputFile.empty();
  if (BuildsMain && S.Main)
    Opts.InputFile = projectPath(Base, *S.Main);
  if (BuildsMain && S.Output && !Opts.GivenOutput &&
      Opts.Act == Action::EmitExe) {
    Opts.OutputFile = projectPath(Base, *S.Output);
    size_t Slash = slashes(Opts.OutputFile).rfind('/');
    if (Slash != std::string::npos && Slash > 0)
      llvm::sys::fs::create_directories(Opts.OutputFile.substr(0, Slash));
  }
  if (S.Mode && !Opts.GivenMode)
    Opts.Mode = *S.Mode;
  if (S.Safe && !Opts.GivenSafe)
    Opts.Safe = *S.Safe;
  if (S.OptLevel && !Opts.GivenOptLevel)
    Opts.OptLevel = *S.OptLevel;
  if (S.Target && !Opts.GivenTarget)
    Opts.TargetTriple = *S.Target;
  if (S.CPU && !Opts.GivenCPU)
    Opts.TargetCPU = *S.CPU;
  if (S.Features && Opts.TargetFeatures.empty()) // -mattr wins
    Opts.TargetFeatures = *S.Features;
  if (S.ErrorLimit && !Opts.GivenErrorLimit)
    Opts.ErrorLimit = *S.ErrorLimit;
  if (S.CodeView && !Opts.GivenDebugFormat)
    Opts.CodeView = *S.CodeView;
  Opts.DebugInfo = Opts.DebugInfo || S.Debug.value_or(false) || Opts.CodeView;
  if (S.Verbose && !Opts.GivenVerbose)
    Opts.Verbose = *S.Verbose;
  if (S.ReportUnsafe && !Opts.GivenReportUnsafe)
    Opts.ReportUnsafe = *S.ReportUnsafe;
  Opts.SeparateUnits = Opts.SeparateUnits || S.SeparateUnits.value_or(false);
  Opts.WholeProgram = Opts.WholeProgram || S.WholeProgram.value_or(false);
  Opts.Incremental = Opts.Incremental || S.Incremental.value_or(false);
  Opts.WarningsAsErrors =
      Opts.WarningsAsErrors || S.WarningsAsErrors.value_or(false);
  Opts.WarnUnusedVariables =
      Opts.WarnUnusedVariables && S.WarnUnusedVariables.value_or(true);
  Opts.WarnDeprecated = Opts.WarnDeprecated && S.WarnDeprecated.value_or(true);
  if (!Opts.WarnUnsafe.has_value() && S.WarnUnsafe.has_value())
    Opts.WarnUnsafe = *S.WarnUnsafe;
  Opts.RangeChecks = Opts.RangeChecks && S.RangeChecks.value_or(true);
  Opts.OverflowChecks = Opts.OverflowChecks && S.OverflowChecks.value_or(true);
  Opts.Assertions = Opts.Assertions || S.Assertions.value_or(false);
  Opts.Contracts = Opts.Contracts || S.Contracts.value_or(false);
  Opts.VerifyChecksOnly =
      Opts.VerifyChecksOnly || S.VerifyChecksOnly.value_or(false);
  if (S.VerifySolver && Opts.VerifySolver.empty()) // (a name, or a path)
    Opts.VerifySolver = slashes(*S.VerifySolver).find('/') == std::string::npos
                            ? *S.VerifySolver
                            : projectPath(Base, *S.VerifySolver);
  if (S.VerifySeconds && !Opts.VerifySeconds)
    Opts.VerifySeconds = static_cast<unsigned>(*S.VerifySeconds);
  if (!Opts.MemTracking)
    Opts.MemTracking = S.MemTracking;
  for (const std::string &P : S.UnitPaths)
    Opts.IncludeDirs.push_back(projectPath(Base, P));
  for (const std::string &P : S.LibraryPaths)
    Opts.LibraryDirs.push_back(projectPath(Base, P));
  for (const std::string &P : S.Generators) // (a library one: its name)
    Opts.Generators.push_back(isLibraryGenerator(P) ? P : projectPath(Base, P));
  for (const std::string &P : S.Tests)
    Opts.TestPaths.push_back(projectPath(Base, P));
  for (const std::string &P : S.Benches)
    Opts.BenchPaths.push_back(projectPath(Base, P));
  if (S.GeneratedDir && Opts.GeneratedDir.empty())
    Opts.GeneratedDir = projectPath(Base, *S.GeneratedDir);
  if (S.GeneratorTimeout && !Opts.GivenGeneratorTimeout)
    Opts.GeneratorTimeout = *S.GeneratorTimeout;
  // (first: a value on the command line replaces the project's)
  Opts.Defines.insert(Opts.Defines.begin(), S.Defines.begin(), S.Defines.end());
  Opts.Libraries.insert(Opts.Libraries.end(), S.Libraries.begin(),
                        S.Libraries.end());
  if (BuildsMain && !S.Main) {
    Diags.error("no input file, and the project file '" + llvm::Twine(Path) +
                "' has no \"main\" program");
    return false;
  }
  return true;
}
