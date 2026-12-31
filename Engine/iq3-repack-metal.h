#pragma once

// In-memory b13743 edits, restricted to the two dense FFN shapes (519168
// blocks each). Keep the stock reduction, dequantization math and launch.
namespace iq3 {
static NSRange unique(NSString * source, NSString * marker) {
    NSRange r = [source rangeOfString:marker];
    if (r.location == NSNotFound || r.location != [source rangeOfString:marker options:NSBackwardsSearch].location) {
        throw std::runtime_error("Unexpected IQ3_S shader marker");
    }
    return r;
}

static void edit(NSMutableString * text, NSString * from, NSString * to) {
    [text replaceCharactersInRange:unique(text, from) withString:to];
}

static NSRange section(NSString * text, NSString * first, NSString * last) {
    NSUInteger start = unique(text, first).location, end = unique(text, last).location;
    if (end <= start) { throw std::runtime_error("Invalid IQ3_S shader span"); }
    return NSMakeRange(start, end-start);
}

static NSString * single_source(NSString * source, Order order) {
    if (order == Order::stock) { return source; }
    NSMutableString * result = [source mutableCopy];
    auto span = section(source, @"void kernel_mul_mv_iq3_s_f32_impl(", @"void kernel_mul_mv_iq3_s_f32_disp(");
    NSMutableString * body = [[source substringWithRange:span] mutableCopy];
    // Non-split groups always start at a multiple of four rows.
    if (order == Order::rows4) {
        edit(body, @"x + ibl;", @"x + 4*ibl;");
        edit(body, @"dh    += args.nb01/2;", @"dh += 55;");
        [body replaceOccurrencesOfString:@"+= args.nb01;" withString:@"+= 110;" options:0 range:NSMakeRange(0, body.length)];
    } else {
        edit(body, @"device const block_iq3_s * xr = x + ibl;",
             @"const int i = first_row*nb + ibl; device const uint8_t * p = (device const uint8_t *)src0;");
        edit(body, @"xr->qs", @"p + 2*519168 + 64*i");
        edit(body, @"xr->qh", @"p + 66*519168 + 8*i");
        edit(body, @"xr->signs", @"p + 74*519168 + 32*i");
        edit(body, @"xr->scales", @"p + 106*519168 + 4*i");
        edit(body, @"&xr->d", @"(device const half *)p + i");
        edit(body, @"dh    += args.nb01/2;", @"dh += nb;");
        edit(body, @"qs    += args.nb01;", @"qs += 64*nb;");
        edit(body, @"qh    += args.nb01;", @"qh += 8*nb;");
        edit(body, @"sc    += args.nb01;", @"sc += 4*nb;");
        edit(body, @"signs += args.nb01;", @"signs += 32*nb;");
    }
    [result replaceCharactersInRange:span withString:body];
    return result;
}

static NSString * mma_source(NSString * source, Order order, bool keepStock = false) {
    if (order == Order::stock) { return source; }
    NSMutableString * result = [source mutableCopy];
    auto span = section(source, @"template<short NT, short RT, typename block_q, short nl, ", @"#define MUL_MV_MMA_GEN(");
    NSMutableString * kernel = [[source substringWithRange:span] mutableCopy];
    edit(kernel, @"kernel void kernel_mul_mv_mma_gen(", @"kernel void packed_mma(");
    auto pointers = section(kernel, @"device const block_q * x[NT];", @"// B lane j");
    [kernel replaceCharactersInRange:pointers withString:@"const int width = args.ne00 / 256;\n"];
    NSString * call = @"dequantize_func(x[t] + ci/nl, ci%nl, w);";
    NSString * row = @"const int row = tile.i01 + 8*t + tile.fm;\n";
    if (order == Order::rows4) {
        edit(kernel, call, [row stringByAppendingString:
            @"const int i = (row & ~3)*width + 4*(ci/nl) + (row & 3);\n"
             "dequantize_func((device const block_q *)src0 + i, ci%nl, w);"]);
    } else {
        auto deq = section(source, @"void dequantize_iq3_s(", @"void dequantize_iq2_s(");
        NSMutableString * helper = [[source substringWithRange:deq] mutableCopy];
        // The span ends with the next function's template declaration.
        [helper deleteCharactersInRange:unique(helper, @"template <typename type4x4>")];
        edit(helper, @"dequantize_iq3_s(device const block_iq3_s * xb,", @"packed_deq(device const uint8_t * p, int i,");
        edit(helper, @"xb->d", @"((device const half *)p)[i]");
        edit(helper, @"xb->qs", @"p + 2*519168 + 64*i");
        edit(helper, @"xb->qh", @"(p + 66*519168 + 8*i)");
        edit(helper, @"xb->signs", @"p + 74*519168 + 32*i");
        edit(helper, @"xb->scales", @"(p + 106*519168 + 4*i)");
        edit(kernel, call, [row stringByAppendingString:
            @"packed_deq((device const uint8_t *)src0, row*width + ci/nl, ci%nl, w);"]);
        [kernel insertString:[@"template <typename type4x4>\n" stringByAppendingString:helper] atIndex:0];
    }
    [kernel appendString:@"template [[host_name(\"kernel_mul_mv_mma_iq3_s_f32_nt4_rt1\")]] kernel mul_mv_mma_t "
                         "packed_mma<4, 1, block_iq3_s, QK_NL, dequantize_iq3_s>;\n"];
    if (keepStock) {
        edit(kernel, @"kernel_mul_mv_mma_iq3_s_f32_nt4_rt1", @"aozora_pack_mma");
        return [result stringByAppendingString:kernel];
    }
    edit(result, @"MUL_MV_MMA_GEN(\"iq3_s\",   block_iq3_s,   QK_NL, dequantize_iq3_s)", kernel);
    return result;
}
}
