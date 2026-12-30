#include "metal-bridge.h"
#include "metal-profile.h"
#include <algorithm>

extern "C" bool aozora_sampling_decode() {
    return ocr_profile::metal.sampling();
}

extern "C" bool aozora_iq3_rows2_enabled() {
    return ocr_profile::use_rows2() || ocr_profile::use_xxs_rows2();
}

extern "C" bool aozora_iq3_xxs_rows2_enabled() {
    return ocr_profile::use_xxs_rows2();
}

extern "C" void aozora_record_gpu(const char * op, const char * type, const int64_t * lhs,
                                  const int64_t * rhs, int fused, double start, double end) {
    using Shape = ocr_profile::MetalProfile::Shape;
    Shape a{}, b{};
    if (lhs) { std::copy_n(lhs, a.size(), a.begin()); }
    if (rhs) { std::copy_n(rhs, b.size(), b.begin()); }
    ocr_profile::metal.record({op, type, a, b, fused}, start, end);
}
