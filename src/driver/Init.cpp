// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Init.cpp - p3 init, the project scaffolder ---------------------------===//
//
// See Init.h. The files' texts are the same as selfhost/pcinit.pas writes.
//
//===----------------------------------------------------------------------===//

#include "p3/Driver/Init.h"

#include "llvm/ADT/SmallString.h"
#include "llvm/ADT/StringRef.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/Path.h"
#include "llvm/Support/raw_ostream.h"

#include <cctype>
#include <string>
#include <vector>

using namespace p3;

namespace {

/// A Pascal identifier: letters, digits and '_', not starting with a digit.
bool validName(llvm::StringRef N) {
  if (N.empty() || std::isdigit(static_cast<unsigned char>(N[0])))
    return false;
  for (char C : N)
    if (!std::isalnum(static_cast<unsigned char>(C)) && C != '_')
      return false;
  return true;
}

/// The reserved words of the three modes together (TokenKinds.def): a
/// program cannot be named one, in whichever mode.
bool reservedWord(llvm::StringRef N) {
  static const char *const Words[] = {
    "and", "array", "begin", "case", "const", "div", "do", "downto",
    "else", "end", "file", "for", "function", "goto", "if", "in",
    "label", "mod", "nil", "not", "of", "or", "packed", "procedure",
    "program", "record", "repeat", "set", "then", "to", "type", "until",
    "var", "while", "with", "unit", "interface", "implementation", "uses", "initialization",
    "finalization", "string", "shl", "shr", "xor", "inline", "asm", "object",
    "constructor", "destructor", "class", "inherited", "is", "as", "property", "try",
    "except", "finally", "raise"};
  std::string L = N.lower();
  for (const char *W : Words)
    if (L == W)
      return true;
  return false;
}

/// A project name from a directory's: lowercase letters, digits and '_',
/// anything else becoming '_'. Empty if there is nothing to make it of.
std::string nameFromDirectory(llvm::StringRef Dir) {
  std::string N;
  bool Any = false;
  for (char C : Dir) {
    if (std::isalnum(static_cast<unsigned char>(C))) {
      N += static_cast<char>(std::tolower(static_cast<unsigned char>(C)));
      Any = true;
    } else
      N += '_';
  }
  if (!Any)
    return "";
  if (std::isdigit(static_cast<unsigned char>(N[0])))
    N = "app_" + N;
  return N;
}

struct File {
  std::string Path; // relative to the project's directory, with '/'
  std::string Text;
};

std::string projectJson(const std::string &Name, const std::string &Mode) {
  return "{\n"
         "  \"formatVersion\": 1,\n"
         "  \"name\": \"" + Name + "\",\n"
         "  \"version\": \"0.1.0\",\n"
         "  \"main\": \"src/" + Name + ".pas\",\n"
         "  \"output\": \"bin/" + Name + "\",\n"
         "  \"mode\": \"" + Mode + "\",\n"
         "  \"unitPaths\": [\"src/lib\"],\n"
         "  \"optimize\": 0,\n"
         "  \"debug\": true,\n"
         "  \"tasks\": [\n"
         "    { \"name\": \"dev\", \"optimize\": 0, \"debug\": true },\n"
         "    { \"name\": \"release\", \"optimize\": 2, \"debug\": false }\n"
         "  ]\n"
         "}\n";
}

std::string programText(const std::string &Name, const std::string &Mode) {
  if (Mode == "iso")
    return "program " + Name + "(output);\n"
           "begin\n"
           "  writeln('Hello from " + Name + "')\n"
           "end.\n";
  return "program " + Name + ";\n"
         "begin\n"
         "  writeln('Hello from " + Name + "');\n"
         "end.\n";
}

const char *GitIgnore = "bin/\n"
                        "gen/\n"
                        "*.o\n"
                        "*.p3i\n"
                        "*.dSYM/\n";

int fail(const llvm::Twine &Msg) {
  llvm::errs() << "p3: error: " << Msg << "\n";
  return 1;
}

} // namespace

int p3::runInit(llvm::ArrayRef<const char *> Args) {
  std::string Name, Mode = "objfpc";
  bool HaveName = false;
  for (const char *A : Args) {
    llvm::StringRef S = A;
    if (S.consume_front("--mode=") || S.consume_front("-mode=")) {
      Mode = S.str();
    } else if (S.starts_with("-") && S != "-") {
      return fail("init: unknown option '" + llvm::Twine(A) +
                  "' (usage: p3 init [<name>] [--mode=iso|tp|objfpc])");
    } else if (HaveName) {
      return fail("init: too many arguments (usage: p3 init [<name>] "
                  "[--mode=iso|tp|objfpc])");
    } else {
      Name = A;
      HaveName = true;
    }
  }
  if (Mode != "iso" && Mode != "tp" && Mode != "objfpc")
    return fail("init: unknown mode '" + llvm::Twine(Mode) +
                "' (iso, tp or objfpc)");

  // Where: <name>/, or here.
  std::string Dir; // "" for here
  bool Here = !HaveName || Name == ".";
  if (Here) {
    llvm::SmallString<256> Cwd;
    if (llvm::sys::fs::current_path(Cwd))
      return fail("init: cannot find the current directory");
    Name = nameFromDirectory(llvm::sys::path::filename(Cwd));
    if (Name.empty() || reservedWord(Name))
      return fail("init: cannot make a project name from this directory; "
                  "give one: p3 init <name>");
  } else {
    if (!validName(Name))
      return fail("init: '" + llvm::Twine(Name) +
                  "' is not a valid project name (letters, digits and _, not "
                  "starting with a digit)");
    if (reservedWord(Name))
      return fail("init: '" + llvm::Twine(Name) +
                  "' is a reserved word of Pascal, so it cannot name a program");
    Dir = Name + "/";
  }

  std::vector<File> Files = {
      {"p3.json", projectJson(Name, Mode)},
      {"src/" + Name + ".pas", programText(Name, Mode)},
      {"src/lib/.gitkeep", ""},
      {".gitignore", GitIgnore},
  };
  for (const File &F : Files)
    if (llvm::sys::fs::exists(Dir + F.Path))
      return fail("init: '" + llvm::Twine(Dir + F.Path) +
                  "' already exists; nothing was written");
  for (const File &F : Files) {
    std::string Full = Dir + F.Path;
    llvm::StringRef Parent = llvm::sys::path::parent_path(Full);
    if (!Parent.empty())
      if (std::error_code EC = llvm::sys::fs::create_directories(Parent))
        return fail("init: cannot create directory '" + llvm::Twine(Parent) +
                    "': " + EC.message());
    std::error_code EC;
    llvm::raw_fd_ostream OS(Full, EC, llvm::sys::fs::OF_None);
    if (EC)
      return fail("init: cannot write '" + llvm::Twine(Dir + F.Path) +
                  "': " + EC.message());
    OS << F.Text;
  }

  llvm::outs() << "Created project '" << Name << "' in "
               << (Here ? std::string("the current directory")
                        : "directory " + Name)
               << ":\n";
  for (const File &F : Files)
    llvm::outs() << "  " << Dir << F.Path << "\n";
  llvm::outs() << (Here ? "Build it" : "cd " + Name + ", then build it")
               << " with 'p3' (or 'p3 task release') and run bin/" << Name
               << " (bin\\" << Name << ".exe on Windows).\n";
  return 0;
}
