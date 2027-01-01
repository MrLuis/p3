// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Format.cpp - p3 fmt, the source formatter ----------------------------===//
//
// See Format.h. Three steps: scan the text into tokens (words, numbers,
// strings, symbols, comments) with the white space before each; lay them
// out, keeping the line breaks, with a stack of the open constructs (begin,
// try, case, repeat, record, class, var/const/type sections) giving each
// line's indentation; check that the output has the tokens of the input.
//
//===----------------------------------------------------------------------===//

#include "p3/Driver/Format.h"
#include "p3/Basic/ByteOrderMark.h"

#include "llvm/ADT/SmallString.h"
#include "llvm/ADT/StringRef.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/Path.h"
#include "llvm/Support/raw_ostream.h"

#include <algorithm>
#include <cctype>
#include <cstring>
#include <string>
#include <vector>

using namespace p3;

namespace {

enum class TK { Word, Number, String, Sym, Block, Line };

struct Tok {
  TK K;
  llvm::StringRef Text;
  llvm::StringRef Gap; ///< the white space before it (with its line breaks)
  unsigned Newlines;   ///< line breaks in Gap
};

bool isComment(const Tok &T) { return T.K == TK::Block || T.K == TK::Line; }

bool wordChar(char C) {
  return std::isalnum(static_cast<unsigned char>(C)) || C == '_' ||
         (static_cast<unsigned char>(C) >= 0x80);
}

llvm::StringRef rtrim(llvm::StringRef S) {
  while (!S.empty() && (S.back() == ' ' || S.back() == '\t' || S.back() == '\r'))
    S = S.drop_back();
  return S;
}

//===----------------------------------------------------------------------===//
// The scanner
//===----------------------------------------------------------------------===//

/// The end of a template string (`...` with ${...} interpolations) whose
/// opening backtick is at S[I-1]: the index after its closing one.
size_t templateEnd(llvm::StringRef S, size_t I, bool Raw);

/// The index after the '}' closing an interpolation whose text starts at I.
size_t interpolationEnd(llvm::StringRef S, size_t I) {
  unsigned Depth = 1;
  while (I < S.size()) {
    char C = S[I];
    if (C == '{') {
      ++Depth;
      ++I;
    } else if (C == '}') {
      ++I;
      if (--Depth == 0)
        return I;
    } else if (C == '\'') {
      ++I;
      while (I < S.size() && S[I] != '\n') {
        if (S[I++] == '\'') {
          if (I < S.size() && S[I] == '\'')
            ++I;
          else
            break;
        }
      }
    } else if (C == '`') {
      I = templateEnd(S, I + 1, false);
    } else {
      ++I;
    }
  }
  return I;
}

size_t templateEnd(llvm::StringRef S, size_t I, bool Raw) {
  while (I < S.size()) {
    char C = S[I];
    if (C == '`') {
      if (I + 1 < S.size() && S[I + 1] == '`') {
        I += 2;
        continue;
      }
      return I + 1;
    }
    if (!Raw && C == '$' && I + 1 < S.size() && S[I + 1] == '{') {
      I = interpolationEnd(S, I + 2);
      continue;
    }
    ++I;
  }
  return I;
}

/// Is the < at I the one of a generic's type parameters: `generic TList<`,
/// `function TFoo.Map<`? With Args, or of `specialize TList<`.
bool typeListOpens(const std::vector<Tok> &T, size_t I, bool Args) {
  size_t J = I; // the first word of the name
  do {
    if (J == 0 || T[J - 1].K != TK::Word)
      return false;
    --J;
  } while (J > 0 && T[J - 1].Text == "." && J-- > 0);
  if (J == 0 || T[J - 1].K != TK::Word)
    return false;
  llvm::StringRef W = T[J - 1].Text;
  return W.equals_insensitive("generic") || W.equals_insensitive("function") ||
         W.equals_insensitive("procedure") ||
         (Args && W.equals_insensitive("specialize"));
}

/// Does the > of a `>=` after the tokens T end type parameters or arguments
/// (generic TList<T>=class)? It is then two symbols.
bool typeListEnds(const std::vector<Tok> &T) {
  int Depth = 1;
  for (size_t I = T.size(); I-- > 0;) {
    const Tok &X = T[I];
    if (X.K == TK::Word || isComment(X))
      continue;
    if (X.K != TK::Sym)
      return false;
    if (X.Text == ">")
      ++Depth;
    else if (X.Text == ">>")
      Depth += 2;
    else if (X.Text == "<") {
      if (--Depth == 0)
        return typeListOpens(T, I, true);
    } else if (X.Text != "," && X.Text != ";" && X.Text != ":" && X.Text != ".")
      return false;
  }
  return false;
}

void scan(llvm::StringRef S, std::vector<Tok> &Out) {
  size_t I = 0, N = S.size();
  while (true) {
    size_t G = I;
    unsigned NL = 0;
    while (I < N && (S[I] == ' ' || S[I] == '\t' || S[I] == '\n' ||
                     S[I] == '\r' || S[I] == '\f' || S[I] == '\v')) {
      if (S[I] == '\n')
        ++NL;
      ++I;
    }
    if (I >= N)
      return;
    llvm::StringRef Gap = S.slice(G, I);
    size_t B = I;
    TK K = TK::Sym;
    char C = S[I];
    char C1 = I + 1 < N ? S[I + 1] : '\0';
    if (C == '{') {
      size_t E = S.find('}', I);
      I = E == llvm::StringRef::npos ? N : E + 1;
      K = TK::Block;
    } else if (C == '(' && C1 == '*') {
      size_t E = S.find("*)", I + 2);
      I = E == llvm::StringRef::npos ? N : E + 2;
      K = TK::Block;
    } else if (C == '/' && C1 == '/') {
      while (I < N && S[I] != '\n')
        ++I;
      K = TK::Line;
    } else if (C == '\'') {
      ++I;
      while (I < N && S[I] != '\n') {
        if (S[I++] == '\'') {
          if (I < N && S[I] == '\'')
            ++I;
          else
            break;
        }
      }
      K = TK::String;
    } else if (C == '`') {
      I = templateEnd(S, I + 1, false);
      K = TK::String;
    } else if ((C == 'r' || C == 'R') && C1 == '`') {
      I = templateEnd(S, I + 2, true);
      K = TK::String;
    } else if (C == '#') {
      ++I;
      if (I < N && S[I] == '$')
        ++I;
      while (I < N && std::isalnum(static_cast<unsigned char>(S[I])))
        ++I;
      K = TK::String;
    } else if (std::isdigit(static_cast<unsigned char>(C))) {
      while (I < N && (std::isdigit(static_cast<unsigned char>(S[I])) || S[I] == '_'))
        ++I;
      if (I + 1 < N && S[I] == '.' &&
          std::isdigit(static_cast<unsigned char>(S[I + 1]))) {
        ++I;
        while (I < N && (std::isdigit(static_cast<unsigned char>(S[I])) || S[I] == '_'))
          ++I;
      }
      if (I < N && (S[I] == 'e' || S[I] == 'E')) {
        size_t J = I + 1;
        if (J < N && (S[J] == '+' || S[J] == '-'))
          ++J;
        if (J < N && std::isdigit(static_cast<unsigned char>(S[J]))) {
          while (J < N && std::isdigit(static_cast<unsigned char>(S[J])))
            ++J;
          I = J;
        }
      }
      K = TK::Number;
    } else if ((C == '$' && std::isxdigit(static_cast<unsigned char>(C1))) ||
               (C == '%' && (C1 == '0' || C1 == '1')) ||
               (C == '&' && C1 >= '0' && C1 <= '7')) {
      ++I;
      while (I < N && (std::isalnum(static_cast<unsigned char>(S[I])) || S[I] == '_'))
        ++I;
      K = TK::Number;
    } else if (wordChar(C) || (C == '&' && wordChar(C1))) {
      ++I;
      while (I < N && wordChar(S[I]))
        ++I;
      K = TK::Word;
    } else {
      static const char *const Two[] = {":=", "<>", "<=", ">=", "..", "+=", "-=",
                                        "*=", "/=", "**", "><", "<<", ">>", "@@", "=>"};
      I += 1;
      for (const char *T : Two)
        if (C == T[0] && C1 == T[1]) {
          I = B + 2;
          break;
        }
      if (I == B + 2 && C == '>' && C1 == '=' && typeListEnds(Out))
        I = B + 1;
    }
    llvm::StringRef Text = S.slice(B, I);
    if (K == TK::Line)
      Text = rtrim(Text);
    Out.push_back({K, Text, Gap, NL});
  }
}

//===----------------------------------------------------------------------===//
// Words
//===----------------------------------------------------------------------===//

bool oneOf(const std::string &W, std::initializer_list<const char *> L) {
  for (const char *S : L)
    if (W == S)
      return true;
  return false;
}

bool keyword(const std::string &W) {
  return oneOf(W, {"and", "array", "begin", "case", "const", "div", "do", "downto",
                   "else", "end", "file", "for", "function", "goto", "if", "in",
                   "label", "mod", "not", "of", "or", "packed", "procedure",
                   "program", "record", "repeat", "set", "then", "to", "type",
                   "until", "var", "while", "with", "unit", "interface",
                   "implementation", "uses", "initialization", "finalization",
                   "shl", "shr", "xor", "inline", "asm", "object",
                   "constructor", "destructor", "class", "inherited", "is", "as",
                   "property", "try", "except", "finally", "raise", "operator"});
}

/// Keywords that take a space before '(' or '['.
bool spaceBeforeOpen(const std::string &W) {
  return oneOf(W, {"if", "while", "until", "case", "and", "or", "not", "xor", "in",
                   "then", "do", "else", "of", "to", "downto", "is", "as", "div",
                   "mod", "shl", "shr", "with", "for", "raise"});
}

std::string lower(llvm::StringRef S) { return S.lower(); }

//===----------------------------------------------------------------------===//
// The layout
//===----------------------------------------------------------------------===//

/// Flat: an unsafe/checked/unchecked/scope block (its statements are not
/// indented, as in p3's own sources). Routine: a procedure or function whose body is not over (the routines
/// declared in it are indented under it).
enum class Ctx { Block, Try, Case, Repeat, Record, Class, Decl, Asm, Routine, Variant, Flat };

struct Entry {
  Ctx K;
  unsigned SavedCont;
};

class Layout {
  const std::vector<Tok> &T;
  unsigned Ind;
  std::string Out;
  std::vector<std::string> W;     ///< lower-case words ("" for the rest)
  std::vector<char> Binary;       ///< + and - that are binary
  std::vector<char> Postfix;      ///< ^ that follows an operand
  std::vector<char> Generic;      ///< the < and > (or >>) of type arguments; 2: of a list with constraints
  std::vector<Entry> Stack;
  unsigned Cont = 0;              ///< single-statement bodies open (if/else/do)
  int Paren = 0;
  /// The open if statements: the depth of Stack and Cont where each began
  /// (an else goes back to the Cont of its if).
  std::vector<std::pair<size_t, unsigned>> Ifs;
  /// How deep Stack and Ifs get (the self-hosted p3's have a fixed size); a
  /// compiler refuses far less.
  static constexpr size_t MaxDepth = 8192;
  bool TooDeep = false;
  bool InHeader = false;          ///< in the directives after a routine's header
  bool InInterface = false;       ///< in the interface part of a unit
  bool ElseCase = false;          ///< the last else is a case's
  int PrevSig = -1;               ///< the last token that is not a comment
  int LineOld = 0, LineNew = 0;   ///< the indentation of the current line, as written and as made
  int StmtOld = 0, StmtNew = 0;   ///< the same for the last line that is not a continuation
  int AnchorOld = 0, AnchorNew = 0; ///< the same for the line that opened the outermost open (

  bool sym(size_t I, const char *S) const {
    return I < T.size() && T[I].K == TK::Sym && T[I].Text == S;
  }
  bool word(size_t I, const char *S) const { return I < T.size() && W[I] == S; }
  bool prevSym(const char *S) const { return PrevSig >= 0 && sym(PrevSig, S); }
  bool prevWord(const char *S) const { return PrevSig >= 0 && word(PrevSig, S); }
  /// Where a declaration section or routine may start.
  bool atDeclStart() const {
    return PrevSig < 0 || prevSym(";") || prevWord("interface") ||
           prevWord("implementation");
  }
  bool blockish() const {
    if (Stack.empty())
      return false;
    Ctx K = Stack.back().K;
    return K != Ctx::Decl && K != Ctx::Routine;
  }
  bool routineWord(size_t I) const {
    return I < T.size() && oneOf(W[I], {"procedure", "function", "constructor",
                                         "destructor", "operator"});
  }
  /// Does the word at I start a routine (with a body, perhaps)?
  bool routineStart(size_t I) const {
    if (!atDeclStart() || InInterface || Paren != 0)
      return false;
    if (!(Stack.empty() || topIs(Ctx::Routine)))
      return false;
    return routineWord(I) ||
           ((word(I, "class") || word(I, "generic")) && routineWord(nextCode(I)));
  }
  Ctx top() const { return Stack.back().K; }
  bool topIs(Ctx K) const { return !Stack.empty() && Stack.back().K == K; }

  void push(Ctx K) {
    if (Stack.size() >= MaxDepth) {
      TooDeep = true;
      return;
    }
    Stack.push_back({K, Cont});
    Cont = 0;
  }
  void pop() {
    Cont = Stack.back().SavedCont;
    Stack.pop_back();
    while (!Ifs.empty() && Ifs.back().first > Stack.size())
      Ifs.pop_back();
  }

  /// The next token that is not a comment after I.
  size_t nextCode(size_t I) const {
    for (++I; I < T.size(); ++I)
      if (!isComment(T[I]))
        return I;
    return T.size();
  }

  bool operandEnds(size_t I) const { // does token I end an operand?
    const Tok &X = T[I];
    switch (X.K) {
    case TK::Number: case TK::String: return true;
    case TK::Word: return !keyword(W[I]) || W[I] == "inherited";
    case TK::Sym: return X.Text == ")" || X.Text == "]" || (X.Text == "^" && Postfix[I]);
    default: return false;
    }
  }

  void prepare() {
    W.assign(T.size(), "");
    Binary.assign(T.size(), 0);
    Postfix.assign(T.size(), 0);
    Generic.assign(T.size(), 0);
    int P = -1;
    for (size_t I = 0; I < T.size(); ++I) {
      if (T[I].K == TK::Word)
        W[I] = lower(T[I].Text);
      if (isComment(T[I]))
        continue;
      bool Prev = P >= 0 && operandEnds(P);
      if (T[I].K == TK::Sym) {
        if (T[I].Text == "+" || T[I].Text == "-")
          Binary[I] = Prev;
        else if (T[I].Text == "^")
          Postfix[I] = Prev;
      }
      P = static_cast<int>(I);
    }
    // TList<Integer>: a < right after a name, closed by a > with only
    // names, dots and commas between (anything else: a comparison). In the
    // type parameters of a generic also constraints (T: class; U: record).
    for (size_t I = 1; I < T.size(); ++I) {
      if (!sym(I, "<") || T[I - 1].K != TK::Word || keyword(W[I - 1]))
        continue;
      bool Params = typeListOpens(T, I, false), Constraints = false;
      if (!Params && T[I].Gap.size())
        continue;
      int Depth = 0;
      for (size_t J = I; J < T.size(); ++J) {
        const Tok &X = T[J];
        if (X.K == TK::Sym && X.Text == "<") {
          ++Depth;
        } else if (X.K == TK::Sym && (X.Text == ">" || X.Text == ">>")) {
          Depth -= X.Text == ">" ? 1 : 2;
          if (Depth <= 0) {
            if (Depth == 0) {
              Generic[I] = Generic[J] = 1;
              for (size_t K = I; K < J; ++K)
                if (sym(K, "<") || sym(K, ">") || sym(K, ">>"))
                  Generic[K] = 1;
              if (Constraints)
                Generic[I] = Generic[J] = 2;
            }
            break;
          }
        } else if (Params && (isComment(X) || sym(J, ":") || sym(J, ";") ||
                              oneOf(W[J], {"class", "record", "constructor"}))) {
          Constraints = true;
        } else if (X.K == TK::Word ? keyword(W[J])
                                   : !(X.K == TK::Sym && (X.Text == "," || X.Text == "." || X.Text == "(" ||
                                         X.Text == ")"))) {
          break;
        }
      }
    }
  }

  static bool isOp(llvm::StringRef S) {
    return S == ":=" || S == "+=" || S == "-=" || S == "*=" || S == "/=" ||
           S == "=" || S == "<>" || S == "<=" || S == ">=" || S == "*" ||
           S == "/" || S == "**" || S == "><" || S == "<" || S == ">" ||
           S == "<<" || S == ">>" || S == "=>";
  }

  /// The spaces between token I-1 and I when they are on the same line.
  unsigned gap(size_t I) const {
    const Tok &A = T[I - 1], &B = T[I];
    unsigned Orig = static_cast<unsigned>(B.Gap.size());
    unsigned Keep = Orig ? 1 : 0;
    if (isComment(B)) {
      if (isComment(A) || (B.Text.size() > 2 && B.Text[1] == '$'))
        return Keep; // ({$IFDEF}...{$ENDIF} stay where they are)
      return std::max(1u, Orig);
    }
    if (isComment(A))
      return Keep;
    auto a = [&](const char *S) { return A.K == TK::Sym && A.Text == S; };
    auto b = [&](const char *S) { return B.K == TK::Sym && B.Text == S; };
    if ((a("<") && Generic[I - 1]) || (b("<") && Generic[I]) ||
        ((b(">") || b(">>")) && Generic[I]))
      return 0;
    if ((a(">") || a(">>")) && Generic[I - 1])
      return b("=") ? 1 : Keep;
    if (b(")") || b("]") || a("(") || a("[") || b(",") || b(";"))
      return 0;
    if (a(",") || a(";"))
      return 1;
    if (a(".") || b(".") || a("..") || b("..") || a("@"))
      return 0;
    if (b("^") && Postfix[I])
      return 0;
    if (a("^"))
      return Postfix[I - 1] ? Keep : 0;
    if (A.K == TK::Word && W[I - 1] == "operator" && B.K == TK::Sym)
      return Keep; // class operator :=(...)
    if (b("(") && A.K == TK::Sym && I >= 2 && T[I - 2].K == TK::Word &&
        W[I - 2] == "operator")
      return Keep;
    if ((A.K == TK::Sym && isOp(A.Text)) || (B.K == TK::Sym && isOp(B.Text)))
      return 1;
    if (A.K == TK::Sym && (A.Text == "+" || A.Text == "-"))
      return Binary[I - 1] ? 1 : 0;
    if (B.K == TK::Sym && (B.Text == "+" || B.Text == "-"))
      return Binary[I] ? 1 : Keep;
    // x:5:2 (a format) keeps its spacing; any other colon is "a: b"
    auto number = [&](size_t J) { return J < T.size() && T[J].K == TK::Number; };
    if (b(":"))
      return Paren > 0 && (number(I - 1) || number(I + 1)) ? Keep : 0;
    if (a(":"))
      return Paren > 0 && (number(I) || (I >= 2 && number(I - 2))) ? Keep : 1;
    if (b("(") || b("[")) {
      if (A.K == TK::Word) {
        if (spaceBeforeOpen(W[I - 1]))
          return 1;
        // (`requires (x > 0);` after a heading is not a call)
        return keyword(W[I - 1]) || W[I - 1] == "requires" ||
                       W[I - 1] == "ensures" || W[I - 1] == "modifies" ||
                       W[I - 1] == "invariant" ||
                       W[I - 1] == "decreases" ||
                       W[I - 1] == "implies"
                   ? Keep
                   : 0;
      }
      if (a(")") || a("]") || (a("^") && Postfix[I - 1]))
        return 0;
    }
    return Keep;
  }

  void newline(const Tok &X, size_t I) {
    if (I == 0)
      return;
    Out += '\n';
    if (X.Newlines >= 2)
      Out += '\n';
  }

  /// Text of a block comment moved from column Old to column New (the
  /// lines after the first shift with it), trailing white space dropped.
  static void emitComment(std::string &Out, llvm::StringRef Text, int Delta) {
    bool First = true;
    while (true) {
      size_t NL = Text.find('\n');
      llvm::StringRef Line = rtrim(NL == llvm::StringRef::npos ? Text : Text.take_front(NL));
      if (First) {
        Out += Line;
      } else if (!Line.empty()) {
        if (Delta > 0) {
          Out.append(static_cast<size_t>(Delta), ' ');
        } else {
          size_t Cut = 0;
          while (Cut < static_cast<size_t>(-Delta) && Cut < Line.size() &&
                 (Line[Cut] == ' ' || Line[Cut] == '\t'))
            ++Cut;
          Line = Line.drop_front(Cut);
        }
        Out += Line;
      }
      First = false;
      if (NL == llvm::StringRef::npos)
        return;
      Out += '\n';
      Text = Text.drop_front(NL + 1);
    }
  }

  /// A gap copied as written, without trailing white space on its lines.
  void rawGap(llvm::StringRef G) {
    size_t NL = G.rfind('\n');
    if (NL == llvm::StringRef::npos) {
      Out += G;
      return;
    }
    Out.append(static_cast<size_t>(std::count(G.begin(), G.end(), '\n')), '\n');
    Out += G.drop_front(NL + 1);
  }

  /// Is the word at I the `static` of a `static assert(...)`?
  bool staticAssert(size_t I) const {
    return word(I, "static") && nextCode(I) < T.size() &&
           word(nextCode(I), "assert");
  }

  /// Does the word at I end the var/const/type section on top?
  bool endsDecl(size_t I) const {
    const std::string &Wd = W[I];
    return oneOf(Wd, {"begin", "implementation", "initialization",
                      "finalization", "asm"}) ||
           (atDeclStart() &&
            oneOf(Wd, {"procedure", "function", "constructor", "destructor",
                       "operator", "var", "const", "type", "label", "uses",
                       "threadvar", "resourcestring", "exports", "class"})) ||
           (word(I, "generic") && atDeclStart() && routineWord(nextCode(I))) ||
           (atDeclStart() && staticAssert(I));
  }

  /// `unsafe ... end`, `checked ... end`, `unchecked ... end`, `scope ...
  /// end`: blocks of statements (not the same words used as names).
  bool statementBlock(size_t I) const {
    if (!oneOf(W[I], {"unsafe", "checked", "unchecked", "scope"}))
      return false;
    bool Start = PrevSig < 0 || prevSym(";") || prevSym(":") ||
                 (PrevSig >= 0 && T[PrevSig].K == TK::Word &&
                  oneOf(W[PrevSig], {"begin", "then", "else", "do", "try", "repeat",
                                     "finally", "except"}));
    size_t N = nextCode(I);
    if (!Start || N >= T.size() || T[N].K != TK::Word)
      return false;
    return !keyword(W[N]) ||
           oneOf(W[N], {"begin", "if", "while", "repeat", "for", "case", "with", "try",
                        "raise", "var", "const", "goto", "inherited", "end"});
  }

  bool classBody(size_t I) const { // `class` at I opens a type's body?
    if (!(prevSym("=") || prevWord("packed")))
      return false;
    size_t N = nextCode(I);
    if (word(N, "of"))
      return false;
    if (sym(N, ";"))
      return false;
    if (sym(N, "(")) {
      int D = 0;
      for (; N < T.size(); ++N) {
        if (sym(N, "("))
          ++D;
        else if (sym(N, ")") && --D == 0)
          break;
      }
      N = nextCode(N);
      if (sym(N, ";"))
        return false;
    }
    return true;
  }

public:
  Layout(const std::vector<Tok> &T, unsigned Ind) : T(T), Ind(Ind) {}

  bool tooDeep() const { return TooDeep; }

  std::string run() {
    prepare();
    for (size_t I = 0; I < T.size() && !TooDeep; ++I) {
      const Tok &X = T[I];
      bool Comment = isComment(X);
      bool First = I == 0 || X.Newlines > 0;
      const std::string &Wd = W[I];

      // Inside an asm block the text is left as written.
      // (`@end` is a label)
      if (topIs(Ctx::Asm) &&
          (Wd != "end" || (X.Gap.empty() && T[I - 1].Text.ends_with("@")))) {
        if (I)
          rawGap(X.Gap);
        emitComment(Out, X.Text, 0);
        if (!Comment)
          PrevSig = static_cast<int>(I);
        continue;
      }

      bool Structural = !Comment && Paren == 0;
      int Adjust = 0;
      bool ClosedRoutine = false, HeaderLike = false;
      bool Header = false;
      // a directive line of a routine's header (cdecl; external 'lib';)
      bool HeaderDirective = false;
      if (Structural && First) {
        // (`static;` is a directive, `static assert` is not)
        HeaderDirective = InHeader && prevSym(";") && !staticAssert(I) &&
                    oneOf(Wd, {"external", "cdecl", "stdcall", "register", "pascal",
                               "safecall", "overload", "inline", "forward", "varargs",
                               "virtual", "override", "abstract", "reintroduce",
                               "static", "export", "assembler", "dynamic", "message",
                               "final", "nostackframe", "ms_abi_default",
                               "sysv_abi_default", "compiletime", "noreturn",
                               "requires", "ensures", "modifies", "decreases"});
        if (!HeaderDirective)
          InHeader = false;
      }
      if (Structural) {
        if (Wd == "end") {
          while (topIs(Ctx::Decl) || topIs(Ctx::Variant))
            pop();
          if (!Stack.empty()) {
            Ctx K = top();
            pop();
            if ((K == Ctx::Block || K == Ctx::Asm) && topIs(Ctx::Routine)) {
              pop();
              ClosedRoutine = true;
            }
          }
        } else if (oneOf(Wd, {"implementation", "initialization", "finalization"})) {
          Stack.clear();
          Cont = 0;
          InInterface = false;
        } else if ((Wd == "forward" || Wd == "external") && topIs(Ctx::Routine) &&
                   prevSym(";")) {
          pop();
        } else if (Wd == "until") {
          if (topIs(Ctx::Repeat))
            pop();
        } else if (atDeclStart() && staticAssert(I)) {
          // back to the level of the declarations, or of the record
          while (topIs(Ctx::Decl) || topIs(Ctx::Variant))
            pop();
        } else if (topIs(Ctx::Decl) && endsDecl(I)) {
          pop();
        }
        if (Wd == "else") {
          ElseCase = topIs(Ctx::Case) && prevSym(";");
          if (ElseCase)
            Adjust = -1;
          else if (!Ifs.empty() && Ifs.back().first == Stack.size()) {
            Cont = Ifs.back().second;
            Ifs.pop_back();
          } else if (Cont > 0) {
            --Cont;
          }
        }
        if (Wd == "finally" || Wd == "except") {
          if (topIs(Ctx::Try))
            Adjust = -1;
        }
        if ((topIs(Ctx::Class) || topIs(Ctx::Record)) &&
            oneOf(Wd, {"strict", "private", "protected", "public", "published",
                       "automated"}))
          Adjust = -1;
      }

      if (Structural && !Header)
        Header = routineStart(I);

      if (Comment && topIs(Ctx::Decl) && Paren == 0) {
        size_t NC = nextCode(I);
        if (NC < T.size() && endsDecl(NC)) {
          Adjust = -1;
          HeaderLike = routineWord(NC) || word(NC, "generic") || word(NC, "class");
        }
      }

      if (First) {
        newline(X, I);
        bool Directive = X.K == TK::Block && X.Text.size() > 2 &&
                         (X.Text[1] == '$' || (X.Text[1] == '*' && X.Text[2] == '$'));
        size_t Col;
        if (Directive) {
          llvm::StringRef Lead = X.Gap;
          size_t NL = Lead.rfind('\n');
          Lead = NL == llvm::StringRef::npos ? (I == 0 ? llvm::StringRef() : Lead)
                                             : Lead.drop_front(NL + 1);
          Out += Lead;
          Col = Lead.size();
        } else {
          // the body of an if/else/do on the next line
          bool Bump = PrevSig >= 0 &&
                      (prevWord("then") || prevWord("else") || prevWord("do") ||
                       (Paren == 0 && (topIs(Ctx::Case) || topIs(Ctx::Variant)) &&
                        prevSym(":")));
          if (Bump) {
            size_t NC = Comment ? nextCode(I) : I;
            if ((word(NC, "begin") && (prevWord("then") || prevWord("else") ||
                                       prevWord("do"))) ||
                (prevWord("else") && (ElseCase || word(NC, "if"))))
              Bump = false; // (else if: a chain)
          }
          int Level = Adjust, Routines = 0;
          for (const Entry &E : Stack) {
            Level += static_cast<int>(E.SavedCont);
            if (E.K == Ctx::Routine)
              ++Routines;
            else if (E.K != Ctx::Flat)
              ++Level;
          }
          if (HeaderDirective)
            ++Level;
          if (Routines)
            Level += (Header || ClosedRoutine || HeaderLike) ? Routines : Routines - 1;
          Level += static_cast<int>(Cont);
          if (Bump) {
            ++Level;
            if (!Comment)
              ++Cont;
          }
          int Old = 0;
          for (char Ch : X.Gap.substr(X.Gap.rfind('\n') == llvm::StringRef::npos
                                          ? X.Gap.size()
                                          : X.Gap.rfind('\n') + 1))
            Old += Ch == '\t' ? 8 : 1;
          int Aligned = -1;
          bool Continued = Paren > 0;
          if (Paren > 0) {
            int P = Paren;
            if (sym(I, ")") || sym(I, "]") || (Generic[I] == 2 && !sym(I, "<")))
              --P;
            Level += P;
            // keep what is written if it is to the right of the line that
            // opened the parenthesis (arguments aligned under it)
            if (Old > AnchorOld)
              Aligned = AnchorNew + (Old - AnchorOld);
          } else if (PrevSig >= 0 && !Bump) {
            const Tok &P = T[PrevSig];
            bool Op = false;
            if (P.K == TK::Sym)
              Op = P.Text == "," || isOp(P.Text) || P.Text == "+" || P.Text == "-" ||
                   P.Text == "<" || P.Text == ">";
            else if (P.K == TK::Word)
              Op = oneOf(W[PrevSig], {"and", "or", "xor", "div", "mod", "shl", "shr",
                                      "in", "is", "as", "not"});
            if (Op)
              ++Level;
            Continued = Op;
            if (Op && Old > StmtOld)
              Aligned = StmtNew + (Old - StmtOld);
          }
          if (Level < 0)
            Level = 0;
          Col = static_cast<size_t>(Level) * Ind;
          if (Aligned >= 0)
            Col = static_cast<size_t>(Aligned);
          Out.append(Col, ' ');
          LineOld = Old;
          LineNew = static_cast<int>(Col);
          if (!Continued) {
            StmtOld = Old;
            StmtNew = LineNew;
          }
        }
        if (X.K == TK::Block) {
          size_t NL = X.Gap.rfind('\n');
          int Old = NL == llvm::StringRef::npos ? (I == 0 ? 0 : static_cast<int>(X.Gap.size()))
                                                : static_cast<int>(X.Gap.size() - NL - 1);
          emitComment(Out, X.Text, static_cast<int>(Col) - Old);
        } else {
          Out += X.Text;
        }
      } else {
        Out.append(gap(I), ' ');
        emitComment(Out, X.Text, 0);
      }

      if (Comment)
        continue;

      // after the token
      if (Paren == 0) {
        if (atDeclStart() && !blockish() &&
            (routineWord(I) || ((word(I, "class") || word(I, "generic")) &&
                                routineWord(nextCode(I)))))
          InHeader = true;
        if (Wd == "if") {
          if (Ifs.size() >= MaxDepth)
            TooDeep = true;
          else
            Ifs.push_back({Stack.size(), Cont});
        }
        if (Header) {
          push(Ctx::Routine);
        } else if (Wd == "begin") {
          push(Ctx::Block);
        } else if (statementBlock(I)) {
          push(Ctx::Flat);
        } else if (Wd == "try") {
          push(Ctx::Try);
        } else if (Wd == "repeat") {
          push(Ctx::Repeat);
        } else if (Wd == "asm") {
          push(Ctx::Asm);
        } else if (Wd == "case") {
          push(topIs(Ctx::Record) || topIs(Ctx::Class) ? Ctx::Variant : Ctx::Case);
        } else if (Wd == "type" && prevSym("=") && word(nextCode(I), "helper")) {
          push(Ctx::Class); // type helper for ...
        } else if (Wd == "record") {
          push(Ctx::Record);
        } else if (Wd == "object") {
          if (!prevWord("of"))
            push(Ctx::Class);
        } else if (Wd == "interface" || Wd == "dispinterface") {
          if (prevSym("="))
            push(Ctx::Class);
          else
            InInterface = true;
        } else if (Wd == "class") {
          if (classBody(I))
            push(Ctx::Class);
        } else if (oneOf(Wd, {"var", "const", "type", "label", "threadvar",
                              "resourcestring"})) {
          if (atDeclStart() && !topIs(Ctx::Decl) && !blockish())
            push(Ctx::Decl);
        }
      }
      if (X.K == TK::Sym) {
        if (X.Text == "(" || X.Text == "[" || (Generic[I] == 2 && X.Text == "<")) {
          if (Paren++ == 0) {
            AnchorOld = LineOld;
            AnchorNew = LineNew;
          }
        }
        else if ((X.Text == ")" || X.Text == "]" || Generic[I] == 2) && Paren > 0)
          --Paren;
        else if (X.Text == ";" && Paren == 0) {
          Cont = 0;
          while (!Ifs.empty() && Ifs.back().first >= Stack.size())
            Ifs.pop_back();
        }
      }
      PrevSig = static_cast<int>(I);
    }
    if (!Out.empty())
      Out += '\n';
    return std::move(Out);
  }
};

/// The tokens and comments of S, one per line, with the white space that
/// formatting may change left out.
std::string signature(llvm::StringRef S) {
  std::vector<Tok> Toks;
  scan(S, Toks);
  std::string Sig;
  for (const Tok &X : Toks) {
    llvm::StringRef Text = X.Text;
    if (X.K == TK::Block) {
      while (!Text.empty()) {
        size_t NL = Text.find('\n');
        llvm::StringRef Line = NL == llvm::StringRef::npos ? Text : Text.take_front(NL);
        Sig += rtrim(Line.ltrim(" \t"));
        Sig += '\n';
        if (NL == llvm::StringRef::npos)
          break;
        Text = Text.drop_front(NL + 1);
      }
    } else {
      Sig += Text;
      Sig += '\n';
    }
  }
  return Sig;
}

/// The source with its line ends as '\n'.
std::string normalized(llvm::StringRef Src, bool &CRLF) {
  size_t NL = Src.find('\n');
  CRLF = NL != llvm::StringRef::npos && NL > 0 && Src[NL - 1] == '\r';
  std::string S;
  S.reserve(Src.size());
  for (size_t I = 0; I < Src.size(); ++I) {
    if (Src[I] == '\r' && I + 1 < Src.size() && Src[I + 1] == '\n')
      continue;
    S += Src[I];
  }
  return S;
}

} // namespace

bool p3::formatSource(llvm::StringRef Src, const FormatOptions &Opts,
                      std::string &Out, std::string &Err) {
  // A byte order mark stays where it is, before the formatted text.
  llvm::StringRef Mark = Src.take_front(byteOrderMark(Src));
  Src = Src.drop_front(Mark.size());
  bool CRLF;
  std::string S = normalized(Src, CRLF);
  std::vector<Tok> Toks;
  scan(S, Toks);
  Layout L(Toks, Opts.Indent ? Opts.Indent : 2);
  std::string R = L.run();
  if (L.tooDeep()) {
    Err = "cannot format this file: its statements are nested too deeply (more "
          "than 8192 levels); left as it is";
    return false;
  }
  if (signature(S) != signature(R)) {
    Err = "cannot format this file safely (an unterminated comment or string?); "
          "left as it is";
    return false;
  }
  if (CRLF) {
    std::string C;
    for (char Ch : R) {
      if (Ch == '\n')
        C += '\r';
      C += Ch;
    }
    R = std::move(C);
  }
  Out = Mark.str() + R;
  return true;
}

//===----------------------------------------------------------------------===//
// The command
//===----------------------------------------------------------------------===//

namespace {

bool sourceFile(llvm::StringRef Path) {
  llvm::StringRef E = llvm::sys::path::extension(Path);
  return E.equals_insensitive(".pas") || E.equals_insensitive(".pp") ||
         E.equals_insensitive(".p") || E.equals_insensitive(".lpr") ||
         E.equals_insensitive(".dpr");
}

void collect(llvm::StringRef Dir, std::vector<std::string> &Files) {
  std::error_code EC;
  llvm::sys::fs::recursive_directory_iterator It(Dir, EC), End;
  for (; !EC && It != End; It.increment(EC)) {
    llvm::StringRef P = It->path();
    llvm::StringRef Name = llvm::sys::path::filename(P);
    llvm::sys::fs::file_status St;
    if (llvm::sys::fs::status(P, St))
      continue;
    if (llvm::sys::fs::is_directory(St)) {
      if (Name.starts_with(".") && Name != "." && Name != "..")
        It.no_push();
    } else if (sourceFile(P)) {
      Files.push_back(P.str());
    }
  }
  std::sort(Files.begin(), Files.end());
}

void usage(llvm::raw_ostream &OS) {
  OS << "usage: p3 fmt [--check] [--stdout] [--indent=N] <file|directory|->...\n"
        "  Reformats Pascal source in place (a directory: its .pas, .pp, .p,\n"
        "  .lpr and .dpr files, without the hidden directories); '-' reads\n"
        "  the standard input and writes the standard output.\n"
        "  --check     change nothing, list the files that would change, and\n"
        "              exit 1 if there are any\n"
        "  --stdout    write the result to the standard output\n"
        "  --indent=N  spaces per level (default 2)\n";
}

} // namespace

int p3::runFormat(llvm::ArrayRef<const char *> Args) {
  bool Check = false, ToStdout = false;
  FormatOptions Opts;
  std::vector<std::string> Inputs;
  for (const char *A : Args) {
    llvm::StringRef S(A);
    if (S == "--check") {
      Check = true;
    } else if (S == "--stdout") {
      ToStdout = true;
    } else if (S.starts_with("--indent=")) {
      unsigned N = 0;
      if (S.drop_front(9).getAsInteger(10, N) || N < 1 || N > 16) {
        llvm::errs() << "p3: error: --indent needs a number from 1 to 16\n";
        return 1;
      }
      Opts.Indent = N;
    } else if (S == "-h" || S == "--help") {
      usage(llvm::outs());
      return 0;
    } else if (S.starts_with("-") && S != "-") {
      llvm::errs() << "p3: error: unknown option '" << S << "' of 'p3 fmt'\n";
      usage(llvm::errs());
      return 1;
    } else {
      Inputs.push_back(S.str());
    }
  }
  if (Inputs.empty()) {
    llvm::errs() << "p3: error: 'p3 fmt' needs a file or directory to format\n";
    usage(llvm::errs());
    return 1;
  }
  std::vector<std::string> Files;
  for (const std::string &In : Inputs) {
    if (In != "-" && llvm::sys::fs::is_directory(In)) {
      std::vector<std::string> Found;
      collect(In, Found);
      Files.insert(Files.end(), Found.begin(), Found.end());
    } else {
      Files.push_back(In);
    }
  }
  int Status = 0;
  for (const std::string &F : Files) {
    bool Stdin = F == "-";
    auto Buf = Stdin ? llvm::MemoryBuffer::getSTDIN() : llvm::MemoryBuffer::getFile(F);
    if (!Buf) {
      llvm::errs() << "p3: error: cannot read '" << F << "'\n";
      Status = 1;
      continue;
    }
    std::string Out, Err;
    if (!formatSource((*Buf)->getBuffer(), Opts, Out, Err)) {
      llvm::errs() << "p3: error: " << F << ": " << Err << "\n";
      Status = 1;
      continue;
    }
    bool Changed = Out != (*Buf)->getBuffer();
    if (Stdin || ToStdout) {
      if (Check) {
        if (Changed) {
          llvm::outs() << (Stdin ? "<stdin>" : F) << "\n";
          Status = 1;
        }
      } else {
        llvm::outs() << Out;
      }
    } else if (Changed) {
      if (Check) {
        llvm::outs() << F << "\n";
        Status = 1;
      } else {
        std::error_code EC;
        llvm::raw_fd_ostream OS(F, EC, llvm::sys::fs::OF_None);
        if (EC) {
          llvm::errs() << "p3: error: cannot write '" << F << "': " << EC.message() << "\n";
          Status = 1;
          continue;
        }
        OS << Out;
      }
    }
  }
  return Status;
}
