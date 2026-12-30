cmake_minimum_required(VERSION 3.14...3.28)
project(AozoraOCREngine LANGUAGES C CXX)

# Internal server_context API. Update together with Scripts/build_inference.sh.
set(LLAMA_BUILD_NUMBER 13743)
set(LLAMA_BUILD_COMMIT 7635c1fd4ea1183536bbefe7bf1f2d5aafafdad9)
set(archive "${CMAKE_CURRENT_SOURCE_DIR}/../.build/inference/llama-${LLAMA_BUILD_COMMIT}.tar.gz")
if(NOT EXISTS "${archive}")
    set(archive "https://github.com/ggml-org/llama.cpp/archive/${LLAMA_BUILD_COMMIT}.tar.gz")
endif()
include(FetchContent)
FetchContent_Declare(llama
    URL "${archive}"
    URL_HASH SHA256=d8a956f315a190fd25b1f11103a8394b1009d05fa18d63715731d25c4039fd92)

set(BUILD_SHARED_LIBS OFF)
set(GGML_BACKEND_DL OFF)
set(GGML_NATIVE OFF)
set(GGML_BLAS OFF)
set(GGML_METAL_EMBED_LIBRARY ON)
if(CMAKE_OSX_ARCHITECTURES STREQUAL "arm64")
    set(GGML_METAL ON)
elseif(CMAKE_OSX_ARCHITECTURES STREQUAL "x86_64")
    set(GGML_METAL OFF)
else()
    message(FATAL_ERROR "Select one architecture: arm64 or x86_64")
endif()
set(LLAMA_BUILD_COMMON ON)
set(LLAMA_BUILD_SERVER ON)
set(LLAMA_BUILD_TOOLS ON)
set(LLAMA_BUILD_UI OFF)
set(LLAMA_CURL OFF)
set(LLAMA_OPENSSL OFF)
FetchContent_MakeAvailable(llama)

add_executable(aozora-engine main.cpp)
target_compile_features(aozora-engine PRIVATE cxx_std_17)
target_include_directories(aozora-engine PRIVATE "${llama_SOURCE_DIR}/tools/server")
target_link_libraries(aozora-engine PRIVATE server-context)

# Instrument only our build's copies. Never edit the shared runtime sources.
function(profile_calls target source pattern expected counter)
    get_target_property(dir ${target} SOURCE_DIR)
    get_target_property(files ${target} SOURCES)
    list(FIND files "${source}" index)
    file(READ "${dir}/${source}" code)
    string(REGEX MATCHALL "${pattern}" matches "${code}")
    list(LENGTH matches count)
    if(index LESS 0 OR NOT count EQUAL expected)
        message(FATAL_ERROR "Recheck profiling hooks for ${source}")
    endif()
    string(REGEX REPLACE "${pattern}"
        "{ ocr_profile::Counter::Scope timer{ocr_profile::${counter}}; \\0; }"
        code "${code}")
    set(copy "${CMAKE_CURRENT_BINARY_DIR}/profiled-${source}")
    file(GENERATE OUTPUT "${copy}" CONTENT "#include \"${CMAKE_CURRENT_SOURCE_DIR}/profile.h\"\n${code}")
    list(REMOVE_AT files ${index})
    list(APPEND files "${copy}")
    set_property(TARGET ${target} PROPERTY SOURCES "${files}")
endfunction()

profile_calls(server-context server-context.cpp
    "res = mtmd_batch_encode[(]mbatch.get[(][)][)]" 1 image)
profile_calls(llama-common sampling.cpp
    "llama_sampler_(apply[(]grmr|accept[(]gsmpl->grmr), [^;]+" 5 grammar)
