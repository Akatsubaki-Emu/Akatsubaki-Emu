cmake_minimum_required(VERSION 3.21)
project(AkatsubakiCleanFEXCoreIOS LANGUAGES C CXX ASM)

if(NOT APPLE OR NOT CMAKE_SYSTEM_NAME STREQUAL "iOS")
  message(FATAL_ERROR "This wrapper is for an iOS Apple toolchain only")
endif()
if(NOT CMAKE_OSX_ARCHITECTURES MATCHES "arm64")
  message(FATAL_ERROR "Clean FEXCore iOS build must target arm64")
endif()
if(NOT DEFINED FEX_SOURCE_DIR OR NOT EXISTS "${FEX_SOURCE_DIR}/FEXCore/CMakeLists.txt")
  message(FATAL_ERROR "FEX_SOURCE_DIR must point to the vendored clean FEXCore source bundle")
endif()

set(CMAKE_C_STANDARD 11)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
set(CMAKE_MODULE_PATH "${FEX_SOURCE_DIR}/Data/CMake")

set(BUILD_TESTING OFF CACHE BOOL "" FORCE)
set(BUILD_STEAM_SUPPORT ON CACHE BOOL "" FORCE)
set(ENABLE_FEX_ALLOCATOR OFF CACHE BOOL "" FORCE)
set(ENABLE_JEMALLOC_GLIBC_ALLOC OFF CACHE BOOL "" FORCE)
set(ENABLE_VIXL_DISASSEMBLER OFF CACHE BOOL "" FORCE)
set(ENABLE_VIXL_SIMULATOR OFF CACHE BOOL "" FORCE)
set(ENABLE_ZYDIS OFF CACHE BOOL "" FORCE)
set(ENABLE_FEXCORE_PROFILER OFF CACHE BOOL "" FORCE)
set(ENABLE_GLIBC_ALLOCATOR_HOOK_FAULT OFF CACHE BOOL "" FORCE)
set(FMT_DOC OFF CACHE BOOL "" FORCE)
set(FMT_INSTALL OFF CACHE BOOL "" FORCE)
set(FMT_TEST OFF CACHE BOOL "" FORCE)
set(XXHASH_BUILD_XXHSUM OFF CACHE BOOL "" FORCE)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(ANKERL_ENABLE_EXAMPLE OFF CACHE BOOL "" FORCE)
set(ANKERL_ENABLE_MODULES OFF CACHE BOOL "" FORCE)

include(CheckCXXSourceCompiles)
check_cxx_source_compiles("
  __attribute__((preserve_all)) void fex_preserve_all_probe() {}
  int main() { fex_preserve_all_probe(); return 0; }
" HAS_CLANG_PRESERVE_ALL)

# FEXCore's upstream LinkerGC helper passes GNU-only flags. On Apple platforms
# dead stripping is controlled by the final application link.
macro(LinkerGC target)
  if(NOT APPLE AND CMAKE_BUILD_TYPE MATCHES "RELEASE")
    target_link_options(${target} PRIVATE "LINKER:--gc-sections" "LINKER:--strip-all" "LINKER:--as-needed")
  endif()
endmacro()

include_directories(BEFORE SYSTEM "${CMAKE_CURRENT_SOURCE_DIR}/include")
find_package(Python3 COMPONENTS Interpreter REQUIRED)
find_package(Threads REQUIRED)

add_subdirectory("${FEX_SOURCE_DIR}/External/SoftFloat-3e" "${CMAKE_BINARY_DIR}/SoftFloat-3e")
add_subdirectory("${FEX_SOURCE_DIR}/External/cephes" "${CMAKE_BINARY_DIR}/cephes")
add_subdirectory("${FEX_SOURCE_DIR}/CodeEmitter" "${CMAKE_BINARY_DIR}/CodeEmitter")
add_subdirectory("${FEX_SOURCE_DIR}/FEXHeaderUtils" "${CMAKE_BINARY_DIR}/FEXHeaderUtils")
add_subdirectory("${FEX_SOURCE_DIR}/External/fmt" "${CMAKE_BINARY_DIR}/fmt")
add_subdirectory("${FEX_SOURCE_DIR}/External/xxhash/cmake_unofficial" "${CMAKE_BINARY_DIR}/xxhash")
add_subdirectory("${FEX_SOURCE_DIR}/External/unordered_dense" "${CMAKE_BINARY_DIR}/unordered_dense")
add_subdirectory("${FEX_SOURCE_DIR}/FEXCore" "${CMAKE_BINARY_DIR}/FEXCore")
