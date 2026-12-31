#pragma once

#include <atomic>
#include <chrono>

// Process-wide counters. Report only when a single request is active.
namespace ocr_profile {
struct Counter {
    std::atomic<long long> ns{0};
    std::atomic<int> calls{0};

    void reset() {
        ns = 0;
        calls = 0;
    }

    struct Scope {
        Counter & counter;
        std::chrono::steady_clock::time_point start = std::chrono::steady_clock::now();
        ~Scope() {
            auto duration = std::chrono::steady_clock::now() - start;
            counter.ns += std::chrono::duration_cast<std::chrono::nanoseconds>(duration).count();
            ++counter.calls;
        }
    };
};

inline std::atomic<int> projector_device{-1};
inline Counter image;
inline Counter grammar;
} // namespace ocr_profile
