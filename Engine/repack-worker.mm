// One immutable model per development worker. Populate before serving requests.
#import <Metal/Metal.h>
#include "repack-worker.h"
#include "metal-profile.h"
#include <unordered_map>
#include <stdexcept>
#define GGML_COMMON_DECL_CPP
#include "ggml-common.h"
#include "iq3-repack.h"
#include "iq3-repack-metal.h"

static std::unordered_map<const void *, id<MTLBuffer>> packed;

bool aozora_packing() { return ocr_profile::packing(); }

bool aozora_pack_weight(const void * data) {
    static id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    id<MTLBuffer> buffer = [device newBufferWithLength:57108480 options:MTLResourceStorageModeShared];
    if (!buffer) { return false; }
    iq3::transform<false>(iq3::Order::rows4, data, buffer.contents, 6656, 19968);
    return packed.emplace(data, buffer).second;
}

void * aozora_packed_buffer(const void * data) {
    const auto & weights = packed;
    auto entry = weights.find(data);
    return entry == weights.end() ? nullptr : (__bridge void *)entry->second;
}

void aozora_count_packed(const char * name) {
    if (!name || !ocr_profile::audit_pack()) { return; }
    if (!strcmp(name, "aozora_pack_mma")) { ++ocr_profile::pack_mma; }
    if (!strcmp(name, "kernel_mul_mv_iq3_s_f32_pack")) { ++ocr_profile::pack_single; }
}

NSString * aozora_extend_packed(NSString * source, bool mma) {
    using namespace iq3;
    try {
        if (mma) { return mma_source(source, Order::rows4, true); }
        NSString * modified = single_source(source, Order::rows4);
        auto range = section(modified, @"template<int nr0, typename args_t>\nvoid kernel_mul_mv_iq3_s_f32_impl(",
                             @"template<int nr0, typename args_t>\nvoid kernel_mul_mv_iq2_s_f32_impl(");
        NSString * extra = [[modified substringWithRange:range]
            stringByReplacingOccurrencesOfString:@"kernel_mul_mv_iq3_s_f32" withString:@"kernel_mul_mv_iq3_s_f32_pack"];
        return [source stringByAppendingString:extra];
    } catch (const std::exception &) {
        return nil;
    }
}
