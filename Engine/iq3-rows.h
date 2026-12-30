#pragma once
#import <Foundation/Foundation.h>

// Append one extra entry point to the in-memory b13743 library. The original
// entry point and its pipeline cache key remain available for all other shapes.
static NSString * aozora_with_iq3_rows2(NSString * source, bool xxs) {
    NSString * name = xxs ? @"kernel_mul_mv_iq3_xxs_f32" : @"kernel_mul_mv_iq3_s_f32";
    return [source stringByAppendingFormat:
        @"\nkernel void %@_rows2(\n"
         "    constant ggml_metal_kargs_mul_mv & args,\n"
         "    device const char * weights, device const char * input, device char * output,\n"
         "    threadgroup char * scratch [[threadgroup(0)]],\n"
         "    uint3 group [[threadgroup_position_in_grid]],\n"
         "    ushort lane [[thread_index_in_simdgroup]], ushort simd [[simdgroup_index_in_threadgroup]]) {\n"
         "    %@_impl<2, constant ggml_metal_kargs_mul_mv &>(\n"
         "        args, weights, input, output, scratch, group, lane, simd);\n"
         "}\n", name, name];
}
