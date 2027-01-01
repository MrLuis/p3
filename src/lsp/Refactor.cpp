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
#include "p3/Basic/ByteOrderMark.h"
#include "p3/Basic/UnitScopes.h"
#include "llvm/ADT/StringExtras.h"
#include <memory>


#include <algorithm>
#include <cctype>
#include <map>
#include <set>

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

/// Does the > of a `>=` after the tokens R end type parameters or arguments
/// (generic TList<T>=class)? It is then two symbols.
bool typeListEnds(const Tokens &R) {
  int Depth = 1;
  size_t I = R.size();
  while (I > 0 && Depth > 0) {
    const Tok &X = R[--I];
    if (X.S == ">")
      ++Depth;
    else if (X.S == "<")
      --Depth;
    else if (X.K != Tok::Ident && X.S != "," && X.S != ";" && X.S != ":" &&
             X.S != ".")
      return false;
  }
  // the name before the <, and what is before it
  do {
    if (I == 0 || R[I - 1].K != Tok::Ident)
      return false;
    --I;
  } while (I > 0 && R[I - 1].S == "." && I-- > 0);
  return I > 0 && (R[I - 1].S == "generic" || R[I - 1].S == "function" ||
                   R[I - 1].S == "procedure" || R[I - 1].S == "specialize");
}

/// A word that opens or closes something in the scanner below.
bool isBlockWord(llvm::StringRef W) {
  for (const char *B : {"begin", "end", "case", "try", "asm", "record", "object",
                        "class", "interface", "repeat", "until"})
    if (W == B)
      return true;
  return false;
}

Tokens tokenize(llvm::StringRef T, bool All) {
  Tokens R;
  size_t I = p3::byteOrderMark(T), N = T.size();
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
      // `@end` in an asm block is a label
      if (B > 0 && T[B - 1] == '@' && isBlockWord(W))
        W.insert(0, "@");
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
    if (L == 2 && C == '>' && typeListEnds(R))
      L = 1;
    R.add({Tok::Sym, B, I + L, T.substr(I, L).str()});
    I += L;
  }
  return R;
}

/// A routine's heading, from `generic`, `class` or its keyword to the ';'
/// after its last directive.
struct Heading {
  bool Valid = false;
  size_t Begin = 0, End = 0;
  size_t SigEnd = 0; ///< the end of the result type (or of the parameters, or the name)
  size_t NameBegin = 0, NameEnd = 0; ///< the name, qualified, with generic arguments
  std::vector<std::string> Parts; ///< the name's parts (lower case), without generic arguments
  std::string LastPart; ///< the last part as written
  size_t LastBegin = 0; ///< where it starts (its generic parameters go up to NameEnd)
  size_t NextTok = 0; ///< the token after it
  bool Abstract = false, External = false, Forward = false;
  bool Virtual = false, Override = false; ///< virtual or dynamic; override
  std::string Key; ///< the parameters' modes and types: tells overloads apart
  std::vector<std::string> ParamNames; ///< as written
  std::string Kind; ///< function, procedure, constructor, destructor (lower case)
  std::vector<std::pair<size_t, size_t>> Defaults; ///< default values (to leave out of a body)
};

struct Method {
  Heading H;
  bool NeedsBody = false;
  std::string Section; ///< its visibility section, as ClassDecl::Sections; "" the default
};

struct ClassDecl {
  std::string Name, Low; ///< the name as written; lower case
  std::string Kind;          ///< class, object, record, type (a helper), interface, dispinterface
  size_t Begin = 0, End = 0; ///< from its name to after its `end`
  size_t HeadEnd = 0;        ///< the end of its heading (`class(TBase, IFoo)`)
  size_t EndTok = 0;         ///< where its `end` is
  std::vector<Method> Methods;
  std::vector<std::string> Heritage; ///< the names in its parentheses, lower case
  /// Its visibility sections: the keyword (lower case; `strict private` is
  /// "private") and where it starts.
  std::vector<std::pair<std::string, size_t>> Sections;
  bool isInterface() const { return Kind == "interface" || Kind == "dispinterface"; }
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
    "compiletime", "rtlproc", "ms_abi_default", "sysv_abi_default"};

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
    H.Begin = I > 0 && is(I - 1, "generic") ? Toks[I - 1].B : Toks[I].B;
    if (is(I, "class"))
      ++I;
    if (I < N)
      H.Kind = Toks[I].S;
    ++I; // the keyword
    H.NameBegin = I < N ? Toks[I].B : T.size();
    while (I < N) {
      const Tok &P = Toks[I];
      if (P.K == Tok::Str || P.S == "(" || P.S == ";" || P.S == ":")
        break;
      H.Parts.push_back(P.S);
      H.LastPart = T.substr(P.B, P.E - P.B).str();
      H.LastBegin = P.B;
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
      H.Virtual |= Toks[I].S == "virtual" || Toks[I].S == "dynamic";
      H.Override |= Toks[I].S == "override";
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
        if (isIdent(I)) {
          ++Names;
          H.ParamNames.push_back(T.substr(Toks[I].B, Toks[I].E - Toks[I].B).str());
        }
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
    C.Kind = Kind;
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
    if (is(J, "(")) {
      size_t Close = skipBrackets(J, false);
      for (size_t K = J + 1; K + 1 < Close; ++K) { // a name after '(' or ','
        if (!is(K - 1, "(") && !is(K - 1, ","))
          continue;
        size_t P = is(K, "specialize") ? K + 1 : K;
        std::string Name = dottedName(P);
        if (!Name.empty())
          C.Heritage.push_back(llvm::StringRef(Name).lower());
      }
      J = Close;
    }
    if (is(J, ";"))
      return false; // `class(TBase);`: no members
    C.HeadEnd = Toks[J - 1].E;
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
      } else if (Stack.size() == 1 &&
                 (S == "private" || S == "protected" || S == "public" || S == "published" ||
                  (S == "strict" && (is(J + 1, "private") || is(J + 1, "protected"))))) {
        C.Sections.push_back({S == "strict" ? Toks[J + 1].S : S, Toks[J].B});
        if (S == "strict")
          ++J;
      } else if (Stack.size() == 1 && routineAt(J)) {
        Heading H = heading(J);
        J = std::max(H.NextTok, J + 1);
        if (H.Valid && H.Parts.size() == 1)
          C.Methods.push_back(
              {H, !H.Abstract && !H.External, C.Sections.empty() ? "" : C.Sections.back().first});
        continue;
      }
      ++J;
    }
    return false;
  }

  /// Past a routine's body, from the token after its heading: its local
  /// declarations and routines, then the block. Returns the end of its `end;`.
  size_t body(size_t &I, size_t *MainBegin = nullptr) const {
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
      if (S == "begin" || S == "asm" || S == "try" || opensBlock(I)) {
        if (MainBegin && Stack.empty() && !Pending)
          *MainBegin = I; // (its block: the token)
        Stack.push_back('b');
      } else if (S == "case") {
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

  size_t tokBegin(size_t I) const { return Toks[I].B; }
  size_t tokEnd(size_t I) const { return Toks[I].E; }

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

  /// The units of the uses clauses, in lower case, without a scope name.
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
          R.push_back(p3::withoutUnitScope(llvm::StringRef(Name).lower()).str());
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
    if (S == 0) {
      size_t Start = p3::byteOrderMark(T);
      return TextEdit{Start, Start, "uses " + Unit.str() + ";\n\n"};
    }
    size_t At = Toks[S - 1].E;
    return TextEdit{At, At, "\n\nuses " + Unit.str() + ";"};
  }

  /// A uses clause: its `uses` and ';' tokens, its units (first and last
  /// token of each: `name in 'file'`) and their names in lower case.
  struct Clause {
    size_t Uses = 0, Semi = 0;
    std::vector<std::pair<size_t, size_t>> Items;
    std::vector<std::string> Names;
    bool Plain = true; ///< no comment or directive in it
  };

  std::vector<Clause> clauses() const {
    std::vector<Clause> R;
    for (size_t I = 0; I < N; ++I) {
      if (!is(I, "uses"))
        continue;
      Clause C;
      C.Uses = I++;
      while (I < N && !is(I, ";")) {
        size_t First = I;
        std::string Name = dottedName(I);
        while (I < N && !is(I, ",") && !is(I, ";"))
          ++I;
        if (!Name.empty()) {
          C.Items.push_back({First, I - 1});
          C.Names.push_back(p3::withoutUnitScope(llvm::StringRef(Name).lower()).str());
        }
        if (is(I, ","))
          ++I;
      }
      if (I >= N)
        break;
      C.Semi = I;
      llvm::StringRef In = T.substr(Toks[C.Uses].E, Toks[C.Semi].B - Toks[C.Uses].E);
      C.Plain = !In.contains('{') && !In.contains("(*") && !In.contains("//");
      R.push_back(std::move(C));
    }
    return R;
  }

  size_t implementationAt() const {
    if (!is(0, "unit"))
      return llvm::StringRef::npos;
    for (size_t I = 0; I < N; ++I)
      if (is(I, "implementation"))
        return Toks[I].B;
    return llvm::StringRef::npos;
  }

  std::map<std::string, unsigned> wordsUsed() const {
    std::map<std::string, unsigned> R;
    size_t Impl = implementationAt();
    std::vector<Clause> Cs = clauses();
    size_t C = 0;
    for (size_t I = 0; I < N; ++I) {
      while (C < Cs.size() && Cs[C].Semi < I)
        ++C;
      if (C < Cs.size() && Cs[C].Uses <= I && I <= Cs[C].Semi)
        continue;
      if (Toks[I].K == Tok::Ident)
        R[Toks[I].S] |= Impl == llvm::StringRef::npos || Toks[I].B < Impl ? 1 : 2;
    }
    return R;
  }

  /// The heading Offset is in, from its first word to the end of its parameters.
  std::optional<Signature> signatureAt(size_t Offset) const {
    size_t Impl = implementationAt();
    for (size_t I = 0; I < N && Toks[I].B <= Offset; ++I) {
      if (!routineAt(I))
        continue;
      Heading H = heading(I);
      if (!H.Valid || Offset > H.SigEnd)
        continue;
      Signature S;
      S.Kind = H.Kind;
      size_t J = I;
      if (is(J, "class"))
        ++J;
      ++J; // the keyword
      while (J < N) {
        S.NameBegin = Toks[J].B;
        S.NameEnd = Toks[J].E;
        ++J;
        if (is(J, "<"))
          J = skipBrackets(J, true);
        if (!is(J, ".") || !isIdent(J + 1))
          break;
        ++J;
      }
      S.ListBegin = S.ListEnd = Toks[J - 1].E;
      if (is(J, "(")) {
        size_t Close = skipBrackets(J, false);
        S.ListBegin = Toks[J].B;
        S.ListEnd = Toks[Close - 1].E;
        paramList(J + 1, Close - 1, S);
      }
      bool InType = false;
      for (const ClassDecl &C : Classes)
        InType |= C.Begin <= H.Begin && H.Begin <= C.End;
      S.Body = !H.Forward && !H.External && !InType && (Impl == llvm::StringRef::npos || H.Begin > Impl);
      return S;
    }
    return std::nullopt;
  }

  /// The parameters between tokens B and E, as written.
  void paramList(size_t B, size_t E, Signature &S) const {
    auto text = [&](size_t F, size_t L) { return T.substr(Toks[F].B, Toks[L].E - Toks[F].B).str(); };
    for (size_t I = B; I < E;) {
      size_t G = I;
      for (int Depth = 0; G < E && !(Depth == 0 && is(G, ";")); ++G) {
        if (is(G, "(") || is(G, "["))
          ++Depth;
        else if (is(G, ")") || is(G, "]"))
          --Depth;
      }
      Param P;
      if (is(I, "var") || is(I, "const") || is(I, "out") || is(I, "constref"))
        P.Mode = Toks[I++].S;
      std::vector<std::pair<size_t, size_t>> Names;
      for (; I < G && !is(I, ":"); ++I)
        if (isIdent(I))
          Names.push_back({Toks[I].B, Toks[I].E});
      if (is(I, ":")) {
        size_t First = ++I, Last = I;
        for (int Depth = 0; I < G; ++I) {
          if (is(I, "(") || is(I, "["))
            ++Depth;
          else if (is(I, ")") || is(I, "]"))
            --Depth;
          else if (Depth == 0 && is(I, "="))
            break;
          Last = I;
        }
        if (First < G && First <= Last)
          P.Type = text(First, Last);
        if (is(I, "=") && I + 1 < G)
          P.Default = text(I + 1, G - 1);
      }
      for (auto [NB, NE] : Names) {
        P.Name = T.substr(NB, NE - NB).str();
        S.Params.push_back(P);
        S.ParamNames.push_back({NB, NE});
      }
      I = G + 1;
    }
  }

  /// The uses of a routine whose names end at NameEnds.
  std::vector<CallArgs> calls(const std::vector<size_t> &NameEnds) const {
    std::vector<CallArgs> R;
    for (size_t NE : NameEnds) {
      CallArgs C;
      auto It = std::lower_bound(Toks.begin(), Toks.end(), NE,
                                 [](const Tok &K, size_t V) { return K.E < V; });
      if (It == Toks.end() || It->E != NE) {
        R.push_back(C);
        continue;
      }
      size_t K = It - Toks.begin();
      C.Call = !(K > 0 && is(K - 1, "@")) && !is(K + 1, ":=") && !is(K + 1, "<");
      C.Begin = C.End = NE;
      if (C.Call && is(K + 1, "(")) {
        size_t Close = skipBrackets(K + 1, false);
        C.Parens = true;
        C.Begin = Toks[K + 1].B;
        C.End = Toks[Close - 1].E;
        size_t A = K + 2;
        for (size_t I = A, Depth = 0; I < Close; ++I) {
          if (is(I, "(") || is(I, "["))
            ++Depth;
          else if ((is(I, ")") || is(I, "]")) && Depth > 0)
            --Depth;
          else if (Depth == 0 && (is(I, ",") || I == Close - 1)) {
            if (A < I)
              C.Args.push_back(T.substr(Toks[A].B, Toks[I - 1].E - Toks[A].B).str());
            A = I + 1;
          }
        }
      }
      R.push_back(std::move(C));
    }
    return R;
  }

  /// Extract procedure: the statements in [B, E) as a procedure nested in
  /// the routine they are in (in a program's main block: a procedure before
  /// it). Edits, or Why not.
  std::optional<Extraction> extract(size_t B, size_t E, std::string &Why) const {
    // the tokens of the selection
    size_t F = 0;
    while (F < N && Toks[F].B < B)
      ++F;
    size_t L = F;
    while (L < N && Toks[L].E <= E)
      ++L;
    if (F >= L) {
      Why = "select the statements to extract";
      return std::nullopt;
    }
    --L; // (the last)
    size_t SelB = Toks[F].B, SelE = Toks[L].E;
    // the routine whose block it is in: the innermost
    size_t Impl = implementationAt();
    size_t Main = llvm::StringRef::npos, HeadB = 0;
    for (size_t I = 0; I < N; ++I) {
      if (!routineAt(I))
        continue;
      Heading H = heading(I);
      if (!H.Valid || H.Forward || H.External || (Impl != llvm::StringRef::npos && H.Begin < Impl))
        continue;
      bool InType = false;
      for (const ClassDecl &C : Classes)
        InType |= C.Begin <= H.Begin && H.Begin <= C.End;
      if (InType)
        continue;
      size_t J = H.NextTok, MB = N;
      size_t End = body(J, &MB);
      if (MB < N && Toks[MB].B < SelB && SelE <= End && (Main == llvm::StringRef::npos || Toks[MB].B > Main)) {
        Main = Toks[MB].B;
        HeadB = H.Begin;
      }
    }
    bool TopLevel = false;
    if (Main == llvm::StringRef::npos && Impl == llvm::StringRef::npos && Anchor != llvm::StringRef::npos &&
        Anchor < SelB && T.substr(Anchor, 5).equals_insensitive("begin")) {
      Main = Anchor; // a program's main block
      TopLevel = true;
    }
    if (Main == llvm::StringRef::npos) {
      Why = "the selection is not in a routine's statements";
      return std::nullopt;
    }
    // whole statements
    static const std::set<std::string> Before{"begin", ";", "do", "then", "else", "repeat", "try",
                                              "finally", "except", ":", "otherwise"},
        After{";", "end", "until", "else", "finally", "except"};
    if (F == 0 || !Before.count(Toks[F - 1].S) || (L + 1 < N && !is(L, ";") && !After.count(Toks[L + 1].S))) {
      Why = "the selection is not whole statements";
      return std::nullopt;
    }
    std::vector<std::string> Stack;
    for (size_t I = F; I <= L; ++I) {
      const std::string &S = Toks[I].S;
      if (Toks[I].K == Tok::Ident && S == "exit") {
        Why = "the statements use exit, which would leave only the new procedure";
        return std::nullopt;
      }
      if (S == "(" || S == "[")
        Stack.push_back(S);
      else if (S == ")" || S == "]") {
        if (Stack.empty() || Stack.back() != (S == ")" ? "(" : "["))
          return Why = "the selection is not whole statements", std::nullopt;
        Stack.pop_back();
      } else if (Toks[I].K == Tok::Ident &&
                 (S == "begin" || S == "try" || S == "case" || S == "asm" || opensBlock(I) || opensType(I))) {
        Stack.push_back("end");
      } else if (Toks[I].K == Tok::Ident && S == "repeat") {
        Stack.push_back("until");
      } else if (Toks[I].K == Tok::Ident && (S == "end" || S == "until")) {
        if (Stack.empty() || Stack.back() != S)
          return Why = "the selection is not whole statements", std::nullopt;
        Stack.pop_back();
      }
    }
    if (!Stack.empty()) {
      Why = "the selection is not whole statements";
      return std::nullopt;
    }
    // a name nothing in the file has
    std::set<std::string> Words;
    for (const Tok &K : Toks)
      if (K.K == Tok::Ident)
        Words.insert(K.S);
    std::string Name = "Extracted";
    for (unsigned K = 2; Words.count(llvm::StringRef(Name).lower()); ++K)
      Name = "Extracted" + std::to_string(K);
    // the procedure, before the block, indented as the routine's heading
    // (one step more for a nested one)
    auto blanks = [&](size_t Off) {
      size_t LS = T.rfind('\n', Off);
      LS = LS == llvm::StringRef::npos ? 0 : LS + 1;
      size_t K = LS;
      while (K < Off && (T[K] == ' ' || T[K] == '\t'))
        ++K;
      return std::make_pair(LS, T.substr(LS, K - LS).str());
    };
    auto [MainLS, MainIndent] = blanks(Main);
    if (MainLS + MainIndent.size() != Main) {
      Why = "the routine's begin is not on a line of its own";
      return std::nullopt;
    }
    std::string PIndent = TopLevel ? "" : blanks(HeadB).second + "  ";
    std::string FirstIndent = blanks(SelB).second;
    std::string Body;
    llvm::StringRef Sel = T.substr(SelB, SelE - SelB);
    bool First = true;
    while (!Sel.empty() || First) {
      auto [Line, Rest] = Sel.split('\n');
      std::string Ln = Line.rtrim("\r").str();
      if (!First) { // without the selection's first indentation
        size_t K = 0;
        while (K < Ln.size() && K < FirstIndent.size() && (Ln[K] == ' ' || Ln[K] == '\t'))
          ++K;
        Ln = Ln.substr(K);
      }
      Body += (Ln.empty() ? "" : PIndent + "  " + Ln) + "\n";
      First = false;
      Sel = Rest;
      if (Rest.empty())
        break;
    }
    Extraction X;
    X.Name = Name;
    X.Edits.push_back({MainLS, MainLS,
                       PIndent + "procedure " + Name + ";\n" + PIndent + "begin\n" + Body + PIndent + "end;\n\n"});
    X.Edits.push_back({SelB, SelE, Name + (is(L, ";") ? ";" : "")});
    return X;
  }

  /// The index of the first token at or after Off.
  size_t tokenAt(size_t Off) const {
    return std::lower_bound(Toks.begin(), Toks.end(), Off, [](const Tok &K, size_t V) { return K.B < V; }) -
           Toks.begin();
  }

  /// Whether tokens F..L are an expression of their own: brackets balanced,
  /// no statement words, not part of a longer designator.
  bool expression(size_t F, size_t L) const {
    static const std::set<std::string> Stop{";", ":=", "then", "do", "of", "else", "to", "downto",
                                            "until", "begin", "end", "var", ":"};
    int Depth = 0;
    for (size_t I = F; I <= L; ++I) {
      if (is(I, "(") || is(I, "["))
        ++Depth;
      else if (is(I, ")") || is(I, "]")) {
        if (--Depth < 0)
          return false;
      } else if (Depth == 0 && Stop.count(Toks[I].S) && Toks[I].K != Tok::Str)
        return false;
    }
    if (Depth != 0)
      return false;
    if (F > 0 && (is(F - 1, ".") || is(F - 1, "@") || is(F - 1, "^")))
      return false;
    if (L + 1 < N && (is(L + 1, ".") || is(L + 1, "(") || is(L + 1, "[") || is(L + 1, "^") || is(L + 1, ":=")))
      return false;
    return true;
  }

  /// The statement token I is in, if it is one that starts its own line in
  /// a statement list (not the lone statement of a then, else or do; not a
  /// while's or until's condition): its first token.
  std::optional<size_t> statementOf(size_t I, std::string &Why) const {
    int Depth = 0;
    size_t K = I;
    while (K > 0) {
      const std::string &S = Toks[K - 1].S;
      if (S == ")" || S == "]")
        ++Depth;
      else if (S == "(" || S == "[")
        --Depth;
      else if (Depth <= 0 && Toks[K - 1].K == Tok::Ident &&
               (S == "then" || S == "else" || S == "do" || S == "until" || S == "of" || S == "otherwise")) {
        Why = "the expression is in a condition or a lone branch; make it a begin ... end block first";
        return std::nullopt;
      } else if (Depth <= 0 && (S == ";" || (Toks[K - 1].K == Tok::Ident &&
                                             (S == "begin" || S == "repeat" || S == "try" ||
                                              S == "finally" || S == "except"))))
        break;
      --K;
    }
    if (K == 0 || is(K, "while")) {
      Why = "the expression is in a condition or a lone branch; make it a begin ... end block first";
      return std::nullopt;
    }
    size_t LS = T.rfind('\n', Toks[K].B);
    LS = LS == llvm::StringRef::npos ? 0 : LS + 1;
    if (T.substr(LS, Toks[K].B - LS).find_first_not_of(" \t") != llvm::StringRef::npos) {
      Why = "the statement does not start its line";
      return std::nullopt;
    }
    return K;
  }

  std::optional<Extraction> extractVar(size_t B, size_t E, std::string &Why) const {
    size_t F = tokenAt(B), L = F;
    while (L < N && Toks[L].E <= E)
      ++L;
    if (F >= L) {
      Why = "select the expression to extract";
      return std::nullopt;
    }
    --L;
    if (!expression(F, L)) {
      Why = "the selection is not an expression";
      return std::nullopt;
    }
    std::optional<size_t> St = statementOf(F, Why);
    if (!St)
      return std::nullopt;
    std::set<std::string> Words;
    for (const Tok &K : Toks)
      if (K.K == Tok::Ident)
        Words.insert(K.S);
    std::string Name = "Value";
    for (unsigned K = 2; Words.count(llvm::StringRef(Name).lower()); ++K)
      Name = "Value" + std::to_string(K);
    size_t SB = Toks[*St].B, LS = T.rfind('\n', SB);
    LS = LS == llvm::StringRef::npos ? 0 : LS + 1;
    std::string Indent = T.substr(LS, SB - LS).str();
    Extraction X;
    X.Name = Name;
    X.Edits.push_back({LS, LS,
                       Indent + "var " + Name + " := " +
                           T.substr(Toks[F].B, Toks[L].E - Toks[F].B).str() + ";\n"});
    X.Edits.push_back({Toks[F].B, Toks[L].E, Name});
    return X;
  }

  /// Inline variable: the variable declared at Decl, used at Refs (its
  /// name's offsets), all of its uses.
  std::optional<Extraction> inlineVar(size_t Decl, const std::vector<size_t> &Refs, std::string &Why) const {
    auto fail = [&](const char *W) {
      Why = W;
      return std::nullopt;
    };
    size_t D = tokenAt(Decl);
    if (D >= N || Toks[D].B != Decl)
      return fail("the variable's declaration is not here");
    // the value: of an inline declaration, or of the one assignment
    std::vector<size_t> Writes, Reads;
    for (size_t R : Refs) {
      size_t K = tokenAt(R);
      if (K >= N || Toks[K].B != R)
        return fail("a use of the variable is not where the analysis saw it");
      (is(K + 1, ":=") ? Writes : Reads).push_back(K);
    }
    size_t VB, VE;              // the value's tokens
    size_t RemB, RemE;          // the statement to take out (a line if it has one)
    std::vector<TextEdit> Edits;
    auto lineOfOwn = [&](size_t B, size_t E, size_t &OB, size_t &OE) {
      size_t LS = T.rfind('\n', B);
      LS = LS == llvm::StringRef::npos ? 0 : LS + 1;
      size_t LE = T.find('\n', E);
      bool Alone = T.substr(LS, B - LS).find_first_not_of(" \t") == llvm::StringRef::npos &&
                   T.substr(E, (LE == llvm::StringRef::npos ? T.size() : LE) - E).find_first_not_of(" \t\r") ==
                       llvm::StringRef::npos;
      OB = Alone ? LS : B;
      OE = Alone ? (LE == llvm::StringRef::npos ? T.size() : LE + 1) : E;
    };
    auto valueTo = [&](size_t I, size_t &Last) { // from token I to before its ';' (or end)
      int Depth = 0;
      size_t K = I;
      for (; K < N; ++K) {
        if (is(K, "(") || is(K, "["))
          ++Depth;
        else if (is(K, ")") || is(K, "]"))
          --Depth;
        else if (Depth == 0 && (is(K, ";") || is(K, "end") || is(K, "else") || is(K, "until")))
          break;
      }
      Last = K;
      return K > I;
    };
    size_t Stop;
    bool Inline = D > 0 && is(D - 1, "var") && is(D + 1, ":=");
    if (D > 0 && is(D - 1, "var") && is(D + 1, ":")) // var X: T := V; (not a var section's X: T;)
      for (size_t I = D + 2; I < N && !is(I, ";") && !Inline; ++I)
        Inline = is(I, ":=");
    if (Inline) { // var X [: T] := V;
      if (!Writes.empty())
        return fail("the variable is assigned again");
      size_t I = D + 1;
      if (is(I, ":"))
        while (I < N && !is(I, ":=") && !is(I, ";"))
          ++I;
      if (!is(I, ":=") || !valueTo(I + 1, Stop))
        return fail("the variable has no value to inline");
      VB = I + 1;
      VE = Stop - 1;
      lineOfOwn(Toks[D - 1].B, is(Stop, ";") ? Toks[Stop].E : Toks[Stop - 1].E, RemB, RemE);
      Edits.push_back({RemB, RemE, ""});
    } else {
      if (Writes.size() != 1)
        return fail("the variable must be assigned exactly once");
      size_t W = Writes[0];
      static const std::set<std::string> Before{"begin", ";", "repeat", "try", "finally", "except"};
      if (W == 0 || !Before.count(Toks[W - 1].S) || !valueTo(W + 2, Stop) || !is(Stop, ";"))
        return fail("the assignment is not a statement of its own");
      VB = W + 2;
      VE = Stop - 1;
      for (size_t R : Reads)
        if (R < W)
          return fail("the variable is read before it is assigned");
      lineOfOwn(Toks[W].B, Toks[Stop].E, RemB, RemE);
      Edits.push_back({RemB, RemE, ""});
      // the declaration: `X: T;` alone, or X in a list of names
      bool Single = is(D + 1, ":") && (D == 0 || !is(D - 1, ","));
      if (Single) {
        size_t I = D + 1;
        while (I < N && !is(I, ";"))
          ++I;
        if (I >= N)
          return fail("the variable's declaration is not one this can take out");
        size_t OB, OE;
        lineOfOwn(Toks[D].B, Toks[I].E, OB, OE);
        // (the last of a var section: the var goes too)
        if (is(D - 1, "var") && !(isIdent(I + 1) && is(I + 2, ":")) && !(isIdent(I + 1) && is(I + 2, ","))) {
          size_t VB2, VE2;
          lineOfOwn(Toks[D - 1].B, Toks[D - 1].E, VB2, VE2);
          if (VE2 == OB)
            OB = VB2;
          else
            return fail("the variable's declaration is not one this can take out");
        }
        Edits.push_back({OB, OE, ""});
      } else if (is(D + 1, ",")) {
        Edits.push_back({Toks[D].B, Toks[D + 2].B, ""});
      } else if (D > 0 && is(D - 1, ",")) {
        Edits.push_back({Toks[D - 2].E, Toks[D].E, ""});
      } else {
        return fail("the variable's declaration is not one this can take out");
      }
    }
    // what the value reads is not assigned before the last read
    size_t LastRead = Reads.empty() ? 0 : *std::max_element(Reads.begin(), Reads.end());
    for (size_t I = VB; I <= VE; ++I)
      if (Toks[I].K == Tok::Ident)
        for (size_t K = VE + 1; K < LastRead; ++K)
          if (Toks[K].S == Toks[I].S && is(K + 1, ":=") && Toks[K].K == Tok::Ident)
            return fail("what the value reads is assigned before the variable's last use");
    std::string V = T.substr(Toks[VB].B, Toks[VE].E - Toks[VB].B).str();
    // a name, a literal, a call, a designator: as it is; else in parentheses
    bool Plain = true;
    for (size_t I = VB, Depth = 0; I <= VE; ++I) {
      if (is(I, "(") || is(I, "["))
        ++Depth;
      else if ((is(I, ")") || is(I, "]")) && Depth > 0)
        --Depth;
      else if (Depth == 0 && Toks[I].K != Tok::Str && Toks[I].K != Tok::Num && !is(I, ".") &&
               !is(I, "^") && !(Toks[I].K == Tok::Ident && !(Toks[I].S == "and" || Toks[I].S == "or" ||
                                                               Toks[I].S == "not" || Toks[I].S == "div" ||
                                                               Toks[I].S == "mod" || Toks[I].S == "xor" ||
                                                               Toks[I].S == "shl" || Toks[I].S == "shr" ||
                                                               Toks[I].S == "in" || Toks[I].S == "is" ||
                                                               Toks[I].S == "as")))
        Plain = false;
    }
    for (size_t R : Reads)
      Edits.push_back({Toks[R].B, Toks[R].E, Plain ? V : "(" + V + ")"});
    std::sort(Edits.begin(), Edits.end(), [](const TextEdit &A, const TextEdit &B) { return A.Begin < B.Begin; });
    for (size_t K = 1; K < Edits.size(); ++K)
      if (Edits[K].Begin < Edits[K - 1].End)
        return fail("the edits overlap");
    Extraction X;
    X.Name = text(D);
    X.Edits = std::move(Edits);
    return X;
  }

  /// The `end` that closes the block opening at I (begin, try, case, asm, a
  /// p3 block or a record type), or N.
  size_t blockEndOf(size_t I) const {
    int Depth = 0;
    for (; I < N; ++I) {
      if (Toks[I].K != Tok::Ident)
        continue;
      const std::string &S = Toks[I].S;
      if (S == "begin" || S == "try" || S == "case" || S == "asm" || opensBlock(I) || opensType(I))
        ++Depth;
      else if (S == "end" && --Depth == 0)
        return I;
    }
    return N;
  }

  /// Where the line of offset Off starts, and whether only blanks precede Off on it.
  size_t lineStart(size_t Off, bool &Alone) const {
    size_t LS = T.rfind('\n', Off == 0 ? 0 : Off - 1);
    LS = (LS == llvm::StringRef::npos || Off == 0) ? 0 : LS + 1;
    if (Off > 0 && T[Off - 1] == '\n')
      LS = Off;
    Alone = T.substr(LS, Off - LS).find_first_not_of(" \t") == llvm::StringRef::npos;
    return LS;
  }

  /// Remove `with`: the with statement whose header holds Off. Uses: the
  /// names resolved through a with (their offset, and their record's), Calls:
  /// where a routine is used.
  std::optional<Extraction> removeWith(size_t Off, const std::vector<std::pair<size_t, size_t>> &Uses,
                                       const std::set<size_t> &Calls, std::string &Why) const {
    auto fail = [&](const char *W) {
      Why = W;
      return std::nullopt;
    };
    // the nearest with whose header (to its do) holds Off
    size_t W = N;
    for (size_t K = std::min(tokenAt(Off), N - 1) + 1; K-- > 0;) {
      if (!(is(K, "with") && Toks[K].K == Tok::Ident))
        continue;
      size_t D = K + 1;
      for (int Depth = 0; D < N && !(Depth == 0 && is(D, "do")); ++D)
        if (is(D, "(") || is(D, "["))
          ++Depth;
        else if (is(D, ")") || is(D, "]"))
          --Depth;
        else if (is(D, ";"))
          break;
      if (is(D, "do") && Toks[K].B <= Off && Off <= Toks[D].E)
        W = K;
      break;
    }
    if (W >= N)
      return fail("there is no with statement here");
    // the records, up to do
    std::vector<std::pair<size_t, size_t>> Records; // first and last token
    size_t I = W + 1, F = I;
    for (int Depth = 0; I < N; ++I) {
      if (is(I, "(") || is(I, "["))
        ++Depth;
      else if (is(I, ")") || is(I, "]"))
        --Depth;
      else if (Depth == 0 && (is(I, ",") || is(I, "do"))) {
        if (I == F)
          return fail("the with statement is incomplete");
        Records.push_back({F, I - 1});
        F = I + 1;
        if (is(I, "do"))
          break;
      }
    }
    if (I >= N || I + 1 >= N)
      return fail("the with statement is incomplete");
    size_t Do = I, B = I + 1; // the body's first token
    size_t BodyEnd;           // the body's last token
    bool Compound = is(B, "begin");
    if (Compound) {
      BodyEnd = blockEndOf(B);
      if (BodyEnd >= N)
        return fail("the with statement's body has no end");
    } else {
      BodyEnd = B;
      // a statement: to before the ; or end, else, until of its list
      int Depth = 0;
      for (size_t K = B; K < N; ++K) {
        const std::string &S = Toks[K].S;
        bool Word = Toks[K].K == Tok::Ident;
        if (S == "(" || S == "[" || (Word && (S == "begin" || S == "try" || S == "case" || S == "asm" ||
                                              S == "repeat" || opensBlock(K))))
          ++Depth;
        else if (S == ")" || S == "]" || (Word && (S == "end" || S == "until"))) {
          if (Depth == 0)
            break;
          --Depth;
        } else if (Depth == 0 && S == ";")
          break;
        BodyEnd = K;
      }
    }
    // the records: designators whose meaning the body cannot change
    for (auto [RF, RL] : Records) {
      for (size_t K = RF; K <= RL; ++K) {
        if (is(K, "("))
          return fail("a record of the with statement is not a variable (it calls or converts)");
        if (Calls.count(Toks[K].B))
          return fail("a record of the with statement is a function's value");
        if (Toks[K].K == Tok::Ident)
          for (size_t Q = B; Q <= BodyEnd; ++Q)
            if (Toks[Q].S == Toks[K].S && Toks[Q].K == Tok::Ident && is(Q + 1, ":=") &&
                (Q == 0 || !is(Q - 1, ".")))
              return fail("the body assigns to what a record of the with statement reads");
      }
    }
    // record's first offset -> its text, itself with the prefixes of the
    // names in it an earlier record of the statement gives (with a, b do)
    std::map<size_t, std::string> Prefix;
    for (auto [RF, RL] : Records) {
      std::vector<std::pair<size_t, size_t>> In; // (offset, record) of uses in it
      for (auto [U, R] : Uses)
        if (U >= Toks[RF].B && U < Toks[RL].E && Prefix.count(R))
          In.push_back({U, R});
      std::sort(In.begin(), In.end());
      std::string Text;
      size_t At = Toks[RF].B;
      for (auto [U, R] : In) {
        Text += T.substr(At, U - At).str() + Prefix[R];
        At = U;
      }
      Prefix[Toks[RF].B] = Text + T.substr(At, Toks[RL].E - At).str() + ".";
    }
    std::vector<TextEdit> Edits;
    for (auto [U, R] : Uses)
      if (U >= Toks[B].B && U < Toks[BodyEnd].E && Prefix.count(R))
        Edits.push_back({U, U, Prefix[R]});
    // unwrap begin ... end when the with is a statement of a list
    bool WithAlone, EndAlone, BeginLast;
    size_t WLS = lineStart(Toks[W].B, WithAlone);
    size_t ELS = Compound ? lineStart(Toks[BodyEnd].B, EndAlone) : 0;
    size_t AfterEnd = Compound && is(BodyEnd + 1, ";") ? BodyEnd + 1 : BodyEnd;
    BeginLast = Compound && T.substr(Toks[B].E, T.find('\n', Toks[B].E) - Toks[B].E).find_first_not_of(" \t\r") ==
                                llvm::StringRef::npos;
    size_t AfterEndLine = T.find('\n', Toks[AfterEnd].E);
    bool EndLineOnly = Compound && T.substr(Toks[AfterEnd].E, (AfterEndLine == llvm::StringRef::npos ? T.size()
                                                                                                    : AfterEndLine) -
                                                                 Toks[AfterEnd].E)
                                           .find_first_not_of(" \t\r") == llvm::StringRef::npos;
    bool InList = W > 0 && (is(W - 1, ";") || is(W - 1, "begin") || is(W - 1, "repeat") || is(W - 1, "try") ||
                            is(W - 1, "finally") || is(W - 1, "except"));
    if (Compound && InList && WithAlone && EndAlone && BeginLast && EndLineOnly && BodyEnd > B + 1) {
      size_t BeginLineEnd = T.find('\n', Toks[B].E);
      Edits.push_back({WLS, BeginLineEnd + 1, ""});
      std::string EndText;
      // the with statement's ; now ends the body's last statement
      if (AfterEnd != BodyEnd && !is(BodyEnd - 1, ";"))
        Edits.push_back({Toks[BodyEnd - 1].E, Toks[BodyEnd - 1].E, ";"});
      Edits.push_back({ELS, AfterEndLine == llvm::StringRef::npos ? T.size() : AfterEndLine + 1, ""});
      // dedent the body's lines to the with's
      size_t WithIndent = Toks[W].B - WLS, Inner = std::string::npos;
      for (size_t L = BeginLineEnd + 1; L < ELS;) {
        size_t LE = T.find('\n', L);
        size_t First = T.find_first_not_of(" \t", L);
        if (First < LE && T[First] != '\r')
          Inner = std::min(Inner, First - L);
        L = LE + 1;
      }
      if (Inner != std::string::npos && Inner > WithIndent) {
        size_t Delta = Inner - WithIndent;
        for (size_t L = BeginLineEnd + 1; L < ELS;) {
          size_t LE = T.find('\n', L);
          if (T.substr(L, Delta).find_first_not_of(" \t") == llvm::StringRef::npos && L + Delta <= LE)
            Edits.push_back({L, L + Delta, ""});
          L = LE + 1;
        }
      }
    } else {
      Edits.push_back({Toks[W].B, Toks[B].B, ""}); // `with r do `
    }
    (void)Do;
    std::stable_sort(Edits.begin(), Edits.end(), [](const TextEdit &A, const TextEdit &B) {
      return A.Begin != B.Begin ? A.Begin < B.Begin : A.End < B.End;
    });
    for (size_t K = 1; K < Edits.size(); ++K)
      if (Edits[K].Begin < Edits[K - 1].End)
        return fail("the edits overlap");
    Extraction X;
    X.Name = "with";
    X.Edits = std::move(Edits);
    return X;
  }

  /// The field whose name is at Decl, declared alone (`Name: Type;`): its
  /// name as written, its type's text, and the end of its `;`. Or Why not.
  bool fieldAt(size_t Decl, std::string &Name, std::string &Type, size_t &End, std::string &Why) const {
    size_t D = tokenAt(Decl);
    if (D >= N || Toks[D].B != Decl || Toks[D].K != Tok::Ident) {
      Why = "there is no field here";
      return false;
    }
    if (!is(D + 1, ":") || (D > 0 && is(D - 1, ","))) {
      Why = "the field is declared with others (a, b: T); declare it alone first";
      return false;
    }
    if (D > 1 && is(D - 1, "var") && is(D - 2, "class")) {
      Why = "a class var is not a field of an object";
      return false;
    }
    size_t I = D + 2;
    for (int Depth = 0; I < N && !(Depth == 0 && is(I, ";")); ++I)
      if (is(I, "(") || is(I, "["))
        ++Depth;
      else if (is(I, ")") || is(I, "]"))
        --Depth;
      else if (Depth == 0 && Toks[I].K == Tok::Ident && (Toks[I].S == "end" || Toks[I].S == "record"))
        break;
    if (!is(I, ";") || I == D + 2) {
      Why = "the field's declaration is not one this can move";
      return false;
    }
    static const std::set<std::string> TypeWords{"array", "of", "set", "file", "packed", "record", "object",
                                                 "procedure", "function", "reference", "to", "class",
                                                 "interface", "specialize"};
    for (size_t K = D + 2; K < I; ++K)
      if ((Toks[K].K != Tok::Ident && !is(K, ".") && !is(K, "<") && !is(K, ">") && !is(K, ",")) ||
          (Toks[K].K == Tok::Ident && (TypeWords.count(Toks[K].S) || (K > D + 2 && isIdent(K - 1))))) {
        Why = "the field's type has no name, and a getter cannot return it; declare the type first";
        return false;
      }
    Name = text(D);
    Type = T.substr(Toks[D + 2].B, Toks[I - 1].E - Toks[D + 2].B).str();
    End = Toks[I].E;
    return true;
  }

  /// Whether a member of the class declared in [B, E) has the name (lower case).
  bool namedIn(size_t B, size_t E, llvm::StringRef Low) const {
    for (size_t I = tokenAt(B); I < N && Toks[I].B < E; ++I)
      if (Toks[I].K == Tok::Ident && Toks[I].S == Low)
        return true;
    return false;
  }

  /// A routine's heading at the top level of the text (not a method's, not a
  /// local routine's), whose name holds NameAt: the heading, whether it has
  /// a body (and where that ends), whether it is in a unit's interface.
  struct Place {
    Heading H;
    bool Body = false, InInterface = false;
    size_t BodyEnd = 0;
  };
  std::optional<Place> placeAt(size_t NameAt) const {
    size_t Impl = implementationAt();
    for (size_t I = 0; I < N;) {
      bool InClass = false;
      for (const ClassDecl &C : Classes)
        InClass |= C.Begin <= Toks[I].B && Toks[I].B < C.End;
      if (InClass || !routineAt(I)) {
        ++I;
        continue;
      }
      Heading H = heading(I);
      if (!H.Valid) {
        ++I;
        continue;
      }
      Place P;
      P.H = H;
      P.InInterface = Impl != llvm::StringRef::npos && H.Begin < Impl;
      P.Body = !P.InInterface && !H.Forward && !H.External;
      size_t J = std::max(H.NextTok, I + 1);
      if (P.Body)
        P.BodyEnd = body(J);
      if (H.NameBegin <= NameAt && NameAt < H.NameEnd)
        return H.Parts.size() == 1 ? std::optional<Place>(P) : std::nullopt;
      I = J;
    }
    return std::nullopt;
  }

  /// Where a forward declaration goes in a unit's implementation: after
  /// `implementation` and its uses clause.
  size_t implementationStart() const {
    size_t Impl = implementationAt();
    if (Impl == llvm::StringRef::npos)
      return Impl;
    size_t I = tokenAt(Impl) + 1;
    if (is(I, "uses"))
      while (I < N && !is(I, ";"))
        ++I;
    return I < N && is(I, ";") ? Toks[I].E : Toks[tokenAt(Impl)].E;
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
        Classes.push_back(std::move(C)); // (interfaces too)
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
  std::vector<TextEdit> Edits{{H.NameBegin, H.LastBegin, C.Name + "."}};
  for (auto [B, E] : H.Defaults)
    Edits.push_back({B, E, ""});
  return rewrite(T, H.Begin, H.SigEnd, Edits) + ";";
}

/// The indentation of the line Offset is on, and whether only blanks precede
/// it there.
bool lineIndent(llvm::StringRef T, size_t Offset, size_t &LineStart, std::string &Indent) {
  LineStart = T.rfind('\n', Offset); // (before Offset)
  LineStart = LineStart == llvm::StringRef::npos ? 0 : LineStart + 1;
  llvm::StringRef Before = T.substr(LineStart, Offset - LineStart);
  size_t Blanks = Before.find_first_not_of(" \t");
  Indent = Before.substr(0, Blanks).str();
  return Blanks == llvm::StringRef::npos;
}

/// Where new bodies of C's methods go: after the class's last body, else
/// after the last routine (below the class), else at the start of the block.
std::optional<TextEdit> placeBodies(llvm::StringRef T, const Scanner &Sc, const ClassDecl &C,
                                    const std::vector<std::string> &Texts) {
  const Body *Last = nullptr;
  for (const Body &B : Sc.Bodies)
    if (B.ClassLow == C.Low && (!Last || B.End > Last->End))
      Last = &B;
  std::string Text;
  size_t After = Last ? Last->End : Sc.LastBody > C.End ? Sc.LastBody : 0;
  if (After) {
    for (const std::string &B : Texts)
      Text += "\n\n" + B;
    return TextEdit{After, After, Text};
  }
  if (Sc.Anchor == llvm::StringRef::npos)
    return std::nullopt;
  size_t LS;
  std::string Indent;
  bool OwnLine = lineIndent(T, Sc.Anchor, LS, Indent);
  for (const std::string &B : Texts)
    Text += B + "\n\n";
  if (!OwnLine)
    Text = "\n" + Text;
  return TextEdit{OwnLine ? LS : Sc.Anchor, OwnLine ? LS : Sc.Anchor, Text};
}

std::optional<ClassCompletion> complete(llvm::StringRef T, const Scanner &Sc, const ClassDecl &C) {
  if (C.isInterface())
    return std::nullopt;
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
      std::vector<TextEdit> Edits{{B->H.NameBegin, B->H.LastBegin, ""}};
      Text += Indent + rewrite(T, B->H.Begin, B->H.SigEnd, Edits) + ";\n";
    }
    if (!OwnLine)
      Text += EndIndent;
    R.Edits.push_back({OwnLine ? LS : C.EndTok, OwnLine ? LS : C.EndTok, Text});
  }
  if (!NoBody.empty()) {
    std::vector<std::string> Texts;
    for (const Method *M : NoBody)
      Texts.push_back(bodyHeading(T, C, M->H) + "\nbegin\nend;");
    if (auto Ed = placeBodies(T, Sc, C, Texts))
      R.Edits.push_back(*Ed);
  }
  if (R.Edits.empty())
    return std::nullopt;
  for (TextEdit &Ed : R.Edits)
    lineEnds(T, Ed.NewText);
  return R;
}

/// TObject (what a class without a base inherits) and TInterfacedObject, as
/// the compiler declares them: their virtual methods.
const char *const SystemText = "unit system;\ninterface\ntype\n  TObject = class\n  public\n"
                               "    destructor Destroy; virtual;\n  end;\n"
                               "  TInterfacedObject = class(TObject)\n  end;\nimplementation\nend.\n";

/// A method of some class or interface, in the text it is declared in.
struct Inherited {
  llvm::StringRef Text;
  const ClassDecl *Owner;
  const Method *M;
};

/// The classes of the text and of the others (the units it uses), and
/// TObject, looked up by name in that order.
class Lookup {
  std::vector<std::unique_ptr<Scanner>> Scs;
  std::vector<llvm::StringRef> Texts;

public:
  Lookup(llvm::StringRef Text, const std::vector<std::string> &Others) {
    Texts.push_back(Text);
    for (const std::string &O : Others)
      Texts.push_back(O);
    Texts.push_back(SystemText);
    for (llvm::StringRef T : Texts)
      Scs.push_back(std::make_unique<Scanner>(T));
  }
  const Scanner &main() const { return *Scs.front(); }
  /// The type declaration named Name (perhaps qualified), and its text.
  const ClassDecl *find(llvm::StringRef Name, llvm::StringRef &Text) const {
    size_t Dot = Name.rfind('.');
    std::string Low = (Dot == llvm::StringRef::npos ? Name : Name.substr(Dot + 1)).lower();
    for (size_t K = 0; K < Scs.size(); ++K)
      for (const ClassDecl &C : Scs[K]->Classes)
        if (C.Low == Low) {
          Text = Texts[K];
          return &C;
        }
    return nullptr;
  }
};

std::string methodKey(const Heading &H) { return H.Parts.back() + "|" + H.Key; }

bool declares(const ClassDecl &C, const Heading &H) {
  for (const Method &M : C.Methods)
    if (methodKey(M.H) == methodKey(H))
      return true;
  return false;
}

/// C's ancestors, nearest first, with their texts.
std::vector<std::pair<const ClassDecl *, llvm::StringRef>> ancestors(const Lookup &L,
                                                                     const ClassDecl &C) {
  std::vector<std::pair<const ClassDecl *, llvm::StringRef>> R;
  std::set<const ClassDecl *> Seen{&C};
  const ClassDecl *K = &C;
  while (true) {
    llvm::StringRef Text;
    const ClassDecl *Base = K->Heritage.empty() ? nullptr : L.find(K->Heritage[0], Text);
    if (!K->Heritage.empty() && !Base)
      break; // not known: neither is what it inherits
    if ((!Base || Base->isInterface()) && K->Kind == "class" && K->Low != "tobject")
      Base = L.find("TObject", Text);
    if (!Base || Base->isInterface() || !Seen.insert(Base).second)
      break;
    R.push_back({Base, Text});
    K = Base;
  }
  return R;
}

/// The methods of interface I and of the interfaces it inherits.
void interfaceMethods(const Lookup &L, const ClassDecl &I, llvm::StringRef Text,
                      std::set<const ClassDecl *> &Seen, std::set<std::string> &Keys,
                      std::vector<Inherited> &R) {
  if (!Seen.insert(&I).second)
    return;
  for (const Method &M : I.Methods)
    if (Keys.insert(methodKey(M.H)).second)
      R.push_back({Text, &I, &M});
  for (const std::string &H : I.Heritage) {
    llvm::StringRef T;
    if (const ClassDecl *P = L.find(H, T); P && P->isInterface())
      interfaceMethods(L, *P, T, Seen, Keys, R);
  }
}

/// Declarations (in C) and bodies for the methods.
std::vector<TextEdit> implement(llvm::StringRef T, const Scanner &Sc, const ClassDecl &C,
                                const std::vector<Inherited> &Ms, bool Override) {
  // the declarations, by visibility: the one C ends with first
  std::string Last = C.Sections.empty() ? "public" : C.Sections.back().first;
  std::vector<std::string> Order{Last};
  for (const char *V : {"private", "protected", "public", "published"})
    if (Last != V)
      Order.push_back(V);
  size_t LS;
  std::string EndIndent, Indent, SecIndent;
  bool OwnLine = lineIndent(T, C.EndTok, LS, EndIndent);
  Indent = EndIndent + "  ";
  SecIndent = EndIndent;
  if (!C.Methods.empty()) {
    size_t L;
    std::string MI;
    if (lineIndent(T, C.Methods.back().H.Begin, L, MI))
      Indent = MI;
  }
  if (!C.Sections.empty()) {
    size_t L;
    std::string SI;
    if (lineIndent(T, C.Sections.back().second, L, SI))
      SecIndent = SI;
  }
  std::string Decls = OwnLine ? "" : "\n";
  for (const std::string &V : Order) {
    bool Any = false;
    for (const Inherited &I : Ms) {
      std::string Vis = Override && !I.M->Section.empty() ? I.M->Section : "public";
      if (Vis != V)
        continue;
      if (!Any && V != Last)
        Decls += SecIndent + V + "\n";
      Any = true;
      Decls += Indent + rewrite(I.Text, I.M->H.Begin, I.M->H.SigEnd, {}) + ";" +
               (Override ? " override;" : "") + "\n";
    }
    if (Any && V != Last)
      Last = V; // (a section opened: what follows is in it)
  }
  if (!OwnLine)
    Decls += EndIndent;
  std::vector<TextEdit> R{{OwnLine ? LS : C.EndTok, OwnLine ? LS : C.EndTok, Decls}};
  // the bodies: empty, or calling the inherited method
  std::vector<std::string> Bodies;
  for (const Inherited &I : Ms) {
    const Heading &H = I.M->H;
    std::string B = bodyHeading(I.Text, C, H) + "\nbegin\n";
    if (Override && !H.Abstract) {
      if (H.Kind == "function") {
        B += "  Result := inherited " + H.LastPart;
        if (!H.ParamNames.empty())
          B += "(" + llvm::join(H.ParamNames, ", ") + ")";
        B += ";\n";
      } else {
        B += "  inherited;\n";
      }
    }
    Bodies.push_back(B + "end;");
  }
  if (auto Ed = placeBodies(T, Sc, C, Bodies))
    R.push_back(*Ed);
  for (TextEdit &Ed : R)
    lineEnds(T, Ed.NewText);
  return R;
}

std::string capitalised(llvm::StringRef S) {
  std::string R = S.str();
  if (!R.empty())
    R[0] = static_cast<char>(std::toupper(static_cast<unsigned char>(R[0])));
  return R;
}

std::optional<Encapsulation> encapsulate(llvm::StringRef T, const Scanner &Sc, size_t Decl, std::string &Why) {
  const ClassDecl *C = nullptr;
  for (const ClassDecl &K : Sc.Classes)
    if (K.Begin <= Decl && Decl < K.EndTok && (!C || K.Begin > C->Begin))
      C = &K;
  if (!C || C->Kind != "class") {
    Why = "the field is not one of a class";
    return std::nullopt;
  }
  std::string Name, Type, Vis = "public";
  size_t End;
  if (!Sc.fieldAt(Decl, Name, Type, End, Why))
    return std::nullopt;
  for (auto &[V, At] : C->Sections)
    if (At < Decl)
      Vis = V;
  if (Vis == "private") // (a property no one outside can use)
    Vis = "public";
  Encapsulation X;
  if (Name.size() > 1 && (Name[0] == 'F' || Name[0] == 'f') && std::isupper(static_cast<unsigned char>(Name[1]))) {
    X.Field = Name;
    X.Property = Name.substr(1);
  } else {
    X.Field = "F" + capitalised(Name);
    X.Property = Name;
  }
  std::string Getter = "Get" + capitalised(X.Property), Setter = "Set" + capitalised(X.Property);
  for (const std::string &New : {X.Field, X.Property, Getter, Setter})
    if (New != Name && Sc.namedIn(C->Begin, C->End, llvm::StringRef(New).lower())) {
      Why = "the class already has a member named '" + New + "'";
      return std::nullopt;
    }
  // the field's line goes
  size_t LS;
  std::string FieldIndent;
  size_t LE = T.find('\n', End);
  if (!lineIndent(T, Decl, LS, FieldIndent) ||
      T.substr(End, (LE == llvm::StringRef::npos ? T.size() : LE) - End).find_first_not_of(" \t\r") !=
          llvm::StringRef::npos) {
    Why = "the field does not have its line to itself";
    return std::nullopt;
  }
  X.Edits.push_back({LS, LE == llvm::StringRef::npos ? T.size() : LE + 1, ""});
  // at the end of the class: the field (private), its getter and setter, the property
  size_t ELS;
  std::string EndIndent, SecIndent;
  bool OwnLine = lineIndent(T, C->EndTok, ELS, EndIndent);
  SecIndent = EndIndent;
  if (!C->Sections.empty()) {
    size_t L;
    std::string SI;
    if (lineIndent(T, C->Sections.back().second, L, SI))
      SecIndent = SI;
  }
  std::string Decls = OwnLine ? "" : "\n";
  Decls += SecIndent + "private\n" + FieldIndent + X.Field + ": " + Type + ";\n" + FieldIndent + "function " +
           Getter + ": " + Type + ";\n" + FieldIndent + "procedure " + Setter + "(const AValue: " + Type +
           ");\n" + SecIndent + Vis + "\n" + FieldIndent + "property " + X.Property + ": " + Type + " read " +
           Getter + " write " + Setter + ";\n";
  if (!OwnLine)
    Decls += EndIndent;
  X.Edits.push_back({OwnLine ? ELS : C->EndTok, OwnLine ? ELS : C->EndTok, Decls});
  std::vector<std::string> Bodies{
      "function " + C->Name + "." + Getter + ": " + Type + ";\nbegin\n  " + Getter + " := " + X.Field + ";\nend;",
      "procedure " + C->Name + "." + Setter + "(const AValue: " + Type + ");\nbegin\n  " + X.Field +
          " := AValue;\nend;"};
  if (auto Ed = placeBodies(T, Sc, *C, Bodies))
    X.Edits.push_back(*Ed);
  else {
    Why = "there is nowhere to put the getter's and setter's bodies";
    return std::nullopt;
  }
  for (TextEdit &Ed : X.Edits)
    lineEnds(T, Ed.NewText);
  X.Inside.push_back({C->Begin, C->End});
  for (const Body &B : Sc.Bodies)
    if (B.ClassLow == C->Low)
      X.Inside.push_back({B.H.Begin, B.End});
  return X;
}

/// [B, E) and the rest of its lines, if nothing else is on them (with the
/// line feed), else [B, E).
std::pair<size_t, size_t> ownLines(llvm::StringRef T, size_t B, size_t E) {
  size_t LS = T.rfind('\n', B); // (before B)
  LS = LS == llvm::StringRef::npos ? 0 : LS + 1;
  size_t LE = T.find('\n', E);
  size_t LEnd = LE == llvm::StringRef::npos ? T.size() : LE;
  if (T.substr(LS, B - LS).find_first_not_of(" \t") != llvm::StringRef::npos ||
      T.substr(E, LEnd - E).find_first_not_of(" \t\r") != llvm::StringRef::npos)
    return {B, E};
  return {LS, LE == llvm::StringRef::npos ? T.size() : LE + 1};
}

/// The lines of [B, E), with a blank line after them (if there is one) and
/// the comment lines right above them (`//`, or `{...}` on one line).
std::pair<size_t, size_t> withComments(llvm::StringRef T, size_t B, size_t E) {
  auto [LB, LE] = ownLines(T, B, E);
  if (LB != B || LE == E)
    return {B, E};
  // a blank line after
  size_t Next = T.find('\n', LE);
  if (Next != llvm::StringRef::npos && T.substr(LE, Next - LE).find_first_not_of(" \t\r") == llvm::StringRef::npos)
    LE = Next + 1;
  while (LB > 0) {
    size_t PS = T.rfind('\n', LB - 1); // (before the line feed that ends the line above)
    PS = PS == llvm::StringRef::npos ? 0 : PS + 1;
    llvm::StringRef L = T.substr(PS, LB - PS).trim();
    bool Comment = L.starts_with("//") || (L.starts_with("{") && !L.starts_with("{$") && L.ends_with("}") &&
                                           L.count('{') == 1 && L.count('}') == 1);
    if (!Comment)
      break;
    LB = PS;
  }
  return {LB, LE};
}

/// The places of a routine's headings (their names at Names) in T.
bool placesOf(const Scanner &Sc, const std::vector<size_t> &Names, std::vector<Scanner::Place> &Ps,
              std::string &Why) {
  for (size_t N : Names) {
    std::optional<Scanner::Place> P = Sc.placeAt(N);
    if (!P) {
      Why = "the routine is a method, a local routine, or not one this can move";
      return false;
    }
    Ps.push_back(*P);
  }
  return true;
}

} // namespace

std::optional<std::vector<TextEdit>> p3::lsp::changeVisibility(llvm::StringRef T, const std::vector<size_t> &Names,
                                                               const std::vector<size_t> &Uses, bool Public,
                                                               std::string &Why) {
  Scanner Sc(T);
  size_t Impl = Sc.implementationAt();
  if (Impl == llvm::StringRef::npos) {
    Why = "the routine is not in a unit";
    return std::nullopt;
  }
  std::vector<Scanner::Place> Ps;
  if (!placesOf(Sc, Names, Ps, Why))
    return std::nullopt;
  const Scanner::Place *Body = nullptr, *Intf = nullptr;
  std::vector<const Scanner::Place *> Forwards;
  for (const Scanner::Place &P : Ps)
    if (P.Body)
      Body = Body ? nullptr : &P;
    else if (P.InInterface)
      Intf = &P;
    else if (P.H.Forward)
      Forwards.push_back(&P);
  if (!Body) {
    Why = "the routine does not have one body in this unit";
    return std::nullopt;
  }
  std::vector<TextEdit> Edits;
  if (Public) {
    if (Intf) {
      Why = "the routine is already in the interface";
      return std::nullopt;
    }
    size_t LS, _;
    std::string Indent;
    lineIndent(T, Impl, LS, Indent);
    (void)_;
    std::string Head = (Forwards.empty() ? T.substr(Body->H.Begin, Body->H.End - Body->H.Begin)
                                         : T.substr(Forwards[0]->H.Begin, Forwards[0]->H.End - Forwards[0]->H.Begin))
                           .str();
    if (!Forwards.empty()) { // its directives, without forward
      size_t F = llvm::StringRef(Head).lower().rfind("forward");
      if (F != std::string::npos) {
        size_t E = Head.find(';', F);
        size_t B = F;
        while (B > 0 && (Head[B - 1] == ' ' || Head[B - 1] == '\t'))
          --B;
        Head.erase(B, (E == std::string::npos ? Head.size() : E + 1) - B);
      }
    }
    Edits.push_back({LS, LS, Head + "\n\n"});
    for (const Scanner::Place *F : Forwards) {
      auto [B, E] = ownLines(T, F->H.Begin, F->H.End);
      Edits.push_back({B, E, ""});
    }
  } else {
    if (!Intf) {
      Why = "the routine is not in the interface";
      return std::nullopt;
    }
    auto [B, E] = ownLines(T, Intf->H.Begin, Intf->H.End);
    Edits.push_back({B, E, ""});
    // used above its body: a forward declaration
    bool Above = false;
    for (size_t U : Uses)
      Above |= U > Impl && U < Body->H.Begin;
    if (Above && Forwards.empty()) {
      size_t At = Sc.implementationStart();
      Edits.push_back({At, At, "\n\n" + T.substr(Intf->H.Begin, Intf->H.End - Intf->H.Begin).str() + " forward;"});
    }
  }
  std::sort(Edits.begin(), Edits.end(), [](const TextEdit &A, const TextEdit &B) { return A.Begin < B.Begin; });
  for (TextEdit &Ed : Edits)
    lineEnds(T, Ed.NewText);
  return Edits;
}

std::optional<RoutineMove> p3::lsp::moveRoutine(llvm::StringRef Src, const std::vector<size_t> &Names,
                                                llvm::StringRef Dest, std::string &Why) {
  Scanner Sc(Src), Dc(Dest);
  std::vector<Scanner::Place> Ps;
  if (!placesOf(Sc, Names, Ps, Why))
    return std::nullopt;
  const Scanner::Place *Body = nullptr, *Intf = nullptr;
  for (const Scanner::Place &P : Ps)
    if (P.Body)
      Body = Body ? nullptr : &P;
    else if (P.InInterface)
      Intf = &P;
  if (!Body) {
    Why = "the routine does not have one body in this file";
    return std::nullopt;
  }
  size_t DImpl = Dc.implementationAt();
  if (DImpl == llvm::StringRef::npos || Dc.Anchor == llvm::StringRef::npos) {
    Why = "the other unit has no implementation section to put it in";
    return std::nullopt;
  }
  RoutineMove M;
  // out of the source: the body (with its comments), the other headings
  auto [BB, BE] = withComments(Src, Body->H.Begin, Body->BodyEnd);
  M.SrcEdits.push_back({BB, BE, ""});
  for (const Scanner::Place &P : Ps)
    if (&P != Body) {
      auto [B, E] = ownLines(Src, P.H.Begin, P.H.End);
      M.SrcEdits.push_back({B, E, ""});
    }
  std::sort(M.SrcEdits.begin(), M.SrcEdits.end(),
            [](const TextEdit &A, const TextEdit &B) { return A.Begin < B.Begin; });
  for (size_t K = 1; K < M.SrcEdits.size(); ++K)
    if (M.SrcEdits[K].Begin < M.SrcEdits[K - 1].End) {
      Why = "the routine's headings overlap";
      return std::nullopt;
    }
  // into the other unit: its heading in the interface, the body before the
  // end of the implementation
  std::string Head = Intf ? Src.substr(Intf->H.Begin, Intf->H.End - Intf->H.Begin).str()
                          : Src.substr(Body->H.Begin, Body->H.End - Body->H.Begin).str();
  size_t LS;
  std::string Indent;
  lineIndent(Dest, DImpl, LS, Indent);
  M.DestEdits.push_back({LS, LS, Head + "\n\n"});
  std::string Text = Src.substr(BB, Body->BodyEnd - BB).str();
  size_t AS;
  bool OwnLine = lineIndent(Dest, Dc.Anchor, AS, Indent);
  if (OwnLine)
    M.DestEdits.push_back({AS, AS, Text + "\n\n"});
  else
    M.DestEdits.push_back({Dc.Anchor, Dc.Anchor, "\n" + Text + "\n\n"});
  for (TextEdit &Ed : M.DestEdits)
    lineEnds(Dest, Ed.NewText);
  return M;
}

bool p3::lsp::inClassDecl(llvm::StringRef Text, size_t Offset) {
  for (const ClassDecl &K : Scanner(Text).Classes)
    if (K.Begin <= Offset && Offset <= K.End && (K.Kind == "class" || K.Kind == "object"))
      return true;
  return false;
}

std::vector<Implementation> p3::lsp::implementAt(llvm::StringRef Text, size_t Offset,
                                                 const std::vector<std::string> &Others) {
  std::vector<Implementation> R;
  Lookup L(Text, Others);
  const Scanner &Sc = L.main();
  const ClassDecl *C = nullptr;
  for (const ClassDecl &K : Sc.Classes)
    if (K.Begin <= Offset && Offset <= K.End && (K.Kind == "class" || K.Kind == "object"))
      C = &K;
  if (!C)
    return R;
  auto Chain = ancestors(L, *C);
  auto implemented = [&](const Heading &H) {
    if (declares(*C, H))
      return true;
    for (auto [A, T] : Chain)
      if (declares(*A, H))
        return true;
    return false;
  };
  // the interfaces it names
  std::set<const ClassDecl *> Done;
  for (const std::string &H : C->Heritage) {
    llvm::StringRef T;
    const ClassDecl *I = L.find(H, T);
    if (!I || !I->isInterface() || Done.count(I))
      continue;
    Done.insert(I);
    std::set<const ClassDecl *> Seen;
    std::set<std::string> Keys;
    std::vector<Inherited> All, Missing;
    interfaceMethods(L, *I, T, Seen, Keys, All);
    for (const Inherited &M : All)
      if (!implemented(M.M->H))
        Missing.push_back(M);
    if (!Missing.empty())
      R.push_back({"Implement interface '" + I->Name + "'", implement(Text, Sc, *C, Missing, false)});
  }
  // the virtual methods it inherits (the nearest declaration of each)
  std::set<std::string> Seen;
  std::vector<Inherited> Virtuals, Abstracts;
  for (auto [A, T] : Chain)
    for (const Method &M : A->Methods) {
      if (!Seen.insert(methodKey(M.H)).second || !(M.H.Virtual || M.H.Override || M.H.Abstract) ||
          declares(*C, M.H))
        continue;
      Virtuals.push_back({T, A, &M});
      if (M.H.Abstract)
        Abstracts.push_back({T, A, &M});
    }
  if (Abstracts.size() > 1)
    R.push_back({"Implement abstract methods", implement(Text, Sc, *C, Abstracts, true)});
  for (size_t K = 0; K < Virtuals.size() && K < 20; ++K)
    R.push_back({"Override '" + Virtuals[K].Owner->Name + "." + Virtuals[K].M->H.LastPart + "'",
                 implement(Text, Sc, *C, {Virtuals[K]}, true)});
  return R;
}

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

std::optional<Signature> p3::lsp::signatureAt(llvm::StringRef Text, size_t Offset) {
  return Scanner(Text).signatureAt(Offset);
}

std::string p3::lsp::renderParams(const std::vector<Param> &Params, bool Defaults) {
  if (Params.empty())
    return "";
  std::string R = "(";
  for (size_t K = 0; K < Params.size(); ++K) {
    const Param &P = Params[K];
    bool Def = Defaults && !P.Default.empty();
    // with the one before: the same mode and type, neither with a default
    bool Join = K > 0 && Params[K - 1].Mode == P.Mode && Params[K - 1].Type == P.Type &&
                !P.Type.empty() && !Def && !(Defaults && !Params[K - 1].Default.empty());
    if (K > 0)
      R += Join ? ", " : "; ";
    if (!Join && !P.Mode.empty())
      R += P.Mode + " ";
    R += P.Name;
    bool Last = K + 1 == Params.size() || Params[K + 1].Mode != P.Mode ||
                Params[K + 1].Type != P.Type || P.Type.empty() || Def ||
                (Defaults && !Params[K + 1].Default.empty());
    if (Last && !P.Type.empty())
      R += ": " + P.Type;
    if (Def)
      R += " = " + P.Default;
  }
  return R + ")";
}

bool p3::lsp::sameParams(const std::vector<Param> &A, const std::vector<Param> &B) {
  auto norm = [](llvm::StringRef S) {
    std::string R;
    for (char C : S.lower())
      if (C != ' ' && C != '\t' && C != '\r' && C != '\n')
        R += C;
    return R;
  };
  if (A.size() != B.size())
    return false;
  for (size_t K = 0; K < A.size(); ++K)
    if (norm(A[K].Name) != norm(B[K].Name) || A[K].Mode != B[K].Mode || norm(A[K].Type) != norm(B[K].Type))
      return false;
  return true;
}

std::vector<CallArgs> p3::lsp::callArguments(llvm::StringRef Text, const std::vector<size_t> &NameEnds) {
  return Scanner(Text, false).calls(NameEnds);
}

std::optional<std::string> p3::lsp::newArguments(const CallArgs &C, const std::vector<Param> &Old,
                                                 const std::vector<Param> &New,
                                                 const std::vector<int> &From) {
  if (!C.Call)
    return std::nullopt;
  std::vector<std::string> A;
  std::vector<bool> Missing; // (a default value: left out at the end)
  for (size_t K = 0; K < New.size(); ++K) {
    int F = From[K];
    if (F >= 0 && static_cast<size_t>(F) < C.Args.size()) {
      A.push_back(C.Args[F]);
      Missing.push_back(false);
    } else if (F >= 0) {
      A.push_back(Old[F].Default);
      Missing.push_back(true);
    } else if (!New[K].Default.empty()) {
      A.push_back(New[K].Default);
      Missing.push_back(true);
    } else {
      A.push_back(New[K].Name);
      Missing.push_back(false);
    }
  }
  while (!A.empty() && Missing.back()) {
    A.pop_back();
    Missing.pop_back();
  }
  std::string R = A.empty() ? "" : "(" + llvm::join(A, ", ") + ")";
  if (!C.Parens && A.empty())
    return std::nullopt;
  if (C.Parens && A == C.Args && !A.empty())
    return std::nullopt;
  return R;
}

std::optional<Extraction> p3::lsp::extractProcedure(llvm::StringRef Text, size_t Begin, size_t End,
                                                    std::string &Why) {
  std::optional<Extraction> X = Scanner(Text).extract(Begin, End, Why);
  if (X)
    for (TextEdit &Ed : X->Edits)
      lineEnds(Text, Ed.NewText);
  return X;
}

std::optional<Extraction> p3::lsp::extractVariable(llvm::StringRef Text, size_t Begin, size_t End,
                                                   std::string &Why) {
  std::optional<Extraction> X = Scanner(Text, false).extractVar(Begin, End, Why);
  if (X)
    for (TextEdit &Ed : X->Edits)
      lineEnds(Text, Ed.NewText);
  return X;
}

std::optional<Extraction> p3::lsp::inlineVariable(llvm::StringRef Text, size_t Decl,
                                                  const std::vector<size_t> &Refs, std::string &Why) {
  return Scanner(Text, false).inlineVar(Decl, Refs, Why);
}

std::optional<Extraction> p3::lsp::removeWith(llvm::StringRef Text, size_t Offset,
                                              const std::vector<std::pair<size_t, size_t>> &Uses,
                                              const std::set<size_t> &Calls, std::string &Why) {
  return Scanner(Text, false).removeWith(Offset, Uses, Calls, Why);
}

std::optional<Encapsulation> p3::lsp::encapsulateField(llvm::StringRef Text, size_t Decl, std::string &Why) {
  Scanner Sc(Text);
  return encapsulate(Text, Sc, Decl, Why);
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

bool p3::lsp::hasInitialization(llvm::StringRef UnitText) {
  Scanner Sc(UnitText);
  return Sc.Anchor != llvm::StringRef::npos &&
         !UnitText.substr(Sc.Anchor, 3).equals_insensitive("end");
}

std::vector<std::pair<size_t, size_t>> p3::lsp::usesRanges(llvm::StringRef Text) {
  Scanner Sc(Text, false);
  std::vector<std::pair<size_t, size_t>> R;
  for (const auto &C : Sc.clauses())
    R.push_back({Sc.tokBegin(C.Uses), Sc.tokEnd(C.Semi)});
  return R;
}

size_t p3::lsp::implementationAt(llvm::StringRef Text) {
  return Scanner(Text, false).implementationAt();
}

std::map<std::string, unsigned> p3::lsp::wordsUsed(llvm::StringRef Text) {
  return Scanner(Text, false, true).wordsUsed();
}

std::vector<TextEdit> p3::lsp::organiseUses(llvm::StringRef Text,
                                            const std::map<std::string, UnitUse> &Units) {
  Scanner Sc(Text, false);
  std::vector<Scanner::Clause> Cs = Sc.clauses();
  std::map<std::string, unsigned> Words = wordsUsed(Text);
  size_t Impl = Sc.implementationAt();
  bool IsUnit = Impl != llvm::StringRef::npos;
  // the clauses: a program's, or a unit's interface's and implementation's
  int Intf = -1, Imp = -1;
  for (size_t K = 0; K < Cs.size(); ++K) {
    if (IsUnit && Sc.tokBegin(Cs[K].Uses) > Impl)
      Imp = Imp < 0 ? static_cast<int>(K) : Imp;
    else
      Intf = Intf < 0 ? static_cast<int>(K) : Intf;
  }
  struct Item {
    std::string Name, Text;
  };
  auto items = [&](const Scanner::Clause &C) {
    std::vector<Item> R;
    for (size_t K = 0; K < C.Items.size(); ++K)
      R.push_back({C.Names[K], Text.substr(Sc.tokBegin(C.Items[K].first),
                                           Sc.tokEnd(C.Items[K].second) - Sc.tokBegin(C.Items[K].first))
                                   .str()});
    return R;
  };
  // what stays of each clause, and what moves to the implementation
  std::vector<std::vector<Item>> Kept(Cs.size());
  std::vector<Item> Moved;
  bool ImpPlain = Imp < 0 || Cs[Imp].Plain;
  for (size_t K = 0; K < Cs.size(); ++K) {
    if (!Cs[K].Plain) {
      Kept[K] = items(Cs[K]);
      continue;
    }
    for (Item &It : items(Cs[K])) {
      auto U = Units.find(It.Name);
      if (U == Units.end())
        Kept[K].push_back(std::move(It));
      else if (U->second.Where == 0 && !U->second.Initialization)
        ; // not used
      else if (IsUnit && static_cast<int>(K) == Intf && U->second.Where == 2 && ImpPlain)
        Moved.push_back(std::move(It));
      else
        Kept[K].push_back(std::move(It));
    }
  }
  if (Imp >= 0)
    for (Item &It : Moved)
      Kept[Imp].push_back(std::move(It));
  // sorted, where the order says nothing
  auto sortable = [&](const std::vector<Item> &L) {
    for (const Item &It : L)
      if (!Units.count(It.Name))
        return false;
    for (const auto &[W, Where] : Words) {
      unsigned In = 0;
      for (const Item &It : L)
        In += Units.at(It.Name).Names.count(W);
      if (In > 1)
        return false;
    }
    return true;
  };
  auto byName = [](const Item &A, const Item &B) {
    return llvm::StringRef(A.Name).compare_insensitive(B.Name) < 0;
  };
  std::vector<TextEdit> Edits;
  for (size_t K = 0; K < Cs.size(); ++K) {
    const Scanner::Clause &C = Cs[K];
    if (!C.Plain)
      continue;
    std::vector<Item> &L = Kept[K];
    if (sortable(L))
      std::stable_sort(L.begin(), L.end(), byName);
    std::vector<std::string> Old = C.Names, New;
    for (const Item &It : L)
      New.push_back(It.Name);
    if (Old == New)
      continue;
    size_t B = Sc.tokBegin(C.Uses), E = Sc.tokEnd(C.Semi);
    if (L.empty()) { // the clause goes, with the blank lines after it
      while (E < Text.size() && (Text[E] == ' ' || Text[E] == '\t' || Text[E] == '\r' || Text[E] == '\n'))
        ++E;
      Edits.push_back({B, E, ""});
      continue;
    }
    // as it was written: what is between `uses` and the first unit, and
    // between units (a line of their own, or a line)
    size_t First = Sc.tokBegin(C.Items.front().first);
    std::string Lead = Text.substr(Sc.tokEnd(C.Uses), First - Sc.tokEnd(C.Uses)).str();
    std::string Sep = ", ";
    if (C.Items.size() > 1) {
      llvm::StringRef Between =
          Text.substr(Sc.tokEnd(C.Items[0].second), Sc.tokBegin(C.Items[1].first) - Sc.tokEnd(C.Items[0].second));
      if (Between.contains('\n'))
        Sep = Between.str();
    } else if (Lead.find('\n') != std::string::npos) {
      Sep = ",\n" + Lead.substr(Lead.rfind('\n') + 1);
    }
    std::string NewText = Lead;
    for (size_t I = 0; I < L.size(); ++I)
      NewText += (I ? Sep : "") + L[I].Text;
    Edits.push_back({Sc.tokEnd(C.Uses), Sc.tokBegin(C.Semi), NewText});
  }
  if (Imp < 0 && !Moved.empty()) { // a clause for the implementation
    std::sort(Moved.begin(), Moved.end(), byName);
    std::string NewText = "\n\nuses ";
    for (size_t I = 0; I < Moved.size(); ++I)
      NewText += (I ? ", " : "") + Moved[I].Text;
    size_t At = Impl + std::string("implementation").size();
    Edits.push_back({At, At, NewText + ";"});
  }
  std::sort(Edits.begin(), Edits.end(),
            [](const TextEdit &A, const TextEdit &B) { return A.Begin < B.Begin; });
  for (TextEdit &Ed : Edits)
    lineEnds(Text, Ed.NewText);
  return Edits;
}
