// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Parser.h - Recursive-descent Pascal parser -----------------*- C++ -*-===//
//
// Grammar accepted so far (M8):
//
//   program     = "program" ident [ "(" identList ")" ] ";" block "." .
//   block       = { constPart | typePart | varPart | routineDecl } compound .
//                 (ISO: in that order, each part at most once; TP: any order)
//   constPart   = "const" ident "=" constExpr ";" { ident "=" constExpr ";" } .
//   typePart    = "type" ident "=" type ";" { ident "=" type ";" } .
//   varPart     = "var" identList ":" type ";" { identList ":" type ";" } .
//   routineDecl = ("procedure" ident [params] | "function" ident [params]
//                 [":" typeIdent]) ";" ( "forward" | block ) ";" .
//   params      = "(" ["var"] identList ":" typeIdent { ";" ... } ")" .
//
//   type        = simpleType | ["packed"] (arrayType | recordType) .
//   simpleType  = typeIdent | "(" identList ")" | constExpr ".." constExpr .
//   arrayType   = "array" "[" simpleType { "," simpleType } "]" "of" type .
//   recordType  = "record" fieldList "end" .
//   fieldList   = [ identList ":" type { ";" identList ":" type } ]
//                 [ ";" variantPart ] [ ";" ] .
//   variantPart = "case" [ ident ":" ] typeIdent "of"
//                 caseLabels ":" "(" fieldList ")" { ";" ... } .
//
//   statement   = [ assignment | procCall | compound | if | while | repeat
//                 | for | case | with ] .
//   assignment  = designator ":=" expression .
//   designator  = ident { "[" expression { "," expression } "]" | "." ident } .
//   with        = "with" designator { "," designator } "do" statement .
//   (if/while/repeat/for/case: see M5 notes in the implementation)
//
//   expression  = simpleExpr [ relOp simpleExpr ] .
//   simpleExpr  = [ "+" | "-" ] term { addOp term } .
//   term        = factor { mulOp factor } .
//   factor      = unsignedNumber | string | designator | ident "(" args ")"
//               | "(" expression ")" | "not" factor .
//
// Error recovery: report, then skip to a synchronizing token (';', 'end',
// 'begin', ...) and continue. Constructs from later milestones are reported
// as "not supported yet" rather than as confusing syntax errors.
//
//===----------------------------------------------------------------------===//
#ifndef P3_PARSE_PARSER_H
#define P3_PARSE_PARSER_H

#include "p3/AST/AST.h"
#include "p3/Basic/Directives.h"
#include "p3/Basic/LangOptions.h"
#include "p3/Lexer/Token.h"

#include "llvm/ADT/SmallVector.h"
#include "llvm/ADT/StringMap.h"

#include <functional>
#include <initializer_list>
#include <optional>

namespace p3 {

class ASTContext;
class DiagnosticsEngine;
class Lexer;

/// The tokens of a generic routine (objfpc), parsed again for each
/// specialization, and the lexer switches in effect where it was declared.
struct GenericTokens {
  llvm::ArrayRef<Token> Tokens;
  bool LongStrings = false, AdvancedRecords = false, CorbaInterfaces = false,
       InlineOn = false, TypeHelpers = false, DelphiMode = false,
       ScopedEnums = false,
       RaceChecks = false, NullSafe = false, NilPointers = false,
       ResultSwitch = false, OutSwitch = false, DefaultParamsSwitch = false;
  unsigned PackRecords = 0;
  /// A generic type's: the next of its method implementations (a list
  /// that starts at the type's tokens), or null.
  GenericTokens *NextMethod = nullptr;
  /// A method implementation's: the attributes written before it, which are
  /// not among its tokens ([NoInline]); its specializations have them too.
  llvm::ArrayRef<Attribute> Attributes;
};

class Parser {
  Lexer &Lex;
  DiagnosticsEngine &Diags;
  ASTContext &Ctx;
  const LangOptions &LangOpts;

  /// Nesting of expressions, statements and types being parsed. Deeper
  /// than MaxNesting is a fatal error (instead of a stack overflow).
  unsigned Nesting = 0;
  static constexpr unsigned MaxNesting = 256;
  /// Enters one nesting level; false (after a fatal error) if too deep.
  bool enterNesting();
  /// The levels at which the parser calls itself without enterNesting
  /// ('not' and sign chains, 'else if', nested routines): at most
  /// MaxTreeDepth, as in the checker.
  unsigned TreeDepth = 0;
  bool enterTreeLevel();
  Expr *parseOperand();

  Token Tok;                  ///< current lookahead token
  Token PeekTok;              ///< the token after Tok, if HasPeek
  /// The tokens after PeekTok that peekAt has read.
  llvm::SmallVector<Token, 4> Ahead;
  /// Generic routines: the tokens consumed are recorded here; or tokens are
  /// replayed from a generic's instead of being lexed.
  llvm::SmallVectorImpl<Token> *Recording = nullptr;
  const GenericTokens *Replay = nullptr;
  size_t ReplayPos = 0;
  /// Parsing a generic routine: type parameters may follow its name
  /// (GenericTypeParams receives them).
  bool ParsingGeneric = false;
  /// In an `ensures` or an `invariant`: `old(x)` is the value at the
  /// routine's start.
  bool InEnsures = false;
  bool atContract();
  enum class LoopBody { None, While, For };
  LoopBody AtLoopBody = LoopBody::None; ///< the next `begin` is a loop's
  bool atLoopClause();
  void parseLoopClauses(llvm::SmallVectorImpl<Stmt *> &Body, LoopBody Loop);
  bool parseContract(llvm::SmallVectorImpl<RoutineDecl::Contract> &Contracts);
  /// The generic types declared so far, by name: a method implementation
  /// for one of them (TList.Add) is a template.
  llvm::StringMap<TypeDecl *> GenericTypes;
  /// specialize TList<integer>.Create in an expression: the type is given
  /// a hidden name ($spec1 = specialize TList<integer>), declared in the
  /// block being parsed, which gets these declarations when it ends.
  /// (Also the hidden routines of lambdas, $lambda1: see parseLambda.)
  llvm::SmallVector<Decl *, 4> HiddenTypeDecls;
  /// The static asserts parsed in the declaration parts being parsed; a block
  /// takes those from its mark (takeStaticAsserts).
  llvm::SmallVector<StaticAssert, 4> PendingAsserts;
  llvm::ArrayRef<StaticAssert> takeStaticAsserts(size_t Mark);
  bool startsStaticAssert();
  void parseStaticAssert(llvm::ArrayRef<Decl *> Before);
  /// `static assert(Cond [, Msg])`, without the ';'; false after an error.
  bool parseStaticAssertHead(StaticAssert &A);
  /// The static asserts at this point of a record or class body, added to
  /// Asserts.
  void parseMemberAsserts(llvm::SmallVectorImpl<StaticAssert> &Asserts);
  unsigned HiddenTypes = 0;
  unsigned HiddenLambdas = 0;
  Expr *parseLambda();
  GenericTokens *captureSwitches();
  TypeDecl *parseTypeDecl(bool InMembers, bool Generic);
  bool mergePartial(TypeDecl *Later, llvm::SmallVectorImpl<Decl *> &Decls);
  TypeSpec *parseSpecializeType();
  llvm::ArrayRef<Identifier> GenericTypeParams;
  /// The `where` clauses of the generic being parsed (GenericTypeParams'
  /// constraints).
  llvm::ArrayRef<TypeConstraint> GenericConstraints;
  /// declared(NAME) in $IF: the used units' names (their own, and those of
  /// their interfaces), given the units of the uses clauses read since the
  /// last call and the unit being parsed (if any); set by the driver.
  std::function<std::vector<std::string>(llvm::ArrayRef<Identifier>,
                                         llvm::StringRef)>
      UsedUnitNames;
  llvm::SmallVector<Identifier, 4> PendingUses;
  llvm::StringRef UnitName;
  /// unit.name: Name (a used unit's, if the program has no name of its own
  /// that hides it) followed by '.' and an identifier
  /// becomes one identifier "unit.name", which Scope::lookup resolves in
  /// that unit's interface. False after a syntax error.
  bool qualifyName(Identifier &Name);
  /// A type's name, whose first identifier is Name: [unit.]name, qualified
  /// by the classes or records that enclose it (TOuter.TInner; they go to
  /// Qualifiers, outermost first, and Name is the last one). Everything that
  /// takes such a name reads it here. False after a syntax error.
  bool qualifyTypeName(Identifier &Name,
                       llvm::SmallVectorImpl<Identifier> &Qualifiers);
  /// The longest name of a used unit that starts with First, whose next token
  /// is peekAt(At), and has a '.' after it: Unit, and At the token after it.
  bool findUnitName(llvm::StringRef First, size_t &At, std::string &Unit);
  void loadPendingUses();
  /// declared(NAME): Name is declared from here on.
  void declareName(const Identifier &Name);
  void nextToken(Token &T);
  // The lexer's switches (a replayed generic's: as where it was declared).
  bool longStrings() const;
  bool advancedRecords() const;
  bool typeHelpers() const;
  bool delphiMode() const;
  bool raceChecks() const;
  /// `shared` or `isolated` before a variable's or field's type (objfpc).
  RaceQualifier parseRaceQualifier();
  bool scopedEnums() const;
  unsigned packRecords() const;
  bool resultSwitch() const;
  bool outSwitch() const;
  bool defaultParamsSwitch() const;
  bool corbaInterfaces() const;
  bool inlineOn() const;
  bool startsGeneric();
  /// The word of a section that is not reserved (`threadvar` or
  /// `resourcestring`): it is one where a declaration starts and a name
  /// follows it.
  bool startsWordSection(llvm::StringRef Word);
  bool startsWordSection();
  bool startsSpecialize();
  RoutineDecl *parseGenericRoutine(bool HeadingOnly);
  /// The type parameters of a generic and the '>' after them, the '<' being
  /// consumed: `T, U` or, with constraints, `T: class; U, V: record` (into
  /// GenericTypeParams and GenericConstraints). False if there is no '>'.
  bool parseTypeParamList();
  /// class, record, constructor, IFoo<T>   (into C); false after an error
  bool parseConstraints(TypeConstraint &C);
  /// The '>' that ends type parameters or arguments: also the first half of
  /// a `>=`, whose '=' becomes the current token.
  bool expectTypeListEnd(llvm::StringRef Context);
  /// `where` starts a constraint clause here (objfpc).
  bool startsWhere();
  /// where T: class, constructor, IFoo<T>   (adds to GenericConstraints)
  void parseWhereClause();
  /// `generic [class] function M<T>(...)` in a class (objfpc).
  RoutineDecl *parseGenericMethodHeading(bool InRecord = false);
  /// In a class's or interface's heading: a type's name (Spec: null, or the
  /// named type if classes enclose it: TOuter.TInner, Name the last name), or
  /// (objfpc) `specialize TGen<...>` (Spec, Name its generic's name).
  bool parseHeadingType(Identifier &Name, TypeSpec *&Spec, llvm::StringRef What);
  /// specialize Name<T1, ...>, after which a call's arguments may follow.
  bool parseSpecialization(Identifier &Name,
                           llvm::SmallVectorImpl<TypeSpec *> &TypeArgs);
  bool parseTypeArgs(llvm::SmallVectorImpl<TypeSpec *> &TypeArgs);
  bool HasPeek = false;
  SourceLocation PrevTokEnd;  ///< end of the last consumed token
  /// The body of a lambda that copies everything it uses ([=]): the names
  /// consumed (not after a '.'), or null. LastKind: the last token consumed.
  std::vector<Identifier> *LambdaNames = nullptr;
  tok::TokenKind LastKind = tok::unknown;

  // Token helpers
  SourceLocation consumeToken();
  void noteConsumed(); ///< records the current token as consumed
  const Token &peekToken();
  /// The token I places after Tok (0: Tok itself).
  const Token &peekAt(size_t I);
  bool tryConsume(tok::TokenKind K);
  /// If the current token is K, consume it. Otherwise report
  /// "expected 'K' <Context>" right after the previous token and return false.
  bool expect(tok::TokenKind K, llvm::StringRef Context);
  /// Skips tokens until one of Stop (not consumed) or EOF.
  void skipUntil(std::initializer_list<tok::TokenKind> Stop);
  static std::string describe(tok::TokenKind K);
  Identifier makeIdentifier(const Token &T) const;
  Identifier makeLabel(const Token &T) const;
  /// Consumes an identifier into Out, or reports "expected <What>".
  bool expectIdentifier(Identifier &Out, llvm::StringRef What);
  bool parseIdentList(llvm::SmallVectorImpl<Identifier> &Names,
                      llvm::StringRef What);
  void unsupported(llvm::StringRef What);

  bool startsStatement() const;
  bool startsDeclarationPart() const;
  bool isIdentifierNamed(llvm::StringRef Name) const;
  /// The value of a typed constant: an expression or (TP) an aggregate.
  Expr *parseTypedConstValue();

  // Declarations
  Block *parseBlock(bool InRoutine = false);
  bool AsmBody = false; ///< the block parsed last is asm ... end
  /// Declaration parts; InInterface: routine headings without bodies.
  void parseDeclarations(llvm::SmallVectorImpl<Decl *> &Decls, bool InInterface);
  bool parseUsesClause(llvm::SmallVectorImpl<Identifier> &Uses);
  /// The parts after the first of a name with dots (Acme.Net.Http) are added
  /// to Name and Spelling, each after a '.' if there is something before it.
  bool parseDottedName(std::string &Name, std::string &Spelling);
  /// A unit's name, in a uses clause or its heading; System.SysUtils is unit
  /// sysutils.
  bool parseUnitName(Identifier &Unit);
  /// InMembers: a section of a class or advanced record, which ends at a
  /// visibility word (private, public, ...).
  void parseConstPart(llvm::SmallVectorImpl<Decl *> &Decls, bool InMembers = false);
  void parseTypePart(llvm::SmallVectorImpl<Decl *> &Decls, bool InMembers = false);
  bool isVisibilityWord() const;
  /// A type name, qualified by enclosing classes (objfpc): TOuter.TInner.
  TypeSpec *parseNamedType();
  void parseResourceStrings(llvm::SmallVectorImpl<Decl *> &Decls);
  void parseVarPart(llvm::SmallVectorImpl<Decl *> &Decls);
  RoutineDecl *parseRoutineDecl(bool HeadingOnly = false);
  RoutineDecl *parseRoutineDeclImpl(bool HeadingOnly);
  /// InRecord: in an advanced record (`static` allowed); RecordClassMethod:
  /// a record's class method, which must be `static`.
  RoutineDecl *parseMethodHeading(bool InRecord = false,
                                  bool RecordClassMethod = false);
  /// Advanced records (objfpc): `class operator +(...): T;` in a record, the
  /// operator's name (`operator+`), and `class operator TR.+(...)` ... body.
  RoutineDecl *parseOperatorHeading();
  /// `class constructor Name;` / `class destructor Name;` in a class or an
  /// advanced record (after `class`).
  RoutineDecl *parseClassInitHeading();
  bool ParsingClassInit = false; ///< in parseRoutineDecl: `class constructor`
  /// Makes R a class constructor or destructor (a static class procedure).
  void markClassInit(RoutineDecl *R, ClassInitKind K);
  bool parseInlineDirective(SourceLocation Loc);
  /// Free Pascal's hint directives (Decl::HintFlag): written after a
  /// declaration's type or value (Separated: after a routine's or
  /// property's `;`, each one followed by `;`).
  struct Hints {
    unsigned char Flags = 0;
    llvm::StringRef Message;
  };
  unsigned char hintFlagOf(const Token &T) const;
  Hints parseHints();
  bool parseSeparatedHint(Hints &H);
  /// `views A, B;` after a heading: the parameters a returned span may view.
  bool atViewsClause();
  bool atInvalidatesClause();
  bool parseInvalidatesClause(llvm::SmallVectorImpl<Identifier> &Names);
  bool parseViewsClause(llvm::SmallVectorImpl<Identifier> &Names);
  /// Attributes (`[Name]`, `[Name(args)]`) before a declaration, collected
  /// until the declaration they belong to is made.
  using AttrList = llvm::SmallVector<Attribute, 2>;
  bool parseAttributes(AttrList &Out);
  AttrList CarriedAttrs; ///< read by a type part, for the routine after it
  llvm::ArrayRef<Attribute> takeAttributes(AttrList &Pending);
  void attachAttributes(AttrList &Pending, llvm::ArrayRef<Decl *> Ds);
  /// A calling convention word (cdecl, stdcall) at Tok, or Default.
  CallConv callConvOf(const Token &T) const;
  /// Consumes the calling convention word at Tok into CC (warning if one
  /// was already given).
  void takeCallConv(CallConv &CC);
  bool parseOperatorName(Identifier &Name);
  RoutineDecl *parseOperatorDecl(bool HeadingOnly);
  PropertyDecl *parsePropertyDecl();
  /// Close: tok::r_paren, or tok::r_square for an array property's indexes.
  bool parseFormalParams(llvm::SmallVectorImpl<VarDecl *> &Params,
                         tok::TokenKind Close = tok::r_paren);

  // Types
  TypeSpec *parseType();
  TypeSpec *parseTypeImpl();
  TypeSpec *parseSimpleType();
  TypeSpec *parseTypeIdentifier(llvm::StringRef Context);
  TypeSpec *parseArrayType(SourceLocation Start, bool Packed);
  TypeSpec *parseRecordType(SourceLocation Start, bool Packed);
  TypeSpec *parseRecordTypeBody(SourceLocation Start, bool Packed);
  bool startsUnion();
  TypeSpec *parseUnionType(SourceLocation Start);
  TypeSpec *parseAdvancedRecord(SourceLocation Start, SourceLocation RecordLoc,
                                bool Packed);
  /// parseFieldList skipped to the record's `end` after an error.
  bool RecordBodySkipped = false;
  TypeSpec *parseClassType(SourceLocation Start);
  TypeSpec *parseInterfaceType(SourceLocation Start);
  /// After `type` (`record`), at `helper`: a type (record) helper (objfpc).
  TypeSpec *parseTypeHelper(SourceLocation Start, bool Record = false);
  bool parseClassVarNames(llvm::SmallVectorImpl<Decl *> &Members,
                          Visibility Vis);
  /// (Asserts: where a record's body takes static asserts.)
  FieldList *parseFieldList(
      tok::TokenKind Close,
      llvm::SmallVectorImpl<StaticAssert> *Asserts = nullptr);
  VariantPart *parseVariantPart(tok::TokenKind Close);

  // Statements
  CompoundStmt *parseCompoundStmt();
  /// Parses statements separated by ';' up to (not including) Terminator
  /// (or Alt, if given: the body of a try statement ends at `except` or
  /// `finally`). OpenLoc/OpenWord name the construct for "to match this
  /// ..." notes.
  RoutineDecl *parseFinalization();
  void parseStatementSequence(llvm::SmallVectorImpl<Stmt *> &Body,
                              tok::TokenKind Terminator,
                              SourceLocation OpenLoc, llvm::StringRef OpenWord,
                              tok::TokenKind Alt = tok::eof);
  Stmt *parseStatement();
  Stmt *parseStatementImpl();
  bool startsCheckedBlock();
  bool startsDefer();
  void rejectAutoFreeField();
  Stmt *parseCheckedBlock();
  bool startsCheckedExpr();
  Expr *parseCheckedExpr();
  bool startsUnsafeBlock();
  Stmt *parseUnsafeBlock();
  bool startsUnsafeExpr();
  Expr *parseUnsafeExpr();
  bool isAsyncWord(llvm::StringRef W);
  Stmt *parseAsyncStatement();
  bool startsAwaitExpr();
  bool startsSpawnExpr();
  Expr *parseAwaitExpr();
  Expr *parseSpawnExpr();
  Stmt *parseScopeStmt();
  Stmt *parseDetachedStmt();
  Stmt *parseForAwait(SourceLocation ForLoc);
  TypeSpec *parseAsyncType();
  TypeSpec *parseTypeIdentifierImpl(llvm::StringRef Context);
  TypeSpec *nullableSuffix(TypeSpec *TS);
  bool nullSafe() const;
  bool nilPointers() const;
  bool startsIteratorType();
  bool startsYieldStmt();
  Stmt *parseYieldStmt();
  void setCheckedSwitches(SourceLocation L, bool Checked,
                          CheckDirectives::State &Before,
                          CheckDirectives::State &WrapBefore);
  void setUnsafeSwitches(SourceLocation L,
                         CheckDirectives::State &UnsafeBefore,
                         CheckDirectives::State &PtrMathBefore,
                         CheckDirectives::State &TypedBefore);
  void restoreUnsafeSwitches(SourceLocation L,
                             CheckDirectives::State UnsafeBefore,
                             CheckDirectives::State PtrMathBefore,
                             CheckDirectives::State TypedBefore);
  Stmt *parseAssignmentOrCall();
  Stmt *finishDesignatorStmt(SourceLocation Start, Expr *Target);
  /// The statement starting with a designator being parsed: its tokens so
  /// far (for += -= *= /=, which read the designator again), or null.
  llvm::SmallVectorImpl<Token> *StmtTokens = nullptr;
  /// A designator statement, with StmtTokens recording its tokens.
  template <typename ParseFn> Stmt *recordingDesignator(ParseFn Parse);
  bool isAssignOp() const;
  /// Target := Value, or Target op= Value (Free Pascal's C operators:
  /// Target := Target op (Value), Target parsed again from StmtTokens).
  Stmt *parseAssignment(SourceLocation Start, Expr *Target);
  /// The designator of Toks parsed again (as a factor).
  Expr *reparseDesignator(llvm::ArrayRef<Token> Toks);
  Expr *parseInherited();
  Stmt *parseVarDeclStmt();
  Stmt *parseDestructure(SourceLocation Start, llvm::ArrayRef<Expr *> Targets,
                         llvm::ArrayRef<VarDecl *> Vars);
  TypeSpec *parseTupleType(bool Always);
  /// The values of an enumeration from the current token to its ')', after
  /// the ones in Names (which have no numbers).
  TypeSpec *parseEnumValues(SourceLocation Start, bool Scoped,
                            llvm::SmallVectorImpl<Identifier> &Names);
  Stmt *parseIfStmt();
  Stmt *parseWhileStmt();
  Stmt *parseRepeatStmt();
  /// Whole: it is the body of a routine.
  Stmt *parseAsmStmt(bool Whole = false);
  /// A directive of a routine whose body is an asm block (`assembler`,
  /// `nostackframe`, `ms_abi_default`, ...) at Tok, or `register`, which
  /// changes nothing.
  struct AsmDirectives {
    SourceLocation Assembler, NoFrame;
    AsmBlock::ABIKind ABI = AsmBlock::PlatformABI;
  };
  bool parseAsmDirective(AsmDirectives &D, CallConv &CC);
  Stmt *parseForStmt();
  Stmt *parseCaseStmt();
  Stmt *parseWithStmt();
  Stmt *parseTryStmt();
  Stmt *parseRaiseStmt();
  bool isOnHandler() const;
  void diagNoGoto();
  CaseLabel *parseCaseLabel(bool AllowRange);
  Expr *parseConstant();
  bool isCaseElse() const;
  /// "(" param { "," param } ")" -- AllowFormat permits e:w:p (write/writeln).
  bool parseActualParams(llvm::SmallVectorImpl<Expr *> &Args, bool AllowFormat);

  // Expressions
  /// First: the first operand, already parsed (or null).
  Expr *parseExpression(Expr *First = nullptr);
  Expr *parseExpressionImpl(Expr *First);
  /// First: the expression's first factor, already parsed (no sign).
  Expr *parseSimpleExpression(Expr *First = nullptr);
  Expr *parseTerm(Expr *First = nullptr);
  Expr *parseFactor();
  /// Applies `[...]` and `.field` selectors to Base.
  Expr *parseSelectors(Expr *Base);
  Expr *parseWithCopy(Expr *Base);
  /// Is the token the start of a template string?
  bool atTemplate() const {
    return Tok.is(tok::template_head) ||
           (Tok.is(tok::string_literal) && Tok.isTemplate());
  }
  bool parseTemplateParts(llvm::SmallVectorImpl<Expr *> &Texts,
                          llvm::SmallVectorImpl<Expr *> &Values);
  Expr *parseTemplate();
  bool parseTemplateArgs(llvm::SmallVectorImpl<Expr *> &Args);
  /// ident { selector }
  Expr *parseDesignator();
  std::optional<BinaryOp> peekRelOp() const;
  std::optional<BinaryOp> peekAddOp() const;
  std::optional<BinaryOp> peekMulOp() const;

public:
  Parser(Lexer &Lex, DiagnosticsEngine &Diags, ASTContext &Ctx);

  /// A specialization of generic routine G: its declaration parsed again
  /// from its tokens (an ordinary routine, named as G).
  RoutineDecl *reparseGeneric(const RoutineDecl *G);
  /// A specialization of generic type G: its declaration parsed again (an
  /// ordinary type declaration, named as G), and in Methods the
  /// implementations of its methods.
  TypeDecl *reparseGenericType(const TypeDecl *G,
                               llvm::SmallVectorImpl<Decl *> &Methods);
  Lexer &getLexer() { return Lex; }
  ~Parser();
  /// Makes declared(NAME) in $IF see the used units' declarations (F
  /// loads the units named and returns their names).
  void enableDeclared(
      std::function<std::vector<std::string>(llvm::ArrayRef<Identifier>,
                                             llvm::StringRef)>
          F);

  /// Parses a whole program. Always returns a (possibly partial) AST;
  /// check the DiagnosticsEngine for errors.
  ProgramDecl *parseProgram();

  /// Parses a unit file (Turbo/FPC). Returns null on a fatal syntax error.
  UnitDecl *parseUnit();

  /// Does the input start with `unit` (a unit file, Turbo/FPC)?
  bool startsWithUnit() const { return Tok.is(tok::kw_unit); }
};

} // namespace p3

#endif // P3_PARSE_PARSER_H
