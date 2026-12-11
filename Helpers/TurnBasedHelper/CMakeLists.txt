cmake_minimum_required(VERSION 3.20)
project(sidelamp_turnbased_helper VERSION 0.1.0 LANGUAGES C CXX)

find_package(Threads REQUIRED)

set(SIDELAMP_LLAMA_CPP_OMNI_SOURCE "" CACHE PATH
    "Path to pinned llama.cpp-omni checkout (7bee433 / tag b301)")

if(NOT SIDELAMP_LLAMA_CPP_OMNI_SOURCE AND DEFINED ENV{LLAMA_CPP_OMNI_DIR})
    set(SIDELAMP_LLAMA_CPP_OMNI_SOURCE "$ENV{LLAMA_CPP_OMNI_DIR}")
endif()

if(NOT SIDELAMP_LLAMA_CPP_OMNI_SOURCE)
    get_filename_component(_sibling_llama "${CMAKE_CURRENT_SOURCE_DIR}/../../../llama.cpp-omni" ABSOLUTE)
    if(EXISTS "${_sibling_llama}/include/llama.h")
        set(SIDELAMP_LLAMA_CPP_OMNI_SOURCE "${_sibling_llama}")
    endif()
endif()

if(NOT SIDELAMP_LLAMA_CPP_OMNI_SOURCE OR NOT EXISTS "${SIDELAMP_LLAMA_CPP_OMNI_SOURCE}/include/llama.h")
    message(FATAL_ERROR
        "SIDELAMP_LLAMA_CPP_OMNI_SOURCE must point to a llama.cpp-omni checkout containing include/llama.h.\n"
        "Pass -DSIDELAMP_LLAMA_CPP_OMNI_SOURCE=/path/to/llama.cpp-omni or set LLAMA_CPP_OMNI_DIR.")
endif()

# Build static libraries with embedded Metal shaders so sidelamp-turnbased-helper is a
# single self-contained Mach-O binary with zero dylib symbol conflicts against omni-duplex-helper.
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(GGML_METAL ON CACHE BOOL "" FORCE)
set(GGML_METAL_EMBED_LIBRARY ON CACHE BOOL "" FORCE)
set(GGML_BACKEND_DL OFF CACHE BOOL "" FORCE)
set(ENABLE_COREML OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_COMMON ON CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TOOLS ON CACHE BOOL "" FORCE)
set(LLAMA_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_APP OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_UI OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(LLAMA_OPENSSL OFF CACHE BOOL "" FORCE)
set(LLAMA_TOOLS_INSTALL OFF CACHE BOOL "" FORCE)

add_subdirectory(
    "${SIDELAMP_LLAMA_CPP_OMNI_SOURCE}"
    "${CMAKE_CURRENT_BINARY_DIR}/llama-cpp-omni"
    EXCLUDE_FROM_ALL
)

add_executable(sidelamp-turnbased-helper
    main.cpp
)

target_compile_features(sidelamp-turnbased-helper PRIVATE cxx_std_20)
set_target_properties(sidelamp-turnbased-helper PROPERTIES
    CXX_EXTENSIONS OFF
    RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}"
)

target_include_directories(sidelamp-turnbased-helper SYSTEM PRIVATE
    "${SIDELAMP_LLAMA_CPP_OMNI_SOURCE}/vendor"
    "${SIDELAMP_LLAMA_CPP_OMNI_SOURCE}/common"
    "${SIDELAMP_LLAMA_CPP_OMNI_SOURCE}/tools/mtmd"
)

target_link_libraries(sidelamp-turnbased-helper PRIVATE
    llama-common
    mtmd
    Threads::Threads
)

if(APPLE)
    find_library(SIDELAMP_ACCELERATE Accelerate REQUIRED)
    target_link_libraries(sidelamp-turnbased-helper PRIVATE "${SIDELAMP_ACCELERATE}")
endif()

if(CMAKE_CXX_COMPILER_ID MATCHES "Clang|GNU")
    target_compile_options(sidelamp-turnbased-helper PRIVATE -Wall -Wextra -Wpedantic)
endif()
