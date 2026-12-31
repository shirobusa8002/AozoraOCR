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
target_include_directories(aozora-engine PRIVATE "${llama_SOURCE_DIR}/tools/server" "${llama_SOURCE_DIR}/src")
target_link_libraries(aozora-engine PRIVATE server-context)

# Fail at configure time if a pinned insertion point has moved or become ambiguous.
function(insert_before code_var anchor addition)
    string(FIND "${${code_var}}" "${anchor}" first)
    string(FIND "${${code_var}}" "${anchor}" last REVERSE)
    if(first LESS 0 OR NOT first EQUAL last)
        message(FATAL_ERROR "Recheck profiling hook at ${anchor}")
    endif()
    string(REPLACE "${anchor}" "${addition}\n${anchor}" patched "${${code_var}}")
    set(${code_var} "${patched}" PARENT_SCOPE)
endfunction()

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
    if(target STREQUAL "server-context" AND GGML_METAL)
        insert_before(code "            ret = llama_process(ctx_tgt, LLAMA_PROCESS_TYPE_DECODE, batch.view.get());"
            "            const auto is_decode = [&](int idx) {
                const auto & token = batch.tokens[off + idx];
                return !token.is_prompt && !token.media && token.i_embd < 0 && token.output;
            };
            const bool both = slots.size() == 2 && batch.view.size() == 2 &&
                slots[0].state == SLOT_STATE_GENERATING && slots[1].state == SLOT_STATE_GENERATING &&
                is_decode(0) && is_decode(1) && batch.tokens[off].id_slot != batch.tokens[off+1].id_slot;
            const bool remaining = slots.size() == 2 && batch.view.size() == 1 && is_decode(0) &&
                ((slots[0].state == SLOT_STATE_GENERATING && slots[1].state == SLOT_STATE_IDLE) ||
                 (slots[1].state == SLOT_STATE_GENERATING && slots[0].state == SLOT_STATE_IDLE));
            ocr_profile::MetalProfile::Decode sample(ocr_profile::metal,
                slots.size() == 1 && slots.front().state == SLOT_STATE_GENERATING,
                batch.view.size(), slots.empty() ? 0 : slots.front().stats.n_gen, both, remaining);")
        set(code "#include \"${CMAKE_CURRENT_SOURCE_DIR}/metal-profile.h\"\n${code}")
    endif()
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

# Report the projector backend actually selected after initialization.
get_target_property(dir mtmd SOURCE_DIR)
get_target_property(files mtmd SOURCES)
file(READ "${dir}/mtmd-subcontext.cpp" code)
insert_before(code "    ptrs.push_back(backend_cpu);"
    "    ocr_profile::projector_device = ggml_backend_dev_type(ggml_backend_get_device(backend));")
set(copy "${CMAKE_CURRENT_BINARY_DIR}/profiled-mtmd-subcontext.cpp")
file(GENERATE OUTPUT "${copy}" CONTENT "#include \"${CMAKE_CURRENT_SOURCE_DIR}/profile.h\"\n${code}")
list(REMOVE_ITEM files mtmd-subcontext.cpp)
list(APPEND files "${copy}")
set_property(TARGET mtmd PROPERTY SOURCES "${files}")

if(GGML_METAL)
    target_sources(aozora-engine PRIVATE repack-worker.mm)
    target_compile_definitions(aozora-engine PRIVATE AOZORA_PACK_METAL)
    target_include_directories(aozora-engine PRIVATE "${llama_SOURCE_DIR}/ggml/src")
    set_source_files_properties(repack-worker.mm PROPERTIES LANGUAGE CXX COMPILE_OPTIONS "-x;objective-c++;-fobjc-arc")
    get_target_property(dir ggml-metal SOURCE_DIR)
    get_target_property(files ggml-metal SOURCES)
    file(READ "${dir}/ggml-metal-context.m" code)
    insert_before(code "void ggml_metal_synchronize(ggml_metal_t ctx) {"
        "#include \"${CMAKE_CURRENT_SOURCE_DIR}/metal-bridge.h\"")
    insert_before(code "            [cmd_buf release];\n        }\n\n        [ctx->cmd_bufs_ext removeAllObjects];"
        "            if (aozora_collect_windows()) { aozora_gpu_window(cmd_buf.GPUStartTime, cmd_buf.GPUEndTime); }")
    insert_before(code "enum ggml_status ggml_metal_graph_compute("
        "#include \"${CMAKE_CURRENT_SOURCE_DIR}/metal-sample.inc\"")
    insert_before(code "                i1 = MIN(i1, gf->n_nodes);"
        "                if (aozora_sampling_decode()) {
                    i1 = MIN(i1, gf->n_nodes);
                    enum ggml_status status = aozora_sample_chunk(ctx, gf, queue, i0, i1);
                    if (status != GGML_STATUS_SUCCESS) { return status; }
                    i0 = i1;
                    continue;
                }")
    set(copy "${CMAKE_CURRENT_BINARY_DIR}/profiled-ggml-metal-context.m")
    file(GENERATE OUTPUT "${copy}" CONTENT "${code}")
    list(REMOVE_ITEM files ggml-metal-context.m)
    list(APPEND files "${copy}" "${CMAKE_CURRENT_SOURCE_DIR}/metal-bridge.cpp")

    # Keep the stock shader and cache key for every non-candidate dispatch.
    file(READ "${dir}/ggml-metal-device.m" code)
    # Carry the compiled entry point through the pipeline cache. Record it
    # at dispatch, not at compile time or when the encoder only binds it.
    insert_before(code "    id<MTLComputePipelineState> obj;" "    char * aozora_name;")
    insert_before(code "        /*.obj  =*/ nil," "        /*.aozora_name =*/ NULL,")
    insert_before(code "    [pipeline->obj release];" "    free(pipeline->aozora_name);")
    insert_before(code "        res.pipeline->obj = obj;" "        res.pipeline->aozora_name = strdup(base);")
    insert_before(code "    id<MTLComputeCommandEncoder> obj;" "    const char * aozora_name;")
    insert_before(code "    [encoder->obj setComputePipelineState:pipeline.pipeline->obj];"
        "    encoder->aozora_name = pipeline.pipeline->aozora_name;")
    insert_before(code "    [encoder->obj setBuffer:buffer.metal offset:buffer.offs atIndex:idx];"
        "    if (idx == 1 && aozora_packing() && encoder->aozora_name &&
            (!strcmp(encoder->aozora_name, \"aozora_pack_mma\") || !strcmp(encoder->aozora_name, \"kernel_mul_mv_iq3_s_f32_pack\"))) {
        id<MTLBuffer> original = buffer.metal;
        buffer.metal = aozora_packed_buffer((const char *)original.contents + buffer.offs);
        GGML_ASSERT(buffer.metal);
        buffer.offs = 0;
    }")
    insert_before(code "    [encoder->obj dispatchThreadgroups:MTLSizeMake(tg0, tg1, tg2)"
        "    if (aozora_fixed_enabled() && encoder->aozora_name && strcmp(encoder->aozora_name, \"aozora_iq3_s_6656x19968_nt4_rt1\") == 0) { aozora_fixed_dispatch(); }
    if (aozora_packing()) { aozora_count_packed(encoder->aozora_name); }
    if (aozora_sampling_decode()) { aozora_dispatch_name(encoder->aozora_name); }")
    insert_before(code "                lib = [device newLibraryWithSource:src options:options error:&error];"
        "                if (aozora_packing() && (kind == GGML_METAL_LIB_MUL_MV || kind == GGML_METAL_LIB_MUL_MV_MMA)) {
                    NSString * extended = [aozora_extend_packed(src, kind == GGML_METAL_LIB_MUL_MV_MMA) retain];
                    if (extended) { [src release]; src = extended; }
                }
                if (kind == GGML_METAL_LIB_MUL_MV_MMA && aozora_fixed_enabled()) {
                    NSString * extended = [aozora_fixed_mma_source(src) retain];
                    if (!extended) {
                        err_per_lib[kind] = [[NSError errorWithDomain:@\"AozoraIQ3\" code:1 userInfo:nil] retain];
                        atomic_store(&any_failure, true);
                        [src release];
                        [options release];
                        return;
                    }
                    [src release];
                    src = extended;
                }
                if (kind == GGML_METAL_LIB_MUL_MV && aozora_iq3_rows2_enabled()) {
                    NSString * extended = [aozora_with_iq3_rows2(src, aozora_iq3_xxs_rows2_enabled()) retain];
                    [src release];
                    src = extended;
                }")
    set(copy "${CMAKE_CURRENT_BINARY_DIR}/profiled-ggml-metal-device.m")
    file(GENERATE OUTPUT "${copy}" CONTENT
        "#include \"${CMAKE_CURRENT_SOURCE_DIR}/metal-bridge.h\"\n#include \"${CMAKE_CURRENT_SOURCE_DIR}/iq3-rows.h\"\n#include \"${CMAKE_CURRENT_SOURCE_DIR}/iq3-mma-fixed.h\"\n#include \"${CMAKE_CURRENT_SOURCE_DIR}/repack-worker.h\"\n${code}")
    list(REMOVE_ITEM files ggml-metal-device.m)
    list(APPEND files "${copy}")

    file(READ "${dir}/ggml-metal-device.cpp" code)
    insert_before(code "    snprintf(base, 256, \"kernel_mul_mv_%s_%s%s\","
        "    if ((tsrc0 == GGML_TYPE_IQ3_S || tsrc0 == GGML_TYPE_IQ3_XXS) && tsrc1 == GGML_TYPE_F32 && !split &&
            ne02 == 1 && ne03 == 1 && ne11 == 1 && ne12 == 1 && ne13 == 1 &&
            ocr_profile::metal.select_rows2(ne00, ne01, tsrc0 == GGML_TYPE_IQ3_XXS)) {
        nr0 = 2;
        suffix = \"_rows2\";
    }
    if (tsrc0 == GGML_TYPE_IQ3_S && tsrc1 == GGML_TYPE_F32 && !split &&
        ne00 == 6656 && ne01 == 19968 && ne02 == 1 && ne03 == 1 &&
        ne11 == 1 && ne12 == 1 && ne13 == 1 && nr0 == 4 && nsg == 2 &&
        ocr_profile::metal.packed_decode(false) && aozora_packed_buffer(op->src[0]->data)) {
        suffix = \"_pack\";
    }")
    insert_before(code "    snprintf(name, 256, \"%s_nsg=%d_ne12=%d_r2=%d_r3=%d_ne00=%d_add=%d\","
        "    if (tsrc0 == GGML_TYPE_IQ3_S && tsrc1 == GGML_TYPE_F32 && !add &&
        nt == 4 && rt == 1 && nsg == 8 && op->src[0]->ne[0] == 6656 && op->src[0]->ne[1] == 19968 &&
        op->src[1]->ne[0] == 6656 && op->src[1]->ne[1] == 2 && ne12 == 1 && op->src[1]->ne[3] == 1 &&
        r2 == 1 && r3 == 1) {
        if (ocr_profile::metal.packed_decode(true) && aozora_packed_buffer(op->src[0]->data)) {
            snprintf(base, 256, \"aozora_pack_mma\");
        } else if (ocr_profile::metal.fixed_pair()) {
            snprintf(base, 256, \"aozora_iq3_s_6656x19968_nt4_rt1\");
        }
    }")
    set(copy "${CMAKE_CURRENT_BINARY_DIR}/profiled-ggml-metal-device.cpp")
    file(GENERATE OUTPUT "${copy}" CONTENT "#include \"${CMAKE_CURRENT_SOURCE_DIR}/repack-worker.h\"\n#include \"${CMAKE_CURRENT_SOURCE_DIR}/metal-profile.h\"\n${code}")
    list(REMOVE_ITEM files ggml-metal-device.cpp)
    list(APPEND files "${copy}")
    set_property(TARGET ggml-metal PROPERTY SOURCES "${files}")
    target_include_directories(ggml-metal PRIVATE "${dir}")
endif()
