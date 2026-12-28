//===--- BitVectors.cpp - A script in bit vectors only -------------*- C++ -*-===//
//
// Part of p3, a Pascal compiler.
//
//===----------------------------------------------------------------------===//
//
// Solvers are bad at terms that mix numbers and bit vectors, which is how the
// encoder writes `and`, `or`, `xor` and shifts. Here the numbers of a script
// become bit vectors too. Each term gets as many bits as it can need, from
// the ranges that the script asserts of its constants, so that nothing wraps:
// a term stands for exactly the number it had. What cannot be written that
// way (a number without a range, a quantifier, an array) is left out, and then
// the script says less than the first: "unsat" is still right, "sat" is not.
//
// (The self-hosted compiler writes the same text, byte for byte: see
// selfhost/pcverifybits.pas.)
//
//===----------------------------------------------------------------------===//

#include "p3/Verify/Verify.h"
#include "llvm/ADT/ArrayRef.h"
#include "llvm/ADT/StringExtras.h"
#include "llvm/ADT/StringRef.h"
#include <algorithm>
#include <map>
#include <set>

using namespace p3;

namespace {

/// More bits than a term of a routine needs, and than a solver is good at.
constexpr unsigned MaxBits = 200;

struct Node {
  std::string Atom; ///< empty: a list
  std::vector<Node> Kids;

  bool is(llvm::StringRef Head, size_t Count) const {
    return Kids.size() == Count && Kids[0].Atom == Head;
  }
  std::string text() const {
    if (Kids.empty())
      return Atom.empty() ? "()" : Atom;
    std::string S = "(";
    for (size_t I = 0; I < Kids.size(); ++I)
      S += (I ? " " : "") + Kids[I].text();
    return S + ")";
  }
};

Node parse(llvm::StringRef S, size_t &At) {
  Node N;
  while (At < S.size() && S[At] == ' ')
    ++At;
  if (At < S.size() && S[At] == '(') {
    ++At;
    while (At < S.size() && S[At] != ')') {
      N.Kids.push_back(parse(S, At));
      while (At < S.size() && S[At] == ' ')
        ++At;
    }
    ++At;
    return N;
  }
  size_t From = At;
  while (At < S.size() && S[At] != ' ' && S[At] != '(' && S[At] != ')')
    ++At;
  N.Atom = S.slice(From, At).str();
  return N;
}

/// How many bits the decimal number has; Power: it is a power of two.
unsigned bitsOf(std::string N, bool &Power) {
  unsigned Bits = 0, Ones = 0;
  while (N != "0") {
    std::string Half;
    unsigned Rest = 0;
    for (char C : N) {
      unsigned D = Rest * 10 + static_cast<unsigned>(C - '0');
      if (D / 2 || !Half.empty())
        Half += static_cast<char>('0' + D / 2);
      Rest = D % 2;
    }
    Ones += Rest;
    ++Bits;
    N = Half.empty() ? "0" : Half;
  }
  Power = Ones == 1;
  return Bits;
}

bool isNumeral(const std::string &A) {
  return !A.empty() &&
         A.find_first_not_of("0123456789") == std::string::npos;
}

/// A term of the new script.
struct Term {
  enum Kind {
    None, ///< it cannot be written
    Bool,
    Number, ///< two's complement, Width bits
    Bits,   ///< a bit vector of the first script
  } K = None;
  unsigned Width = 0;
  std::string Text;

  std::string sort() const {
    return K == Bool ? "Bool" : "(_ BitVec " + std::to_string(Width) + ")";
  }
};

std::string num(unsigned N) { return std::to_string(N); }

/// The number T in Width bits, which are not fewer than it has.
std::string wide(const Term &T, unsigned Width) {
  if (T.Width == Width)
    return T.Text;
  return "((_ sign_extend " + num(Width - T.Width) + ") " + T.Text + ")";
}

/// The low Width bits of the number T.
std::string low(const Term &T, unsigned Width) {
  if (T.Width <= Width)
    return wide(T, Width);
  return "((_ extract " + num(Width - 1) + " 0) " + T.Text + ")";
}

Term number(unsigned Width, std::string Text) {
  if (Width > MaxBits)
    return {};
  return {Term::Number, Width, std::move(Text)};
}

struct Translator {
  std::map<std::string, Term> Known; ///< constants, and elements by their text
  std::set<std::string> Pending; ///< numbers declared, no range yet
  /// The constants declared; true: something was said of it.
  std::map<std::string, bool> Said;
  std::vector<std::pair<std::string, Term>> Let;
  bool Exact = true; ///< nothing has been left out
  std::string Out;

  Term term(const Node &N);
  Term numbers(const std::string &Op, const std::vector<Term> &A);
  Term divided(const Node &N, const Term &X);
  void mention(const Node &N);
  void range(const Node &N);
  void assertion(const Node &N);
  void line(llvm::StringRef L);
};

/// N is `mod`, `div`, `pas_mod` or `pas_div` of the number X and something: only
/// a numeral above 0 is followed (what a division by 0 gives is not defined).
Term Translator::divided(const Node &N, const Term &X) {
  const std::string &Op = N.Kids[0].Atom, &By = N.Kids[2].Atom;
  if (!isNumeral(By) || By == "0")
    return {};
  bool Power;
  unsigned B = bitsOf(By, Power);
  if (Power && Op == "mod") { // the low bits
    if (B == 1)
      return number(1, "(_ bv0 1)");
    return number(B, "((_ zero_extend 1) " + low(X, B - 1) + ")");
  }
  if (Power && Op == "div") { // rounds down, as a shift does
    unsigned K = std::min(B - 1, X.Width - 1);
    return number(X.Width - K, "((_ extract " + num(X.Width - 1) + " " +
                                   num(K) + ") " + X.Text + ")");
  }
  unsigned W = std::max(X.Width, B + 1) + 1;
  if (W > MaxBits)
    return {};
  std::string L = wide(X, W), R = "(_ bv" + By + " " + num(W) + ")";
  if (Op == "mod")
    return number(B + 1, low({Term::Number, W, "(bvsmod " + L + " " + R + ")"},
                             B + 1));
  if (Op == "pas_mod")
    return number(B + 1, low({Term::Number, W, "(bvsrem " + L + " " + R + ")"},
                             B + 1));
  if (Op == "div")
    L = "(bvsub " + L + " (bvsmod " + L + " " + R + "))";
  return number(X.Width, low({Term::Number, W, "(bvsdiv " + L + " " + R + ")"},
                             X.Width));
}

/// An operation or a comparison of numbers.
Term Translator::numbers(const std::string &Op, const std::vector<Term> &A) {
  const char *F = Op == "+"    ? "bvadd"
                  : Op == "-"  ? "bvsub"
                  : Op == "*"  ? "bvmul"
                  : Op == "<"  ? "bvslt"
                  : Op == "<=" ? "bvsle"
                  : Op == ">"  ? "bvsgt"
                  : Op == ">=" ? "bvsge"
                               : nullptr;
  if (!F)
    return {};
  if (Op == "-" && A.size() == 1)
    return number(A[0].Width + 1, "(bvneg " + wide(A[0], A[0].Width + 1) + ")");
  if (A.size() < 2)
    return {};
  if (Op == "+" || Op == "-" || Op == "*") {
    Term T = A[0];
    for (size_t I = 1; I < A.size(); ++I) {
      unsigned W = Op == "*" ? T.Width + A[I].Width
                             : std::max(T.Width, A[I].Width) + 1;
      T = number(W, "(" + std::string(F) + " " + wide(T, W) + " " +
                        wide(A[I], W) + ")");
      if (T.K == Term::None)
        return T;
    }
    return T;
  }
  if (A.size() != 2)
    return {};
  unsigned W = std::max(A[0].Width, A[1].Width);
  return {Term::Bool, 0,
          "(" + std::string(F) + " " + wide(A[0], W) + " " + wide(A[1], W) +
              ")"};
}

Term Translator::term(const Node &N) {
  if (N.Kids.empty()) {
    if (isNumeral(N.Atom)) {
      bool Power;
      unsigned W = bitsOf(N.Atom, Power) + 1;
      return number(W, "(_ bv" + N.Atom + " " + num(W) + ")");
    }
    if (N.Atom == "true" || N.Atom == "false")
      return {Term::Bool, 0, N.Atom};
    for (size_t I = Let.size(); I-- > 0;)
      if (Let[I].first == N.Atom)
        return Let[I].second;
    auto It = Known.find(N.Atom);
    return It == Known.end() ? Term() : It->second;
  }
  const std::string &Op = N.Kids[0].Atom;
  if (Op == "select") { // (known if the script gave its range)
    auto It = Let.empty() ? Known.find(N.text()) : Known.end();
    return It == Known.end() ? Term() : It->second;
  }
  if (N.is("let", 3)) {
    std::vector<std::pair<std::string, Term>> New;
    std::string Text = "(let (";
    for (const Node &B : N.Kids[1].Kids) {
      Term T = B.Kids.size() == 2 ? term(B.Kids[1]) : Term();
      if (T.K == Term::None)
        return T;
      Text += (New.empty() ? "(" : " (") + B.Kids[0].Atom + " " + T.Text + ")";
      T.Text = B.Kids[0].Atom;
      New.push_back({B.Kids[0].Atom, std::move(T)});
    }
    size_t Before = Let.size();
    Let.insert(Let.end(), New.begin(), New.end());
    Term T = term(N.Kids[2]);
    Let.resize(Before);
    if (T.K != Term::None)
      T.Text = Text + ") " + T.Text + ")";
    return T;
  }
  if (N.is("-", 2) && isNumeral(N.Kids[1].Atom)) {
    bool Power;
    unsigned W = bitsOf(N.Kids[1].Atom, Power);
    W += Power ? 0 : 1;
    return number(W, "(bvneg (_ bv" + N.Kids[1].Atom + " " + num(W) + "))");
  }
  // (- (mod (+ X H) S) H), where S is twice H, a power of two: the low bits of
  // X, with their sign.
  if (N.is("-", 3) && isNumeral(N.Kids[2].Atom) && N.Kids[1].is("mod", 3) &&
      N.Kids[1].Kids[1].is("+", 3) &&
      N.Kids[1].Kids[1].Kids[2].Atom == N.Kids[2].Atom &&
      isNumeral(N.Kids[1].Kids[2].Atom)) {
    bool HalfPower, SizePower;
    unsigned H = bitsOf(N.Kids[2].Atom, HalfPower);
    unsigned S = bitsOf(N.Kids[1].Kids[2].Atom, SizePower);
    if (HalfPower && SizePower && S == H + 1) {
      Term X = term(N.Kids[1].Kids[1].Kids[1]);
      if (X.K != Term::Number)
        return {};
      return X.Width <= H ? X : number(H, low(X, H));
    }
  }
  if (N.Kids.size() == 2 && N.Kids[0].is("_", 3) &&
      N.Kids[0].Kids[1].Atom == "int2bv") {
    Term X = term(N.Kids[1]);
    unsigned W = 0;
    llvm::StringRef(N.Kids[0].Kids[2].Atom).getAsInteger(10, W);
    if (X.K != Term::Number || !W || W > MaxBits)
      return {};
    return {Term::Bits, W, low(X, W)};
  }
  if (Op.empty())
    return {};
  std::vector<Term> A;
  for (size_t I = 1; I < N.Kids.size(); ++I) {
    A.push_back(term(N.Kids[I]));
    if (A.back().K == Term::None)
      return {};
  }
  auto All = [&](Term::Kind K) {
    return std::all_of(A.begin(), A.end(),
                       [&](const Term &T) { return T.K == K; });
  };
  auto Same = [&](const Term &X, const Term &Y) {
    return X.K == Y.K && (X.K != Term::Bits || X.Width == Y.Width);
  };
  if (Op == "bv2nat")
    return A.size() == 1 && A[0].K == Term::Bits
               ? number(A[0].Width + 1, "((_ zero_extend 1) " + A[0].Text + ")")
               : Term();
  if (Op == "bvand" || Op == "bvor" || Op == "bvxor" || Op == "bvshl")
    return A.size() == 2 && A[0].K == Term::Bits && Same(A[0], A[1])
               ? Term{Term::Bits, A[0].Width,
                      "(" + Op + " " + A[0].Text + " " + A[1].Text + ")"}
               : Term();
  if (Op == "=" && A.size() == 2 && Same(A[0], A[1])) {
    unsigned W = std::max(A[0].Width, A[1].Width);
    return {Term::Bool, 0, "(= " + wide(A[0], W) + " " + wide(A[1], W) + ")"};
  }
  if (Op == "ite" && A.size() == 3 && A[0].K == Term::Bool &&
      Same(A[1], A[2])) {
    unsigned W = std::max(A[1].Width, A[2].Width);
    return {A[1].K, W,
            "(ite " + A[0].Text + " " + wide(A[1], W) + " " + wide(A[2], W) +
                ")"};
  }
  if (Op == "and" || Op == "or" || Op == "not" || Op == "=>") {
    if (!All(Term::Bool))
      return {};
    std::string S = "(" + Op;
    for (const Term &T : A)
      S += " " + T.Text;
    return {Term::Bool, 0, S + ")"};
  }
  if (!All(Term::Number))
    return {};
  if ((Op == "mod" || Op == "div" || Op == "pas_mod" || Op == "pas_div") &&
      A.size() == 2)
    return divided(N, A[0]);
  return numbers(Op, A);
}

/// Reads the range that an assertion, (and (<= numeral X) (<= X numeral)), says of
/// a constant or of an element that is not known yet, and declares it.
void Translator::range(const Node &N) {
  if (!N.is("and", 3) || !N.Kids[1].is("<=", 3) || !N.Kids[2].is("<=", 3))
    return;
  const Node &X = N.Kids[1].Kids[2];
  std::string Name = X.text();
  if (N.Kids[2].Kids[1].text() != Name || Known.count(Name) ||
      (X.Kids.empty() ? !Pending.count(Name) : X.Kids[0].Atom != "select"))
    return;
  unsigned W = 0;
  for (const Node *B : {&N.Kids[1].Kids[1], &N.Kids[2].Kids[2]}) {
    if (!isNumeral(B->Atom) &&
        !(B->is("-", 2) && isNumeral(B->Kids[1].Atom)))
      return;
    W = std::max(W, term(*B).Width);
  }
  if (!W)
    return;
  // (an element gets a constant: what is stored in the array is not followed)
  std::string As = Name;
  if (!X.Kids.empty()) {
    As = "elem!" + num(static_cast<unsigned>(Known.size()));
    Exact = false;
  }
  Known[Name] = {Term::Number, W, As};
  Out += "(declare-const " + As + " (_ BitVec " + num(W) + "))\n";
}

/// Something is said of the constants in N.
void Translator::mention(const Node &N) {
  if (N.Kids.empty())
    if (auto It = Said.find(N.Atom); It != Said.end())
      It->second = true;
  for (const Node &K : N.Kids)
    mention(K);
}

void Translator::assertion(const Node &N) {
  if (N.Kids.size() > 1 && N.Kids[0].Atom == "and")
    range(N);
  // The value of a constant that nothing was said of yet: there always is one,
  // so that no solution is lost or won if this is left out.
  bool Defines = false;
  if (N.is("=", 3) && Said.count(N.Kids[1].Atom) && !Said[N.Kids[1].Atom]) {
    mention(N.Kids[2]);
    Defines = !Said[N.Kids[1].Atom];
  }
  if (N.Kids.empty() || N.Kids[0].Atom != "and")
    mention(N);
  // A constant that is given its value.
  if (N.is("=", 3) && Pending.count(N.Kids[1].Atom) &&
      !Known.count(N.Kids[1].Atom)) {
    Term T = term(N.Kids[2]);
    if (T.K != Term::Number) {
      Exact &= Defines;
      return;
    }
    const std::string &Name = N.Kids[1].Atom;
    Out += "(define-fun " + Name + " () " + T.sort() + " " + T.Text + ")\n";
    T.Text = Name;
    Known[Name] = std::move(T);
    return;
  }
  if (N.Kids.size() > 1 && N.Kids[0].Atom == "and") {
    for (size_t I = 1; I < N.Kids.size(); ++I)
      assertion(N.Kids[I]);
    return;
  }
  Term T = term(N);
  if (T.K != Term::Bool)
    Exact &= Defines;
  else
    Out += "(assert " + T.Text + ")\n";
}

/// A line that is not of a check.
void Translator::line(llvm::StringRef L) {
  size_t At = 0;
  if (L.starts_with("(declare-const ")) {
    Node N = parse(L, At);
    if (N.Kids.size() != 3)
      return;
    const std::string &Name = N.Kids[1].Atom;
    Said[Name] = false;
    if (N.Kids[2].Atom == "Int") {
      Pending.insert(Name);
    } else if (N.Kids[2].Atom == "Bool") {
      Known[Name] = {Term::Bool, 0, Name};
      Out += L.str() + "\n";
    }
  } else if (L.starts_with("(define-fun ") &&
             !L.starts_with("(define-fun pas_")) {
    Node N = parse(L, At);
    if (N.Kids.size() != 5)
      return;
    const std::string &Name = N.Kids[1].Atom;
    mention(N.Kids[4]);
    Term T = term(N.Kids[4]);
    if (T.K != Term::Number && T.K != Term::Bool)
      return;
    Out += "(define-fun " + Name + " () " + T.sort() + " " + T.Text + ")\n";
    T.Text = Name;
    Known[Name] = std::move(T);
  } else if (L.starts_with("(assert ")) {
    Node N = parse(L, At);
    if (N.Kids.size() == 2)
      assertion(N.Kids[1]);
  }
}

} // namespace

bool verify::hasBits(llvm::ArrayRef<std::string> Lines) {
  return std::any_of(Lines.begin(), Lines.end(), [](llvm::StringRef L) {
    return !L.starts_with(";") && L.contains("((_ int2bv ");
  });
}

verify::BitScript
verify::bitVectors(llvm::ArrayRef<std::string> Lines,
                   llvm::function_ref<bool(size_t)> Wanted,
                   llvm::ArrayRef<std::string> Asks) {
  BitScript B;
  Translator T;
  T.Out = "(reset)\n";
  if (!Asks.empty())
    T.Out += "(set-option :produce-models true)\n";
  T.Out += "(set-logic QF_BV)\n";
  size_t Next = 0;
  for (size_t I = 0; I < Lines.size(); ++I) {
    if (Lines[I] != "(push 1)" || I + 4 >= Lines.size()) {
      T.line(Lines[I]);
      continue;
    }
    size_t Check = Next++, At = 0;
    Node N = parse(Lines[I + 2], At);
    I += 4;
    if (!Wanted(Check))
      continue;
    Term Goal = N.Kids.size() == 2 ? T.term(N.Kids[1]) : Term();
    if (Goal.K != Term::Bool)
      continue;
    T.Out += "(push 1)\n(assert " + Goal.Text + ")\n";
    std::string Values;
    for (const std::string &A : Asks) {
      At = 0;
      Term Value = T.term(parse(A, At));
      if (Value.K == Term::None)
        continue;
      // (a name, so that the reply is one line)
      std::string Name = "ask!" + num(static_cast<unsigned>(B.Asked.size()));
      T.Out += "(define-fun " + Name + " () " + Value.sort() + " " +
               Value.Text + ")\n";
      Values += "(get-value (" + Name + "))\n";
      B.Asked.push_back(A);
    }
    T.Out += "(check-sat)\n" + Values + "(pop 1)\n";
    B.Checks.push_back(Check);
    B.Exact.push_back(T.Exact);
  }
  B.Text = std::move(T.Out);
  return B;
}

std::string verify::bitValue(llvm::StringRef Reply) {
  // ((term value)): the value is the last word.
  while (!Reply.empty() && (Reply.back() == ')' || Reply.back() == ' '))
    Reply = Reply.drop_back();
  llvm::StringRef V = Reply.substr(Reply.find_last_of(" (") + 1);
  if (V == "true" || V == "false")
    return V.str();
  std::string Bits;
  if (V.consume_front("#b")) {
    Bits = V.str();
  } else if (V.consume_front("#x")) {
    for (char C : V) {
      unsigned D = llvm::hexDigitValue(C);
      for (unsigned K = 4; K-- > 0;)
        Bits += D >> K & 1 ? '1' : '0';
    }
  }
  if (Bits.empty())
    return "";
  bool Negative = Bits[0] == '1';
  std::string N = "0"; // twice the number so far, and the next bit
  for (char C : Bits) {
    unsigned Carry = (C == '1') != Negative ? 1 : 0;
    for (size_t I = N.size(); I-- > 0;) {
      unsigned D = static_cast<unsigned>(N[I] - '0') * 2 + Carry;
      N[I] = static_cast<char>('0' + D % 10);
      Carry = D / 10;
    }
    if (Carry)
      N.insert(N.begin(), '1');
  }
  if (!Negative)
    return N;
  // (the bits were turned round: -1 - N)
  size_t I = N.size();
  while (I > 0 && N[I - 1] == '9')
    N[--I] = '0';
  if (I > 0)
    ++N[I - 1];
  else
    N.insert(N.begin(), '1');
  return "(- " + N + ")";
}
