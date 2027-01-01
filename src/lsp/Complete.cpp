// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#include "p3/LSP/Complete.h"
#include "p3/AST/AST.h"
#include "p3/AST/Type.h"
#include "p3/Basic/SourceManager.h"
#include "p3/Driver/Driver.h"
#include "p3/LSP/Analysis.h"
#include "p3/Sema/Sema.h"

#include "llvm/ADT/DenseSet.h"
#include "llvm/ADT/StringSet.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/Path.h"

#include <algorithm>

using namespace p3;
using namespace p3::lsp;

namespace {

std::string typeName(const Type *T) { return T ? T->getName() : std::string("?"); }

const char *paramPrefix(const VarDecl *P) {
  switch (P->getVarKind()) {
  case VarDecl::VarParam: return "var ";
  case VarDecl::ConstParam: return "const ";
  default: return "";
  }
}

/// Add(a: integer; var b: string): integer, with the range of each parameter.
std::string routineLabel(const RoutineDecl *R, std::vector<std::pair<unsigned, unsigned>> *Params) {
  std::string L = R->getName().Spelling.str();
  if (R->getParams().empty() && !R->hasParamList()) {
    // no parentheses: none to show
  } else {
    L += "(";
    bool First = true;
    for (const VarDecl *P : R->getParams()) {
      if (!First)
        L += "; ";
      First = false;
      unsigned B = static_cast<unsigned>(L.size());
      L += paramPrefix(P) + P->getName().Spelling.str() + ": " + typeName(P->getType());
      if (Params)
        Params->push_back({B, static_cast<unsigned>(L.size())});
    }
    L += ")";
  }
  if (R->isFunction() && R->getResultType())
    L += ": " + typeName(R->getResultType());
  return L;
}

std::string describe(const Decl *D) {
  switch (D->getKind()) {
  case Decl::DK_Routine: {
    auto *R = llvm::cast<RoutineDecl>(D);
    const char *Kw = R->getMethodKind() == MethodKind::Constructor  ? "constructor "
                     : R->getMethodKind() == MethodKind::Destructor ? "destructor "
                     : R->isFunction()                               ? "function "
                                                                     : "procedure ";
    return Kw + routineLabel(R, nullptr);
  }
  case Decl::DK_Var: return typeName(llvm::cast<VarDecl>(D)->getType());
  case Decl::DK_Field: return typeName(llvm::cast<FieldDecl>(D)->getType());
  case Decl::DK_Property: return typeName(llvm::cast<PropertyDecl>(D)->getType());
  case Decl::DK_Const: return typeName(llvm::cast<ConstDecl>(D)->getType());
  case Decl::DK_Type: return D->isPredeclared() ? "" : "type";
  case Decl::DK_Unit: return "unit";
  default: return "";
  }
}

struct Collector {
  CompletionResult &Out;
  llvm::StringSet<> Seen;
  /// Members of a class are listed as seen from code in Inside (a method's
  /// class) of module Module (the file's program or unit); not when Module is
  /// null.
  const ClassType *Inside = nullptr;
  const void *Module = nullptr;

  /// May code here use member M of class Owner?
  bool visible(const Decl *M, const ClassType *Owner) const {
    if (!Module)
      return true;
    bool SameModule = Owner->getModule() == Module;
    bool Descendant = Inside && Inside->inheritsFrom(Owner);
    switch (M->getVisibility()) {
    case Visibility::Public:
    case Visibility::Published: return true;
    case Visibility::Protected: return SameModule || Descendant;
    case Visibility::Private: return SameModule;
    case Visibility::StrictProtected: return Descendant;
    case Visibility::StrictPrivate: return Inside == Owner;
    }
    return true;
  }

  void add(const Decl *D) {
    if (!D || !D->getName().isValid())
      return;
    llvm::StringRef N = D->getName().Spelling;
    if (N.empty() || N.starts_with("$") || N.starts_with("__p3c") || (!isalpha((unsigned char)N[0]) && N[0] != '_'))
      return;
    if (!Seen.insert(N.lower()).second)
      return; // (the nearer one hides it)
    CompletionItem I;
    I.Label = N.str();
    I.Kind = kindOfDecl(D);
    I.Detail = describe(D);
    Out.Items.push_back(std::move(I));
  }

  void addName(llvm::StringRef Name, SymKind K, const std::string &Detail) {
    if (Name.empty() || !Seen.insert(Name.lower()).second)
      return;
    Out.Items.push_back({Name.str(), K, Detail});
  }

  /// The values an enumeration declares.
  void enumValues(const TypeDecl *TD) {
    if (!TD || !TD->getType())
      return;
    if (auto *ET = llvm::dyn_cast<EnumType>(TD->getType()))
      if (auto *ES = llvm::dyn_cast_or_null<EnumTypeSpec>(TD->getTypeSpec());
          ES && !ES->isScoped())
        for (const ConstDecl *V : ET->getValues())
          add(V);
  }

  void block(const Block *B) {
    if (!B)
      return;
    for (const Decl *D : B->getDecls()) {
      add(D);
      if (auto *TD = llvm::dyn_cast<TypeDecl>(D))
        enumValues(TD);
    }
  }

  /// The members of a class, its ancestors' after.
  void classMembers(const ClassType *C) {
    for (const ClassType *Owner = C; Owner; Owner = Owner->getParent())
      for (const Decl *M : Owner->getMembers())
        if (visible(M, Owner))
          add(M);
  }

  void members(const Type *T) {
    if (!T)
      return;
    if (auto *PT = llvm::dyn_cast<PointerType>(T))
      T = PT->getPointee();
    if (!T)
      return;
    if (auto *CT = llvm::dyn_cast<ClassType>(T)) {
      classMembers(CT);
    } else if (auto *RT = llvm::dyn_cast<RecordType>(T)) {
      for (const FieldDecl *F : RT->getAllFields())
        add(F);
      if (const ClassType *M = RT->getMemberTable())
        classMembers(M);
    } else if (auto *IT = llvm::dyn_cast<InterfaceType>(T)) {
      for (; IT; IT = IT->getParent()) {
        for (const RoutineDecl *R : IT->getMethods())
          add(R);
        for (const PropertyDecl *P : IT->getProperties())
          add(P);
      }
    } else if (auto *ET = llvm::dyn_cast<EnumType>(T)) {
      for (const ConstDecl *V : ET->getValues()) // (a scoped enumeration, Color.Red)
        add(V);
    }
  }
};

unsigned offsetOf(const AnalysisView &V, SourceLocation L, llvm::StringRef File, bool &InFile) {
  InFile = false;
  FileID FID = V.SM.getFileID(L);
  if (!FID || overlayKey(V.SM.getFilename(FID)) != File)
    return 0;
  InFile = true;
  size_t Off = L.getPointer() - V.SM.getBufferData(FID).data();
  if (auto Sp = V.Spliced.find(File); Sp != V.Spliced.end()) // (the text as written)
    Off = splicedToOriginal(Sp->second, Off);
  return static_cast<unsigned>(Off);
}

/// The class a method belongs to (the implementation of one outside the class
/// has it on the declaration in the class).
const ClassType *classOf(const RoutineDecl *R) {
  if (const ClassType *C = R->getClass())
    return C;
  const RoutineDecl *Canon = R->getCanonical();
  return Canon ? Canon->getClass() : nullptr;
}

/// The routines (outermost first) whose text contains Offset.
void routinesAt(const AnalysisView &V, const CompletionRequest &Req, const Block *B,
                std::vector<const RoutineDecl *> &Chain) {
  if (!B)
    return;
  for (const Decl *D : B->getDecls()) {
    auto *R = llvm::dyn_cast<RoutineDecl>(D);
    if (!R || !R->getBody() || !R->getBody()->getBody())
      continue;
    bool In1, In2;
    unsigned Begin = offsetOf(V, R->getLocation(), Req.File, In1);
    unsigned End = offsetOf(V, R->getBody()->getBody()->getRange().getEnd(), Req.File, In2);
    if (In1 && In2 && Begin <= Req.Offset && Req.Offset <= End + 1) {
      Chain.push_back(R);
      routinesAt(V, Req, R->getBody(), Chain);
      return;
    }
  }
}

/// A declaration's block: a program's, a unit's two.
void moduleBlocks(const Decl *Root, std::vector<const Block *> &Out) {
  if (auto *P = llvm::dyn_cast<ProgramDecl>(Root))
    Out.push_back(P->getBlock());
  else if (auto *U = llvm::dyn_cast<UnitDecl>(Root)) {
    Out.push_back(U->getInterface());
    Out.push_back(U->getImplementation());
  }
}

void completeScope(const AnalysisView &V, const CompletionRequest &Req, CompletionResult &Out) {
  Collector C{Out, {}, nullptr, nullptr};
  std::vector<const Block *> Mods;
  moduleBlocks(V.Root, Mods);
  std::vector<const RoutineDecl *> Chain;
  for (const Block *B : Mods)
    routinesAt(V, Req, B, Chain);
  // innermost first: parameters and locals, the class of a method, outward
  for (auto It = Chain.rbegin(); It != Chain.rend(); ++It) {
    const RoutineDecl *R = *It;
    for (const VarDecl *P : R->getParams())
      C.add(P);
    if (R->isFunction())
      C.addName("Result", SymKind::Var, typeName(R->getResultType()));
    C.block(R->getBody());
    if (const ClassType *Cls = classOf(R)) {
      C.addName("Self", SymKind::Var, typeName(Cls));
      C.classMembers(Cls);
    }
  }
  for (const Block *B : Mods)
    C.block(B);
  for (const UnitDecl *U : V.Units)
    if (U != V.Root)
      C.block(U->getInterface());
  Sema S(V.Ctx, V.Diags, V.LangOpts);
  for (const Decl *D : S.standardDecls())
    C.add(D);
}

void completeMember(const AnalysisView &V, const CompletionRequest &Req, CompletionResult &Out) {
  Collector C{Out, {}, nullptr, V.Root};
  // in a method, the class's own private members are visible
  std::vector<const Block *> Mods;
  moduleBlocks(V.Root, Mods);
  std::vector<const RoutineDecl *> Chain;
  for (const Block *B : Mods)
    routinesAt(V, Req, B, Chain);
  for (auto It = Chain.rbegin(); It != Chain.rend() && !C.Inside; ++It)
    C.Inside = classOf(*It);
  Expr *Base = nullptr;
  forEachExpr(V, [&](Expr *E) {
    if (Base)
      return;
    if (auto *F = llvm::dyn_cast<FieldExpr>(E))
      if (F->getField().Spelling.equals_insensitive(Req.Placeholder))
        Base = F->getBase();
  });
  if (!Base)
    return;
  // unit.name
  if (auto *N = llvm::dyn_cast<NameRefExpr>(Base))
    if (auto *U = llvm::dyn_cast_or_null<UnitDecl>(N->getDecl())) {
      C.block(U->getInterface());
      return;
    }
  // TypeName.member: the type's members (class methods, constructors, ...)
  if (auto *N = llvm::dyn_cast<NameRefExpr>(Base))
    if (auto *TD = llvm::dyn_cast_or_null<TypeDecl>(N->getDecl())) {
      C.members(TD->getType());
      return;
    }
  C.members(Base->getType());
}

void completeSignature(const AnalysisView &V, const CompletionRequest &Req, CompletionResult &Out) {
  // The name written just before Offset: its use resolved to a routine.
  const RoutineDecl *Callee = nullptr;
  forEachRef(V, [&](const Identifier &Id, Decl *D) {
    bool In;
    unsigned B = offsetOf(V, Id.Loc, Req.File, In);
    if (!In || !D || B + Id.Spelling.size() != Req.Offset)
      return;
    if (auto *R = llvm::dyn_cast<RoutineDecl>(D))
      Callee = R;
  });
  if (!Callee)
    return;
  // its overloads: the chain from the first
  std::vector<const RoutineDecl *> All;
  for (const RoutineDecl *R = Callee->getCanonical() ? Callee->getCanonical() : Callee; R; R = R->getNextOverload())
    All.push_back(R);
  if (All.empty())
    All.push_back(Callee);
  for (const RoutineDecl *R : All) {
    SignatureInfo S;
    S.Label = routineLabel(R, &S.Params);
    Out.Signatures.push_back(std::move(S));
  }
  // the one written first is the one the call resolved to
  for (size_t I = 0; I < All.size(); ++I)
    if (All[I] == Callee || All[I] == Callee->getCanonical()) {
      std::swap(Out.Signatures[0], Out.Signatures[I]);
      break;
    }
}

/// The units `uses` can name: the .pas and .pp files of the directories it
/// searches (not this file itself).
void completeUses(const AnalysisView &V, const CompletionRequest &Req, CompletionResult &Out) {
  Collector C{Out, {}, nullptr, nullptr};
  std::string Self = llvm::sys::path::stem(Req.File).lower();
  for (const std::string &Dir : V.UnitDirs) {
    std::error_code EC;
    for (llvm::sys::fs::directory_iterator It(Dir, EC), End; !EC && It != End; It.increment(EC)) {
      llvm::StringRef Ext = llvm::sys::path::extension(It->path());
      if (!Ext.equals_insensitive(".pas") && !Ext.equals_insensitive(".pp"))
        continue;
      llvm::StringRef Stem = llvm::sys::path::stem(It->path());
      if (Stem.lower() == Self || Stem.empty() || !(isalpha((unsigned char)Stem[0]) || Stem[0] == '_'))
        continue;
      if (!Stem.consume_front_insensitive(Req.Placeholder) || Stem.empty())
        continue;
      C.addName(Stem, SymKind::Unit, "unit");
    }
  }
}

} // namespace

void lsp::complete(const AnalysisView &V, const CompletionRequest &Req, CompletionResult &Out) {
  Out.Answered = true;
  switch (Req.What) {
  case CompletionRequest::Scope: completeScope(V, Req, Out); break;
  case CompletionRequest::Member: completeMember(V, Req, Out); break;
  case CompletionRequest::Signature: completeSignature(V, Req, Out); break;
  case CompletionRequest::Uses: completeUses(V, Req, Out); break;
  }
  std::stable_sort(Out.Items.begin(), Out.Items.end(),
                   [](const CompletionItem &A, const CompletionItem &B) {
                     return llvm::StringRef(A.Label).compare_insensitive(B.Label) < 0;
                   });
}
