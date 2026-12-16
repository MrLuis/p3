// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- TypeLayout.cpp - How types lie in memory ---------------------------===//

#include "p3/AST/TypeLayout.h"

#include "llvm/ADT/StringExtras.h"
#include "llvm/IR/Type.h"
#include "llvm/Support/ErrorHandling.h"
#include "llvm/Support/MathExtras.h"

using namespace p3;

static bool hasConstantSizeFields(const RecordType *R) {
  for (FieldDecl *F : R->getAllFields())
    if (!hasConstantSize(F->getType()))
      return false;
  return true;
}


bool p3::hasConstantSize(Type *T) {
  if (!T)
    return false;
  switch (T->getKind()) {
  case Type::TK_Error:
  case Type::TK_Untyped:
  case Type::TK_OpenArray:
  case Type::TK_ArrayOfConst:
    return false;
  case Type::TK_Vector:
    return !llvm::cast<VectorType>(T)->isScalable();
  case Type::TK_Subrange:
    return hasConstantSize(llvm::cast<SubrangeType>(T)->getHost());
  case Type::TK_Array:
    return hasConstantSize(llvm::cast<ArrayType>(T)->getElementType());
  case Type::TK_Record:
    return hasConstantSizeFields(llvm::cast<RecordType>(T));
  default:
    return true;
  }
}


llvm::Type *TypeLayout::memType(Type *T){
  if (llvm::Type *L = LoweredTypes.lookup(T))
    return L;
  llvm::Type *L = lowerType(T);
  LoweredTypes[T] = L;
  return L;
}


llvm::Type *TypeLayout::lowerType(Type *T){
  switch (T->getKind()) {
  case Type::TK_Integer:
    return intType(llvm::cast<IntegerType>(T)->getBits());
  case Type::TK_Real:    return llvm::cast<RealType>(T)->getBits() == 32 ? llvm::Type::getFloatTy(Ctx)
                                                     : llvm::Type::getDoubleTy(Ctx);
  case Type::TK_Boolean: return intType(8);
  case Type::TK_Char:    return intType(8);
  case Type::TK_WideChar: return intType(16);
  case Type::TK_Enum:    return intType(32);
  case Type::TK_Subrange:
    return memType(llvm::cast<SubrangeType>(T)->getHost());
  case Type::TK_String:
    return llvm::ArrayType::get(
        intType(8), llvm::cast<StringLiteralType>(T)->getLength());
  case Type::TK_Array: {
    auto *A = llvm::cast<ArrayType>(T);
    OrdinalBounds Bd = getOrdinalBounds(A->getIndexType());
    uint64_t N = static_cast<uint64_t>(Bd.Hi - Bd.Lo + 1);
    if (A->hasBitElements()) // the elements' bits, in whole bytes
      return llvm::ArrayType::get(
          intType(8), (N * bitPackedWidth(A->getElementType()) + 7) / 8);
    return llvm::ArrayType::get(memType(A->getElementType()), N);
  }
  case Type::TK_Record: {
    auto *R = llvm::cast<RecordType>(T);
    std::string Name = T->getDeclName().empty()
                           ? std::string("record")
                           : ("record." + T->getDeclName()).str();
    if (R->isBitPacked()) {
      uint64_t Bits = layoutBitPacked(R->getLayoutFieldList(), 0);
      return llvm::StructType::create(
          Ctx, {llvm::ArrayType::get(intType(8), (Bits + 7) / 8)},
          Name);
    }
    if (unsigned N = R->getFieldAlignment()) {
      // Free Pascal's layout under {$packrecords N} (packed: 1), as the
      // record's bytes in units of its alignment (which LLVM then gives
      // it as a field or an element).
      uint64_t End = 0, Align = 1;
      layoutAligned(R->getLayoutFieldList(), N, End, Align);
      uint64_t Size = (End + Align - 1) / Align * Align;
      return llvm::StructType::create(
          Ctx,
          {llvm::ArrayType::get(intType(static_cast<unsigned>(Align * 8)),
                                Size / Align)},
          Name);
    }
    return layoutFieldList(R->getLayoutFieldList(), Name, /*BaseOffset=*/0);
  }
  case Type::TK_Pointer:
  case Type::TK_Nil:
  case Type::TK_File: // a PasFile* owned by the runtime
    return llvm::PointerType::getUnqual(Ctx);
  case Type::TK_Set:
    return intType(llvm::cast<SetType>(T)->getStorageBits());
  case Type::TK_Vector: { // the lanes as one register-shaped value
    auto *V = llvm::cast<VectorType>(T);
    return llvm::VectorType::get(memType(V->getElementType()),
                                 static_cast<unsigned>(V->getCount()),
                                 V->isScalable());
  }
  case Type::TK_ShortString: // length byte + chars
    return llvm::ArrayType::get(
        intType(8), llvm::cast<ShortStringType>(T)->getMaxLength() + 1);
  case Type::TK_Routine: // {function, static link}
    return llvm::StructType::get(llvm::PointerType::getUnqual(Ctx), llvm::PointerType::getUnqual(Ctx));
  case Type::TK_Interface: // {object, method table}
    return llvm::StructType::get(llvm::PointerType::getUnqual(Ctx), llvm::PointerType::getUnqual(Ctx));
  case Type::TK_Span:      // {data, count}
    return llvm::StructType::get(llvm::PointerType::getUnqual(Ctx), intType(64));
  case Type::TK_DynArray: // its elements, or null when empty
  case Type::TK_OpenArray: // its {data, count} pair
  case Type::TK_ArrayOfConst: // its header slot
  case Type::TK_AnsiString: // its characters, or null when empty
  case Type::TK_ClassRef: // a reference to the class's VMT
  case Type::TK_Class: // a reference to the object
  case Type::TK_Task:  // a counted reference to the task
  case Type::TK_Token: // a counted reference to the token
  case Type::TK_Iterator: // a counted reference to the generator
    return llvm::PointerType::getUnqual(Ctx);
  case Type::TK_Error:
  case Type::TK_Untyped: // (untyped parameters are passed by reference)
    break;
  }
  llvm_unreachable("type has no storage representation");
}


/// Builds the struct for a record field list and records each field's
/// byte offset from the start of the record. Variants are laid out as
/// their own structs, all overlaying one storage buffer.
llvm::StructType *TypeLayout::layoutFieldList(FieldList *FL, const std::string &Name,
                                  uint64_t BaseOffset){
  llvm::SmallVector<llvm::Type *, 8> Elems;
  llvm::SmallVector<FieldDecl *, 8> Fields;
  for (FieldDecl *F : FL->Fixed) {
    Elems.push_back(memType(F->getType()));
    Fields.push_back(F);
  }
  VariantPart *VP = FL->Variant;
  if (VP && VP->Tag) {
    Elems.push_back(memType(VP->Tag->getType()));
    Fields.push_back(VP->Tag);
  }

  // Lay out each variant first to size the overlay buffer. Their field
  // offsets are shifted once the buffer's own offset is known.
  llvm::SmallVector<Variant *, 4> Variants;
  uint64_t MaxSize = 0, MaxAlign = 1;
  if (VP) {
    for (Variant *V : VP->Variants) {
      llvm::StructType *VT = layoutFieldList(V->Fields, Name + ".variant", 0);
      Variants.push_back(V);
      MaxSize = std::max<uint64_t>(MaxSize, DL.getTypeAllocSize(VT));
      MaxAlign = std::max<uint64_t>(MaxAlign, DL.getABITypeAlign(VT).value());
    }
    llvm::Type *Chunk = intType(static_cast<unsigned>(MaxAlign * 8));
    Elems.push_back(
        llvm::ArrayType::get(Chunk, (MaxSize + MaxAlign - 1) / MaxAlign));
  }

  llvm::StructType *ST = llvm::StructType::create(Ctx, Elems, Name);
  const llvm::StructLayout *SL = DL.getStructLayout(ST);
  for (size_t I = 0; I < Fields.size(); ++I)
    FieldOffsets[Fields[I]] = BaseOffset + SL->getElementOffset(I);
  if (VP) {
    uint64_t BufferOffset = BaseOffset + SL->getElementOffset(Fields.size());
    for (Variant *V : Variants)
      shiftFieldOffsets(V->Fields, BufferOffset);
  }
  return ST;
}


/// Lays out the fields of FL from byte End as Free Pascal does under
/// {$packrecords N}: each field at a multiple of the smaller of its
/// alignment and N; a variant part (each variant from the same offset) at
/// a multiple of the smaller of N and 16. End becomes the end of the
/// last field; Align the largest alignment used.
void TypeLayout::layoutAligned(FieldList *FL, uint64_t N, uint64_t &End,
                   uint64_t &Align){
  auto Place = [&](FieldDecl *F) {
    uint64_t A = std::min(alignOf(F->getType()), N);
    End = (End + A - 1) / A * A;
    FieldOffsets[F] = End;
    End += sizeOf(F->getType());
    Align = std::max(Align, A);
  };
  for (FieldDecl *F : FL->Fixed)
    Place(F);
  VariantPart *VP = FL->Variant;
  if (!VP)
    return;
  if (VP->Tag)
    Place(VP->Tag);
  uint64_t VA = std::min<uint64_t>(N, 16);
  uint64_t Start = (End + VA - 1) / VA * VA, Max = Start;
  for (Variant *V : VP->Variants) {
    uint64_t E = Start;
    layoutAligned(V->Fields, N, E, Align);
    Max = std::max(Max, E);
  }
  End = Max;
}


/// Lays out the fields of a bitpacked record from bit Start, as Free
/// Pascal does: ordinals take their bitPackedWidth bits, one after
/// another; other fields and the variant part start at a byte. Returns
/// the bit after the last field.
uint64_t TypeLayout::layoutBitPacked(FieldList *FL, uint64_t Start){
  uint64_t Bit = Start;
  auto Place = [&](FieldDecl *F) {
    if (F->getType()->isOrdinal()) {
      FieldBitOffsets[F] = Bit;
      Bit += bitPackedWidth(F->getType());
      return;
    }
    Bit = (Bit + 7) / 8 * 8;
    FieldOffsets[F] = Bit / 8;
    Bit += sizeOf(F->getType()) * 8;
  };
  for (FieldDecl *F : FL->Fixed)
    Place(F);
  if (VariantPart *VP = FL->Variant) {
    if (VP->Tag)
      Place(VP->Tag);
    uint64_t VarStart = (Bit + 7) / 8 * 8, End = VarStart;
    for (Variant *V : VP->Variants)
      End = std::max(End, (layoutBitPacked(V->Fields, VarStart) + 7) / 8 * 8);
    Bit = End;
  }
  return Bit;
}


void TypeLayout::shiftFieldOffsets(FieldList *FL, uint64_t Delta){
  for (FieldDecl *F : FL->Fixed)
    FieldOffsets[F] += Delta;
  if (VariantPart *VP = FL->Variant) {
    if (VP->Tag)
      FieldOffsets[VP->Tag] += Delta;
    for (Variant *V : VP->Variants)
      shiftFieldOffsets(V->Fields, Delta);
  }
}
