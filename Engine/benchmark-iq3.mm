// Isolated IQ3 experiments. Compile b13743's generated shader in memory.
// The worker, GGUF, and on-disk shader source are never modified.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import "iq3-rows.h"
#import "iq3-pair.h"
#import "iq3-mma-fixed.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <random>
#include <stdexcept>
#include <type_traits>
#include <vector>

#define GGML_COMMON_DECL_CPP
#include "ggml-common.h"
#include "iq3-tensors.h"
#include "iq3-repack.h"
#include "iq3-repack-metal.h"
#include <chrono>
#include "ggml-metal/ggml-metal-impl.h"

static_assert(N_R0_IQ3_S == 4 && N_SG_IQ3_S == 2 && QK_K == 256, "Recheck b13743 launch layout");
static_assert(N_R0_IQ3_XXS == 4 && N_SG_IQ3_XXS == 2, "Recheck b13743 IQ3_XXS launch layout");

template<typename Block>
struct Layout {
    static_assert(std::is_same_v<Block, block_iq3_s> || std::is_same_v<Block, block_iq3_xxs>);
    static constexpr bool xxs = std::is_same_v<Block, block_iq3_xxs>;
    static constexpr int nsg = xxs ? N_SG_IQ3_XXS : N_SG_IQ3_S;
    // XXS stages 256 lookup values plus the 128-byte sign table.
    static constexpr int scratch = xxs ? 256 * sizeof(uint32_t) + 128 : 512 * sizeof(uint32_t);
};

template<typename Block>
static id<MTLComputePipelineState> pipeline(id<MTLDevice> dev, NSString * source, int rows) {
    constexpr bool xxs = Layout<Block>::xxs;
    NSString * key = xxs ? @"N_R0_IQ3_XXS" : @"N_R0_IQ3_S";
    NSString * marker = [NSString stringWithFormat:@"#define %@ 4\n", key];
    if ([source componentsSeparatedByString:marker].count != 2) {
        throw std::runtime_error("Unexpected IQ3 shader version");
    }
    const bool separateEntry = rows == 2;
    NSString * variant = separateEntry ? aozora_with_iq3_rows2(source, xxs) :
        [source stringByReplacingOccurrencesOfString:marker
            withString:[NSString stringWithFormat:@"#define %@ %d\n", key, rows]];
    MTLCompileOptions * options = [MTLCompileOptions new];
    options.preprocessorMacros = @{@"GGML_METAL_EMBED_LIBRARY": @"1"};
    NSError * error = nil;
    id<MTLLibrary> library = [dev newLibraryWithSource:variant options:options error:&error];
    if (!library) { throw std::runtime_error(error.localizedDescription.UTF8String); }

    MTLFunctionConstantValues * values = [MTLFunctionConstantValues new];
    int16_t nsg = Layout<Block>::nsg, one = 1;
    bool split = false;
    [values setConstantValue:&nsg type:MTLDataTypeShort atIndex:FC_MUL_MV];
    for (int offset : {2, 3, 4}) {
        [values setConstantValue:&one type:MTLDataTypeShort atIndex:FC_MUL_MV + offset];
    }
    [values setConstantValue:&split type:MTLDataTypeBool atIndex:FC_MUL_MV + 5];
    NSString * entry = xxs ? @"kernel_mul_mv_iq3_xxs_f32" : @"kernel_mul_mv_iq3_s_f32";
    if (separateEntry) { entry = [entry stringByAppendingString:@"_rows2"]; }
    id<MTLFunction> fn = [library newFunctionWithName:entry constantValues:values error:&error];
    if (!fn) { throw std::runtime_error(error.localizedDescription.UTF8String); }
    id<MTLComputePipelineState> state = [dev newComputePipelineStateWithFunction:fn error:&error];
    if (!state || state.threadExecutionWidth != 32 || state.maxTotalThreadsPerThreadgroup < 64) {
        throw std::runtime_error("Unsupported Metal pipeline");
    }
    return state;
}

// b13743 ggml-metal-device.cpp: both shapes have > 6144 rows and >= 8 K steps.
// Keep rt1, eight SIMD groups and no fused residual ADD for all tile counts.
static constexpr int16_t mmaNSG = 8;
static id<MTLLibrary> mma_library(id<MTLDevice> dev, NSString * path, bool fixed = false, iq3::Order order = iq3::Order::stock) {
    NSError * error = nil;
    NSString * source = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&error];
    if (!source) { throw std::runtime_error(error.localizedDescription.UTF8String); }
    source = iq3::mma_source(source, order);
    if (fixed) {
        source = aozora_fixed_mma_source(source);
        if (!source) { throw std::runtime_error("Unexpected b13743 MMA shader layout"); }
    }
    MTLCompileOptions * options = [MTLCompileOptions new];
    options.preprocessorMacros = @{@"GGML_METAL_EMBED_LIBRARY": @"1"};
    id<MTLLibrary> library = [dev newLibraryWithSource:source options:options error:&error];
    if (!library) { throw std::runtime_error(error.localizedDescription.UTF8String); }

    return library;
}

template<typename Block>
static id<MTLComputePipelineState> mma_pipeline(id<MTLDevice> dev, id<MTLLibrary> library, int nt,
                                                 int fixedK = 0, int fixedM = 0) {
    if (nt != 1 && nt != 2 && nt != 4) { throw std::runtime_error("Unsupported MMA tile count"); }
    NSError * error = nil;
    MTLFunctionConstantValues * values = [MTLFunctionConstantValues new];
    int16_t nsg = mmaNSG, one = 1;
    int32_t ne00 = 0; // generic kernel uses args.ne00
    bool add = false;
    [values setConstantValue:&nsg type:MTLDataTypeShort atIndex:FC_MUL_MV_MMA];
    for (int i : {1, 2, 3}) {
        [values setConstantValue:&one type:MTLDataTypeShort atIndex:FC_MUL_MV_MMA + i];
    }
    [values setConstantValue:&ne00 type:MTLDataTypeInt atIndex:FC_MUL_MV_MMA + 4];
    [values setConstantValue:&add type:MTLDataTypeBool atIndex:FC_MUL_MV_MMA + 5];
    NSString * type = Layout<Block>::xxs ? @"iq3_xxs" : @"iq3_s";
    NSString * entry = [NSString stringWithFormat:@"kernel_mul_mv_mma_%@_f32_nt%d_rt1", type, nt];
    if (fixedK || fixedM) {
        if (Layout<Block>::xxs || nt != 4) { throw std::runtime_error("Expected IQ3_S nt4"); }
        entry = aozora_fixed_entry(fixedK, fixedM);
        if (!entry) { throw std::runtime_error("Unsupported IQ3_S shape"); }
    }
    id<MTLFunction> fn = [library newFunctionWithName:entry constantValues:values error:&error];
    if (!fn) { throw std::runtime_error(error.localizedDescription.UTF8String); }
    auto state = [dev newComputePipelineStateWithFunction:fn error:&error];
    if (!state || state.threadExecutionWidth != 32 || state.maxTotalThreadsPerThreadgroup < 32 * mmaNSG) {
        throw std::runtime_error("Cannot reproduce eight SIMD groups for IQ3 MMA");
    }
    return state;
}

enum class Dispatch { single, sequential, grid, fused, mma };

template<typename Block>
struct Problem {
    int k, m;
    id<MTLBuffer> matrix, input, output;

    Problem(id<MTLDevice> dev, int k, int m, int vectors = 1, bool synthetic = true) : k(k), m(m) {
        if (k % QK_K || k < 1024 || m % 16) { throw std::runtime_error("Unsupported shape"); }
        const size_t blocks = size_t(k / QK_K) * m;
        matrix = [dev newBufferWithLength:blocks * sizeof(Block) options:MTLResourceStorageModeShared];
        input = [dev newBufferWithLength:vectors * k * sizeof(float) options:MTLResourceStorageModeShared];
        output = [dev newBufferWithLength:vectors * m * sizeof(float) options:MTLResourceStorageModeShared];
        if (!matrix || !input || !output) { throw std::runtime_error("Buffer allocation failed"); }

        if (!synthetic) { return; }
        std::mt19937 rng(13743);
        // All table indices and sign bits are legal. Choose finite binary16 scales.
        auto * data = static_cast<Block *>(matrix.contents);
        for (size_t i = 0; i < blocks; ++i) {
            auto * bytes = reinterpret_cast<unsigned char *>(&data[i]);
            for (size_t j = sizeof(data[i].d); j < sizeof(Block); ++j) { bytes[j] = rng() & 255; }
            data[i].d = 0x1800 + (rng() % 0x1000);
        }
    }

    double measure(id<MTLCommandQueue> queue, id<MTLComputePipelineState> state, int rows,
                   Dispatch mode = Dispatch::single, int nt = 4) {
        const bool mma = mode == Dispatch::mma;
        if (mma && !(k == 6656 && m == 19968) &&
            !(!Layout<Block>::xxs && k == 19968 && m == 6656)) {
            throw std::runtime_error("Unexpected MMA shape or type");
        }
        const int count = mode == Dispatch::grid || mode == Dispatch::fused || mma ? 2 : 1;
        const int calls = mode == Dispatch::sequential ? 2 : 1;
        const uint64_t step = k * sizeof(float);
        if (input.length != step * count * calls || output.length != m * sizeof(float) * count * calls) {
            throw std::runtime_error("Vector count does not match buffers");
        }
        const uint64_t stride = k / QK_K * sizeof(Block);
        ggml_metal_kargs_mul_mv args = {
            k, m, 1, sizeof(Block), stride, matrix.length, matrix.length,
            k, count, 1, sizeof(float), step, step * count, step * count, m, count, rows, 1, 1
        };
        // Poison output before each dispatch to catch unwritten rows.
        std::memset(output.contents, 0xff, output.length);
        id<MTLCommandBuffer> buffer = [queue commandBuffer];
        id<MTLComputeCommandEncoder> enc = [buffer computeCommandEncoder];
        if (!enc) { throw std::runtime_error("No Metal encoder"); }
        [enc setComputePipelineState:state];
        if (mma) {
            ggml_metal_kargs_mul_mv_ext ext = {
                k, m, 1, sizeof(Block), stride, matrix.length, matrix.length,
                k, count, 1, sizeof(float), step, step * count, step * count, m, count, 1, 1
            };
            [enc setBytes:&ext length:sizeof(ext) atIndex:0];
            [enc setBuffer:output offset:0 atIndex:4];
        } else {
            [enc setBytes:&args length:sizeof(args) atIndex:0];
        }
        [enc setBuffer:matrix offset:0 atIndex:1];
        const int nsg = mma ? mmaNSG : Layout<Block>::nsg;
        const int tileRows = mma ? 8 * nt : rows * nsg;
        const int scratch = mma ? nsg * nt * 8 * 8 * sizeof(float) : Layout<Block>::scratch;
        [enc setThreadgroupMemoryLength:scratch atIndex:0];
        // Give both baseline launches one command buffer and one GPU timing interval.
        for (int i = 0; i < calls; ++i) {
            [enc setBuffer:input offset:i * step atIndex:2];
            [enc setBuffer:output offset:i * m * sizeof(float) atIndex:3];
            [enc dispatchThreadgroups:MTLSizeMake(m / tileRows, mode == Dispatch::grid ? 2 : 1, 1)
                threadsPerThreadgroup:MTLSizeMake(32, nsg, 1)];
        }
        [enc endEncoding];
        [buffer commit];
        [buffer waitUntilCompleted];
        if (buffer.status != MTLCommandBufferStatusCompleted || !(buffer.GPUEndTime > buffer.GPUStartTime)
            || !(buffer.GPUStartTime > 0)) { throw std::runtime_error("Invalid GPU result"); }
        return (buffer.GPUEndTime - buffer.GPUStartTime) * 1e6;
    }
};

static constexpr int variants[] = {4, 2, 8};
using Pipelines = std::array<id<MTLComputePipelineState>, 3>;

template<typename Block>
static bool benchmark(Problem<Block> problem, id<MTLCommandQueue> queue, const Pipelines & states) {
    std::array<std::vector<double>, 3> samples;
    std::array<int, 3> mismatches{};
    std::mt19937 rng(6656);
    std::vector<float> reference(problem.m);
    for (int round = 0; round < 3; ++round) {
        auto * x = static_cast<float *>(problem.input.contents);
        for (int i = 0; i < problem.k; ++i) { x[i] = (int(rng() % 65536) - 32768) / 32768.f; }
        problem.measure(queue, states[0], variants[0]);
        std::memcpy(reference.data(), problem.output.contents, problem.output.length);
        if (!std::all_of(reference.begin(), reference.end(), [](float v) { return std::isfinite(v); }) ||
            std::all_of(reference.begin(), reference.end(), [](float v) { return v == 0; })) {
            throw std::runtime_error("Invalid baseline");
        }
        // One warmup per pipeline, then each variant runs first, second and last equally often.
        for (int pass = -1; pass < 15; ++pass) {
            for (int j = 0; j < 3; ++j) {
                @autoreleasepool {
                    int index = (j + pass + 1) % 3;
                    double us = problem.measure(queue, states[index], variants[index]);
                    if (std::memcmp(reference.data(), problem.output.contents, problem.output.length) != 0) {
                        ++mismatches[index];
                    }
                    if (pass >= 0) { samples[index].push_back(us); }
                }
            }
        }
    }
    for (int i = 0; i < 3; ++i) {
        auto & times = samples[i];
        std::sort(times.begin(), times.end());
        std::printf("%d,%d,%d,%zu,%.3f,%d\n", problem.k, problem.m, variants[i], times.size(),
                    times[times.size() / 2], mismatches[i]);
    }
    return mismatches == std::array<int, 3>{};
}

template<typename Block>
static bool run(id<MTLDevice> dev, id<MTLCommandQueue> queue, NSString * source) {
    Pipelines states;
    for (int i = 0; i < 3; ++i) { states[i] = pipeline<Block>(dev, source, variants[i]); }
    std::puts("columns,rows,rows_per_simdgroup,samples,median_gpu_us,mismatched_dispatches");
    bool ok = benchmark(Problem<Block>(dev, 6656, 19968), queue, states);
    if constexpr (!Layout<Block>::xxs) {
        ok &= benchmark(Problem<Block>(dev, 19968, 6656), queue, states);
    }
    return ok;
}

static double median(std::vector<double> times) {
    std::sort(times.begin(), times.end());
    const size_t mid = times.size()/2;
    return (times[mid-1] + times[mid])/2;
}

// Balance both position and relative order within every six passes.
static constexpr int orders[][3] = {{0,1,2},{1,2,0},{2,0,1},{2,1,0},{0,2,1},{1,0,2}};

template<typename Block>
static bool compare_pair(Problem<Block> p, id<MTLCommandQueue> queue, const Pipelines & states) {
    const Dispatch modes[] = {Dispatch::sequential, Dispatch::grid, Dispatch::fused};
    const char * names[] = {"serial", "grid", "shared"};
    std::array<std::vector<double>, 3> times, saved;
    std::array<int, 3> mismatches{};
    std::mt19937 rng(6656);
    std::vector<float> reference(2*p.m);
    for (int pair = 0; pair < 3; ++pair) {
        auto * x = static_cast<float *>(p.input.contents);
        for (int i = 0; i < 2*p.k; ++i) { x[i] = (int(rng() % 65536) - 32768) / 32768.f; }
        p.measure(queue, states[0], 4, modes[0]);
        std::memcpy(reference.data(), p.output.contents, p.output.length);
        if (!std::all_of(reference.begin(), reference.end(), [](float f) { return std::isfinite(f); }) ||
            std::equal(reference.begin(), reference.begin()+p.m, reference.begin()+p.m)) {
            throw std::runtime_error("Invalid paired reference");
        }
        for (int pass = -1; pass < 18; ++pass) {
            double us[3]{};
            for (int i : orders[(pass+6)%6]) {
                @autoreleasepool {
                    us[i] = p.measure(queue, states[i], 4, modes[i]);
                    for (int v = 0; v < 2; ++v) {
                        auto * actual = static_cast<float *>(p.output.contents) + v*p.m;
                        if (std::memcmp(reference.data()+v*p.m, actual, p.m*sizeof(float))) { ++mismatches[i]; }
                    }
                }
            }
            if (pass < 0) { continue; }
            for (int i = 0; i < 3; ++i) {
                times[i].push_back(us[i]);
                saved[i].push_back(100*(us[0]-us[i])/us[0]);
            }
        }
    }
    for (int i = 0; i < 3; ++i) {
        std::printf("%s,%d,%d,%s,%zu,%.3f,%.3f,%d\n", Layout<Block>::xxs ? "IQ3_XXS" : "IQ3_S",
                    p.k, p.m, names[i], times[i].size(), median(times[i]), median(saved[i]), mismatches[i]);
    }
    return mismatches == std::array<int, 3>{};
}

template<typename Block>
static bool run_pairs(id<MTLDevice> dev, id<MTLCommandQueue> queue, NSString * source) {
    auto stock = pipeline<Block>(dev, source, 4);
    auto fused = pipeline<Block>(dev, aozora_pair_source(source, Layout<Block>::xxs), 4);
    Pipelines states = {stock, stock, fused};
    bool ok = compare_pair(Problem<Block>(dev, 6656, 19968, 2), queue, states);
    if constexpr (!Layout<Block>::xxs) {
        ok &= compare_pair(Problem<Block>(dev, 19968, 6656, 2), queue, states);
    }
    return ok;
}

// Keep the old grid path as an untimed check on the shared implementation.
// MMA is the sole timing baseline and bitwise acceptance reference.
static bool compare_mma(id<MTLDevice> dev, id<MTLCommandQueue> queue, NSString * source, NSString * path) {
    auto mma = mma_pipeline<block_iq3_xxs>(dev, mma_library(dev, path), 4);
    auto shared = pipeline<block_iq3_xxs>(dev, aozora_pair_source(source, true), 4);
    auto grid = pipeline<block_iq3_xxs>(dev, source, 4);
    Problem<block_iq3_xxs> p(dev, 6656, 19968, 2);
    std::mt19937 rng(6656);
    std::vector<float> reference(2*p.m), control(2*p.m);
    auto * out = static_cast<float *>(p.output.contents);
    bool exact = true;
    std::puts("input,pass,first,mma_us,shared_us,different_f32,max_abs,relative_l2");
    for (int pair = 0; pair < 3; ++pair) {
        auto * x = static_cast<float *>(p.input.contents);
        for (int i = 0; i < 2*p.k; ++i) { x[i] = (int(rng() % 65536) - 32768) / 32768.f; }
        p.measure(queue, grid, 4, Dispatch::grid);
        std::memcpy(control.data(), out, p.output.length);
        p.measure(queue, mma, 4, Dispatch::mma);
        std::memcpy(reference.data(), out, p.output.length);
        p.measure(queue, shared, 4, Dispatch::fused);
        if (std::memcmp(control.data(), out, p.output.length)) {
            throw std::runtime_error("Shared output differs from grid");
        }
        int different = 0;
        double maxAbs = 0, diff2 = 0, norm2 = 0;
        for (int j = 0; j < 2*p.m; ++j) {
            if (!std::isfinite(reference[j]) || !std::isfinite(out[j])) {
                throw std::runtime_error("Nonfinite or missing MMA/shared output");
            }
            different += std::memcmp(&reference[j], out+j, sizeof(float)) != 0;
            const double delta = double(reference[j]) - out[j];
            maxAbs = std::max(maxAbs, std::abs(delta));
            diff2 += delta * delta;
            norm2 += double(reference[j]) * reference[j];
        }
        if (!(norm2 > 0) || std::equal(reference.begin(), reference.begin()+p.m, reference.begin()+p.m)) {
            throw std::runtime_error("Invalid MMA reference");
        }
        exact &= different == 0;
        // Give both kernels 18 untimed passes to settle GPU clocks.
        for (int pass = -18; pass < 18; ++pass) {
            @autoreleasepool {
                const bool sharedFirst = (pass + pair + 18) % 2;
                double times[2]{};
                for (int i = 0; i < 2; ++i) {
                    const bool candidate = (i == 0) == sharedFirst;
                    times[candidate] = p.measure(queue, candidate ? shared : mma, 4,
                                                 candidate ? Dispatch::fused : Dispatch::mma);
                    if (std::memcmp(candidate ? control.data() : reference.data(), out, p.output.length)) {
                        throw std::runtime_error("Unstable MMA/shared output");
                    }
                }
                if (pass < 0) { continue; }
                std::printf("%d,%d,%s,%.6f,%.6f,%d,%.9g,%.9g\n", pair+1, pass+1,
                            sharedFirst ? "shared" : "mma", times[0], times[1],
                            different, maxAbs, std::sqrt(diff2/norm2));
            }
        }
    }
    return exact;
}

template<typename Block>
static bool compare_tiles(id<MTLDevice> dev, id<MTLCommandQueue> queue, id<MTLLibrary> library, int k, int m) {
    constexpr int tiles[] = {4, 2, 1};
    Pipelines states;
    for (int i = 0; i < 3; ++i) { states[i] = mma_pipeline<Block>(dev, library, tiles[i]); }
    Problem<Block> p(dev, k, m, 2);
    std::mt19937 rng(6656);
    std::array<std::vector<float>, 3> outputs;
    auto * out = static_cast<float *>(p.output.contents);
    bool exact = true;
    for (int pair = 0; pair < 3; ++pair) {
        auto * x = static_cast<float *>(p.input.contents);
        for (int j = 0; j < 2*p.k; ++j) { x[j] = (int(rng() % 65536) - 32768) / 32768.f; }
        auto launch = [&](int i) {
            return p.measure(queue, states[i], 4, Dispatch::mma, tiles[i]);
        };
        int different[3]{};
        for (int i = 0; i < 3; ++i) {
            launch(i);
            if (!std::all_of(out, out+2*p.m, [](float f) { return std::isfinite(f); }) ||
                std::equal(out, out+p.m, out+p.m)) {
                throw std::runtime_error("Invalid MMA tile output");
            }
            outputs[i].assign(out, out+2*p.m);
            for (int j = 0; j < 2*p.m; ++j) {
                different[i] += std::memcmp(&outputs[0][j], out+j, sizeof(float)) != 0;
            }
            exact &= different[i] == 0;
        }
        // All six permutations three times each, both before and after warmup.
        for (int pass = -18; pass < 18; ++pass) {
            @autoreleasepool {
                const auto & order = orders[(pass+18+pair)%6];
                double us[3]{};
                for (int i : order) {
                    us[i] = launch(i);
                    if (std::memcmp(outputs[i].data(), out, p.output.length)) {
                        throw std::runtime_error("Unstable MMA tile output");
                    }
                }
                if (pass < 0) { continue; }
                if constexpr (!Layout<Block>::xxs) { std::printf("%d,%d,", k, m); }
                std::printf("%d,%d,%d%d%d,%.6f,%.6f,%.6f,%d,%d\n", pair+1, pass+1,
                            tiles[order[0]], tiles[order[1]], tiles[order[2]],
                            us[0], us[1], us[2], different[1], different[2]);
            }
        }
    }
    return exact;
}

static bool compare_fixed(id<MTLDevice> dev, id<MTLCommandQueue> queue, id<MTLLibrary> library, int k, int m) {
    Problem<block_iq3_s> p(dev, k, m, 2);
    const std::array<id<MTLComputePipelineState>, 2> states = {
        mma_pipeline<block_iq3_s>(dev, library, 4),
        mma_pipeline<block_iq3_s>(dev, library, 4, k, m)
    };
    auto launch = [&](int i) { return p.measure(queue, states[i], 4, Dispatch::mma); };
    std::mt19937 rng(6656);
    std::array<std::vector<float>, 2> outputs;
    auto * out = static_cast<float *>(p.output.contents);
    bool exact = true;
    for (int pair = 0; pair < 3; ++pair) {
        auto * x = static_cast<float *>(p.input.contents);
        for (int j = 0; j < 2*k; ++j) { x[j] = (int(rng() % 65536) - 32768) / 32768.f; }
        for (int i = 0; i < 2; ++i) {
            launch(i);
            if (!std::all_of(out, out+2*m, [](float f) { return std::isfinite(f); }) ||
                std::equal(out, out+m, out+m)) {
                throw std::runtime_error("Invalid fixed-shape comparison output");
            }
            outputs[i].assign(out, out+2*m);
        }
        int different = 0;
        for (int j = 0; j < 2*m; ++j) {
            different += std::memcmp(&outputs[0][j], &outputs[1][j], sizeof(float)) != 0;
        }
        exact &= different == 0;
        for (int pass = -18; pass < 36; ++pass) {
            @autoreleasepool {
                const int first = (pass + 18 + pair) % 2;
                double us[2]{};
                for (int i : {first, 1-first}) {
                    us[i] = launch(i);
                    if (std::memcmp(outputs[i].data(), out, p.output.length)) {
                        throw std::runtime_error("Unstable fixed-shape comparison output");
                    }
                }
                if (pass < 0) { continue; }
                std::printf("%d,%d,%d,%d,%s,%.6f,%.6f,%d\n", k, m, pair+1, pass+1,
                            first ? "fixed" : "stock", us[0], us[1], different);
            }
        }
    }
    return exact;
}

static void read_tensor(FILE * file, const iq3::Tensor & t, void * dst) {
    if (fseeko(file, t.offset, SEEK_SET) || std::fread(dst, 1, t.bytes, file) != t.bytes) {
        throw std::runtime_error("Cannot read IQ3_S weights");
    }
}

static void verify_layouts(FILE * file, const std::vector<iq3::Tensor> & tensors) {
    using namespace iq3;
    const size_t bytes = tensors.front().bytes;
    std::vector<unsigned char> plain(bytes), packed(bytes), restored(bytes);
    std::puts("name,layout,bytes,pack_us,unpack_us");
    for (const auto & t : tensors) {
        if (t.bytes != bytes) { throw std::runtime_error("Unexpected IQ3_S size"); }
        read_tensor(file, t, plain.data());
        for (Order order : {Order::stock, Order::fields, Order::rows4}) {
            using Clock = std::chrono::steady_clock;
            using US = std::chrono::duration<double, std::micro>;
            std::memset(restored.data(), 0xff, bytes);
            auto start = Clock::now();
            transform<false>(order, plain.data(), packed.data(), t.columns, t.rows);
            auto middle = Clock::now();
            transform<true>(order, packed.data(), restored.data(), t.columns, t.rows);
            auto end = Clock::now();
            if (std::memcmp(plain.data(), restored.data(), bytes)) {
                throw std::runtime_error("IQ3_S round trip failed for " + t.name);
            }
            const char * layout = order == Order::stock ? "copy" : order == Order::fields ? "fields" : "rows4";
            std::printf("%s,%s,%zu,%.3f,%.3f\n", t.name.c_str(), layout, bytes,
                        US(middle-start).count(), US(end-middle).count());
        }
    }
}

static bool compare_layouts(id<MTLDevice> dev, id<MTLCommandQueue> queue, NSString * source,
                            NSString * path, FILE * file, const std::vector<iq3::Tensor> & tensors) {
    using namespace iq3;
    Pipelines states[2];
    for (int i = 0; i < 3; ++i) {
        @autoreleasepool {
            states[0][i] = pipeline<block_iq3_s>(dev, single_source(source, Order(i)), 4);
            states[1][i] = mma_pipeline<block_iq3_s>(dev, mma_library(dev, path, false, Order(i)), 4);
        }
    }
    std::puts("name,columns,rows,vectors,round,order,stock_us,fields_us,rows4_us,fields_diff,rows4_diff");
    bool exact = true;
    for (int k : {6656, 19968}) {
        const int m = k == 6656 ? 19968 : 6656;
        for (int vectors : {1, 2}) {
            @autoreleasepool {
                Problem<block_iq3_s> p(dev, k, m, vectors, false);
                id<MTLBuffer> weights[3] = {p.matrix};
                for (int i : {1, 2}) {
                    weights[i] = [dev newBufferWithLength:p.matrix.length options:MTLResourceStorageModeShared];
                    if (!weights[i]) { throw std::runtime_error("Cannot allocate packed weights"); }
                }
                std::mt19937 rng(13743);
                auto * input = static_cast<float *>(p.input.contents);
                auto * out = static_cast<float *>(p.output.contents);
                std::array<std::vector<float>, 3> reference;
                int sequence = 0;
                for (const auto & t : tensors) {
                    if (k != t.columns) { continue; }
                    read_tensor(file, t, weights[0].contents);
                    for (int i : {1, 2}) {
                        transform<false>(Order(i), weights[0].contents, weights[i].contents, k, m);
                    }
                    for (int j = 0; j < k*vectors; ++j) {
                        input[j] = (int(rng()%65536)-32768)/32768.f;
                    }
                    auto launch = [&](int i) {
                        p.matrix = weights[i];
                        return p.measure(queue, states[vectors-1][i], 4, vectors == 1 ? Dispatch::single : Dispatch::mma);
                    };
                    int diff[3]{};
                    for (int i : {0, 1, 2}) {
                        @autoreleasepool {
                            launch(i);
                            reference[i].assign(out, out + m*vectors);
                            for (int j = 0; j < m*vectors; ++j) {
                                if (!std::isfinite(out[j])) { throw std::runtime_error("Invalid packed result"); }
                                diff[i] += std::memcmp(out+j, &reference[0][j], sizeof(float)) != 0;
                            }
                            exact &= diff[i] == 0;
                        }
                    }
                    for (int pass = 0; pass < 6; ++pass) {
                        @autoreleasepool {
                            const auto & order = orders[(sequence+pass)%6];
                            double us[3];
                            for (int i : order) {
                                us[i] = launch(i);
                                if (std::memcmp(out, reference[i].data(), p.output.length)) {
                                    throw std::runtime_error("Unstable packed result");
                                }
                            }
                            std::printf("%s,%d,%d,%d,%d,%d%d%d,%.3f,%.3f,%.3f,%d,%d\n",
                                t.name.c_str(), k, m, vectors, pass+1, order[0], order[1], order[2],
                                us[0], us[1], us[2], diff[1], diff[2]);
                        }
                    }
                    ++sequence;
                }
            }
        }
    }
    return exact;
}

int main(int argc, char ** argv) {
    @autoreleasepool {
        try {
            const bool repack = argc == 4 && !std::strcmp(argv[2], "--iq3-s-repack");
            if (repack || (argc == 4 && !std::strcmp(argv[2], "--iq3-s-index"))) {
                std::unique_ptr<FILE, decltype(&fclose)> file(std::fopen(argv[3], "rb"), fclose);
                auto tensors = iq3::targets(file.get());
                if (repack) { verify_layouts(file.get(), tensors); return 0; }
                std::puts("name,type,columns,rows,bytes");
                for (const auto & t : tensors) {
                    std::printf("%s,IQ3_S,%d,%d,%zu\n", t.name.c_str(), t.columns, t.rows, t.bytes);
                }
                return 0;
            }
            const bool gpu = argc == 4 && !std::strcmp(argv[2], "--iq3-s-metal");
            const bool xxs = argc == 3 && std::strcmp(argv[2], "--iq3-xxs") == 0;
            const bool paired = argc == 3 && std::strcmp(argv[2], "--pair") == 0;
            const bool mma = argc == 3 && std::strcmp(argv[2], "--pair-mma") == 0;
            const bool tiles = argc == 3 && std::strcmp(argv[2], "--mma-tiles") == 0;
            const bool tilesS = argc == 3 && std::strcmp(argv[2], "--mma-tiles-s") == 0;
            const bool fixed = argc == 3 && std::strcmp(argv[2], "--mma-fixed-s") == 0;
            if (argc != 2 && !gpu && !xxs && !paired && !mma && !tiles && !tilesS && !fixed) {
                throw std::runtime_error("Expected generated shader path [--iq3-xxs | --pair | --pair-mma | --mma-tiles | --mma-tiles-s | --mma-fixed-s | --iq3-s-index GGUF | --iq3-s-repack GGUF | --iq3-s-metal GGUF]");
            }
            NSString * source = [NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:nil];
            id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
            id<MTLCommandQueue> queue = [dev newCommandQueue];
            if (!dev || !queue) { throw std::runtime_error("No Metal device"); }
            if (!source) { throw std::runtime_error("Cannot read generated mul_mv source"); }
            if (gpu || mma || tiles || tilesS || fixed) {
                NSString * path = [@(argv[1]).stringByDeletingPathExtension stringByAppendingString:@"_mma.metal"];
                if (gpu) {
                    std::unique_ptr<FILE, decltype(&fclose)> file(std::fopen(argv[3], "rb"), fclose);
                    return compare_layouts(dev, queue, source, path, file.get(), iq3::targets(file.get())) ? 0 : 1;
                }
                if (mma) { return compare_mma(dev, queue, source, path) ? 0 : 1; }
                auto library = mma_library(dev, path, fixed);
                if (fixed) {
                    std::puts("columns,rows,input,pass,first,stock_us,fixed_us,different_f32");
                    bool ok = compare_fixed(dev, queue, library, 6656, 19968);
                    ok &= compare_fixed(dev, queue, library, 19968, 6656);
                    return ok ? 0 : 1;
                }
                if (tilesS) { std::printf("columns,rows,"); }
                std::puts("input,pass,order,nt4_us,nt2_us,nt1_us,nt2_different_f32,nt1_different_f32");
                if (tiles) { return compare_tiles<block_iq3_xxs>(dev, queue, library, 6656, 19968) ? 0 : 1; }
                bool ok = compare_tiles<block_iq3_s>(dev, queue, library, 6656, 19968);
                ok &= compare_tiles<block_iq3_s>(dev, queue, library, 19968, 6656);
                return ok ? 0 : 1;
            }
            if (paired) {
                std::puts("type,columns,rows,mode,samples,median_gpu_us,median_saved_percent,mismatched_vectors");
                bool ok = run_pairs<block_iq3_s>(dev, queue, source);
                ok &= run_pairs<block_iq3_xxs>(dev, queue, source);
                return ok ? 0 : 1;
            }
            const bool ok = xxs ? run<block_iq3_xxs>(dev, queue, source) : run<block_iq3_s>(dev, queue, source);
            return ok ? 0 : 1;
        } catch (const std::exception & error) {
            std::fprintf(stderr, "%s\n", error.what());
            return 2;
        }
    }
}
