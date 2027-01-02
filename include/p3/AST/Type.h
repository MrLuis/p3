// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Type.h - Semantic types ------------------------------------*- C++ -*-===//
//
// Types as Sema understands them (as opposed to TypeSpec, which is how a type
// is *written*). Types live in the ASTContext arena. ISO Pascal uses name
// equivalence: every `array`/`record`/enumeration written in the source is a
// distinct type, so type identity is pointer identity.
//
//   simple:     integer types, real, boolean, char, enumerations, subranges
//               (Turbo/FPC adds int64, cardinal, byte, word, shortint and
//               smallint; longint is integer)
//   structured: arrays, records (with variant parts)
//   internal:   String (a string literal of length N), Error
//
// Pointers/sets (M9) and files (M10) come later.
//
//===----------------------------------------------------------------------===//
#ifndef P3_AST_TYPE_H
#define P3_AST_TYPE_H

#include "p3/Basic/SourceLocation.h"

#include "llvm/ADT/ArrayRef.h"
#include "llvm/ADT/StringRef.h"
#include "llvm/Support/Casting.h"

#include <cstdint>
#include <string>

namespace p3 {

class ConstDecl;
class Decl;
class FieldDecl;
class RoutineDecl;
class PropertyDecl;
class VarDecl;
struct FieldList;

/// A variant of a union: its name, and its payload's fields, which are
/// the NumFields fields of the record from field number FirstField (the
/// tag is field 0).
struct UnionVariant {
  llvm::StringRef Name;     ///< canonical lowercase, interned
  llvm::StringRef Spelling; ///< as written
  SourceLocation Loc;
  unsigned FirstField;
  unsigned NumFields;
};

class Type {
public:
  enum TypeKind {
    TK_Error,    ///< result of a failed check; suppresses follow-up errors
    TK_Integer,
    TK_Real,
    TK_Boolean,
    TK_Char,
    TK_Enum,
    TK_Subrange,
    TK_String,   ///< a string literal of length != 1
    TK_Array,
    TK_Record,
    TK_Pointer,  ///< ^T                                         (M9)
    TK_Nil,      ///< the type of `nil`, compatible with every pointer
    TK_Set,      ///< set of T (T's values must lie in 0..255)   (M9)
    TK_File,     ///< file of T, text                            (M10)
    TK_Routine,  ///< a procedural/functional parameter's type   (M10)
    TK_ShortString, ///< Turbo/FPC string[N]: length byte + N chars (M12)
    TK_AnsiString, ///< ansistring: a reference-counted pointer to chars
    TK_ArrayOfConst, ///< a parameter's `array of const`: TVarRec elements
    TK_OpenArray, ///< a parameter's `array of T`
    TK_DynArray, ///< a dynamic array (Turbo/FPC): a counted reference
    TK_Class,    ///< class ... end (objfpc): a reference to an object
    TK_ClassRef, ///< class of T (objfpc): a reference to a class (its VMT)
    TK_Interface, ///< interface ... end (objfpc): {object, method table}
    TK_Untyped,  ///< an untyped parameter's (Turbo/FPC `var x`, `const x`)
    TK_WideChar, ///< widechar (Turbo/FPC): a 16-bit character code
    TK_Task,     ///< async T (objfpc): a counted reference to a task
    TK_Token,    ///< TCancelToken (objfpc): a counted cancellation token
    TK_Iterator, ///< iterator T (objfpc): a counted reference to a generator
    TK_Vector,   ///< vector[N] of T (p3's own): SIMD lanes, elementwise
    TK_Span,     ///< TSpan<T> / TReadOnlySpan<T>: borrowed {data, count} view
  };

private:
  TypeKind Kind;
  llvm::StringRef DeclName; ///< first name given in a type declaration

protected:
  explicit Type(TypeKind K) : Kind(K) {}

public:
  TypeKind getKind() const { return Kind; }

  bool isError() const { return Kind == TK_Error; }
  bool isInteger() const { return Kind == TK_Integer; }
  bool isReal() const { return Kind == TK_Real; }
  /// A 32-bit real (single).
  bool isSingle() const;
  bool isBoolean() const { return Kind == TK_Boolean; }
  bool isChar() const { return Kind == TK_Char; }
  bool isWideChar() const { return Kind == TK_WideChar; }
  /// char or widechar after stripping subranges.
  bool isCharLike() const;
  bool isEnum() const { return Kind == TK_Enum; }
  bool isSubrange() const { return Kind == TK_Subrange; }
  bool isStringLiteral() const { return Kind == TK_String; }
  bool isArray() const { return Kind == TK_Array; }
  bool isRecord() const { return Kind == TK_Record; }
  bool isPointer() const { return Kind == TK_Pointer; }
  bool isNil() const { return Kind == TK_Nil; }
  bool isUntyped() const { return Kind == TK_Untyped; }
  bool isSet() const { return Kind == TK_Set; }
  bool isVector() const { return Kind == TK_Vector; }
  bool isFile() const { return Kind == TK_File; }
  bool isShortString() const { return Kind == TK_ShortString; }
  bool isAnsiString() const { return Kind == TK_AnsiString; }
  bool isArrayOfConst() const { return Kind == TK_ArrayOfConst; }
  bool isOpenArray() const { return Kind == TK_OpenArray; }
  bool isDynArray() const { return Kind == TK_DynArray; }
  bool isClass() const { return Kind == TK_Class; }
  bool isClassRef() const { return Kind == TK_ClassRef; }
  bool isInterface() const { return Kind == TK_Interface; }
  /// Anything that converts to a short string: short strings, ansistrings,
  /// string types, and chars (Turbo/FPC).
  bool isStringish() const;
  /// An ansistring, or a string constant of more than 255 characters: a
  /// short string cannot hold it, so what is made from it is an ansistring.
  bool isLongString() const;
  bool isTextFile() const;

  /// ISO 7185 6.4.2.1: integer, boolean, char, enumerations and subranges.
  bool isOrdinal() const {
    return Kind == TK_Integer || Kind == TK_Boolean || Kind == TK_Char ||
           Kind == TK_WideChar ||
           Kind == TK_Enum || Kind == TK_Subrange;
  }
  bool isSimple() const { return isOrdinal() || isReal(); }
  /// Types a function may return (ISO 6.6.2: simple or pointer; classes).
  bool isValidResultType() const {
    return isSimple() || isPointer() || isClass() || isClassRef() ||
           isInterface() || isAnsiString() || isDynArray() || isClosureType() ||
           Kind == TK_Task || Kind == TK_Token || Kind == TK_Iterator;
  }
  bool isTask() const { return Kind == TK_Task; }
  bool isIterator() const { return Kind == TK_Iterator; }
  bool isToken() const { return Kind == TK_Token; }
  bool isSpan() const { return Kind == TK_Span; }
  /// A `reference to` procedural type (objfpc).
  bool isClosureType() const;
  bool isStructured() const { return isArray() || isRecord() || isShortString(); }

  /// Integer-like after stripping subranges (an integer type or a subrange
  /// of one).
  bool isIntegerLike() const;
  /// Integer-like with a signed host type (integer, int64, shortint,
  /// smallint). Unsigned hosts are byte, word and cardinal.
  bool isSignedIntegerLike() const;
  /// integer, real, or a subrange of integer.
  bool isNumeric() const { return isIntegerLike() || isReal(); }

  /// Host type of a subrange (recursively); the type itself otherwise.
  Type *getBase();

  /// A string type: a string literal, or `packed array [1..n] of char`.
  bool isStringType() const;
  /// Number of chars of a string type.
  uint64_t getStringLength() const;

  llvm::StringRef getDeclName() const { return DeclName; }
  void setDeclName(llvm::StringRef N) {
    if (DeclName.empty())
      DeclName = N;
  }

  /// Name for diagnostics: the declared name if any, else a description
  /// such as "array [1..10] of integer".
  std::string getName() const;
};

/// The predeclared simple types and the error type.
class BuiltinType : public Type {
public:
  explicit BuiltinType(TypeKind K) : Type(K) {}
  static bool classof(const Type *T) {
    switch (T->getKind()) {
    case TK_Error: case TK_Integer: case TK_Real: case TK_Boolean: case TK_Char:
    case TK_WideChar:
    case TK_Nil: case TK_Untyped:
      return true;
    default:
      return false;
    }
  }
};

/// A predeclared integer type: integer (= longint, 32-bit signed), and in
/// --mode=tp also int64, cardinal, byte, word, shortint, smallint.
class IntegerType final : public BuiltinType {
  unsigned Bits;
  bool Signed;
  llvm::StringRef Name;

public:
  IntegerType(unsigned Bits, bool Signed, llvm::StringRef Name)
      : BuiltinType(TK_Integer), Bits(Bits), Signed(Signed), Name(Name) {}
  unsigned getBits() const { return Bits; }
  bool isSigned() const { return Signed; }
  llvm::StringRef getIntegerName() const { return Name; }
  static bool classof(const Type *T) { return T->getKind() == TK_Integer; }
};

/// real, double (64 bits) and single (32 bits): all of kind TK_Real, as the
/// integer types are all TK_Integer.
class RealType final : public BuiltinType {
  unsigned Bits;
  llvm::StringRef Name;

public:
  RealType(unsigned Bits, llvm::StringRef Name)
      : BuiltinType(TK_Real), Bits(Bits), Name(Name) {}
  unsigned getBits() const { return Bits; }
  llvm::StringRef getRealName() const { return Name; }
  static bool classof(const Type *T) { return T->getKind() == TK_Real; }
};

/// (red, green, blue) -- values 0..N-1.
class EnumType final : public Type {
  llvm::ArrayRef<ConstDecl *> Values; ///< as declared
  int64_t Lo = 0, Hi = -1; ///< the least and the greatest value
  bool Plain = true;       ///< the values are 0, 1, 2, ... in order

public:
  EnumType() : Type(TK_Enum) {}
  llvm::ArrayRef<ConstDecl *> getValues() const { return Values; }
  /// The values, and what follows from their numbers (which with explicit
  /// ones, (A = 5, B = 2), can be in any order, repeat, and be negative).
  void setValues(llvm::ArrayRef<ConstDecl *> V);
  int64_t getLo() const { return Lo; }
  int64_t getHi() const { return Hi; }
  bool isPlain() const { return Plain; }
  /// Is some number from First to Last no value's?
  bool hasGaps(int64_t First, int64_t Last) const;
  bool hasGaps() const { return hasGaps(Lo, Hi); }
  /// The least number of a value from V up; Hi + 1 if there is none.
  int64_t numberFrom(int64_t V) const;
  /// The (first) value whose number is V, or null.
  ConstDecl *valueOf(int64_t V) const;
  static bool classof(const Type *T) { return T->getKind() == TK_Enum; }
};

/// Lo..Hi of a host ordinal type.
class SubrangeType final : public Type {
  Type *Host;
  int64_t Lo, Hi;

public:
  SubrangeType(Type *Host, int64_t Lo, int64_t Hi)
      : Type(TK_Subrange), Host(Host), Lo(Lo), Hi(Hi) {}
  Type *getHost() const { return Host; }
  int64_t getLo() const { return Lo; }
  int64_t getHi() const { return Hi; }
  static bool classof(const Type *T) { return T->getKind() == TK_Subrange; }
};

/// A string literal of a given length (> 1); ISO treats it as a value of
/// `packed array [1..N] of char`.
class StringLiteralType final : public Type {
  uint64_t Length;

public:
  explicit StringLiteralType(uint64_t Length)
      : Type(TK_String), Length(Length) {}
  uint64_t getLength() const { return Length; }
  static bool classof(const Type *T) { return T->getKind() == TK_String; }
};

/// [packed] array [Index] of Element. Multi-dimensional arrays are nested:
/// array [A, B] of T == array [A] of array [B] of T.
class ArrayType final : public Type {
  Type *Index;
  Type *Element;
  bool Packed;
  bool BitPacked = false; ///< bitpacked (Free Pascal)

public:
  ArrayType(Type *Index, Type *Element, bool Packed)
      : Type(TK_Array), Index(Index), Element(Element), Packed(Packed) {}
  Type *getIndexType() const { return Index; }
  Type *getElementType() const { return Element; }
  bool isPacked() const { return Packed; }
  bool isBitPacked() const { return BitPacked; }
  void setBitPacked() { BitPacked = true; }
  /// A bitpacked array of ordinals: its elements take bitPackedWidth bits
  /// each, without addresses.
  bool hasBitElements() const { return BitPacked && Element->isOrdinal(); }
  static bool classof(const Type *T) { return T->getKind() == TK_Array; }
};

/// [packed] record ... end. The layout follows the FieldList tree (fixed
/// part, then an optional variant part whose variants overlay each other).
class ClassType;

class RecordType final : public Type {
  FieldList *Fields;
  llvm::ArrayRef<FieldDecl *> AllFields; ///< flattened, incl. variant fields
  bool Packed;
  bool BitPacked = false; ///< bitpacked (Free Pascal): ordinal fields take
                          ///< bitPackedWidth bits, without addresses
  bool ReadOnly = false;  ///< record readonly: its fields are set only at
                          ///< construction (an initializer, a constructor, with)
  bool MoveOnly = false;  ///< record moveonly: its values are moved, not
                          ///< copied (`move x`), and a copy is an error
  unsigned PackRecords = 0; ///< {$packrecords N} where declared
  /// An advanced record's (objfpc) member table: a ClassType that is not a
  /// type of values, holding the fields, methods, operators and properties
  /// (see ClassType::getRecord). Null for a plain record.
  ClassType *Members = nullptr;
  /// Its `class operator Finalize(var R: T)`, if declared: run on a value
  /// whose lifetime ends, before its fields are finalized (makes the
  /// record managed). Not run on a value an assignment overwrites (as in
  /// Free Pascal, only the fields are released).
  RoutineDecl *Finalizer = nullptr;
  /// `class operator AddRef(var R: T)`: run on each copy the compiler
  /// makes of a value, after its fields are copied. Without a Copy
  /// operator, assignments make such copies too, and then the value
  /// overwritten is finalized (Free Pascal calls neither there).
  RoutineDecl *AddRefOp = nullptr;
  /// `class operator Copy(constref Src: T; var Dst: T)`: does an
  /// assignment, all of it.
  RoutineDecl *CopyOp = nullptr;
  bool Tuple = false; ///< a tuple type: (integer, string)
  /// A union: field 0 of AllFields is the tag; the variants' payloads follow.
  llvm::ArrayRef<UnionVariant> Variants;
  bool Union = false;
  /// A union whose variants' payloads share one place after the tag: the
  /// field list its layout follows (the tag, then the variants as a variant
  /// part). Null: the payloads are laid end to end.
  FieldList *Overlay = nullptr;

public:
  bool isUnion() const { return Union; }
  bool isOverlaid() const { return Overlay != nullptr; }
  void setOverlay(FieldList *FL) { Overlay = FL; }
  /// The field list the layout follows.
  FieldList *getLayoutFieldList() const { return Overlay ? Overlay : Fields; }
  llvm::ArrayRef<UnionVariant> getVariants() const { return Variants; }
  void setUnion(llvm::ArrayRef<UnionVariant> V) {
    Union = true;
    Variants = V;
  }
  bool isMoveOnly() const { return MoveOnly; }
  void setMoveOnly() { MoveOnly = true; }
  RoutineDecl *getFinalizer() const { return Finalizer; }
  void setFinalizer(RoutineDecl *R) { Finalizer = R; }
  RoutineDecl *getAddRefOp() const { return AddRefOp; }
  void setAddRefOp(RoutineDecl *R) { AddRefOp = R; }
  RoutineDecl *getCopyOp() const { return CopyOp; }
  void setCopyOp(RoutineDecl *R) { CopyOp = R; }
  /// Has it a management operator (Finalize, AddRef or Copy)?
  bool hasManagementOp() const { return Finalizer || AddRefOp || CopyOp; }
  bool isTuple() const { return Tuple; }
  void setTuple() { Tuple = true; }
  RecordType(FieldList *Fields, llvm::ArrayRef<FieldDecl *> AllFields,
             bool Packed)
      : Type(TK_Record), Fields(Fields), AllFields(AllFields), Packed(Packed) {}
  FieldList *getFieldList() const { return Fields; }
  llvm::ArrayRef<FieldDecl *> getAllFields() const { return AllFields; }
  FieldDecl *findField(llvm::StringRef Name) const;
  bool isPacked() const { return Packed; }
  bool isBitPacked() const { return BitPacked; }
  void setBitPacked() { BitPacked = true; }
  bool isReadOnly() const { return ReadOnly; }
  void setReadOnly() { ReadOnly = true; }
  /// The largest alignment of its fields: 1 for a packed record, N under
  /// {$packrecords N} (as in Free Pascal); 0: the natural (C) layout.
  unsigned getFieldAlignment() const { return Packed ? 1 : PackRecords; }
  void setPackRecords(unsigned N) { PackRecords = N; }
  ClassType *getMemberTable() const { return Members; }
  void setMemberTable(ClassType *C) { Members = C; }
  static bool classof(const Type *T) { return T->getKind() == TK_Record; }
};

/// The bits an ordinal type T takes in a bitpacked record or array, as in
/// Free Pascal: an integer type's size, 1 for boolean, 8 for char, enough
/// for the largest value of an enumeration or a subrange (two's complement
/// for a subrange with negative values).
unsigned bitPackedWidth(Type *T);
/// Are values of ordinal type T sign-extended from bitPackedWidth bits?
bool bitPackedSigned(Type *T);

/// ^T. The pointee may be declared later in the same type section, so it is
/// filled in once known.
class PointerType final : public Type {
  Type *Pointee;
  bool Untyped = false;  ///< Turbo/FPC `pointer`
  bool TypedAddr = false; ///< @x under {$T+}: compatible with any ^Pointee

public:
  explicit PointerType(Type *Pointee, bool Untyped = false,
                       bool TypedAddr = false)
      : Type(TK_Pointer), Pointee(Pointee), Untyped(Untyped),
        TypedAddr(TypedAddr) {}
  bool isUntyped() const { return Untyped; }
  bool isTypedAddr() const { return TypedAddr; }
  Type *getPointee() const { return Pointee; }
  void setPointee(Type *T) { Pointee = T; }
  static bool classof(const Type *T) { return T->getKind() == TK_Pointer; }
};

/// set of Element. Element is null for the empty set `[]`, which is
/// compatible with every set type.
class SetType final : public Type {
  Type *Element;

public:
  explicit SetType(Type *Element) : Type(TK_Set), Element(Element) {}
  Type *getElementType() const { return Element; }
  bool isEmptySet() const { return Element == nullptr; }
  /// The bits a value of the set takes: bit i is member i. 32 when the
  /// element type's values are at most 31 (as in Free Pascal, and for the
  /// empty set), 64 when at most 63, else 256.
  unsigned getStorageBits() const;
  static bool classof(const Type *T) { return T->getKind() == TK_Set; }
};

/// file of Element; `text` is the predeclared file of char with lines.
class FileType final : public Type {
  Type *Element;
  bool IsText;

public:
  /// Element null (not text): an untyped `file` (Turbo/FPC), whose records
  /// are bytes of the size reset/rewrite give.
  FileType(Type *Element, bool IsText)
      : Type(TK_File), Element(Element), IsText(IsText) {}
  Type *getElementType() const { return Element; }
  bool isText() const { return IsText; }
  bool isUntyped() const { return !IsText && !Element; }
  static bool classof(const Type *T) { return T->getKind() == TK_File; }
};

/// string[MaxLen] (Turbo/FPC); `string` is string[255].
class ShortStringType final : public Type {
  unsigned MaxLen;

public:
  explicit ShortStringType(unsigned MaxLen)
      : Type(TK_ShortString), MaxLen(MaxLen) {}
  unsigned getMaxLength() const { return MaxLen; }
  static bool classof(const Type *T) { return T->getKind() == TK_ShortString; }
};

/// ansistring: reference counted, any length; `string` under {$H+}. Free
/// Pascal's AnsiString(N), with the code page N of its characters, is a type of
/// its own for each N (see ASTContext::getAnsiStringType).
class AnsiStringType final : public Type {
  unsigned CodePage;

public:
  /// Code pages with a meaning to the compiler (Free Pascal's CP_ constants).
  enum : unsigned {
    CP_Default = 0,  ///< AnsiString: the system's
    CP_UTF8 = 65001, ///< UTF8String
    CP_None = 65535, ///< RawByteString: whatever the string assigned to it has
  };
  explicit AnsiStringType(unsigned CodePage)
      : Type(TK_AnsiString), CodePage(CodePage) {}
  unsigned getCodePage() const { return CodePage; }
  /// Does the type say which code page its characters have?
  bool hasCodePage() const {
    return CodePage != CP_Default && CodePage != CP_None;
  }
  static bool classof(const Type *T) { return T->getKind() == TK_AnsiString; }
};

/// `array of T` as a variable's type (Turbo/FPC): indexed from 0, its length
/// set at run time; a variable holds a reference counted one.
class DynArrayType final : public Type {
  Type *Element;

public:
  explicit DynArrayType(Type *Element) : Type(TK_DynArray), Element(Element) {}
  Type *getElementType() const { return Element; }
  static bool classof(const Type *T) { return T->getKind() == TK_DynArray; }
};

/// async T / async (objfpc): a task, the call of an async routine, whose
/// result (when it ends) is a T, or nothing. A value is a counted reference
/// to the runtime's task (a pointer, nil for none).
class TaskType final : public Type {
  Type *Result; ///< null: async (no value)

public:
  explicit TaskType(Type *Result) : Type(TK_Task), Result(Result) {}
  Type *getResult() const { return Result; }
  static bool classof(const Type *T) { return T->getKind() == TK_Task; }
};

/// iterator T (objfpc): the call of an iterator routine, which produces T
/// values one at a time, its body running until the next yield when a
/// value is asked for. A value is a counted reference to the runtime's
/// generator (a pointer, nil for none).
class IteratorType final : public Type {
  Type *Element;
  bool Async; ///< async iterator T: its body may await, and it is consumed
              ///< with for await (a task's body, not a plain loop's)

public:
  explicit IteratorType(Type *Element, bool Async = false)
      : Type(TK_Iterator), Element(Element), Async(Async) {}
  Type *getElementType() const { return Element; }
  bool isAsync() const { return Async; }
  static bool classof(const Type *T) { return T->getKind() == TK_Iterator; }
};

/// TCancelToken (objfpc): a counted reference to a cancellation token (a
/// pointer; nil: a token never cancelled).
class TokenType final : public Type {
public:
  TokenType() : Type(TK_Token) {}
  static bool classof(const Type *T) { return T->getKind() == TK_Token; }
};

/// vector[N] of T (p3's own): N SIMD lanes of an ordinal or real element
/// type, elementwise operators, indexing reads and writes. A value type
/// (registers and stack slots): no reference counting, no elements.
class VectorType final : public Type {
  Type *Element;
  int64_t N;
  bool Scalable;

public:
  VectorType(Type *Element, int64_t N, bool Scalable = false)
      : Type(TK_Vector), Element(Element), N(N), Scalable(Scalable) {}
  Type *getElementType() const { return Element; }
  /// The lanes; of a scalable vector (`vector[*] of T`, SVE) the least it
  /// has: the real count is a multiple of it, known as the program runs.
  int64_t getCount() const { return N; }
  bool isScalable() const { return Scalable; }
  /// The same lane count (or minimum count) and kind of count.
  bool sameLanes(const VectorType *O) const {
    return N == O->N && Scalable == O->Scalable;
  }
  static bool classof(const Type *T) { return T->getKind() == TK_Vector; }
};

/// TSpan<T> / TReadOnlySpan<T>: a borrowed {data, count} slice view (value
/// type, scoped to locals/parameters).
class SpanType final : public Type {
  Type *Element;
  bool ReadOnly;

public:
  SpanType(Type *Element, bool ReadOnly)
      : Type(TK_Span), Element(Element), ReadOnly(ReadOnly) {}
  Type *getElementType() const { return Element; }
  bool isReadOnly() const { return ReadOnly; }
  static bool classof(const Type *T) { return T->getKind() == TK_Span; }
};

/// A parameter's `array of T` (Turbo/FPC): passed as a {data, count} pair.
class OpenArrayType final : public Type {
  Type *Element;

public:
  explicit OpenArrayType(Type *Element) : Type(TK_OpenArray), Element(Element) {}
  Type *getElementType() const { return Element; }
  static bool classof(const Type *T) { return T->getKind() == TK_OpenArray; }
};

/// A parameter's `array of const` (Turbo/FPC): a count and TVarRec elements.
class ArrayOfConstType final : public Type {
  Type *Element;

public:
  explicit ArrayOfConstType(Type *Element)
      : Type(TK_ArrayOfConst), Element(Element) {}
  Type *getElementType() const { return Element; }
  static bool classof(const Type *T) { return T->getKind() == TK_ArrayOfConst; }
};

/// The type of a procedural (Result == null) or functional parameter.
class RoutineType final : public Type {
  llvm::ArrayRef<VarDecl *> Params;
  Type *Result;
  bool CDecl; ///< 'cdecl' (see CallConv)
  bool OfObject; ///< `of object`: a method and its object
  /// `reference to` (objfpc): a closure. Its value is the same pair as a
  /// procedural value's, {function, static link}, but the link is null or
  /// a frame on the heap, reference counted: the type is managed.
  bool Reference;

public:
  RoutineType(llvm::ArrayRef<VarDecl *> Params, Type *Result,
              bool CDecl = false, bool OfObject = false,
              bool Reference = false)
      : Type(TK_Routine), Params(Params), Result(Result), CDecl(CDecl),
        OfObject(OfObject), Reference(Reference) {}
  bool isOfObject() const { return OfObject; }
  bool isReference() const { return Reference; }
  llvm::ArrayRef<VarDecl *> getParams() const { return Params; }
  Type *getResult() const { return Result; }
  bool isCDecl() const { return CDecl; }
  bool isFunction() const { return Result != nullptr; }
  static bool classof(const Type *T) { return T->getKind() == TK_Routine; }
};

/// class [(Parent)] ... end (objfpc). A value of a class type is a pointer
/// to an object: a block on the heap that starts with a pointer to its
/// class's VMT (virtual method table), followed by the fields of its
/// ancestors and its own. Forward declarations (`TFoo = class;`) create the
/// type undefined; the full declaration fills it in.
class InterfaceType;

/// An interface a class supports (listed by it or an ancestor): the methods
/// implementing the interface's methods, by slot.
struct InterfaceImpl {
  InterfaceType *Intf;
  llvm::ArrayRef<RoutineDecl *> Methods;
};

class ClassType final : public Type {
  ClassType *Parent = nullptr;          ///< null only for TObject
  llvm::ArrayRef<InterfaceImpl> Interfaces;
  llvm::ArrayRef<Decl *> Members;       ///< own members, in source order
  llvm::ArrayRef<FieldDecl *> AllFields; ///< ancestors' fields, then own
  llvm::ArrayRef<RoutineDecl *> VTable; ///< the virtual methods, by slot
  const void *Module = nullptr; ///< the program or unit declaring it
  bool Defined = false;
  RecordType *Record = nullptr; ///< see getRecord
  /// The class (or advanced record's member table) whose type section
  /// declares this one (objfpc nested types); null at program or unit level.
  ClassType *Outer = nullptr;
  /// A type helper's member table: the type it extends (Self's type).
  Type *HelperFor = nullptr;
  bool RecordHelper = false; ///< a record helper (not a type helper)
  /// Its class constructor and class destructor (not members), or null.
  RoutineDecl *ClassCtor = nullptr, *ClassDtor = nullptr;

public:
  ClassType() : Type(TK_Class) {}
  RoutineDecl *getClassConstructor() const { return ClassCtor; }
  RoutineDecl *getClassDestructor() const { return ClassDtor; }
  void setClassConstructor(RoutineDecl *R) { ClassCtor = R; }
  void setClassDestructor(RoutineDecl *R) { ClassDtor = R; }
  /// The advanced record whose member table this is, or null for a class.
  /// A member table has no parent, VMT or instances: its methods' Self is
  /// the record (by reference), and its class methods and operators have
  /// no Self.
  RecordType *getRecord() const { return Record; }
  void setRecord(RecordType *R) { Record = R; }
  ClassType *getOuter() const { return Outer; }
  bool isHelper() const { return HelperFor != nullptr; }
  Type *getHelperFor() const { return HelperFor; }
  void setHelperFor(Type *T) { HelperFor = T; }
  bool isRecordHelper() const { return RecordHelper; }
  void setRecordHelper() { RecordHelper = true; }
  /// "record helper" or "type helper", for diagnostics.
  llvm::StringRef helperKindName() const {
    return RecordHelper ? "record helper" : "type helper";
  }
  /// Is Self a reference to the value (an advanced record's, a helper's)?
  bool hasSelfByReference() const { return Record || HelperFor; }
  void setOuter(ClassType *C) { Outer = C; }
  ClassType *getParent() const { return Parent; }
  llvm::ArrayRef<Decl *> getMembers() const { return Members; }
  llvm::ArrayRef<FieldDecl *> getAllFields() const { return AllFields; }
  llvm::ArrayRef<RoutineDecl *> getVTable() const { return VTable; }
  const void *getModule() const { return Module; }
  bool isDefined() const { return Defined; }
  llvm::ArrayRef<InterfaceImpl> getInterfaces() const { return Interfaces; }
  void setInterfaces(llvm::ArrayRef<InterfaceImpl> I) { Interfaces = I; }
  /// Does the class list I (itself or through an ancestor)?
  const InterfaceImpl *findInterface(const InterfaceType *I) const {
    for (const InterfaceImpl &X : Interfaces)
      if (X.Intf == I)
        return &X;
    return nullptr;
  }
  void define(ClassType *P, llvm::ArrayRef<Decl *> M,
              llvm::ArrayRef<FieldDecl *> Fields,
              llvm::ArrayRef<RoutineDecl *> VT, const void *Mod) {
    Parent = P;
    Members = M;
    AllFields = Fields;
    VTable = VT;
    Module = Mod;
    Defined = true;
  }
  void setModule(const void *Mod) { Module = Mod; }
  /// The member Name declared in this class itself.
  Decl *findOwnMember(llvm::StringRef Name) const;
  /// The member Name of this class or its nearest ancestor declaring it;
  /// *Owner receives that class.
  Decl *findMember(llvm::StringRef Name, const ClassType **Owner = nullptr) const;
  /// Is this class C or a descendant of C?
  bool inheritsFrom(const ClassType *C) const;
  static bool classof(const Type *T) { return T->getKind() == TK_Class; }
};

/// interface [(Parent)] ... end (objfpc): methods by slot, the parent's
/// first. A value is {object, the object's class's method table for it}.
/// COM interfaces (the default; IUnknown and its descendants) are reference
/// counted: their objects are TInterfacedObjects, freed when the last
/// interface reference to them goes away. CORBA ones are not.
class InterfaceType final : public Type {
  InterfaceType *Parent = nullptr;
  bool COM = false;
  llvm::ArrayRef<RoutineDecl *> Methods;    ///< own, in source order
  llvm::ArrayRef<RoutineDecl *> AllMethods; ///< by slot
  llvm::ArrayRef<PropertyDecl *> Properties; ///< own (objfpc)
  const void *Module = nullptr;
  bool Defined = false;

public:
  InterfaceType() : Type(TK_Interface) {}
  InterfaceType *getParent() const { return Parent; }
  llvm::ArrayRef<RoutineDecl *> getMethods() const { return Methods; }
  /// Its own properties, read and written through its methods.
  llvm::ArrayRef<PropertyDecl *> getProperties() const { return Properties; }
  void setProperties(llvm::ArrayRef<PropertyDecl *> P) { Properties = P; }
  llvm::ArrayRef<RoutineDecl *> getAllMethods() const { return AllMethods; }
  const void *getModule() const { return Module; }
  bool isDefined() const { return Defined; }
  bool isCOM() const { return COM; }
  void setCOM(bool C) { COM = C; }
  void define(InterfaceType *P, llvm::ArrayRef<RoutineDecl *> M,
              llvm::ArrayRef<RoutineDecl *> All, const void *Mod) {
    Parent = P;
    Methods = M;
    AllMethods = All;
    Module = Mod;
    Defined = true;
  }
  /// Is this interface I or a descendant of I?
  bool inheritsFrom(const InterfaceType *I) const {
    for (const InterfaceType *X = this; X; X = X->Parent)
      if (X == I)
        return true;
    return false;
  }
  static bool classof(const Type *T) { return T->getKind() == TK_Interface; }
};

/// class of C (objfpc): its values are C and its descendants.
class ClassRefType final : public Type {
  ClassType *Of;

public:
  explicit ClassRefType(ClassType *Of) : Type(TK_ClassRef), Of(Of) {}
  ClassType *getClass() const { return Of; }
  static bool classof(const Type *T) { return T->getKind() == TK_ClassRef; }
};

/// Turbo/FPC: do L and R compare as short strings? (Two chars, or two ISO
/// string types of equal length, keep their own comparisons.)
inline bool needsStringCompare(Type *L, Type *R) {
  if (!L->isStringish() || !R->isStringish())
    return false;
  if (L->isCharLike() && R->isCharLike())
    return false; // compared as ordinals
  if (L->isStringType() && R->isStringType() &&
      L->getStringLength() == R->getStringLength())
    return false;
  return true;
}

/// True if T is, or contains, a file type (files cannot be copied).
bool containsFile(Type *T);

/// True if T is, or contains, a TSpan / TReadOnlySpan (cannot escape).
bool containsSpan(Type *T);
/// Is T, or an element or a field of it, a scalable vector (vector[*] of T)?
/// Their size is not known to the compiler: locals and parameters only.
bool containsScalable(Type *T);

/// True if T is, or contains, a procedural type.
bool containsRoutineType(Type *T);

/// True if T is, or contains, a COM interface or an ansistring (a
/// reference-counted value:
/// managed by the compiled code when assigned, copied and finalized).
bool isManaged(Type *T);

/// A type with a C equivalent, for external routines.
bool isCType(Type *T);
/// A record a C routine can take or return by value (a plain struct).
bool isCRecord(Type *T);

/// True if T is, or holds (as a field, or an element of an array or
/// dynamic array), a record with a management operator (`class operator
/// Finalize`, `AddRef` or `Copy`).
bool containsManagementOp(Type *T);

/// True if T is a record with an owned field (`F: TFoo owned`), or holds one
/// (as a field, or an element of a static array): a value that owns objects,
/// which cannot be copied.
bool containsOwned(Type *T);
/// Is T a move-only record (`record moveonly`), or an array or record that
/// holds one? Its values are moved, not copied.
bool containsMoveOnly(Type *T);

/// True if assigning a value of type T calls a Copy operator: T is a
/// record with one, or has fields or array elements that do. (Not through
/// a record with AddRef and no Copy, which is copied as a whole, or
/// through a dynamic array, whose assignment copies no elements.)
bool containsCopyOp(Type *T);

/// True if T is, or contains, a COM interface.
bool containsInterface(Type *T);

/// Bounds of an ordinal type: integer [-2^31, 2^31-1] (other integer types
/// by width and signedness), char [0, 255], boolean [0, 1], enum [0, N-1],
/// subrange [Lo, Hi].
struct OrdinalBounds {
  int64_t Lo, Hi;
};
/// Lo..Hi of ordinal type T. For qword (whose values do not fit int64_t)
/// 0..INT64_MAX: callers that need its whole range test isQWord.
OrdinalBounds getOrdinalBounds(Type *T);
/// Is T qword (unsigned 64-bit), not a subrange of it? Its values are kept
/// as their 64 bits in int64_t.
bool isQWord(const Type *T);

/// Are A and B ordinal types with the same host? All integer types count as
/// one host (Turbo/FPC): they are compatible, and assignment between them is
/// range-checked.
bool haveSameOrdinalHost(Type *A, Type *B);

} // namespace p3

#endif // P3_AST_TYPE_H
