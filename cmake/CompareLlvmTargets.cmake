# ctest llvmtargets-generators: the Python and the CMake generator of
# llvmtargets.inc write the same file. See tests/CMakeLists.txt.
execute_process(COMMAND ${PYTHON} ${SCRIPT} ${INCLUDE} ${OUT} RESULT_VARIABLE r)
if(NOT r EQUAL 0)
  message(FATAL_ERROR "gen-llvm-targets.py failed (${r})")
endif()
execute_process(COMMAND ${CMAKE_COMMAND} -E compare_files ${CMAKE_FILE} ${OUT}
                RESULT_VARIABLE r)
if(NOT r EQUAL 0)
  message(FATAL_ERROR "cmake/GenLlvmTargets.cmake and utils/gen-llvm-targets.py differ")
endif()
