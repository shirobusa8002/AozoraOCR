// Developer-only worker: one local OCR request per line. stdout is the private
// result channel, never a performance log. No HTTP listener is constructed.
#include "arg.h"
#include "build-info.h"
#include "common.h"
#include "server-context.h"
#include "profile.h"

#include <chrono>
#include <iostream>
#include <stdexcept>
#include <sys/resource.h>
#include <thread>

using Clock = std::chrono::steady_clock;

static double milliseconds(Clock::time_point start) {
    return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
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

static json infer(server_routes & routes, std::string body) {
    const std::function<bool()> stop = [] { return false; };
    server_http_req request{{}, {}, "/v1/chat/completions", "", std::move(body), {}, stop};
    ocr_profile::image.reset();
    ocr_profile::grammar.reset();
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
    return {{"content", choice.at("message").at("content")},
            {"finish_reason", choice.at("finish_reason")},
            {"timings", result.at("timings")}, {"elapsed_ms", elapsed},
            {"image_encode_ms", ocr_profile::image.ns.load() / 1e6},
            {"image_encode_calls", ocr_profile::image.calls.load()},
            {"grammar_ms", ocr_profile::grammar.ns.load() / 1e6},
            {"grammar_calls", ocr_profile::grammar.calls.load()},
            {"peak_rss_bytes", peak_rss_bytes()}};
}

static int serve(common_params & params) {
    server_context context;
    server_routes routes(params, context);
    const auto start = Clock::now();
    if (!context.load_model(params)) {
        return 3;
    }
    routes.update_meta(context);
    std::thread loop([&] { context.start_loop(); });
    int status = 0;
    try {
        const json ready = {{"revision", llama_commit()}, {"load_ms", milliseconds(start)},
                            {"peak_rss_bytes", peak_rss_bytes()}};
        std::cout << ready.dump() << std::endl;
        std::string body;
        while (std::getline(std::cin, body)) {
            validate_request(body);
            std::cout << infer(routes, std::move(body)).dump() << std::endl;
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
    llama_backend_init();
    llama_numa_init(params.numa);
    const int status = serve(params);
    llama_backend_free();
    return status;
}
