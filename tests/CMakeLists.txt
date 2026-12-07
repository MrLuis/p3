# Unit tests (C++ and C runtime), run through lit like everything else.
find_package(Threads REQUIRED)
add_executable(p3-unittests unit/UnitTestMain.cpp unit/DiagnosticsTest.cpp
  unit/SelfhostDiagTest.cpp unit/RuntimeTest.cpp unit/LspTest.cpp)
# The selfhost diagnostics test reads selfhost/tests/ from the source tree.
target_compile_definitions(p3-unittests PRIVATE
  P3_SOURCE_DIR="${PROJECT_SOURCE_DIR}")
# (p3LSP brings p3Driver: listing both makes Apple's ld warn of a duplicate, an error with -fatal_warnings)
target_link_libraries(p3-unittests PRIVATE p3LSP pascalrt Threads::Threads)
if(UNIX AND NOT APPLE)
  target_link_libraries(p3-unittests PRIVATE m)
elseif(WIN32)
  target_link_libraries(p3-unittests PRIVATE ws2_32 bcrypt)
endif()
set_target_properties(p3-unittests PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY ${PROJECT_BINARY_DIR}/bin)

set(P3_CHECK_DEPS p3 p3-lsp p3-unittests pascalrt rtl)
if(NOT WIN32)
  add_executable(p3-deadline-test ../runtime/async_deadline_test.c)
  target_link_libraries(p3-deadline-test PRIVATE pascalrt Threads::Threads m)
  set_target_properties(p3-deadline-test PROPERTIES
    C_STANDARD 11
    RUNTIME_OUTPUT_DIRECTORY ${PROJECT_BINARY_DIR}/bin)
  list(APPEND P3_CHECK_DEPS p3-deadline-test)
endif()

# lit configuration
find_program(LIT_EXECUTABLE NAMES lit llvm-lit lit.py
  HINTS ${LLVM_TOOLS_BINARY_DIR} $ENV{HOME}/.local/bin)
# LLVM's FileCheck, or the Python port (`pipx install filecheck`) for LLVM
# packages that don't ship it (e.g. Homebrew's llvm@23).
find_program(FILECHECK_EXECUTABLE NAMES FileCheck filecheck
  HINTS ${LLVM_TOOLS_BINARY_DIR} $ENV{HOME}/.local/bin)

configure_file(lit.site.cfg.py.in ${CMAKE_CURRENT_BINARY_DIR}/lit.site.cfg.py @ONLY)

if(LIT_EXECUTABLE AND FILECHECK_EXECUTABLE)
  add_custom_target(check
    COMMAND ${LIT_EXECUTABLE} -sv ${CMAKE_CURRENT_BINARY_DIR}
    DEPENDS ${P3_CHECK_DEPS}
    COMMENT "Running p3 test suite"
    USES_TERMINAL)
  add_test(NAME lit COMMAND ${LIT_EXECUTABLE} -sv ${CMAKE_CURRENT_BINARY_DIR})
  # The language server's transcripts (tests/lsp) against the self-hosted
  # server, which runs the self-hosted compiler.
  if(TARGET p3-lsp-self AND TARGET p3-self)
    add_custom_target(check-lsp-selfhost
      COMMAND ${CMAKE_COMMAND} -E env
              P3_LSP_UNDER_TEST=${PROJECT_BINARY_DIR}/bin/p3-lsp-self
              P3_LSP_COMPILER=${PROJECT_BINARY_DIR}/bin/p3-self
              ${LIT_EXECUTABLE} -sv ${CMAKE_CURRENT_BINARY_DIR}/lsp
      DEPENDS ${P3_CHECK_DEPS} p3-self p3-lsp-self
      COMMENT "Running the language server tests with the self-hosted server"
      USES_TERMINAL)
  endif()
else()
  message(WARNING
    "'check' target disabled: lit='${LIT_EXECUTABLE}' FileCheck='${FILECHECK_EXECUTABLE}'.\n"
    "Install the missing tool(s), then re-run cmake:\n"
    "  lit:       pipx install lit   (or pip install lit)\n"
    "  FileCheck: pipx install filecheck   (or llvm-${P3_LLVM_VERSION}-tools on Debian/Ubuntu)")
endif()

# cmake/GenLlvmTargets.cmake and utils/gen-llvm-targets.py (which utils/seed.py
# uses, having no CMake) must write the same llvmtargets.inc.
find_package(Python3 COMPONENTS Interpreter)
if(Python3_FOUND AND NOT P3_SELFHOST_PROBLEM)
  list(GET LLVM_INCLUDE_DIRS 0 _p3_llvm_include)
  add_test(NAME llvmtargets-generators
    COMMAND ${CMAKE_COMMAND}
            -DPYTHON=${Python3_EXECUTABLE}
            -DSCRIPT=${PROJECT_SOURCE_DIR}/utils/gen-llvm-targets.py
            -DINCLUDE=${_p3_llvm_include}
            -DCMAKE_FILE=${PROJECT_BINARY_DIR}/selfhost/llvmtargets.inc
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/llvmtargets-py.inc
            -P ${PROJECT_SOURCE_DIR}/cmake/CompareLlvmTargets.cmake)
endif()

# The bootstrap of the self-hosted compiler (SELFHOST.md S9): stage 1 built
# by p3, stages 2 and 3 by the previous stage; their IR (for the compiler
# and every .pas file) and the stage 2 and 3 executables must be identical.
find_package(Python3 COMPONENTS Interpreter)
# Both need the self-hosted compiler's build flags (top-level CMakeLists.txt).
if(Python3_FOUND AND P3_SELFHOST_FLAGS)
  set(P3_BOOTSTRAP_ARGS --modules --separate)
  add_custom_target(check-bootstrap
    COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/utils/bootstrap.py
            --p3 $<TARGET_FILE:p3> --runtime $<TARGET_FILE:pascalrt>
            --work ${PROJECT_BINARY_DIR}/bootstrap
            --flags ${PROJECT_BINARY_DIR}/selfhost/flags.txt ${P3_BOOTSTRAP_ARGS}
    DEPENDS p3 p3LatePasses pascalrt rtl
    COMMENT "Bootstrapping the self-hosted compiler"
    USES_TERMINAL)
  # The stage-1 seed (S11): build/seed/p3-seed-<version>-<triple>[.tar.gz].
  add_custom_target(seed
    COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/utils/seed.py make
            --p3 $<TARGET_FILE:p3> --runtime $<TARGET_FILE:pascalrt>
            --flags ${PROJECT_BINARY_DIR}/selfhost/flags.txt
            --out ${PROJECT_BINARY_DIR}/seed
    DEPENDS p3 p3LatePasses pascalrt
    COMMENT "Building the stage-1 seed"
    USES_TERMINAL)
endif()
