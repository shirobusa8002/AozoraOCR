#pragma once
#import <Foundation/Foundation.h>
#include <stdexcept>

// Private benchmark library only. Lift each accumulator to two independent
// components while keeping one set of grid lookups, signs and scales.
static NSString * aozora_pair_source(NSString * source, bool xxs) {
    NSString * name = xxs ? @"kernel_mul_mv_iq3_xxs_f32" : @"kernel_mul_mv_iq3_s_f32";
    auto unique = [](NSString * text, NSString * key) {
        if ([text componentsSeparatedByString:key].count != 2) {
            throw std::runtime_error("Unexpected b13743 IQ3 pair shader layout");
        }
        return [text rangeOfString:key];
    };
    NSUInteger start = unique(source, [@"void " stringByAppendingFormat:@"%@_impl(", name]).location;
    NSUInteger end = unique(source, [@"void " stringByAppendingFormat:@"%@_disp(", name]).location;
    if (start >= end) { throw std::runtime_error("Invalid IQ3 function bounds"); }
    NSRange range = NSMakeRange(start, end - start);
    NSMutableString * body = [[source substringWithRange:range] mutableCopy];
    auto change = [&](NSString * before, NSString * after) {
        [body replaceCharactersInRange:unique(body, before) withString:after];
    };
    change(@"float yl[32];", @"float2 yl[32];");
    change(@"float sumf[nr0]={0.f};", @"float2 sumf[nr0]={float2(0.f)};");
    change(@"yl[i] = y4[i];", @"yl[i] = float2(y4[i], y4[args.nb11/sizeof(float) + i]);");
    change(@"float2 sum = {0};", @"float2 sum[2] = {float2(0.f), float2(0.f)};");
    change(@"float sum_all = simd_sum(sumf[row]);", @"float2 sum_all = simd_sum(sumf[row]);");
    NSString * scale = xxs ? @" * 0.5f;" : @";";
    change([@"dst_f32[first_row + row] = sum_all" stringByAppendingString:scale],
           [NSString stringWithFormat:@"dst_f32[first_row + row] = sum_all.x%@\n"
                "            dst_f32[args.ne0 + first_row + row] = sum_all.y%@", scale, scale]);
    return [source stringByReplacingCharactersInRange:range withString:body];
}
