#include "metal-bridge.h"
#include "metal-profile.h"
#include <algorithm>

static thread_local std::vector<std::string> dispatches;

extern "C" bool aozora_collect_windows() { return ocr_profile::gpu_windows.active.load(); }
extern "C" void aozora_gpu_window(double start, double end) { ocr_profile::gpu_windows.record(start, end); }

extern "C" bool aozora_fixed_enabled() { return ocr_profile::use_fixed(); }
extern "C" void aozora_fixed_dispatch() { ++ocr_profile::metal.fixed_calls; }

extern "C" void aozora_begin_op() { dispatches.clear(); }

extern "C" void aozora_dispatch_name(const char * name) {
    dispatches.emplace_back(name ? name : "unknown");
}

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
                                  const int64_t * rhs, int fused, uint64_t matrix_bytes, double start, double end) {
    using Shape = ocr_profile::MetalProfile::Shape;
    Shape a{}, b{};
    if (lhs) { std::copy_n(lhs, a.size(), a.begin()); }
    if (rhs) { std::copy_n(rhs, b.size(), b.begin()); }
    ocr_profile::metal.record({op, type, a, b, fused, dispatches, matrix_bytes}, start, end);
}
