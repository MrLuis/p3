// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Refactor.cpp - Refactorings over a file's text ---------------------===//
//
// Class completion reads the text with a scanner of its own (tokens, with
// comments and strings skipped) rather than the parser: it is wanted while
// the file has the errors it fixes ("declared but never implemented", "has
// no method"), and the edits it makes are text. It finds the classes (also
// objects and records) declared at the top level with their method headings,
// the method bodies, and where the implementation section ends.
//
// selfhost/pclsp.pas does the same; keep the two in step.
//
//===----------------------------------------------------------------------===//

#include "p3/LSP/Refactor.h"

#include "llvm/ADT/StringExtras.h"

#include <algorithm>
#include <cctype>

using namespace p3::lsp;

namespace {

bool identStart(char C) { return std::isalpha(static_cast<unsigned char>(C)) || C == '_'; }
bool identChar(char C) { return std::isalnum(static_cast<unsigned char>(C)) || C == '_'; }

struct Tok {
  enum Kind { Ident, Sym, Str, Num } K;
  size_t B, E;
  std::string S; ///< an identifier in lower case; a symbol
};

/// The tokens of T. Of a conditional section ({$ifdef} ... {$else} ...
/// {$endif}) only the first branch: the others usually repeat its structure
/// (a routine's body for another system); with All, every branch.
struct Tokens : std::vector<Tok> {
  unsigned Skip = 0; ///< in a branch left out: the conditionals open in it
  size_t SkipFrom = 0;
  /// The branches left out: from their {$else} to after their {$endif}.
  std::vector<std::pair<size_t, size_t>> Skipped;
  void add(Tok K) {
    if (!Skip)
      push_back(std::move(K));
  }
};

Tokens tokenize(llvm::StringRef T, bool All) {
  Tokens R;
  size_t I = 0, N = T.size();
  constexpr size_t NPos = llvm::StringRef::npos;
  while (I < N) {
    char C = T[I];
    if (std::isspace(static_cast<unsigned char>(C))) {
      ++I;
      continue;
    }
    if (C == '{') {
      size_t J = T.find('}', I);
      if (I + 1 < N && T[I + 1] == '$' && !All) {
        std::string D = T.substr(I + 2).take_while(identChar).lower();
        if (D == "ifdef" || D == "ifndef" || D == "if" || D == "ifopt") {
          if (R.Skip)
            ++R.Skip;
        } else if (D == "else" || D == "elseif") {
          if (!R.Skip) {
            R.Skip = 1;
            R.SkipFrom = I;
          }
        } else if (D == "endif" || D == "ifend") {
          if (R.Skip && --R.Skip == 0)
            R.Skipped.push_back({R.SkipFrom, J == NPos ? N : J + 1});
        }
      }
      I = J == NPos ? N : J + 1;
      continue;
    }
    if (C == '(' && I + 1 < N && T[I + 1] == '*') {
      size_t J = T.find("*)", I + 2);
      I = J == NPos ? N : J + 2;
      continue;
    }
    if (C == '/' && I + 1 < N && T[I + 1] == '/') {
      size_t J = T.find('\n', I);
      I = J == NPos ? N : J;
      continue;
    }
    size_t B = I;
    if (C == '\'' || C == '#') { // a string, with the characters (#13) next to it
      while (I < N && (T[I] == '\'' || T[I] == '#')) {
        ++I;
        if (T[I - 1] == '#') {
          while (I < N && (identChar(T[I]) || T[I] == '$'))
            ++I;
        } else {
          while (I < N && T[I] != '\'' && T[I] != '\n')
            ++I;
          if (I < N && T[I] == '\'')
            ++I;
        }
      }
      R.add({Tok::Str, B, I, ""});
      continue;
    }
    if (C == '`' || ((C == 'r' || C == 'R') && I + 1 < N && T[I + 1] == '`')) { // a template string
      I = T.find('`', C == '`' ? I + 1 : I + 2);
      I = I == NPos ? N : I + 1;
      R.add({Tok::Str, B, I, ""});
      continue;
    }
    if (identStart(C) || (C == '&' && I + 1 < N && identStart(T[I + 1]))) {
      ++I;
      while (I < N && identChar(T[I]))
        ++I;
      std::string W = T.substr(C == '&' ? B + 1 : B, I - (C == '&' ? B + 1 : B)).lower();
      R.add({Tok::Ident, B, I, std::move(W)});
      continue;
    }
    if (std::isdigit(static_cast<unsigned char>(C)) || C == '$' || C == '%' || C == '&') {
      ++I;
      while (I < N && (identChar(T[I]) ||
                       (T[I] == '.' && I + 1 < N && std::isdigit(static_cast<unsigned char>(T[I + 1]))) ||
                       ((T[I] == '+' || T[I] == '-') && (T[I - 1] == 'e' || T[I - 1] == 'E'))))
        ++I;
      R.add({Tok::Num, B, I, ""});
      continue;
    }
    static const char *Two[] = {":=", "<=", ">=", "<>", "..", "**"};
    size_t L = 1;
    for (const char *P : Two)
      if (T.substr(I).starts_with(P))
        L = 2;
    R.add({Tok::Sym, B, I + L, T.substr(I, L).str()});
    I += L;
  }
  return R;
}

/// A routine's heading, from `class` or its keyword to the ';' after its
/// last directive.
struct Heading {
  bool Valid = false;
  size_t Begin = 0, End = 0;
  size_t SigEnd = 0; ///< the end of the result type (or of the parameters, or the name)
  size_t NameBegin = 0, NameEnd = 0; ///< the name, qualified, with generic arguments
  std::vector<std::string> Parts; ///< the name's parts (lower case), without generic arguments
  std::string LastPart; ///< the last part as written
  size_t NextTok = 0; ///< the token after it
  bool Abstract = false, External = false, Forward = false;
  std::string Key; ///< the parameters' modes and types: tells overloads apart
  std::vector<std::pair<size_t, size_t>> Defaults; ///< default values (to leave out of a body)
};

struct Method {
  Heading H;
  bool NeedsBody = false;
};

struct ClassDecl {
  std::string Name, Low; ///< the name as written; lower case
  size_t Begin = 0, End = 0; ///< from its name to after its `end`
  size_t EndTok = 0;         ///< where its `end` is
  std::vector<Method> Methods;
};

struct Body {
  Heading H;
  std::string ClassLow; ///< the parts before the method's name, lower case, '.' between
  size_t End = 0;       ///< after its `end;`
};

const char *const Directives[] = {
    "virtual", "dynamic", "override", "abstract", "reintroduce", "overload", "static", "inline",
    "final", "message", "cdecl", "stdcall", "register", "pascal", "safecall", "cppdecl", "winapi",
    "deprecated", "platform", "experimental", "unimplemented", "external", "forward", "assembler",
    "nostackframe", "noreturn", "varargs", "export", "iocheck", "vectorcall", "mwpascal",
    "compiletime", "rtlproc"};

bool isDirective(llvm::StringRef S) {
  for (const char *D : Directives)
    if (S == D)
      return true;
  return false;
}

bool isRoutineWord(llvm::StringRef S) {
  return S == "procedure" || S == "function" || S == "constructor" || S == "destructor" ||
         S == "operator";
}

class Scanner {
  llvm::StringRef T;
  Tokens Toks;
  size_t N;

  bool is(size_t I, llvm::StringRef S) const { return I < N && Toks[I].S == S; }
  bool isIdent(size_t I) const { return I < N && Toks[I].K == Tok::Ident; }

  /// A routine heading starts at I: `procedure`..., or `class procedure`...
  /// (not a procedural type, after ':', '=', 'of' or 'to').
  bool routineAt(size_t I) const {
    if (I >= N || Toks[I].K != Tok::Ident)
      return false;
    if (I > 0 && (is(I - 1, ":") || is(I - 1, "=") || is(I - 1, "of") || is(I - 1, "to")))
      return false;
    if (Toks[I].S == "class")
      return I + 1 < N && isRoutineWord(Toks[I + 1].S);
    return isRoutineWord(Toks[I].S);
  }

  /// A type with members, closed by `end`, opens at I: a record, an object,
  /// a union, a class or interface type (not `class;` or `class of`).
  bool opensType(size_t I) const {
    const std::string &S = Toks[I].S;
    if (Toks[I].K != Tok::Ident)
      return false;
    if (S == "record" || S == "object")
      return true;
    if (S == "union")
      return (is(I - 1, "=") || is(I - 1, ":")) && isIdent(I + 1);
    if (S == "type")
      return is(I - 1, "=") && is(I + 1, "helper");
    if ((S != "class" && S != "interface") || !is(I - 1, "=") || is(I + 1, "of"))
      return false;
    size_t J = is(I + 1, "(") ? skipBrackets(I + 1, false) : I + 1; // `class(TBase);`
    return !is(J, ";");
  }

  /// A statement block of p3's closed by `end` opens at I: `unsafe`,
  /// `scope`, `checked` or `unchecked` (not reserved words: where a statement
  /// starts, followed by a word that is not an operator).
  bool opensBlock(size_t I) const {
    const std::string &S = Toks[I].S;
    if (S != "unsafe" && S != "scope" && S != "checked" && S != "unchecked")
      return false;
    static const char *const After[] = {";", "begin", "do", "then", "else", "repeat",
                                        "try", "finally", "except", ":"};
    bool AtStatement = I == 0;
    for (const char *A : After)
      AtStatement |= is(I - 1, A);
    static const char *const Operators[] = {"and", "or", "xor", "div", "mod", "shl", "shr", "in",
                                            "is", "as", "then", "do", "of", "else", "to",
                                            "downto", "until"};
    if (!AtStatement || !isIdent(I + 1))
      return false;
    for (const char *O : Operators)
      if (is(I + 1, O))
        return false;
    return true;
  }

  /// Past the brackets that open at I ('(' or '['; '<' too when Angle).
  size_t skipBrackets(size_t I, bool Angle) const {
    int Depth = 0;
    for (; I < N; ++I) {
      const std::string &S = Toks[I].S;
      if (S == "(" || S == "[" || (Angle && S == "<"))
        ++Depth;
      else if (S == ")" || S == "]" || (Angle && S == ">"))
        --Depth;
      if (Depth == 0)
        return I + 1;
    }
    return N;
  }

  Heading heading(size_t I) const {
    Heading H;
    H.Begin = Toks[I].B;
    if (is(I, "class"))
      ++I;
    ++I; // the keyword
    H.NameBegin = I < N ? Toks[I].B : T.size();
    while (I < N) {
      const Tok &P = Toks[I];
      if (P.K == Tok::Str || P.S == "(" || P.S == ";" || P.S == ":")
        break;
      H.Parts.push_back(P.S);
      H.LastPart = T.substr(P.B, P.E - P.B).str();
      H.NameEnd = P.E;
      ++I;
      if (P.K == Tok::Ident && is(I, "<")) { // generic arguments
        I = skipBrackets(I, true);
        H.NameEnd = Toks[I - 1].E;
      }
      if (!is(I, "."))
        break;
      ++I;
    }
    if (H.Parts.empty())
      return H;
    H.SigEnd = H.NameEnd;
    if (is(I, "(")) {
      size_t Close = skipBrackets(I, false);
      parameters(I + 1, Close - 1, H);
      I = Close;
      H.SigEnd = Toks[I - 1].E;
    }
    if (is(I, ":")) { // the result type
      int Depth = 0;
      for (++I; I < N; ++I) {
        const std::string &S = Toks[I].S;
        if (S == "(" || S == "[" || S == "<")
          ++Depth;
        else if (S == ")" || S == "]" || S == ">")
          --Depth;
        else if (Depth <= 0 && (S == ";" || S == "=" || isRoutineWord(S) || S == "begin"))
          break;
        H.SigEnd = Toks[I].E;
      }
    }
    if (!is(I, ";")) { // not a heading: on to the next ';'
      while (I < N && !is(I, ";"))
        ++I;
      H.NextTok = I + 1;
      return H;
    }
    H.End = Toks[I].E;
    ++I;
    while (isIdent(I) && isDirective(Toks[I].S)) {
      H.Abstract |= Toks[I].S == "abstract";
      H.External |= Toks[I].S == "external";
      H.Forward |= Toks[I].S == "forward";
      int Depth = 0;
      for (; I < N; ++I) {
        if (is(I, "(") || is(I, "["))
          ++Depth;
        else if (is(I, ")") || is(I, "]"))
          --Depth;
        else if (Depth <= 0 && is(I, ";"))
          break;
      }
      if (I < N) {
        H.End = Toks[I].E;
        ++I;
      }
    }
    H.NextTok = I;
    H.Valid = true;
    return H;
  }

  /// The parameters between tokens B and E: their key and default values.
  void parameters(size_t B, size_t E, Heading &H) const {
    size_t I = B;
    while (I < E) {
      size_t G = I; // a group: [mode] names [: type [= default]]
      int Depth = 0;
      while (G < E && !(Depth == 0 && is(G, ";"))) {
        if (is(G, "(") || is(G, "["))
          ++Depth;
        else if (is(G, ")") || is(G, "]"))
          --Depth;
        ++G;
      }
      std::string Mode;
      if (is(I, "var") || is(I, "const") || is(I, "out") || is(I, "constref"))
        Mode = Toks[I++].S;
      unsigned Names = 0;
      while (I < G && !is(I, ":")) {
        if (isIdent(I))
          ++Names;
        ++I;
      }
      std::string Type;
      if (is(I, ":")) {
        size_t TypeEnd = 0;
        for (++I, Depth = 0; I < G; ++I) {
          if (is(I, "(") || is(I, "["))
            ++Depth;
          else if (is(I, ")") || is(I, "]"))
            --Depth;
          else if (Depth == 0 && is(I, "=")) {
            H.Defaults.push_back({TypeEnd, Toks[G - 1].E});
            break;
          }
          Type += (Type.empty() ? "" : " ") +
                  (Toks[I].K == Tok::Ident || Toks[I].K == Tok::Sym
                       ? Toks[I].S
                       : T.substr(Toks[I].B, Toks[I].E - Toks[I].B).str());
          TypeEnd = Toks[I].E;
        }
      }
      for (unsigned K = 0; K < Names; ++K)
        H.Key += Mode + " " + Type + ",";
      I = G + 1;
    }
  }

  /// The type declaration whose name is token I: a class, object, record (or,
  /// not collected, an interface) with a body; I moves past it.
  bool classDecl(size_t &I, ClassDecl &C, bool &Collect) const {
    size_t J = I + 1;
    if (is(J, "<"))
      J = skipBrackets(J, true);
    if (is(J, "where")) // constraints: to the '=' of the type
      while (J < N && !(is(J, "=") && isIdent(J + 1) &&
                        (is(J + 1, "class") || is(J + 1, "object") || is(J + 1, "record") ||
                         is(J + 1, "interface") || is(J + 1, "packed") || is(J + 1, "type"))))
        ++J;
    if (!is(J, "="))
      return false;
    ++J;
    if (is(J, "packed"))
      ++J;
    if (!isIdent(J))
      return false;
    const std::string &Kind = Toks[J].S;
    if (Kind == "type" && is(J + 1, "helper")) // `type helper for T`
      ;
    else if (Kind != "class" && Kind != "object" && Kind != "record" && Kind != "interface" &&
             Kind != "dispinterface")
      return false;
    Collect = Kind != "interface" && Kind != "dispinterface";
    ++J;
    if (is(J, ";") || is(J, "of"))
      return false; // a forward declaration, a class reference
    if (is(J, "helper")) {
      ++J;
      if (is(J, "("))
        J = skipBrackets(J, false);
      if (is(J, "for")) // the type, perhaps qualified
        for (J += 2; is(J, ".") && isIdent(J + 1); J += 2)
          ;
    }
    if (is(J, "abstract") || is(J, "sealed"))
      ++J;
    if (is(J, "("))
      J = skipBrackets(J, false);
    if (is(J, ";"))
      return false; // `class(TBase);`: no members
    C.Name = T.substr(Toks[I].B, Toks[I].E - Toks[I].B).str();
    C.Low = Toks[I].S;
    C.Begin = Toks[I].B;
    std::vector<char> Stack{'c'};
    while (J < N) {
      const std::string &S = Toks[J].S;
      if (S == "end") {
        Stack.pop_back();
        if (Stack.empty()) {
          C.EndTok = Toks[J].B;
          C.End = Toks[J].E;
          I = J + 1;
          return true;
        }
      } else if (opensType(J)) {
        Stack.push_back('r');
      } else if (Stack.size() == 1 && routineAt(J)) {
        Heading H = heading(J);
        J = std::max(H.NextTok, J + 1);
        if (H.Valid && H.Parts.size() == 1)
          C.Methods.push_back({H, !H.Abstract && !H.External});
        continue;
      }
      ++J;
    }
    return false;
  }

  /// Past a routine's body, from the token after its heading: its local
  /// declarations and routines, then the block. Returns the end of its `end;`.
  size_t body(size_t &I) const {
    std::vector<char> Stack;
    unsigned Pending = 0; // local routines whose block is to come
    while (I < N) {
      const std::string &S = Toks[I].S;
      if (Stack.empty() && routineAt(I)) {
        Heading H = heading(I);
        I = std::max(H.NextTok, I + 1);
        if (H.Valid && !H.Forward && !H.External)
          ++Pending;
        continue;
      }
      if (Toks[I].K != Tok::Ident) {
        ++I;
        continue;
      }
      if (S == "begin" || S == "asm" || S == "try" || opensBlock(I))
        Stack.push_back('b');
      else if (S == "case") {
        if (Stack.empty() || Stack.back() != 'r')
          Stack.push_back('b');
      } else if (opensType(I)) {
        Stack.push_back('r');
      } else if (S == "end" && !Stack.empty()) {
        char K = Stack.back();
        Stack.pop_back();
        if (Stack.empty() && K == 'b') {
          if (Pending) {
            --Pending;
          } else {
            size_t End = Toks[I].E;
            ++I;
            if (is(I, ";"))
              End = Toks[I++].E;
            // a body in a conditional section: the other branches with it
            size_t Next = I < N ? Toks[I].B : T.size();
            for (auto [B, E] : Toks.Skipped)
              if (B >= End && B < Next)
                End = std::max(End, E);
            return End;
          }
        }
      }
      ++I;
    }
    return T.size();
  }

public:
  std::vector<ClassDecl> Classes;
  std::vector<Body> Bodies;
  /// Where bodies go when the class has none: the end of a unit's
  /// implementation section, a program's main block. npos: nowhere.
  size_t Anchor = llvm::StringRef::npos;
  size_t LastBody = 0; ///< the end of the last routine body before it

  /// The text as tokens; with Classes, its classes, method bodies and
  /// anchor. With AllBranches, every branch of a conditional section.
  explicit Scanner(llvm::StringRef Text, bool Classes = true, bool AllBranches = false)
      : T(Text), Toks(tokenize(Text, AllBranches)), N(Toks.size()) {
    if (Classes)
      scanClasses();
  }

  /// A name as written (without the '&' of an escaped keyword).
  std::string text(size_t I) const {
    llvm::StringRef W = T.substr(Toks[I].B, Toks[I].E - Toks[I].B);
    return W.starts_with("&") ? W.drop_front().str() : W.str();
  }

  /// Past a declaration from token I: to its ';' (outside brackets and the
  /// members of a record or class type).
  size_t declEnd(size_t I) const {
    int Depth = 0;
    while (I < N) {
      if (opensType(I)) {
        unsigned D = 0;
        for (; I < N; ++I) {
          if (opensType(I))
            ++D;
          else if (is(I, "end") && --D == 0)
            break;
        }
      } else if (is(I, "(") || is(I, "[")) {
        ++Depth;
      } else if (is(I, ")") || is(I, "]")) {
        --Depth;
      } else if (Depth <= 0 && is(I, ";")) {
        return I + 1;
      }
      ++I;
    }
    return N;
  }

  /// A unit's name (dotted parts joined) from token I; I moves past it.
  std::string dottedName(size_t &I) const {
    std::string Name;
    while (isIdent(I)) {
      Name += text(I++);
      if (!is(I, ".") || !isIdent(I + 1))
        break;
      Name += ".";
      ++I;
    }
    return Name;
  }

  UnitInterface interfaceNames() const {
    UnitInterface R;
    size_t I = 1;
    if (!is(0, "unit"))
      return R;
    R.Name = dottedName(I);
    while (I < N && !is(I, "interface"))
      ++I;
    std::string Mode;
    while (I < N && !is(I, "implementation")) {
      const std::string &S = Toks[I].S;
      if (Toks[I].K != Tok::Ident) {
        ++I;
        continue;
      }
      if (S == "type" || S == "const" || S == "var" || S == "threadvar" || S == "resourcestring") {
        Mode = S;
        ++I;
        continue;
      }
      if (S == "uses") {
        I = declEnd(I);
        continue;
      }
      if (routineAt(I)) {
        Heading H = heading(I);
        if (H.Valid && H.Parts.size() == 1 && identStart(H.LastPart[0])) {
          R.Names.push_back(H.LastPart);
          R.Kinds += 'r';
        }
        I = std::max(H.NextTok, I + 1);
        continue;
      }
      if (S == "generic" || Mode.empty()) {
        ++I;
        continue;
      }
      // names [<generic parameters>] '=' or ':'
      size_t J = I + 1;
      std::vector<size_t> Names{I};
      while (is(J, ",") && isIdent(J + 1)) {
        Names.push_back(J + 1);
        J += 2;
      }
      if (is(J, "<"))
        J = skipBrackets(J, true);
      if (!is(J, "=") && !is(J, ":")) {
        ++I;
        continue;
      }
      for (size_t K : Names) {
        R.Names.push_back(text(K));
        R.Kinds += Mode == "type" ? 't' : Mode == "var" || Mode == "threadvar" ? 'v' : 'c';
      }
      if (Mode == "type" && is(J, "=") && is(J + 1, "(")) { // an enumeration's values
        size_t E = skipBrackets(J + 1, false);
        for (size_t K = J + 2; K + 1 < E; ++K)
          if (isIdent(K) && (is(K - 1, "(") || is(K - 1, ","))) {
            R.Names.push_back(text(K));
            R.Kinds += 'e';
          }
      }
      I = declEnd(J);
    }
    return R;
  }

  std::vector<std::string> usedUnits() const {
    std::vector<std::string> R;
    for (size_t I = 0; I < N; ++I) {
      if (!is(I, "uses"))
        continue;
      ++I;
      while (I < N && !is(I, ";")) {
        std::string Name = dottedName(I);
        if (Name.empty())
          ++I;
        else
          R.push_back(llvm::StringRef(Name).lower());
        while (I < N && !is(I, ",") && !is(I, ";")) // `in 'file'`
          ++I;
        if (is(I, ","))
          ++I;
      }
    }
    return R;
  }

  std::optional<TextEdit> addUses(size_t Offset, llvm::StringRef Unit) const {
    // the token after the section's start: a program's heading, a unit's
    // `interface` or `implementation`
    size_t S = 0;
    if (is(0, "unit")) {
      size_t Intf = 0, Impl = 0;
      for (size_t I = 1; I < N; ++I) {
        if (!Intf && is(I, "interface") && is(I - 1, ";"))
          Intf = I;
        if (is(I, "implementation")) {
          Impl = I;
          break;
        }
      }
      S = Impl && Offset >= Toks[Impl].B ? Impl : Intf;
      if (!S)
        return std::nullopt;
      ++S;
    } else if (is(0, "program") || is(0, "library")) {
      while (S < N && !is(S, ";"))
        ++S;
      if (S++ >= N)
        return std::nullopt;
    }
    if (is(S, "uses")) { // at the end of the clause
      size_t E = S;
      while (E < N && !is(E, ";"))
        ++E;
      if (E >= N)
        return std::nullopt;
      return TextEdit{Toks[E].B, Toks[E].B, ", " + Unit.str()};
    }
    if (S == 0)
      return TextEdit{0, 0, "uses " + Unit.str() + ";\n\n"};
    size_t At = Toks[S - 1].E;
    return TextEdit{At, At, "\n\nuses " + Unit.str() + ";"};
  }

  void scanClasses() {
    bool IsUnit = is(0, "unit");
    bool InImpl = !IsUnit;
    size_t I = 0;
    while (I < N) {
      const Tok &K = Toks[I];
      if (K.K != Tok::Ident) {
        ++I;
        continue;
      }
      if (IsUnit && K.S == "implementation")
        InImpl = true;
      bool Last = K.S == "end" && is(I + 1, ".");
      if (InImpl && (Last || (IsUnit ? K.S == "initialization" || K.S == "finalization" || K.S == "begin"
                                     : K.S == "begin"))) {
        Anchor = K.B;
        break;
      }
      ClassDecl C;
      bool Collect = false;
      if (classDecl(I, C, Collect)) {
        if (Collect)
          Classes.push_back(std::move(C));
        continue;
      }
      if (opensType(I)) { // a record type elsewhere: to its end
        unsigned Depth = 0;
        for (; I < N; ++I) {
          if (opensType(I))
            ++Depth;
          else if (is(I, "end") && --Depth == 0)
            break;
        }
        ++I;
        continue;
      }
      if (routineAt(I)) {
        Heading H = heading(I);
        I = std::max(H.NextTok, I + 1);
        if (!H.Valid || (IsUnit && !InImpl) || H.Forward || H.External)
          continue;
        Body B;
        B.End = LastBody = body(I);
        if (H.Parts.size() >= 2) {
          for (size_t P = 0; P + 1 < H.Parts.size(); ++P)
            B.ClassLow += (P ? "." : "") + H.Parts[P];
          B.H = std::move(H);
          Bodies.push_back(std::move(B));
        }
        continue;
      }
      ++I;
    }
  }
};

/// NewText with the line ends of T (LF, or CR LF).
void lineEnds(llvm::StringRef T, std::string &NewText) {
  if (!T.contains("\r\n"))
    return;
  std::string S;
  for (char Ch : NewText)
    if (Ch != '\r')
      S += Ch == '\n' ? "\r\n" : std::string(1, Ch);
  NewText = std::move(S);
}

/// [B, E) of T with the edits (sorted, inside it) made.
std::string rewrite(llvm::StringRef T, size_t B, size_t E, std::vector<TextEdit> Edits) {
  std::sort(Edits.begin(), Edits.end(),
            [](const TextEdit &X, const TextEdit &Y) { return X.Begin < Y.Begin; });
  std::string R;
  for (const TextEdit &Ed : Edits) {
    R += T.substr(B, Ed.Begin - B);
    R += Ed.NewText;
    B = Ed.End;
  }
  R += T.substr(B, E - B);
  return R;
}

/// The heading of a body for M, a method of C.
std::string bodyHeading(llvm::StringRef T, const ClassDecl &C, const Heading &H) {
  std::vector<TextEdit> Edits{{H.NameBegin, H.NameEnd, C.Name + "." + H.LastPart}};
  for (auto [B, E] : H.Defaults)
    Edits.push_back({B, E, ""});
  return rewrite(T, H.Begin, H.SigEnd, Edits) + ";";
}

/// The indentation of the line Offset is on, if only blanks precede it there.
bool lineIndent(llvm::StringRef T, size_t Offset, size_t &LineStart, std::string &Indent) {
  LineStart = T.rfind('\n', Offset); // (before Offset)
  LineStart = LineStart == llvm::StringRef::npos ? 0 : LineStart + 1;
  Indent = T.substr(LineStart, Offset - LineStart).str();
  return Indent.find_first_not_of(" \t") == std::string::npos;
}

std::optional<ClassCompletion> complete(llvm::StringRef T, const Scanner &Sc, const ClassDecl &C) {
  std::vector<const Body *> Bodies;
  for (const Body &B : Sc.Bodies)
    if (B.ClassLow == C.Low)
      Bodies.push_back(&B);
  auto count = [](const auto &L, llvm::StringRef Name, auto Get) {
    unsigned K = 0;
    for (const auto &X : L)
      K += Get(X).Parts.back() == Name;
    return K;
  };
  auto ofMethod = [](const Method &M) -> const Heading & { return M.H; };
  auto ofBody = [](const Body *B) -> const Heading & { return B->H; };
  // a method and a body go together by name, or (overloads) by name and parameters
  auto match = [&](const Heading &M, const Heading &B) {
    if (M.Parts.back() != B.Parts.back())
      return false;
    if (count(C.Methods, M.Parts.back(), ofMethod) == 1 && count(Bodies, M.Parts.back(), ofBody) == 1)
      return true;
    return M.Key == B.Key;
  };
  std::vector<const Method *> NoBody;
  for (const Method &M : C.Methods) {
    if (!M.NeedsBody)
      continue;
    bool Found = false;
    for (const Body *B : Bodies)
      Found |= match(M.H, B->H);
    if (!Found)
      NoBody.push_back(&M);
  }
  std::vector<const Body *> NoDecl;
  for (const Body *B : Bodies) {
    bool Found = false;
    for (const Method &M : C.Methods)
      Found |= match(M.H, B->H);
    if (!Found)
      NoDecl.push_back(B);
  }
  ClassCompletion R;
  R.ClassName = C.Name;
  if (!NoDecl.empty()) { // at the end of the class, indented as its last method
    size_t LS;
    std::string EndIndent, Indent;
    bool OwnLine = lineIndent(T, C.EndTok, LS, EndIndent);
    Indent = EndIndent + "  ";
    if (!C.Methods.empty()) {
      size_t L;
      std::string MI;
      if (lineIndent(T, C.Methods.back().H.Begin, L, MI))
        Indent = MI;
    }
    std::string Text = OwnLine ? "" : "\n";
    for (const Body *B : NoDecl) {
      std::vector<TextEdit> Edits{{B->H.NameBegin, B->H.NameEnd, B->H.LastPart}};
      Text += Indent + rewrite(T, B->H.Begin, B->H.SigEnd, Edits) + ";\n";
    }
    if (!OwnLine)
      Text += EndIndent;
    R.Edits.push_back({OwnLine ? LS : C.EndTok, OwnLine ? LS : C.EndTok, Text});
  }
  if (!NoBody.empty()) {
    const Body *Last = nullptr;
    for (const Body *B : Bodies)
      if (!Last || B->End > Last->End)
        Last = B;
    std::string Text;
    // after the class's last body, else after the last routine (below the class)
    size_t After = Last ? Last->End : Sc.LastBody > C.End ? Sc.LastBody : 0;
    if (After) {
      for (const Method *M : NoBody)
        Text += "\n\n" + bodyHeading(T, C, M->H) + "\nbegin\nend;";
      R.Edits.push_back({After, After, Text});
    } else if (Sc.Anchor != llvm::StringRef::npos) {
      size_t LS;
      std::string Indent;
      bool OwnLine = lineIndent(T, Sc.Anchor, LS, Indent);
      for (const Method *M : NoBody)
        Text += bodyHeading(T, C, M->H) + "\nbegin\nend;\n\n";
      if (!OwnLine)
        Text = "\n" + Text;
      R.Edits.push_back({OwnLine ? LS : Sc.Anchor, OwnLine ? LS : Sc.Anchor, Text});
    }
  }
  if (R.Edits.empty())
    return std::nullopt;
  for (TextEdit &Ed : R.Edits)
    lineEnds(T, Ed.NewText);
  return R;
}

} // namespace

std::optional<ClassCompletion> p3::lsp::completeClassAt(llvm::StringRef Text, size_t Offset) {
  Scanner Sc(Text);
  for (const ClassDecl &C : Sc.Classes)
    if (C.Begin <= Offset && Offset <= C.End)
      return complete(Text, Sc, C);
  for (const Body &B : Sc.Bodies)
    if (B.H.Begin <= Offset && Offset <= B.End)
      for (const ClassDecl &C : Sc.Classes)
        if (C.Low == B.ClassLow)
          return complete(Text, Sc, C);
  return std::nullopt;
}

std::optional<ClassCompletion> p3::lsp::completeClassNamed(llvm::StringRef Text, llvm::StringRef Name) {
  Scanner Sc(Text);
  std::string Low = Name.lower();
  for (const ClassDecl &C : Sc.Classes)
    if (C.Low == Low)
      return complete(Text, Sc, C);
  return std::nullopt;
}

UnitInterface p3::lsp::scanUnitInterface(llvm::StringRef Text) {
  // (every branch of a conditional section: a name too many does no harm)
  return Scanner(Text, false, true).interfaceNames();
}

std::vector<std::string> p3::lsp::usedUnits(llvm::StringRef Text) {
  return Scanner(Text, false).usedUnits();
}

std::optional<TextEdit> p3::lsp::addToUses(llvm::StringRef Text, size_t Offset, llvm::StringRef Unit) {
  auto Ed = Scanner(Text, false).addUses(Offset, Unit);
  if (Ed)
    lineEnds(Text, Ed->NewText);
  return Ed;
}
