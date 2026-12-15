// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- TypeLayout.h - How types lie in memory ---------------------*- C++ -*-===//
//
// The memory representation of each semantic type on a target: its LLVM
// type, hence its size and alignment, and the offsets of record fields. The
// code generator builds with it, and Sema asks it for `SizeOf` constants, so
// there is one size calculation.
//
//===----------------------------------------------------------------------===//
#ifndef P3_AST_TYPELAYOUT_H
#define P3_AST_TYPELAYOUT_H

#include "p3/AST/AST.h"
#include "p3/AST/Type.h"

#include "llvm/ADT/DenseMap.h"
#include "llvm/IR/DataLayout.h"
#include "llvm/IR/DerivedTypes.h"
#include "llvm/IR/LLVMContext.h"

#include <string>

namespace p3 {

/// Is the size of a T known while compiling? Not for open arrays and arrays
/// of const (their length is the caller's), scalable vectors, or a type with
/// an error in it.
bool hasConstantSize(Type *T);

class TypeLayout {
  llvm::LLVMContext &Ctx;
  const llvm::DataLayout &DL;
  llvm::DenseMap<Type *, llvm::Type *> LoweredTypes;

public:
  TypeLayout(llvm::LLVMContext &Ctx, const llvm::DataLayout &DL)
      : Ctx(Ctx), DL(DL) {}

  /// The byte offsets of record (and, from the code generator, class)
  /// fields, and the bit offsets of the ordinal fields of bitpacked records.
  llvm::DenseMap<FieldDecl *, uint64_t> FieldOffsets, FieldBitOffsets;

  /// The in-memory representation of T.
  llvm::Type *memType(Type *T);
  uint64_t sizeOf(Type *T) { return DL.getTypeAllocSize(memType(T)); }
  /// The alignment of a value of type T (a field's natural alignment).
  uint64_t alignOf(Type *T) { return DL.getABITypeAlign(memType(T)).value(); }

private:
  llvm::Type *lowerType(Type *T);
  llvm::IntegerType *intType(unsigned Bits) {
    return llvm::IntegerType::get(Ctx, Bits);
  }

  /// Builds the struct for a record field list and records each field's
  /// byte offset from the start of the record. Variants are laid out as
  /// their own structs, all overlaying one storage buffer.
  llvm::StructType *layoutFieldList(FieldList *FL, const std::string &Name,
                                    uint64_t BaseOffset);

  /// Lays out the fields of FL from byte End as Free Pascal does under
  /// {$packrecords N}: each field at a multiple of the smaller of its
  /// alignment and N; a variant part (each variant from the same offset) at
  /// a multiple of the smaller of N and 16. End becomes the end of the
  /// last field; Align the largest alignment used.
  void layoutAligned(FieldList *FL, uint64_t N, uint64_t &End,
                     uint64_t &Align);

  /// Lays out the fields of a bitpacked record from bit Start, as Free
  /// Pascal does: ordinals take their bitPackedWidth bits, one after
  /// another; other fields and the variant part start at a byte. Returns
  /// the bit after the last field.
  uint64_t layoutBitPacked(FieldList *FL, uint64_t Start);

  void shiftFieldOffsets(FieldList *FL, uint64_t Delta);
};

} // namespace p3

#endif // P3_AST_TYPELAYOUT_H
