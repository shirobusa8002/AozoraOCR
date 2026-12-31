// Replay the incremental CPU work of the fixed-shape dispatch hook.
// Keep the bridge in a separate translation unit, as in the Metal backend.
#import <Foundation/Foundation.h>
#include "metal-bridge.h"
#include "metal-profile.h"
#include <algorithm>
#include <chrono>
#include <random>

static constexpr char target[] = "aozora_iq3_s_6656x19968_nt4_rt1";
static constexpr int repeats = 2000;

static double measure(const std::vector<std::string> & names, bool count, int hits) {
    ocr_profile::metal.fixed_calls = 0;
    auto start = std::chrono::steady_clock::now();
    for (int step = 0; step < repeats; ++step) {
        for (const auto & name : names) {
            if (aozora_fixed_enabled() && count && !std::strcmp(name.c_str(), target)) {
                aozora_fixed_dispatch();
            }
        }
    }
    auto elapsed = std::chrono::steady_clock::now() - start;
    if (ocr_profile::metal.fixed_calls != (count ? hits * repeats : 0)) { std::abort(); }
    return std::chrono::duration<double, std::nano>(elapsed).count() / repeats;
}

int main() {
    @autoreleasepool {
        setenv("AOZORA_PAGE_PAIR", "fixed", 1);
        NSData * data = [NSData dataWithContentsOfFile:@"docs/metal-pair-20261230.json"];
        if (!data) { return 2; }
        NSDictionary * root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        std::puts("phase,round,plain_ns,counted_ns,extra_ns");
        for (NSString * phase in @[@"both", @"tail"]) {
            NSDictionary * sample = root[@"profile"][phase];
            int n = [sample[@"samples"] intValue];
            std::vector<std::string> names;
            if (n <= 0) { return 2; }
            for (NSDictionary * group in sample[@"groups"]) {
                int calls = [group[@"calls"] intValue];
                for (NSString * fn in group[@"functions"]) {
                    bool replace = [fn isEqual:@"kernel_mul_mv_mma_iq3_s_f32_nt4_rt1"] &&
                        [group[@"lhs"] isEqual:@[@6656, @19968, @1, @1]];
                    names.insert(names.end(), calls, replace ? target : fn.UTF8String);
                }
            }
            int hits = [phase isEqual:@"both"] ? 56 : 0;
            if (names.size() != size_t(1180*n) || std::count(names.begin(), names.end(), target) != hits*n) { return 2; }
            std::mt19937 rng(13743);
            for (int i = 0; i <= 10; ++i) {
                std::shuffle(names.begin(), names.end(), rng);
                double ns[2];
                for (int j : {i%2, 1-i%2}) { ns[j] = measure(names, j, hits*n)/n; }
                if (i) { std::printf("%s,%d,%.2f,%.2f,%.2f\n", phase.UTF8String, i, ns[0], ns[1], ns[1]-ns[0]); }
            }
        }
    }
}
