// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#include "p3/LSP/Index.h"

#include "p3/AST/AST.h"
#include "p3/AST/Type.h"
#include "p3/Basic/SourceManager.h"
#include "p3/Driver/Driver.h"
#include "p3/LSP/Analysis.h"

#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/DenseSet.h"

#include "llvm/Support/Path.h"
#include "llvm/Support/raw_ostream.h"

#include <algorithm>
#include <map>

using namespace p3;
using namespace p3::lsp;

int SymbolIndex::fileIndex(llvm::StringRef Path) const {
  for (size_t I = 0; I < Files.size(); ++I)
    if (Files[I] == Path)
      return static_cast<int>(I);
  return -1;
}

const Reference *SymbolIndex::referenceAt(unsigned File, size_t Offset) const {
  auto It = std::upper_bound(
      Refs.begin(), Refs.end(), std::make_pair(File, Offset),
      [](const std::pair<unsigned, size_t> &K, const Reference &R) {
        return K < std::make_pair(R.File, static_cast<size_t>(R.Begin));
      });
  if (It == Refs.begin())
    return nullptr;
  --It;
  return It->File == File && It->Begin <= Offset && Offset <= It->End ? &*It
                                                                       : nullptr;
}

int SymbolIndex::declarationAt(unsigned File, size_t Offset) const {
  for (size_t I = 0; I < Symbols.size(); ++I) {
    const Symbol &S = Symbols[I];
    if (S.File == File && S.NameBegin <= Offset && Offset <= S.NameEnd)
      return static_cast<int>(I);
  }
  return -1;
}

namespace {

bool isWordChar(char C) {
  return (C >= 'a' && C <= 'z') || (C >= 'A' && C <= 'Z') ||
         (C >= '0' && C <= '9') || C == '_';
}

/// Runs of white space become one space; the ends are trimmed.
std::string collapse(llvm::StringRef S) {
  std::string Out;
  bool Space = false;
  for (char C : S) {
    if (C == ' ' || C == '\t' || C == '\r' || C == '\n') {
      Space = !Out.empty();
      continue;
    }
    if (Space)
      Out += ' ';
    Space = false;
    Out += C;
  }
  return Out;
}

/// The text from Begin to the first ';' outside parentheses (or to the end
/// of the line when OneLine), at most 300 bytes.
std::string headerFrom(llvm::StringRef T, size_t Begin, bool OneLine) {
  int Depth = 0;
  size_t I = Begin;
  for (; I < T.size() && I - Begin < 300; ++I) {
    char C = T[I];
    if (C == '(' || C == '[') ++Depth;
    else if (C == ')' || C == ']') --Depth;
    else if (C == ';' && Depth <= 0) break;
    else if (OneLine && C == '\n') break;
  }
  return collapse(T.slice(Begin, I));
}

/// The comment right above the line of Offset: `//` lines, or one { } or
/// (* *) block (not a directive), with no blank line between.
std::string docAbove(llvm::StringRef T, size_t Offset) {
  size_t LineStart = T.rfind('\n', Offset == 0 ? 0 : Offset - 1);
  LineStart = LineStart == llvm::StringRef::npos ? 0 : LineStart + 1;
  std::vector<std::string> Lines;
  size_t End = LineStart;
  while (End > 0) {
    // the previous line: [PrevStart, End-1)
    size_t PrevEnd = End - 1; // the '\n'
    size_t PrevStart = T.rfind('\n', PrevEnd == 0 ? 0 : PrevEnd - 1);
    PrevStart = (PrevStart == llvm::StringRef::npos || PrevEnd == 0) ? 0 : PrevStart + 1;
    llvm::StringRef L = T.slice(PrevStart, PrevEnd).rtrim("\r").trim();
    if (L.starts_with("//")) {
      L = L.drop_front(2);
      while (L.starts_with("/")) L = L.drop_front(1);
      Lines.push_back(L.trim().str());
      End = PrevStart;
      if (PrevStart == 0) break;
      continue;
    }
    if (Lines.empty() && (L.ends_with("}") || L.ends_with("*)"))) {
      bool Brace = L.ends_with("}");
      size_t Close = PrevStart + T.slice(PrevStart, PrevEnd).rfind(Brace ? '}' : '*');
      size_t Open = Brace ? T.rfind('{', Close) : T.slice(0, Close).rfind("(*") ;
      if (Open == llvm::StringRef::npos || T.slice(Open, Open + 3).contains('$'))
        break;
      llvm::StringRef Body =
          T.slice(Open + (Brace ? 1 : 2), Close).trim();
      // the block must start its line
      size_t BS = T.rfind('\n', Open == 0 ? 0 : Open - 1);
      BS = BS == llvm::StringRef::npos ? 0 : BS + 1;
      if (!T.slice(BS, Open).trim().empty())
        break;
      std::string R;
      llvm::SmallVector<llvm::StringRef, 8> Parts;
      Body.split(Parts, '\n');
      for (llvm::StringRef P : Parts) {
        if (!R.empty()) R += '\n';
        R += P.trim().str();
      }
      return R;
    }
    break;
  }
  std::string R;
  for (auto It = Lines.rbegin(); It != Lines.rend(); ++It) {
    if (!R.empty()) R += '\n';
    R += *It;
  }
  return R;
}

struct Builder {
  SourceManager &SM;
  SymbolIndex &Idx;
  llvm::DenseMap<FileID, unsigned> FileMap;
  std::map<std::pair<unsigned, unsigned>, unsigned> SymAt;
  llvm::DenseSet<uint64_t> RefAt;
  llvm::DenseMap<const void *, Decl *> ClassDecl; ///< a class or record type -> its declaration
  llvm::DenseSet<const Decl *> ImplOnly;           ///< routines that implement a declared one
  llvm::StringMap<UnitDecl *> UnitByName;
  llvm::StringMap<Decl *> TypeByName; ///< the types declared so far, by name (a fallback)

  /// For the queries that walk the tree as the index does (Complete.cpp):
  /// told of each use of a name, and each expression.
  std::function<void(const Identifier &, Decl *)> OnRef;
  std::function<void(Expr *)> OnExpr;

  /// What the driver spliced into the files (generated code), if anything.
  const llvm::StringMap<std::vector<SpliceRange>> *Spliced = nullptr;

  Builder(SourceManager &SM, SymbolIndex &Idx) : SM(SM), Idx(Idx) {}

  bool locate(SourceLocation L, unsigned &File, unsigned &Off) {
    FileID FID = SM.getFileID(L);
    if (!FID)
      return false;
    auto It = FileMap.find(FID);
    if (It == FileMap.end()) {
      It = FileMap.try_emplace(FID, static_cast<unsigned>(Idx.Files.size())).first;
      Idx.Files.push_back(overlayKey(SM.getFilename(FID)));
      auto Sp = Spliced ? Spliced->find(Idx.Files.back()) : llvm::StringMap<std::vector<SpliceRange>>::const_iterator();
      if (Spliced && Sp != Spliced->end())
        Idx.Texts.push_back(withoutSplices(SM.getBufferData(FID), Sp->second));
      else
        Idx.Texts.push_back(SM.getBufferData(FID).str());
    }
    File = It->second;
    Off = static_cast<unsigned>(L.getPointer() - SM.getBufferData(FID).data());
    if (Spliced)
      if (auto Sp = Spliced->find(Idx.Files[File]); Sp != Spliced->end())
        Off = static_cast<unsigned>(splicedToOriginal(Sp->second, Off));
    return true;
  }

  /// Is Name written at Off of File? (Nodes the compiler made have a
  /// location but not the text.)
  bool spelled(unsigned File, unsigned Off, llvm::StringRef Name) {
    if (Name.empty())
      return false;
    return llvm::StringRef(Idx.Texts[File]).substr(Off, Name.size()).equals_insensitive(Name);
  }

  static SymKind kindOf(const Decl *D) {
    switch (D->getKind()) {
    case Decl::DK_Program: return SymKind::Program;
    case Decl::DK_Unit: return SymKind::Unit;
    case Decl::DK_Var: {
      auto *V = llvm::cast<VarDecl>(D);
      return V->getVarKind() == VarDecl::Variable ? SymKind::Var : SymKind::Param;
    }
    case Decl::DK_Const:
      // an enumeration's value has no initializer in the tree
      return !llvm::cast<ConstDecl>(D)->getInit() && llvm::cast<ConstDecl>(D)->getType()
                 ? SymKind::EnumMember
                 : SymKind::Const;
    case Decl::DK_Type: {
      auto *TD = llvm::cast<TypeDecl>(D);
      switch (TD->getTypeSpec() ? TD->getTypeSpec()->getKind() : TypeSpec::TS_Named) {
      case TypeSpec::TS_Class: return SymKind::Class;
      case TypeSpec::TS_Record: return SymKind::Record;
      case TypeSpec::TS_Interface: return SymKind::Interface;
      case TypeSpec::TS_Enum: return SymKind::Enum;
      default: return SymKind::Type;
      }
    }
    case Decl::DK_Field: return SymKind::Field;
    case Decl::DK_Routine: {
      auto *R = llvm::cast<RoutineDecl>(D);
      if (R->getMethodKind() == MethodKind::Constructor) return SymKind::Constructor;
      return R->isMethod() ? SymKind::Method : SymKind::Routine;
    }
    case Decl::DK_Property: return SymKind::Property;
    case Decl::DK_Label: return SymKind::Label;
    default: return SymKind::Var;
    }
  }

  std::string detailOf(const Decl *D, unsigned File, unsigned NameBegin) {
    llvm::StringRef T = Idx.Texts[File];
    std::string Name = D->getName().Spelling.str();
    auto TypeName = [](const Type *Ty) { return Ty ? Ty->getName() : std::string("?"); };
    switch (D->getKind()) {
    case Decl::DK_Program: return "program " + Name;
    case Decl::DK_Unit: return "unit " + Name;
    case Decl::DK_Routine: {
      // from the keyword before the (qualified) name
      size_t B = NameBegin;
      while (B > 0 && (isWordChar(T[B - 1]) || T[B - 1] == '.'))
        --B;
      size_t K = B;
      while (K > 0 && (T[K - 1] == ' ' || T[K - 1] == '\t'))
        --K;
      size_t KS = K;
      while (KS > 0 && isWordChar(T[KS - 1]))
        --KS;
      llvm::StringRef Kw = T.slice(KS, K);
      static const char *Words[] = {"procedure", "function", "constructor",
                                    "destructor", "operator", "iterator"};
      for (const char *W : Words)
        if (Kw.equals_insensitive(W))
          return collapse(Kw) + " " + headerFrom(T, B, true);
      return headerFrom(T, B, true);
    }
    case Decl::DK_Var: {
      auto *V = llvm::cast<VarDecl>(D);
      const char *K = V->getVarKind() == VarDecl::Variable ? "var"
                      : V->getVarKind() == VarDecl::VarParam ? "var parameter"
                      : V->getVarKind() == VarDecl::ConstParam ? "const parameter"
                                                               : "parameter";
      return std::string("(") + K + ") " + Name + ": " + TypeName(V->getType());
    }
    case Decl::DK_Field:
      return "(field) " + Name + ": " + TypeName(llvm::cast<FieldDecl>(D)->getType());
    case Decl::DK_Property:
      return "(property) " + Name + ": " + TypeName(llvm::cast<PropertyDecl>(D)->getType());
    case Decl::DK_Const: {
      auto *C = llvm::cast<ConstDecl>(D);
      if (!C->getInit() && C->getType())
        return "(enum member) " + Name + ": " + TypeName(C->getType());
      return "const " + headerFrom(T, NameBegin, true);
    }
    case Decl::DK_Type: {
      std::string H = headerFrom(T, NameBegin, true);
      return "type " + H;
    }
    case Decl::DK_Label: return "label " + Name;
    default: return Name;
    }
  }

  /// The symbol for D, made if it is new; -1 for what has no place in a file
  /// (predeclared names, nodes the compiler made).
  int symbolFor(Decl *D) {
    if (!D || D->isPredeclared() || !D->getName().isValid())
      return -1;
    unsigned File, Off;
    llvm::StringRef Sp = D->getName().Spelling;
    // the name's own location; the declaration's may be its keyword's
    SourceLocation NameLoc = D->getName().Loc.isValid() ? D->getName().Loc : D->getLocation();
    if (!locate(NameLoc, File, Off) || !spelled(File, Off, Sp)) {
      if (getenv("P3_LSP_DEBUG"))
        fprintf(stderr, "symbolFor: %s kind %d not at its location (name loc %d, loc %d)\n",
                Sp.str().c_str(), (int)D->getKind(), (int)D->getName().Loc.isValid(),
                (int)D->getLocation().isValid());
      return -1;
    }
    auto Key = std::make_pair(File, Off);
    auto It = SymAt.find(Key);
    if (It != SymAt.end())
      return static_cast<int>(It->second);
    Symbol S;
    S.Name = Sp.str();
    S.Kind = kindOf(D);
    S.File = File;
    S.NameBegin = Off;
    S.NameEnd = Off + static_cast<unsigned>(Sp.size());
    S.Begin = S.NameBegin;
    S.End = S.NameEnd; // containers grow to what they contain (extend)
    llvm::StringRef T = Idx.Texts[File];
    S.Detail = detailOf(D, File, Off);
    if (S.Kind != SymKind::Param) // (a parameter is on its routine's line)
      S.Doc = docAbove(T, Off);
    unsigned N = static_cast<unsigned>(Idx.Symbols.size());
    Idx.Symbols.push_back(std::move(S));
    SymAt[Key] = N;
    return static_cast<int>(N);
  }

  void extend(int Sym, SourceLocation EndLoc) {
    if (Sym < 0 || !EndLoc.isValid())
      return;
    unsigned File, Off;
    if (!locate(EndLoc, File, Off))
      return;
    Symbol &S = Idx.Symbols[Sym];
    if (File == S.File && Off > S.End)
      S.End = Off;
  }

  /// A declaration in the outline, under Parent.
  int define(Decl *D, int Parent) {
    int S = symbolFor(D);
    if (S < 0)
      return -1;
    Symbol &Sym = Idx.Symbols[S];
    if (!Sym.InOutline) {
      Sym.InOutline = true;
      Sym.Parent = Parent;
    }
    return S;
  }

  /// A declaration the tree keeps only as a name (an enumeration's value).
  void defineName(const Identifier &Id, SymKind Kind, const std::string &Detail, int Parent) {
    unsigned File, Off;
    if (!locate(Id.Loc, File, Off) || !spelled(File, Off, Id.Spelling))
      return;
    auto Key = std::make_pair(File, Off);
    auto It = SymAt.find(Key);
    unsigned N;
    if (It == SymAt.end()) {
      Symbol S;
      S.Name = Id.Spelling.str();
      S.File = File;
      S.NameBegin = Off;
      S.NameEnd = Off + static_cast<unsigned>(Id.Spelling.size());
      S.Begin = S.NameBegin;
      S.End = S.NameEnd;
      N = static_cast<unsigned>(Idx.Symbols.size());
      Idx.Symbols.push_back(std::move(S));
      SymAt[Key] = N;
    } else
      N = It->second;
    Symbol &S = Idx.Symbols[N];
    S.Kind = Kind;
    S.Detail = Detail;
    if (!S.InOutline) {
      S.InOutline = true;
      S.Parent = Parent;
    }
  }

  /// A hint at Loc plus Add bytes.
  void hint(SourceLocation Loc, size_t Add, const std::string &Label, bool PadLeft, bool IsType) {
    unsigned File, Off;
    if (!Loc.isValid() || !locate(Loc, File, Off))
      return;
    InlayHint H;
    H.File = File;
    H.Offset = Off + static_cast<unsigned>(Add);
    H.Label = Label;
    H.PadLeft = PadLeft;
    H.IsType = IsType;
    Idx.Hints.push_back(std::move(H));
  }

  /// `: T` after a name written without a type.
  void typeHint(const VarDecl *V) {
    if (!V || V->getTypeSpec() || !V->getType() || !V->getName().isValid())
      return;
    std::string N = V->getType()->getName();
    if (N.empty() || N == "?")
      return;
    hint(V->getName().Loc, V->getName().Spelling.size(), ": " + N, false, true);
  }

  void ref(const Identifier &Id, Decl *D, const WithContext *W = nullptr) {
    if (!Id.isValid())
      return;
    if (OnRef)
      OnRef(Id, D);
    if (!D)
      return;
    int S = symbolFor(D);
    if (S < 0)
      return;
    unsigned File, Off;
    if (!locate(Id.Loc, File, Off) || !spelled(File, Off, Id.Spelling))
      return;
    llvm::StringRef Spelling = Id.Spelling;
    // unit.name: the unit's name, a use of the unit; then the name
    if (Id.Name.contains(UnitQualifierSeparator)) {
      size_t Dot = Spelling.rfind('.');
      if (Dot == llvm::StringRef::npos)
        return;
      if (UnitDecl *U = UnitByName.lookup(Id.Name.split(UnitQualifierSeparator).first)) {
        int US = symbolFor(U);
        uint64_t Key = (static_cast<uint64_t>(File) << 32) | Off;
        if (US >= 0 && RefAt.insert(Key).second)
          Idx.Refs.push_back({File, Off, Off + static_cast<unsigned>(Dot), static_cast<unsigned>(US), -1});
      }
      Off += static_cast<unsigned>(Dot) + 1;
      Spelling = Spelling.substr(Dot + 1);
    }
    uint64_t Key = (static_cast<uint64_t>(File) << 32) | Off;
    if (!RefAt.insert(Key).second)
      return;
    int With = -1;
    unsigned WF, WO;
    if (W && !W->IsSelf && W->Record && locate(W->Record->getRange().getBegin(), WF, WO) && WF == File)
      With = static_cast<int>(WO);
    Idx.Refs.push_back({File, Off, Off + static_cast<unsigned>(Spelling.size()),
                        static_cast<unsigned>(S), With});
  }

  // --- types ------------------------------------------------------------
  void type(TypeSpec *TS, int Parent = -1) {
    if (!TS)
      return;
    switch (TS->getKind()) {
    case TypeSpec::TS_Named: {
      auto *N = llvm::cast<NamedTypeSpec>(TS);
      for (size_t K = 0; K < N->getQualifierDecls().size(); ++K)
        ref(N->getQualifiers()[K], N->getQualifierDecls()[K]);
      ref(N->getName(), N->getDecl());
      break;
    }
    case TypeSpec::TS_Pointer: {
      auto *P = llvm::cast<PointerTypeSpec>(TS);
      ref(P->getTarget(), P->getTargetDecl());
      break;
    }
    case TypeSpec::TS_Tuple:
      for (const TupleElementSpec &E : llvm::cast<TupleTypeSpec>(TS)->getElements())
        type(E.Type);
      break;
    case TypeSpec::TS_Enum:
      for (Expr *N : llvm::cast<EnumTypeSpec>(TS)->getNumbers())
        if (N)
          expr(N);
      break;
    case TypeSpec::TS_Subrange: {
      auto *S = llvm::cast<SubrangeTypeSpec>(TS);
      expr(S->getLo());
      expr(S->getHi());
      break;
    }
    case TypeSpec::TS_Array: {
      auto *A = llvm::cast<ArrayTypeSpec>(TS);
      for (TypeSpec *I : A->getIndexes())
        type(I);
      type(A->getElement());
      break;
    }
    case TypeSpec::TS_Record: {
      auto *R = llvm::cast<RecordTypeSpec>(TS);
      fields(R->getFields(), Parent);
      for (Decl *M : R->getMembers())
        decl(M, Parent);
      for (const StaticAssert &A : R->getStaticAsserts())
        staticAssert(A);
      break;
    }
    case TypeSpec::TS_Routine: {
      auto *R = llvm::cast<RoutineTypeSpec>(TS);
      for (VarDecl *P : R->getParams()) {
        symbolFor(P); // (named in the type: a declaration, not in the outline)
        type(P->getTypeSpec());
      }
      type(R->getResult());
      break;
    }
    case TypeSpec::TS_String: expr(llvm::cast<StringTypeSpec>(TS)->getMaxLength()); break;
    case TypeSpec::TS_DynArray: type(llvm::cast<DynArrayTypeSpec>(TS)->getElement()); break;
    case TypeSpec::TS_Specialize: {
      auto *SS = llvm::cast<SpecializeTypeSpec>(TS);
      // (Sema does not keep what the generic's name is: the type of that name)
      ref(SS->getName(), TypeByName.lookup(SS->getName().Name));
      for (TypeSpec *A : SS->getArgs())
        type(A);
      break;
    }
    case TypeSpec::TS_Async: type(llvm::cast<AsyncTypeSpec>(TS)->getInner()); break;
    case TypeSpec::TS_OpenArray: type(llvm::cast<OpenArrayTypeSpec>(TS)->getElement()); break;
    case TypeSpec::TS_File: type(llvm::cast<FileTypeSpec>(TS)->getElement()); break;
    case TypeSpec::TS_Set: type(llvm::cast<SetTypeSpec>(TS)->getElement()); break;
    case TypeSpec::TS_Vector: {
      auto *V = llvm::cast<VectorTypeSpec>(TS);
      type(V->getElementType());
      expr(V->getCountExpr());
      break;
    }
    case TypeSpec::TS_Class: {
      auto *C = llvm::cast<ClassTypeSpec>(TS);
      type(C->getParentSpec());
      for (TypeSpec *I : C->getInterfaceSpecs())
        type(I);
      for (Decl *M : C->getMembers())
        decl(M, Parent);
      for (const StaticAssert &A : C->getStaticAsserts())
        staticAssert(A);
      break;
    }
    case TypeSpec::TS_Helper: {
      auto *H = llvm::cast<HelperTypeSpec>(TS);
      type(H->getExtended());
      for (Decl *M : H->getMembers())
        decl(M, Parent);
      break;
    }
    case TypeSpec::TS_Interface: {
      auto *I = llvm::cast<InterfaceTypeSpec>(TS);
      type(I->getParentSpec());
      for (Decl *M : I->getMembers())
        decl(M, Parent);
      break;
    }
    default: break;
    }
  }

  void fields(FieldList *FL, int Parent) {
    if (!FL)
      return;
    for (FieldDecl *F : FL->Fixed)
      decl(F, Parent);
    if (VariantPart *V = FL->Variant) {
      if (V->Tag)
        decl(V->Tag, Parent);
      type(V->TagTypeSpec);
      for (Variant *Var : V->Variants) {
        for (CaseLabel *L : Var->Labels) {
          expr(L->Lo);
          expr(L->Hi);
        }
        fields(Var->Fields, Parent);
      }
    }
  }

  // --- declarations -----------------------------------------------------
  bool InInterface = false; ///< a unit's interface: its routines are headings only

  void staticAssert(const StaticAssert &A) {
    expr(A.Cond);
    expr(A.Msg);
  }

  void block(Block *B, int Parent) {
    if (!B)
      return;
    for (Decl *D : B->getDecls())
      decl(D, Parent);
    for (const StaticAssert &A : B->getStaticAsserts())
      staticAssert(A);
    if (B->getBody())
      stmt(B->getBody());
  }

  void decl(Decl *D, int Parent) {
    if (!D)
      return;
    switch (D->getKind()) {
    case Decl::DK_Var: {
      auto *V = llvm::cast<VarDecl>(D);
      define(V, Parent);
      type(V->getTypeSpec());
      expr(V->getInit());
      expr(V->getDefault());
      expr(V->getAbsolute());
      break;
    }
    case Decl::DK_Const: {
      auto *C = llvm::cast<ConstDecl>(D);
      define(C, Parent);
      expr(C->getInit());
      break;
    }
    case Decl::DK_Type: {
      auto *T = llvm::cast<TypeDecl>(D);
      int S = define(T, Parent);
      if (T->getType())
        ClassDecl[T->getType()] = T;
      if (S >= 0)
        TypeByName.try_emplace(T->getName().Name, T);
      if (auto *ES = llvm::dyn_cast_or_null<EnumTypeSpec>(T->getTypeSpec()))
        for (const Identifier &V : ES->getNames())
          defineName(V, SymKind::EnumMember, "(enum member) " + V.Spelling.str() + ": " +
                                                 T->getName().Spelling.str(), S);
      type(T->getTypeSpec(), S);
      if (auto *CS = llvm::dyn_cast_or_null<ClassTypeSpec>(T->getTypeSpec());
          CS && CS->getParent().isValid())
        if (auto *CT = llvm::dyn_cast_or_null<ClassType>(T->getType()))
          ref(CS->getParent(), ClassDecl.lookup(CT->getParent()));
      if (T->getTypeSpec())
        extend(S, T->getTypeSpec()->getRange().getEnd());
      if (S >= 0 && Parent >= 0)
        extend(Parent, endOf(S));
      break;
    }
    case Decl::DK_Field: {
      auto *F = llvm::cast<FieldDecl>(D);
      define(F, Parent);
      type(F->getTypeSpec());
      break;
    }
    case Decl::DK_Property: {
      auto *P = llvm::cast<PropertyDecl>(D);
      define(P, Parent);
      type(P->getTypeSpec());
      ref(P->getReadName(), P->getRead());
      ref(P->getWriteName(), P->getWrite());
      for (VarDecl *A : P->getParams())
        type(A->getTypeSpec());
      expr(P->getIndexSpec());
      expr(P->getDefaultValue());
      break;
    }
    case Decl::DK_Routine: routine(llvm::cast<RoutineDecl>(D), Parent); break;
    case Decl::DK_Label: define(D, Parent); break;
    default: break;
    }
  }

  unsigned endOf(int S) { return Idx.Symbols[S].End; }
  /// Parent contains what ends at Off of its own file.
  void extend(int Sym, unsigned Off) {
    if (Sym >= 0 && Off > Idx.Symbols[Sym].End)
      Idx.Symbols[Sym].End = Off;
  }

  void routine(RoutineDecl *R, int Parent) {
    // An implementation of a declared routine or method is that
    // declaration's body, not a symbol of its own.
    RoutineDecl *Decl0 = R->getCanonical();
    bool Implements = Decl0 && Decl0 != R;
    int S = -1;
    if (Implements) {
      for (size_t I = 0; I < R->getParams().size() && I < Decl0->getParams().size(); ++I)
        ref(R->getParams()[I]->getName(), Decl0->getParams()[I]);
      ref(R->getName(), Decl0);
      if (R->getClassName().isValid())
        ref(R->getClassName(), ClassDecl.lookup(R->getClass()) ? ClassDecl.lookup(R->getClass())
                                                                : TypeByName.lookup(R->getClassName().Name));
    } else {
      S = define(R, Parent);
    }
    if (S >= 0) { // the heading: to its ';'
      unsigned End = Idx.Symbols[S].NameBegin;
      llvm::StringRef T = Idx.Texts[Idx.Symbols[S].File];
      int Depth = 0;
      for (size_t I = End; I < T.size() && I - End < 400; ++I) {
        if (T[I] == '(') ++Depth;
        else if (T[I] == ')') --Depth;
        else if (T[I] == ';' && Depth <= 0) { End = static_cast<unsigned>(I + 1); break; }
      }
      extend(S, End);
    }
    for (VarDecl *P : R->getParams()) {
      if (!Implements)
        define(P, S);
      type(P->getTypeSpec());
      expr(P->getDefault());
    }
    type(R->getResultTypeSpec());
    // (a heading in a unit's interface, or a method in its class, has the
    // body of its implementation, far from it: the range stays the heading's)
    bool OwnBody = Implements || (!InInterface && !R->isMethod() && !R->isForward());
    if (Block *B = R->getBody()) {
      bool Saved = InInterface;
      InInterface = false;
      block(B, Implements ? -1 : S);
      InInterface = Saved;
      if (B->getBody() && !Implements && OwnBody)
        extend(S, B->getBody()->getRange().getEnd());
    }
    // an override: the method of the parent class in the same virtual slot
    if (S >= 0 && R->isOverride() && R->getVMTIndex() >= 0)
      if (const ClassType *C = R->getClass(); C && C->getParent()) {
        auto VT = C->getParent()->getVTable();
        size_t Slot = static_cast<size_t>(R->getVMTIndex());
        if (Slot < VT.size() && VT[Slot] != R)
          Idx.Symbols[S].Overrides = symbolFor(VT[Slot]);
      }
    if (S >= 0 && Parent >= 0)
      extend(Parent, endOf(S));
    if (RoutineDecl *I = R->getImplementation(); I && I != R) {
      // a method declared in a class, implemented below
      ref(I->getName(), R);
      for (size_t K = 0; K < I->getParams().size() && K < R->getParams().size(); ++K)
        ref(I->getParams()[K]->getName(), R->getParams()[K]);
      if (I->getClassName().isValid())
        ref(I->getClassName(), ClassDecl.lookup(R->getClass()) ? ClassDecl.lookup(R->getClass())
                                                                : TypeByName.lookup(I->getClassName().Name));
      for (const Identifier &O : I->getOuterClassNames())
        (void)O;
    }
  }

  // --- statements -------------------------------------------------------
  void stmts(llvm::ArrayRef<Stmt *> L) {
    for (Stmt *S : L)
      stmt(S);
  }

  void stmt(Stmt *S) {
    if (!S)
      return;
    switch (S->getKind()) {
    case Stmt::SK_Empty:
      if (const StaticAssert *A = llvm::cast<EmptyStmt>(S)->getStaticAssert())
        staticAssert(*A);
      break;
    case Stmt::SK_Compound: stmts(llvm::cast<CompoundStmt>(S)->getBody()); break;
    case Stmt::SK_ProcCall: {
      auto *C = llvm::cast<ProcCallStmt>(S);
      if (C->getAsm()) {
        for (Expr *R : C->getAsm()->Refs)
          expr(R);
        break;
      }
      ref(C->getCallee(), C->getDecl(), C->getWith());
      expr(C->getCalleeValue());
      for (TypeSpec *T : C->getTypeArgs()) type(T);
      args(C->getArgs(), C->getDecl());
      break;
    }
    case Stmt::SK_Assign: {
      auto *A = llvm::cast<AssignStmt>(S);
      expr(A->getTarget());
      expr(A->getValue());
      break;
    }
    case Stmt::SK_If: {
      auto *I = llvm::cast<IfStmt>(S);
      expr(I->getCond()); stmt(I->getThen()); stmt(I->getElse());
      break;
    }
    case Stmt::SK_While: {
      auto *W = llvm::cast<WhileStmt>(S);
      expr(W->getCond()); stmt(W->getBody());
      break;
    }
    case Stmt::SK_Repeat: {
      auto *R = llvm::cast<RepeatStmt>(S);
      stmts(R->getBody()); expr(R->getCond());
      break;
    }
    case Stmt::SK_For: {
      auto *F = llvm::cast<ForStmt>(S);
      if (F->getInlineVar()) { define(F->getInlineVar(), -1); type(F->getInlineVar()->getTypeSpec()); }
      expr(F->getVar()); expr(F->getInit()); expr(F->getFinal()); stmt(F->getBody());
      break;
    }
    case Stmt::SK_ForIn: {
      auto *F = llvm::cast<ForInStmt>(S);
      if (F->getInlineVar()) { define(F->getInlineVar(), -1); type(F->getInlineVar()->getTypeSpec()); }
      expr(F->getVar()); expr(F->getCollection()); stmt(F->getBody());
      break;
    }
    case Stmt::SK_Case: {
      auto *C = llvm::cast<CaseStmt>(S);
      expr(C->getSelector());
      for (CaseArm *A : C->getArms()) {
        for (CaseLabel *L : A->getLabels()) { expr(L->Lo); expr(L->Hi); }
        expr(A->getGuard());
        stmt(A->getBody());
      }
      stmts(C->getElseBody());
      break;
    }
    case Stmt::SK_With: {
      auto *W = llvm::cast<WithStmt>(S);
      for (WithContext *C : W->getRecords()) expr(C->Record);
      stmt(W->getBody());
      break;
    }
    case Stmt::SK_IndirectCall: expr(llvm::cast<IndirectCallStmt>(S)->getCall()); break;
    case Stmt::SK_Labeled: {
      auto *L = llvm::cast<LabeledStmt>(S);
      ref(L->getLabel(), L->getDecl());
      stmt(L->getBody());
      break;
    }
    case Stmt::SK_Goto: {
      auto *G = llvm::cast<GotoStmt>(S);
      ref(G->getLabel(), G->getDecl());
      break;
    }
    case Stmt::SK_Try: {
      auto *T = llvm::cast<TryStmt>(S);
      stmts(T->getBody());
      for (ExceptHandler *H : T->getHandlers()) {
        if (H->getVar()) { define(H->getVar(), -1); }
        if (H->getClass())
          ref(H->getClassName(), ClassDecl.lookup(H->getClass()));
        stmt(H->getBody());
      }
      stmts(T->isFinally() ? T->getFinallyBody() : T->getExceptBody());
      break;
    }
    case Stmt::SK_Raise: {
      auto *R = llvm::cast<RaiseStmt>(S);
      expr(R->getObject()); expr(R->getAddress()); expr(R->getFrame());
      break;
    }
    case Stmt::SK_VarDecl: {
      auto *V = llvm::cast<VarDeclStmt>(S);
      for (VarDecl *D : V->getVars()) { define(D, -1); type(D->getTypeSpec()); typeHint(D); }
      expr(V->getInit());
      break;
    }
    case Stmt::SK_Expr: expr(llvm::cast<ExprStmt>(S)->getExpr()); break;
    case Stmt::SK_Scope: {
      auto *C = llvm::cast<ScopeStmt>(S);
      expr(C->getToken()); stmts(C->getBody());
      break;
    }
    case Stmt::SK_Yield: expr(llvm::cast<YieldStmt>(S)->getValue()); break;
    case Stmt::SK_Detached: {
      auto *D = llvm::cast<DetachedStmt>(S);
      expr(D->getHandler()); expr(D->getCall());
      break;
    }
    case Stmt::SK_Destructure: {
      auto *D = llvm::cast<DestructureStmt>(S);
      for (Expr *T : D->getTargets()) expr(T);
      for (VarDecl *V : D->getVars()) { define(V, -1); type(V->getTypeSpec()); }
      expr(D->getValue());
      break;
    }
    default: break;
    }
  }

  // --- expressions ------------------------------------------------------
  /// The arguments of a call; a named one (Y := 1) is the callee's parameter.
  void args(llvm::ArrayRef<Expr *> L, Decl *Callee) {
    auto *R = llvm::dyn_cast_or_null<RoutineDecl>(Callee);
    for (Expr *A : L) {
      if (auto *N = llvm::dyn_cast_or_null<NamedArgExpr>(A); N && R)
        for (VarDecl *P : R->getParams())
          if (P->getName().Name == N->getName().Name) {
            ref(N->getName(), P);
            break;
          }
      expr(A);
    }
  }

  void exprs(llvm::ArrayRef<Expr *> L) {
    for (Expr *E : L)
      expr(E);
  }

  void expr(Expr *E) {
    if (!E)
      return;
    if (OnExpr)
      OnExpr(E);
    if (RoutineDecl *Op = E->getConversion(); Op && E->getType() && E->getRange().isValid())
      hint(E->getRange().getEnd(), 0, "→ " + E->getType()->getName(), true, false);
    switch (E->getKind()) {
    case Expr::EK_NameRef: {
      auto *N = llvm::cast<NameRefExpr>(E);
      ref(N->getName(), N->getDecl(), N->getWith());
      break;
    }
    case Expr::EK_Paren: expr(llvm::cast<ParenExpr>(E)->getInner()); break;
    case Expr::EK_Move: expr(llvm::cast<MoveExpr>(E)->getOperand()); break;
    case Expr::EK_Unary: expr(llvm::cast<UnaryExpr>(E)->getOperand()); break;
    case Expr::EK_Binary: {
      auto *B = llvm::cast<BinaryExpr>(E);
      expr(B->getLHS()); expr(B->getRHS());
      break;
    }
    case Expr::EK_Call: {
      auto *C = llvm::cast<CallExpr>(E);
      ref(C->getCallee(), C->getDecl(), C->getWith());
      expr(C->getCalleeValue());
      for (TypeSpec *T : C->getTypeArgs()) type(T);
      args(C->getArgs(), C->getDecl());
      break;
    }
    case Expr::EK_Template: exprs(llvm::cast<TemplateExpr>(E)->getParts()); break;
    case Expr::EK_NamedArg: expr(llvm::cast<NamedArgExpr>(E)->getValue()); break;
    case Expr::EK_Formatted: {
      auto *F = llvm::cast<FormattedExpr>(E);
      expr(F->getValue()); expr(F->getWidth()); expr(F->getPrecision());
      break;
    }
    case Expr::EK_Index: {
      auto *I = llvm::cast<IndexExpr>(E);
      expr(I->getBase()); expr(I->getIndex());
      break;
    }
    case Expr::EK_Slice: {
      auto *S = llvm::cast<SliceExpr>(E);
      expr(S->getBase()); expr(S->getLo()); expr(S->getHi());
      break;
    }
    case Expr::EK_Field: {
      auto *F = llvm::cast<FieldExpr>(E);
      expr(F->getBase());
      ref(F->getField(), F->getMember());
      for (TypeSpec *T : F->getTypeArgs()) type(T);
      break;
    }
    case Expr::EK_Deref: expr(llvm::cast<DerefExpr>(E)->getBase()); break;
    case Expr::EK_SetCtor:
      for (const SetElement &El : llvm::cast<SetCtorExpr>(E)->getElements()) { expr(El.Lo); expr(El.Hi); }
      break;
    case Expr::EK_Tuple: exprs(llvm::cast<TupleExpr>(E)->getElements()); break;
    case Expr::EK_Await: expr(llvm::cast<AwaitExpr>(E)->getOperand()); break;
    case Expr::EK_Propagate:
      expr(llvm::cast<PropagateExpr>(E)->getOperand());
      break;
    case Expr::EK_Spawn: expr(llvm::cast<SpawnExpr>(E)->getCall()); break;
    case Expr::EK_Cond: {
      auto *C = llvm::cast<CondExpr>(E);
      expr(C->getCond()); expr(C->getThen()); expr(C->getElse());
      break;
    }
    case Expr::EK_Case: {
      auto *C = llvm::cast<CaseExpr>(E);
      expr(C->getSelector());
      for (CaseArm *A : C->getArms()) {
        for (CaseLabel *L : A->getLabels()) { expr(L->Lo); expr(L->Hi); }
        expr(A->getGuard());
        expr(A->getValue());
      }
      expr(C->getElseValue());
      break;
    }
    case Expr::EK_SafeNav: {
      auto *S = llvm::cast<SafeNavExpr>(E);
      expr(S->getBase()); expr(S->getAccess());
      break;
    }
    case Expr::EK_Coalesce: {
      auto *C = llvm::cast<CoalesceExpr>(E);
      expr(C->getLeft()); expr(C->getRight());
      break;
    }
    case Expr::EK_AddrOf: {
      auto *A = llvm::cast<AddrOfExpr>(E);
      if (RoutineDecl *L = A->getLambda())
        for (VarDecl *P : L->getParams())
          typeHint(P);
      expr(A->getOperand());
      break;
    }
    case Expr::EK_Aggregate: {
      auto *RT = llvm::dyn_cast_or_null<RecordType>(E->getType());
      for (AggregateElement *A : llvm::cast<AggregateExpr>(E)->getElements()) {
        if (RT)
          ref(A->Field, RT->findField(A->Field.Name));
        expr(A->Value);
      }
      break;
    }
    case Expr::EK_WithCopy: {
      auto *W = llvm::cast<WithCopyExpr>(E);
      expr(W->getBase());
      for (size_t K = 0; K < W->getElements().size(); ++K) {
        AggregateElement *A = W->getElements()[K];
        if (K < W->getFields().size())
          ref(A->Field, W->getFields()[K]);
        expr(A->Value);
      }
      break;
    }
    case Expr::EK_Inherited: {
      auto *I = llvm::cast<InheritedExpr>(E);
      ref(I->getName(), I->getMethod());
      break;
    }
    case Expr::EK_IndirectCall: {
      auto *I = llvm::cast<IndirectCallExpr>(E);
      expr(I->getCallee()); exprs(I->getArgs());
      break;
    }
    default: break;
    }
  }

  void uses(llvm::ArrayRef<Identifier> L) {
    for (const Identifier &U : L) {
      auto It = UnitByName.find(U.Name);
      if (It != UnitByName.end())
        ref(U, It->second);
    }
  }

  void root(Decl *R) {
    int S = define(R, -1);
    if (auto *P = llvm::dyn_cast<ProgramDecl>(R)) {
      uses(P->getUses());
      block(P->getBlock(), S);
      if (P->getBlock() && P->getBlock()->getBody())
        extend(S, P->getBlock()->getBody()->getRange().getEnd());
    } else if (auto *U = llvm::dyn_cast<UnitDecl>(R)) {
      uses(U->getInterfaceUses());
      uses(U->getImplementationUses());
      InInterface = true;
      block(U->getInterface(), S);
      InInterface = false;
      block(U->getImplementation(), S);
      for (Block *B : {U->getInterface(), U->getImplementation()})
        if (B && B->getBody())
          extend(S, B->getBody()->getRange().getEnd());
    }
  }
};

} // namespace

std::unique_ptr<SymbolIndex> lsp::buildIndex(const AnalysisView &V) {
  auto Idx = std::make_unique<SymbolIndex>();
  if (!V.UnitDirs.empty()) {
    Idx->LibraryDir = overlayKey(V.UnitDirs.back());
    for (size_t I = 0; I + 1 < V.UnitDirs.size(); ++I)
      Idx->SearchDirs.push_back(overlayKey(V.UnitDirs[I]));
  }
  Builder B(V.SM, *Idx);
  B.Spliced = &V.Spliced;
  for (UnitDecl *U : V.Units)
    B.UnitByName[U->getName().Name] = U;
  if (auto *U = llvm::dyn_cast<UnitDecl>(V.Root))
    B.UnitByName[U->getName().Name] = U;
  for (UnitDecl *U : V.Units)
    B.root(U);
  B.root(V.Root);
  std::stable_sort(Idx->Refs.begin(), Idx->Refs.end(), [](const Reference &A, const Reference &B) {
    return std::make_pair(A.File, A.Begin) < std::make_pair(B.File, B.Begin);
  });
  std::stable_sort(Idx->Hints.begin(), Idx->Hints.end(), [](const InlayHint &A, const InlayHint &B) {
    return std::make_pair(A.File, A.Offset) < std::make_pair(B.File, B.Offset);
  });
  Idx->Hints.erase(std::unique(Idx->Hints.begin(), Idx->Hints.end(),
                               [](const InlayHint &A, const InlayHint &B) {
                                 return A.File == B.File && A.Offset == B.Offset && A.Label == B.Label;
                               }),
                   Idx->Hints.end());
  return Idx;
}

namespace {
void walk(const AnalysisView &V, Builder &B) {
  for (UnitDecl *U : V.Units)
    B.UnitByName[U->getName().Name] = U;
  if (auto *U = llvm::dyn_cast<UnitDecl>(V.Root))
    B.UnitByName[U->getName().Name] = U;
  for (UnitDecl *U : V.Units)
    B.root(U);
  B.root(V.Root);
}
} // namespace

void lsp::forEachExpr(const AnalysisView &V, llvm::function_ref<void(Expr *)> Fn) {
  SymbolIndex Scratch;
  Builder B(V.SM, Scratch);
  B.OnExpr = Fn;
  walk(V, B);
}

void lsp::forEachRef(const AnalysisView &V,
                     llvm::function_ref<void(const Identifier &, Decl *)> Fn) {
  SymbolIndex Scratch;
  Builder B(V.SM, Scratch);
  B.OnRef = Fn;
  walk(V, B);
}

SymKind lsp::kindOfDecl(const Decl *D) { return Builder::kindOf(D); }

void lsp::dumpIndex(const SymbolIndex &Idx, llvm::raw_ostream &OS) {
  // the start of each line of each file, to find a line by bisection
  std::vector<std::vector<unsigned>> Starts(Idx.Texts.size());
  for (size_t F = 0; F < Idx.Texts.size(); ++F) {
    Starts[F].push_back(0);
    for (size_t I = 0; I < Idx.Texts[F].size(); ++I)
      if (Idx.Texts[F][I] == '\n')
        Starts[F].push_back(static_cast<unsigned>(I + 1));
  }
  auto Where = [&](unsigned File, unsigned Off) {
    const std::vector<unsigned> &St = Starts[File];
    auto It = std::upper_bound(St.begin(), St.end(), Off);
    unsigned Line = static_cast<unsigned>(It - St.begin());
    unsigned Col = 1 + Off - *(It - 1);
    return (llvm::sys::path::filename(Idx.Files[File]) + ":" + llvm::Twine(Line) + ":" +
            llvm::Twine(Col)).str();
  };
  static const char *Kinds[] = {"program", "unit", "routine", "method", "constructor", "var", "param",
                                "const", "type", "class", "record", "interface", "enum",
                                "enummember", "field", "property", "label"};
  for (const Symbol &S : Idx.Symbols) {
    OS << "def " << Kinds[static_cast<int>(S.Kind)] << " " << S.Name << " "
       << Where(S.File, S.NameBegin);
    if (S.Parent >= 0 && S.InOutline)
      OS << " in " << Idx.Symbols[S.Parent].Name;
    OS << " | " << S.Detail;
    if (!S.Doc.empty()) {
      std::string D = S.Doc;
      std::replace(D.begin(), D.end(), '\n', '/');
      OS << " | " << D;
    }
    OS << "\n";
  }
  for (const Reference &R : Idx.Refs)
    OS << "ref " << Where(R.File, R.Begin) << " "
       << llvm::StringRef(Idx.Texts[R.File]).slice(R.Begin, R.End) << " -> "
       << Where(Idx.Symbols[R.Sym].File, Idx.Symbols[R.Sym].NameBegin) << "\n";
}
