#pragma once

#include "gguf.h"
#include <array>
#include <cstdio>
#include <memory>
#include <regex>
#include <stdexcept>
#include <string>
#include <vector>

namespace iq3 {
struct Tensor {
    std::string name;
    int columns, rows;
    size_t offset, bytes;
};

// Index the pinned Muse GGUF without allocating its tensor payloads.
inline std::vector<Tensor> targets(FILE * file) {
    if (!file) { throw std::runtime_error("Cannot open GGUF"); }
    std::unique_ptr<gguf_context, decltype(&gguf_free)> ctx(
        gguf_init_from_file_ptr(file, {true, nullptr}), gguf_free);
    if (!ctx || fseeko(file, 0, SEEK_END)) { throw std::runtime_error("Cannot read GGUF metadata"); }
    const auto end = ftello(file);
    if (end < 0) { throw std::runtime_error("Cannot size GGUF"); }
    const size_t data = gguf_get_data_offset(ctx.get());
    const std::regex ffn(R"(blk\.[0-9]+\.ffn_(gate|up|down)\.weight)");
    std::array<int, 3> counts{};
    std::vector<Tensor> found;
    for (int64_t i = 0; i < gguf_get_n_tensors(ctx.get()); ++i) {
        if (gguf_get_tensor_type(ctx.get(), i) != GGML_TYPE_IQ3_S) { continue; }
        std::string name = gguf_get_tensor_name(ctx.get(), i);
        std::smatch match;
        if (!std::regex_match(name, match, ffn)) { continue; }
        const int role = match[1] == "down" ? 2 : match[1] == "up" ? 1 : 0;
        const int k = role == 2 ? 19968 : 6656, m = role == 2 ? 6656 : 19968;
        auto ne = gguf_get_tensor_ne(ctx.get(), i);
        if (ne[0] != k || ne[1] != m || ne[2] != 1 || ne[3] != 1) { continue; }
        const size_t offset = gguf_get_tensor_offset(ctx.get(), i);
        const size_t bytes = gguf_get_tensor_size(ctx.get(), i);
        if (bytes != size_t(k/256)*m*110 || data > size_t(end) ||
            offset > size_t(end)-data || bytes > size_t(end)-data-offset) {
            throw std::runtime_error("Invalid IQ3_S tensor extent");
        }
        found.push_back({name, k, m, data + offset, bytes});
        ++counts[role];
    }
    if (counts != std::array<int, 3>{28, 28, 44}) {
        throw std::runtime_error("Expected Muse IQ3_S gate/up/down counts 28/28/44");
    }
    return found;
}
}
