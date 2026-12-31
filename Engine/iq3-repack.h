#pragma once

#include <cstddef>
#include <cstring>

namespace iq3 {
enum class Order { stock, fields, rows4 };

static_assert(sizeof(block_iq3_s) == 110 && offsetof(block_iq3_s, qs) == 2 &&
              offsetof(block_iq3_s, qh) == 66 && offsetof(block_iq3_s, signs) == 74 &&
              offsetof(block_iq3_s, scales) == 106);

// Each plane starts at blockCount * the field's byte offset in a stock block.
template<bool reverse>
void transform(Order order, const void * source, void * destination, int k, int m) {
    const auto * src = static_cast<const unsigned char *>(source);
    auto * dst = static_cast<unsigned char *>(destination);
    const size_t width = k / 256, count = width * m;
    auto copy = [&](size_t plain, size_t packed, size_t bytes) {
        if constexpr (reverse) { std::memcpy(dst + plain, src + packed, bytes); }
        else { std::memcpy(dst + packed, src + plain, bytes); }
    };
    if (order == Order::stock) {
        copy(0, 0, count * 110);
    } else if (order == Order::fields) {
        for (size_t i = 0; i < count; ++i) {
            auto field = [&](size_t offset, size_t bytes) {
                copy(i*110 + offset, count*offset + i*bytes, bytes);
            };
            field(0, 2);
            field(2, 64);
            field(66, 8);
            field(74, 32);
            field(106, 4);
        }
    } else {
        for (size_t base = 0; base < count; base += width*4) {
            for (size_t col = 0; col < width; ++col) {
                for (size_t lane = 0; lane < 4; ++lane) {
                    copy((base + lane*width + col)*110, (base + col*4 + lane)*110, 110);
                }
            }
        }
    }
}
}
