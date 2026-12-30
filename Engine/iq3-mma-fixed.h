#pragma once
#import <Foundation/Foundation.h>

// b13743, IQ3_S, two F32 vectors. Keep the stock entry points in the same
// library so that both variants use identical helpers and compiler options.
static NSString * aozora_fixed_entry(int k, int m) {
    if (k == 6656 && m == 19968) { return @"aozora_iq3_s_6656x19968_nt4_rt1"; }
    if (k == 19968 && m == 6656) { return @"aozora_iq3_s_19968x6656_nt4_rt1"; }
    return nil;
}

static NSString * aozora_fixed_mma_source(NSString * source) {
    NSRange (^unique)(NSString *, NSString *) = ^NSRange(NSString * text, NSString * marker) {
        if ([text componentsSeparatedByString:marker].count != 2) {
            return NSMakeRange(NSNotFound, 0);
        }
        return [text rangeOfString:marker];
    };
    NSString * prefix = @"template<short NT, short RT, typename block_q, short nl, ";
    NSUInteger start = unique(source, prefix).location;
    NSUInteger end = unique(source, @"#define MUL_MV_MMA_GEN(").location;
    if (start >= end || end == NSNotFound) { return nil; }
    NSMutableString * kernel = [NSMutableString stringWithString:[source substringWithRange:NSMakeRange(start, end-start)]];
    if (unique(kernel, @"kernel void kernel_mul_mv_mma_gen(").location == NSNotFound ||
        unique(kernel, @"const int nch = args.ne00/64;").location == NSNotFound) { return nil; }
    [kernel replaceCharactersInRange:unique(kernel, prefix)
                         withString:@"template<int NCH, short NT, short RT, typename block_q, short nl, "];
    [kernel replaceCharactersInRange:unique(kernel, @"kernel void kernel_mul_mv_mma_gen(")
                         withString:@"kernel void aozora_fixed_mma("];
    [kernel replaceCharactersInRange:unique(kernel, @"const int nch = args.ne00/64;")
                         withString:@"constexpr int nch = NCH;"];
    void (^specialize)(int, int) = ^(int k, int m) {
        [kernel appendFormat:@"template [[host_name(\"%@\")]] kernel mul_mv_mma_t "
                             "aozora_fixed_mma<%d, 4, 1, block_iq3_s, QK_NL, dequantize_iq3_s>;\n",
                             aozora_fixed_entry(k, m), k/64];
    };
    specialize(6656, 19968);
    specialize(19968, 6656);
    return [source stringByReplacingCharactersInRange:NSMakeRange(end, 0) withString:kernel];
}
