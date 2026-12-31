#pragma once

#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <map>
#include <mutex>
#include <string>
#include <tuple>
#include <vector>

namespace ocr_profile {

// Only used by the single-slot preparation trial. Sample completed buffers
// at existing synchronization points without forcing additional GPU waits.
struct GPUWindows {
    std::atomic<bool> active{false};
    std::mutex lock;
    std::vector<std::array<double, 2>> intervals;

    void begin() {
        std::lock_guard<std::mutex> guard(lock);
        intervals.clear();
        active = true;
    }
    void record(double start, double end) {
        std::lock_guard<std::mutex> guard(lock);
        if (active && start > 0 && end > start && std::isfinite(end)) {
            intervals.push_back({start, end});
            if (intervals.size() == 256) { active = false; }
        }
    }
    auto finish() {
        std::lock_guard<std::mutex> guard(lock);
        active = false;
        return intervals;
    }
};
inline GPUWindows gpu_windows;

inline bool audit_pack() {
    static const bool audit = std::getenv("AOZORA_PACK_AUDIT") != nullptr;
    return audit;
}
inline bool packing() {
    static const bool enabled = std::getenv("AOZORA_PACK") != nullptr;
    return enabled;
}
inline std::atomic<int> pack_mma{0}, pack_single{0};
inline bool pack_ready = false;

inline bool use_fixed() {
    static const bool enabled = [] {
        const char * value = std::getenv("AOZORA_PAGE_PAIR");
        return value && std::strcmp(value, "fixed") == 0;
    }();
    return enabled;
}

inline bool use_rows2() {
    static const bool enabled = [] {
        const char * value = std::getenv("AOZORA_IQ3_ROWS2");
        return value && std::strcmp(value, "1") == 0;
    }();
    return enabled;
}

inline bool use_xxs_rows2() {
    static const bool enabled = [] {
        const char * value = std::getenv("AOZORA_IQ3_ROWS2");
        return value && std::strcmp(value, "xxs") == 0;
    }();
    return enabled;
}

// A paired request has separate sample windows for simultaneous decoding
// and for the remaining slot after the first page finishes.
struct MetalProfile {
    static constexpr int after_tokens = 8;
    using Shape = std::array<int64_t, 4>;
    using Key = std::tuple<std::string, std::string, Shape, Shape, int, std::vector<std::string>, uint64_t>;
    struct Total {
        int calls = 0;
        double ms = 0;
    };
    struct Report {
        std::map<Key, Total> groups;
        int invalid_timestamps = 0;
        int samples = 0;
    };

    void reset(bool enabled, bool pair = false) {
        std::lock_guard<std::mutex> guard(lock);
        report = {};
        tail_report = {};
        pair_requested = pair;
        paired_decodes = 0;
        tail_decodes = 0;
        rows2_calls = 0;
        fixed_calls = 0;
        requested = enabled;
    }

    struct Decode {
        MetalProfile & profile;
        Decode(MetalProfile & p, bool generating, int batch, int generated,
               bool both = false, bool remaining = false) : profile(p) {
            profile.pair_tokens = both && batch == 2;
            profile.single_token = (generating || (packing() && remaining)) && batch == 1;
            bool sample = profile.requested && profile.single_token && generated == after_tokens;
            bool tail = false;
            if (profile.pair_requested) {
                tail = remaining && batch == 1 && profile.paired_decodes > 0;
                const auto step = both && batch == 2 ? ++profile.paired_decodes :
                                  tail ? ++profile.tail_decodes : 0;
                sample = step == 9 || step == 25 || step == 41;
            } else if (both && batch == 2) {
                ++profile.paired_decodes;
            }
            if (sample) {
                std::lock_guard<std::mutex> guard(profile.lock);
                profile.record_tail = tail;
                ++(tail ? profile.tail_report : profile.report).samples;
            }
            profile.active = sample;
        }
        ~Decode() { profile.pair_tokens = false; profile.active = false; profile.single_token = false; }
        Decode(const Decode &) = delete;
    };

    bool packed_decode(bool pair) const {
        return pack_ready && (pair ? pair_tokens.load() : single_token.load());
    }
    bool fixed_pair() const { return use_fixed() && pair_tokens.load(); }
    std::atomic<int64_t> fixed_calls{0};
    bool sampling() const { return active.load(); }

    bool select_rows2(int columns, int rows, bool xxs = false) {
        if (!(xxs ? use_xxs_rows2() : use_rows2()) || !single_token) { return false; }
        const bool forward = columns == 6656 && rows == 19968;
        const bool reverse = columns == 19968 && rows == 6656;
        if (!forward && (xxs || !reverse)) { return false; }
        ++rows2_calls;
        return true;
    }

    std::atomic<int64_t> rows2_calls{0};
    std::atomic<int64_t> paired_decodes{0};
    std::atomic<int64_t> tail_decodes{0};

    void record(const Key & key, double start, double end) {
        std::lock_guard<std::mutex> guard(lock);
        if (!active) { return; }
        auto & target = record_tail ? tail_report : report;
        if (!std::isfinite(start) || !std::isfinite(end) || start <= 0 || end <= start) {
            ++target.invalid_timestamps;
            return;
        }
        auto & group = target.groups[key];
        ++group.calls;
        group.ms += (end - start) * 1000;
    }

    Report snapshot(bool tail = false) {
        std::lock_guard<std::mutex> guard(lock);
        return tail ? tail_report : report;
    }

private:
    std::atomic<bool> requested{false};
    std::atomic<bool> pair_requested{false};
    bool record_tail = false;
    Report tail_report;
    std::atomic<bool> active{false};
    std::atomic<bool> pair_tokens{false};
    std::atomic<bool> single_token{false};
    std::mutex lock;
    Report report;
};

inline MetalProfile metal;
} // namespace ocr_profile
