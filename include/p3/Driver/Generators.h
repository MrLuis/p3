// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Generators.h - Source generators ---------------------------*- C++ -*-===//
//
// Source generators (modernizing-pascal.md item 19). A generator is a program
// (`generator Name for Attr;`, unit p3gen) that reads a text description of
// the types marked [Attr] and writes Pascal source for them. The compiler
// builds and runs it before compiling the project: see Driver::runGenerators.
//
// The model is syntactic (no Sema): names, the text of each type as written,
// attributes with literal arguments, locations. Its format is the contract
// with unit p3gen, and is the same in the self-hosted compiler.
//
//===----------------------------------------------------------------------===//
#ifndef P3_DRIVER_GENERATORS_H
#define P3_DRIVER_GENERATORS_H

#include "p3/Basic/SourceManager.h"

#include "llvm/ADT/StringRef.h"

#include <map>
#include <string>
#include <utility>
#include <vector>

namespace p3 {

class Decl;

/// The model of the record and class types declared in Root (a program's
/// block, or a unit's interface) that are marked [Attr] (AttrLower: lower
/// case). Empty (no "type" line) if there are none; NumTypes is how many.
///
/// The model also says what the types of the project are (`known` lines:
/// name, kind, the type an alias or an array is made of, attributes), so
/// that a generator can resolve the types its fields are written as:
/// those of Root, then those of Others (the project's other files).
/// Generated: what earlier generators declared for each type (key: its
/// name, lower case), which this generator sees (`generated` lines). Locs
/// gets where each type is declared.
struct GeneratedMember {
  std::string Generator, Kind, Name, Text;
};
using GeneratedMembers =
    std::map<std::string, std::vector<GeneratedMember>>;
std::string buildModel(const SourceManager &SM, Decl *Root,
                       llvm::StringRef AttrLower, unsigned &NumTypes,
                       llvm::ArrayRef<Decl *> Others = {},
                       const GeneratedMembers *Generated = nullptr,
                       std::map<std::string, std::pair<unsigned, unsigned>>
                           *Locs = nullptr);

/// The kind (function, procedure, constructor, destructor, property, field)
/// and the name of a member declaration a generator wrote ('function
/// ToJson: string;'), for the models of later generators.
GeneratedMember describeGeneratedMember(llvm::StringRef Decl);

/// A generator of p3's library: a name without a directory or an extension
/// (--generator=json), found at <unit library>/generators/<name>.pas.
bool isLibraryGenerator(llvm::StringRef Path);
/// The file of generator Path (a library generator's, or Path itself).
std::string generatorFile(llvm::StringRef Path);

/// P made absolute, without . and .. (the key of Driver's splices).
std::string absolutePath(llvm::StringRef P);

/// Unique generated-file stem for source file P (<stem>-<hash8>), avoiding
/// collisions across directories in a shared generated directory.
std::string generatedFileBase(llvm::StringRef P);

/// Writes Bytes to Path, whole or not at all: another p3 that shares the
/// generated directory may be reading or writing it.
bool writeWhole(llvm::StringRef Path, llvm::StringRef Bytes);

/// A directory of this process in Dir, for what must not be seen half made
/// (a program being built, an output being written); it goes with the object.
class PrivateDir {
  std::string Path;

public:
  explicit PrivateDir(llvm::StringRef Dir);
  ~PrivateDir();
  PrivateDir(const PrivateDir &) = delete;
  PrivateDir &operator=(const PrivateDir &) = delete;
  /// The path of Name in it.
  std::string file(llvm::StringRef Name) const;
};

/// Escapes \, tab and newline in a model or output field.
std::string escapeField(llvm::StringRef S);
std::string unescapeField(llvm::StringRef S);

} // namespace p3

#endif // P3_DRIVER_GENERATORS_H
