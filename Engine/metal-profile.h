#pragma once

#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <map>
#include <mutex>
#include <string>
#include <tuple>

namespace ocr_profile {

// One server slot. Only sample the single-token decode after eight generated
// tokens, never a prompt tail, an image batch or model warmup.
struct MetalProfile {
    static constexpr int after_tokens = 8;
    using Shape = std::array<int64_t, 4>;
    using Key = std::tuple<std::string, std::string, Shape, Shape, int>;
    struct Total {
        int calls = 0;
        double ms = 0;
    };
    struct Report {
        std::map<Key, Total> groups;
        int invalid_timestamps = 0;
    };

    void reset(bool enabled) {
        std::lock_guard<std::mutex> guard(lock);
        report = {};
        requested = enabled;
    }

    struct Decode {
        MetalProfile & profile;
        Decode(MetalProfile & p, bool generating, int batch, int generated) : profile(p) {
            profile.active = profile.requested && generating && batch == 1 && generated == after_tokens;
        }
        ~Decode() { profile.active = false; }
        Decode(const Decode &) = delete;
    };

    bool sampling() const { return active.load(); }

    void record(const Key & key, double start, double end) {
        std::lock_guard<std::mutex> guard(lock);
        if (!active) { return; }
        if (!std::isfinite(start) || !std::isfinite(end) || start <= 0 || end <= start) {
            ++report.invalid_timestamps;
            return;
        }
        auto & group = report.groups[key];
        ++group.calls;
        group.ms += (end - start) * 1000;
    }

    Report snapshot() {
        std::lock_guard<std::mutex> guard(lock);
        return report;
    }

private:
    std::atomic<bool> requested{false};
    std::atomic<bool> active{false};
    std::mutex lock;
    Report report;
};

inline MetalProfile metal;
} // namespace ocr_profile
