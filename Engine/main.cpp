// Developer-only worker: one local OCR request per line (two lines per pair).
// stdout is the private result channel. No HTTP listener is constructed.
#include "arg.h"
#include "build-info.h"
#include "common.h"
#include "server-context.h"
#include "profile.h"
#include "llama-model.h"
#include "metal-profile.h"
#include "repack-worker.h"

#include <chrono>
#include <cstdlib>
#include <future>
#include <iostream>
#include <stdexcept>
#include <sys/resource.h>
#include <thread>

using Clock = std::chrono::steady_clock;

static double milliseconds(Clock::time_point start) {
    return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
}

// Process-wide user and kernel CPU time, summed across all worker threads.
static double cpu_ms() {
    rusage u{};
    if (getrusage(RUSAGE_SELF, &u) != 0) { throw std::runtime_error("getrusage failed"); }
    return 1000.0 * (u.ru_utime.tv_sec + u.ru_stime.tv_sec) +
           (u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1000.0;
}

static json placement(llama_context * ctx) {
    const auto * model = llama_get_model(ctx);
    const int layers = llama_model_n_layer(model);
    json cpu = json::array();
    for (int i = 0; i < layers; ++i) {
        const auto type = ggml_backend_dev_type(model->dev_layer(i));
        if (type == GGML_BACKEND_DEVICE_TYPE_CPU) { cpu.push_back(i); }
        else if (type != GGML_BACKEND_DEVICE_TYPE_GPU && type != GGML_BACKEND_DEVICE_TYPE_IGPU) {
            throw std::runtime_error("Unknown layer device");
        }
    }
    const auto vision = ocr_profile::projector_device.load();
    const auto output = ggml_backend_dev_type(model->dev_output());
    auto gpu = [](int type) { return type == GGML_BACKEND_DEVICE_TYPE_GPU || type == GGML_BACKEND_DEVICE_TYPE_IGPU; };
    if (!gpu(vision) && vision != GGML_BACKEND_DEVICE_TYPE_CPU) { throw std::runtime_error("No projector"); }
    return {{"layers", layers}, {"cpuLayers", cpu}, {"gpuOutput", gpu(output)},
            {"gpuProjector", gpu(vision)}, {"threads", llama_n_threads(ctx)},
            {"batchThreads", llama_n_threads_batch(ctx)}};
}

static long peak_rss_bytes() {
    rusage usage{};
    if (getrusage(RUSAGE_SELF, &usage) != 0) {
        throw std::runtime_error("getrusage failed");
    }
    return usage.ru_maxrss; // macOS reports bytes. High-water mark since launch.
}

static void validate_request(const std::string & body) {
    const auto request = json::parse(body);
    const auto & messages = request.at("messages");
    const auto & parts = messages.at(1).at("content");
    if (request.at("stream") != false || request.at("response_format").at("type") != "json_schema" ||
        messages.size() != 2 || messages.at(0).at("role") != "system" ||
        !messages.at(0).at("content").is_string() || messages.at(1).at("role") != "user" ||
        parts.size() != 2 || parts.at(0).at("type") != "text" ||
        parts.at(1).at("type") != "image_url" ||
        parts.at(1).at("image_url").at("url").get<std::string>().rfind("data:image/jpeg;base64,", 0) != 0) {
        throw std::invalid_argument("expected a non-streaming OCR request");
    }
}

static json metal_report(bool tail = false) {
    const auto sample = ocr_profile::metal.snapshot(tail);
    json groups = json::array();
    for (const auto & [key, total] : sample.groups) {
        const auto & [op, type, lhs, rhs, nodes, functions, matrix_bytes] = key;
        groups.push_back({{"op", op}, {"sourceType", type},
                          {"functions", functions}, {"matrixBytes", matrix_bytes},
                          {"lhs", json::array({lhs[0], lhs[1], lhs[2], lhs[3]})},
                          {"rhs", json::array({rhs[0], rhs[1], rhs[2], rhs[3]})},
                          {"nodes", nodes}, {"calls", total.calls}, {"gpuMS", total.ms}});
    }
    return {{"samples", sample.samples}, {"afterTokens", ocr_profile::MetalProfile::after_tokens},
            {"invalidTimestamps", sample.invalid_timestamps}, {"groups", std::move(groups)}};
}

static json infer(server_routes & routes, std::string body, bool profile_metal, bool paired = false) {
    const std::function<bool()> stop = [] { return false; };
    server_http_req request{{}, {}, "/v1/chat/completions", "", std::move(body), {}, stop};
    if (!paired) {
        ocr_profile::image.reset();
        ocr_profile::grammar.reset();
        ocr_profile::metal.reset(profile_metal);
    }
    const auto start = Clock::now();
    auto response = routes.post_chat_completions(request);
    const auto elapsed = milliseconds(start);
    if (!response || response->status != 200 || response->is_stream()) {
        throw std::runtime_error("inference failed");
    }
    const auto result = json::parse(response->data);
    response->on_complete();
    const auto & choice = result.at("choices").at(0);
    // Forward only the final JSON, finish reason and measurements.
    json reply = {{"content", choice.at("message").at("content")},
            {"finish_reason", choice.at("finish_reason")},
            {"timings", result.at("timings")}, {"elapsed_ms", elapsed},
            {"peak_rss_bytes", peak_rss_bytes()}};
    if (paired) { return reply; } // Process-wide counters cannot be attributed to one page.
    reply["image_encode_ms"] = ocr_profile::image.ns.load() / 1e6;
    reply["image_encode_calls"] = ocr_profile::image.calls.load();
    reply["grammar_ms"] = ocr_profile::grammar.ns.load() / 1e6;
    reply["grammar_calls"] = ocr_profile::grammar.calls.load();
    if (profile_metal) {
        reply["metal"] = metal_report();
    }
    if (ocr_profile::use_rows2()) {
        reply["iq3Rows2Calls"] = ocr_profile::metal.rows2_calls.load();
    } else if (ocr_profile::use_xxs_rows2()) {
        reply["iq3XXSRows2Calls"] = ocr_profile::metal.rows2_calls.load();
    }
    return reply;
}

static int serve(common_params & params, bool grouped, bool profile_pair) {
    const char * flag = std::getenv("AOZORA_PROFILE_METAL");
    const bool profile_metal = flag && std::string(flag) == "1";
    server_context context;
    server_routes routes(params, context);
    const auto start = Clock::now();
    if (!context.load_model(params)) {
        return 3;
    }
    if (params.n_parallel == 2 && context.get_meta().slot_n_ctx != 8192) {
        std::cerr << "Expected 8192 tokens per OCR slot" << std::endl;
        return 3;
    }
    const bool trial = std::getenv("AOZORA_PACK_TRIAL") != nullptr;
    const auto pack_start = Clock::now();
#ifdef AOZORA_PACK_METAL
    if (trial && ocr_profile::packing()) {
        const auto * model = llama_get_model(context.get_llama_context());
        int count = 0;
        for (int i = 0; i < llama_model_n_layer(model); ++i) {
            for (auto role : {".ffn_gate.weight", ".ffn_up.weight"}) {
                const auto name = "blk." + std::to_string(i) + role;
                auto * w = model->get_tensor(name.c_str());
                if (!w || w->type != GGML_TYPE_IQ3_S || w->ne[0] != 6656 || w->ne[1] != 19968 ||
                    w->ne[2] != 1 || w->ne[3] != 1 || !ggml_is_contiguous(w) ||
                    !w->buffer || !w->data) { continue; }
                // b13743 marks even its shared and mapped Metal buffers as
                // non-host. Both expose data via newBufferWithBytesNoCopy.
                const std::string storage = ggml_backend_buffer_name(w->buffer);
                if (storage != "MTL0_Mapped" && storage != "MTL0") { continue; }
                if (!aozora_pack_weight(w->data)) { break; }
                ++count;
            }
        }
        ocr_profile::pack_ready = count == 56;
    }
#endif
    const double pack_ms = ocr_profile::pack_ready ? milliseconds(pack_start) : 0;
    routes.update_meta(context);
    std::thread loop([&] { context.start_loop(); });
    int status = 0;
    try {
        json ready = {{"revision", llama_commit()}, {"load_ms", milliseconds(start)},
                            {"peak_rss_bytes", peak_rss_bytes()}};
        const bool prepare_trial = std::getenv("AOZORA_PREPARE_TRIAL") != nullptr;
        const bool cpu_trial = std::getenv("AOZORA_CPU_TRIAL") != nullptr;
        if (cpu_trial) { ready["placement"] = placement(context.get_llama_context()); }
        if (trial) { ready["packReady"] = ocr_profile::pack_ready; }
        if (grouped) { ready["groupProtocol"] = 1; }
        std::cout << ready.dump() << std::endl;
        int page = 0;
        auto publish = [&](json reply) {
            if (grouped) { reply["pageIndex"] = page++; }
            std::cout << reply.dump() << std::endl;
        };
        std::string body;
        while (std::getline(std::cin, body)) {
            bool two = params.n_parallel == 2;
            if (grouped) {
                if (body != "1" && body != "2") { throw std::invalid_argument("Invalid group size"); }
                two = body == "2";
                if (!std::getline(std::cin, body)) { throw std::invalid_argument("Missing first page"); }
            }
            validate_request(body);
            if (two) {
                std::string second;
                if (!std::getline(std::cin, second)) { throw std::invalid_argument("Missing second page"); }
                validate_request(second);
                ocr_profile::metal.reset(false, profile_pair);
                if (trial) {
                    ocr_profile::image.reset();
                    ocr_profile::pack_mma = 0;
                    ocr_profile::pack_single = 0;
                }
                // Independent requests use separate server slots. Publish in book order.
                auto other = std::async(std::launch::async, [&routes, page = std::move(second)]() mutable {
                    return infer(routes, std::move(page), false, true);
                });
                publish(infer(routes, std::move(body), false, true));
                auto last = other.get();
                last["pairedDecodes"] = ocr_profile::metal.paired_decodes.load();
                if (trial) {
                    last["packMS"] = pack_ms;
                    last["pairImageMS"] = ocr_profile::image.ns.load() / 1e6;
                    if (ocr_profile::audit_pack()) {
                        last["packMMA"] = ocr_profile::pack_mma.load();
                        last["packSingle"] = ocr_profile::pack_single.load();
                    }
                }
                if (ocr_profile::use_fixed()) { last["fixedCalls"] = ocr_profile::metal.fixed_calls.load(); }
                if (profile_pair) {
                    last["pairProfile"] = {{"both", metal_report()}, {"tail", metal_report(true)},
                                           {"tailDecodes", ocr_profile::metal.tail_decodes.load()}};
                }
                last["peak_rss_bytes"] = peak_rss_bytes();
                publish(std::move(last));
                continue;
            }
            if (prepare_trial) { ocr_profile::gpu_windows.begin(); }
            const double before = cpu_trial ? cpu_ms() : 0;
            auto reply = infer(routes, std::move(body), profile_metal);
            if (prepare_trial) {
                json windows = json::array();
                for (const auto & w : ocr_profile::gpu_windows.finish()) {
                    windows.push_back(json::array({w[0], w[1]}));
                }
                reply["gpuWindows"] = std::move(windows);
            }
            if (cpu_trial) { reply["cpuMS"] = cpu_ms() - before; }
            publish(std::move(reply));
        }
        if (!std::cin.eof()) {
            status = 4;
        }
    } catch (const std::exception &) {
        // JSON exceptions can contain private image or text fragments.
        std::cerr << "OCR request failed" << std::endl;
        status = 4;
    }
    context.terminate();
    loop.join();
    return status;
}

int main(int argc, char ** argv) {
    if (argc == 2 && std::string(argv[1]) == "--revision") {
        std::cout << llama_commit() << std::endl;
        return 0;
    }
    common_init();
    common_params params;
    if (!common_params_parse(argc, argv, params, LLAMA_EXAMPLE_SERVER) ||
        params.model.path.empty() || params.mmproj.path.empty() || params.n_parallel != 1) {
        std::cerr << "Expected --model, --mmproj and --parallel 1" << std::endl;
        return 2;
    }
    const char * mode = std::getenv("AOZORA_PAGE_PAIR");
    const bool grouped = mode && std::string(mode) == "groups";
    const bool profile_pair = mode && std::string(mode) == "profile";
    if (grouped || profile_pair || ocr_profile::use_fixed() || (mode && std::string(mode) == "1")) {
        if (params.n_ctx != 8192 || params.kv_unified || !params.cont_batching ||
            std::getenv("AOZORA_PROFILE_METAL") || std::getenv("AOZORA_IQ3_ROWS2")) { return 2; }
        params.n_parallel = 2;
        params.n_ctx = 16384;
    }
    llama_backend_init();
    llama_numa_init(params.numa);
    const int status = serve(params, grouped, profile_pair);
    llama_backend_free();
    return status;
}
