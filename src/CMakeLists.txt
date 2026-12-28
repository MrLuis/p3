configure_file(${PROJECT_SOURCE_DIR}/include/p3/Basic/Version.h.in
               ${PROJECT_BINARY_DIR}/include/p3/Basic/Version.h @ONLY)

add_library(p3Basic STATIC
  basic/SourceManager.cpp
  basic/Diagnostics.cpp
)
target_include_directories(p3Basic PUBLIC ${PROJECT_BINARY_DIR}/include)
target_link_libraries(p3Basic PUBLIC ${P3_LLVM_LIBS})
if(P3_LLVM_TARGET_STUBS)
  # The initializers of the LLVM targets left out (P3_LLVM_TARGETS),
  # compiled into each executable that links LLVM, as WindowsManifestStub.cpp
  # is below: lld's archives, last on the line, call them too.
  target_sources(p3Basic INTERFACE ${P3_LLVM_TARGET_STUBS})
endif()

add_library(p3Lexer STATIC
  lexer/TokenKinds.cpp
  lexer/Lexer.cpp
)
target_link_libraries(p3Lexer PUBLIC p3Basic)

add_library(p3AST STATIC
  ast/AST.cpp
  ast/Type.cpp
  ast/TypeLayout.cpp
  ast/ASTPrinter.cpp
)
target_link_libraries(p3AST PUBLIC p3Basic)

add_library(p3Parse STATIC
  parse/Parser.cpp
)
target_link_libraries(p3Parse PUBLIC p3Lexer p3AST)

add_library(p3Verify STATIC
  verify/Encode.cpp
  verify/BitVectors.cpp
  verify/SmtLib.cpp
)
target_link_libraries(p3Verify PUBLIC p3AST)

add_library(p3Sema STATIC
  sema/Sema.cpp
  sema/SemaFlow.cpp
  sema/SemaTypes.cpp
  sema/SemaClasses.cpp
  sema/SemaGenerics.cpp
  sema/SemaBuiltins.cpp
  sema/SemaStmt.cpp
  sema/SemaAsm.cpp
  sema/SemaExpr.cpp
)
target_link_libraries(p3Sema PUBLIC p3AST)

# The optimizer (LLVM's pipeline and p3's own passes), in a library of its
# own: the self-hosted compiler links it too (--link-shared libLLVM, see the top-level file), so
# it depends on nothing else of p3. It sits with the self-hosted compiler's
# other build files.
add_library(p3LatePasses STATIC codegen/LatePasses.cpp
            codegen/MergeChecks.cpp support/LargeStack.cpp
            support/ListSources.cpp support/RunJobs.cpp
            support/InputHashes.cpp)
find_package(Threads REQUIRED)
target_link_libraries(p3LatePasses PUBLIC ${P3_LLVM_LIBS} Threads::Threads)
set_target_properties(p3LatePasses PROPERTIES
  POSITION_INDEPENDENT_CODE ON
  ARCHIVE_OUTPUT_DIRECTORY ${PROJECT_BINARY_DIR}/selfhost)
# As LLVM is built: without exceptions the code needs no unwinder, which
# Free Pascal's link of the self-hosted compiler would not bring.
if(NOT LLVM_ENABLE_EH)
  target_compile_options(p3LatePasses PRIVATE -fno-exceptions)
endif()

# lld inside the compiler, for Windows hosts (P3_EMBED_LLD): in a library
# of its own, which the self-hosted compiler links too.
add_library(p3LLD STATIC driver/LLDLink.cpp)
target_link_libraries(p3LLD PUBLIC ${P3_LLVM_LIBS})
set_target_properties(p3LLD PROPERTIES
  ARCHIVE_OUTPUT_DIRECTORY ${PROJECT_BINARY_DIR}/selfhost)
if(P3_EMBED_LLD)
  target_link_libraries(p3LLD PUBLIC ${P3_LLD_LIBS})
  target_compile_definitions(p3LLD PRIVATE P3_EMBED_LLD=1)
  # Compiled into each executable that links p3LLD (p3, p3-unittests,
  # p3-self), not into p3LLD: the archives after it (lld's) use it, and a
  # linker reads each archive once, in order.
  target_sources(p3LLD INTERFACE
                 ${CMAKE_CURRENT_SOURCE_DIR}/driver/WindowsManifestStub.cpp)
endif()

# The self-hosted compiler's operating-system calls on Windows
# (selfhost/pcsyshost.inc). Built everywhere, so that it is compiled and can
# be tried (-dP3_HOST_SHIM) where the self-hosted compiler does not use it.
add_library(p3HostSupport STATIC selfhost/HostSupport.cpp)
target_link_libraries(p3HostSupport PUBLIC p3LLD ${P3_LLVM_LIBS})
set_target_properties(p3HostSupport PROPERTIES
  POSITION_INDEPENDENT_CODE ON
  ARCHIVE_OUTPUT_DIRECTORY ${PROJECT_BINARY_DIR}/selfhost)
if(NOT LLVM_ENABLE_EH)
  target_compile_options(p3HostSupport PRIVATE -fno-exceptions)
endif()

add_library(p3CodeGen STATIC
  codegen/CodeGen.cpp
  codegen/CodeGenAnalysis.cpp
  codegen/CodeGenTypes.cpp
  codegen/CodeGenClasses.cpp
  codegen/CodeGenDebug.cpp
  codegen/CodeGenBuiltins.cpp
  codegen/CodeGenCAbi.cpp
  codegen/CodeGenStmtExpr.cpp
  codegen/Backend.cpp
)
target_link_libraries(p3CodeGen PUBLIC p3AST p3LatePasses)

add_library(p3Driver STATIC
  driver/Driver.cpp
  driver/Compiletime.cpp
  driver/Generators.cpp
  driver/Format.cpp
  driver/Bench.cpp
  driver/Verify.cpp
  driver/Runner.cpp
  driver/Test.cpp
  driver/Profile.cpp
  driver/Init.cpp
  driver/Linker.cpp
  driver/Project.cpp
)
target_link_libraries(p3Driver PUBLIC p3Parse p3Sema p3CodeGen p3Verify p3LLD)

# The language server (localdocs/lsp-plan.md): the compiler's own analysis
# over the editor's text, on standard input and output.
add_library(p3LSP STATIC
  lsp/Analysis.cpp
  lsp/Complete.cpp
  lsp/Features.cpp
  lsp/Index.cpp
  lsp/Navigate.cpp
  lsp/Positions.cpp
  lsp/Refactor.cpp
  lsp/Server.cpp
  lsp/Transport.cpp
)
target_link_libraries(p3LSP PUBLIC p3Driver Threads::Threads)
add_executable(p3-lsp ../tools/lsp/main.cpp)
target_link_libraries(p3-lsp PRIVATE p3LSP)
set_target_properties(p3-lsp PROPERTIES RUNTIME_OUTPUT_DIRECTORY ${PROJECT_BINARY_DIR}/bin)

add_executable(p3 driver/main.cpp)
if(P3_EMBED_LLD)
  target_compile_definitions(p3 PRIVATE P3_EMBED_LLD=1)
endif()
target_link_libraries(p3 PRIVATE p3Driver)
set_target_properties(p3 PROPERTIES RUNTIME_OUTPUT_DIRECTORY ${PROJECT_BINARY_DIR}/bin)

# `cmake --install`: bin/p3, with the runtime and units in ../lib, where it
# looks for them (hence these names, not GNUInstallDirs' lib64 and such).
# The installed p3 keeps the path to a shared libLLVM that is outside the
# system's search path (Homebrew's, say).
set_target_properties(p3 p3-lsp PROPERTIES INSTALL_RPATH_USE_LINK_PATH ON)
# (p3-lsp, the language server, finds the units the same way p3 does)
install(TARGETS p3 p3-lsp RUNTIME DESTINATION bin)
install(FILES ${PROJECT_SOURCE_DIR}/LICENSE
              ${PROJECT_SOURCE_DIR}/THIRD_PARTY_NOTICES.md
        DESTINATION share/doc/p3)
