// c++ -std=c++17 Scripts/test_metal_profile.cpp -o .build/test-metal-profile && .build/test-metal-profile
#include "../Engine/metal-profile.h"
#include <cassert>

int main() {
    using namespace ocr_profile;
    GPUWindows windows;
    windows.record(1, 2);
    assert(windows.finish().empty());
    windows.begin();
    windows.record(0, 1);
    windows.record(2, 1);
    windows.record(1, NAN);
    for (int i = 0; i < 300; ++i) { windows.record(i+1, i+2); }
    assert(!windows.active);
    auto captured = windows.finish();
    assert(captured.size() == 256 && captured.front()[0] == 1 && captured.back()[1] == 257);
    windows.begin();
    assert(windows.finish().empty());
    using Decode = MetalProfile::Decode;
    const MetalProfile::Key key{"MUL_MAT", "iq3_s", {6656, 17920, 1, 1}, {6656, 1, 1, 1}, 1, {"kernel"}, 256};
    const char * mode = std::getenv("AOZORA_PAGE_PAIR");
    const bool fixed = mode && std::strcmp(mode, "fixed") == 0;
    { Decode prompt(metal, false, 2, 0); assert(!metal.fixed_pair()); }
    { Decode both(metal, false, 2, 0, true); assert(metal.fixed_pair() == fixed); }
    assert(!metal.fixed_pair());
    { Decode tail(metal, true, 1, 9, false, true); assert(!metal.fixed_pair()); }
    { Decode both(metal, false, 2, 0, true); assert(!metal.packed_decode(true)); }
    pack_ready = true;
    { Decode prompt(metal, false, 2, 0); assert(!metal.packed_decode(true) && !metal.packed_decode(false)); }
    { Decode both(metal, false, 2, 0, true); assert(metal.packed_decode(true) && !metal.packed_decode(false)); }
    { Decode tail(metal, false, 1, 9, false, true); assert(metal.packed_decode(false) == packing()); }
    assert(!metal.packed_decode(true) && !metal.packed_decode(false));
    pack_ready = false;
    ++metal.fixed_calls;
    metal.reset(false);
    assert(metal.fixed_calls == 0);
    { Decode disabled(metal, true, 1, 8); assert(!metal.sampling()); }
    assert(!metal.select_rows2(6656, 19968));
    assert(!metal.select_rows2(6656, 19968, true));
    assert(!(use_rows2() && use_xxs_rows2()));
    {
        Decode single(metal, true, 1, 9);
        assert(!metal.sampling());
        assert(metal.select_rows2(6656, 19968) == use_rows2());
        assert(metal.select_rows2(19968, 6656) == use_rows2());
        assert(!metal.select_rows2(4096, 6656));
        assert(metal.select_rows2(6656, 19968, true) == use_xxs_rows2());
        assert(!metal.select_rows2(19968, 6656, true));
        assert(!metal.select_rows2(6656, 4096, true));
    }
    assert(metal.rows2_calls == (use_rows2() ? 2 : use_xxs_rows2() ? 1 : 0));
    metal.reset(true);
    assert(metal.rows2_calls == 0);
    { Decode prompt(metal, false, 1, 8); assert(!metal.sampling() && !metal.select_rows2(6656, 19968)); }
    { Decode batch(metal, true, 2, 8); assert(!metal.sampling() && !metal.select_rows2(6656, 19968)); }
    { Decode prompt(metal, false, 1, 8); assert(!metal.select_rows2(6656, 19968, true)); }
    { Decode batch(metal, true, 2, 8); assert(!metal.select_rows2(6656, 19968, true)); }
    { Decode early(metal, true, 1, 7); assert(!metal.sampling()); }
    {
        Decode sample(metal, true, 1, 8);
        assert(metal.sampling());
        metal.record(key, 1, 1.001);
        metal.record(key, 2, 2.002);
        auto other = key;
        std::get<2>(other)[1] += 1;
        metal.record(other, 3, 3.003);
        metal.record(key, 0, 2);
        metal.record(key, 1, 1);
        metal.record(key, 2, 1);
        metal.record(key, 1, NAN);
    }
    assert(!metal.sampling());
    metal.record(key, 1, 2);
    const auto report = metal.snapshot();
    assert(report.groups.size() == 2 && report.groups.at(key).calls == 2);
    assert(std::abs(report.groups.at(key).ms - 3) < 1e-8);
    assert(report.invalid_timestamps == 4);
    metal.reset(true);
    assert(metal.snapshot().groups.empty() && metal.snapshot().invalid_timestamps == 0);
    metal.reset(false, true);
    { Decode before(metal, false, 1, 0, false, true); assert(!metal.sampling()); }
    assert(metal.tail_decodes == 0);
    for (int phase = 0; phase < 2; ++phase) {
        for (int i = 1; i <= 50; ++i) {
            { Decode input(metal, false, 2, 8); assert(!metal.sampling()); }
            Decode sample(metal, false, phase ? 1 : 2, 8, !phase, phase);
            assert(metal.sampling() == (i == 9 || i == 25 || i == 41));
            metal.record(key, 1, phase ? 1.001 : 1.002);
        }
    }
    assert(metal.paired_decodes == 50 && metal.tail_decodes == 50);
    assert(metal.snapshot().samples == 3 && metal.snapshot(true).samples == 3);
    assert(std::abs(metal.snapshot().groups.at(key).ms - 6) < 1e-8);
    assert(std::abs(metal.snapshot(true).groups.at(key).ms - 3) < 1e-8);
    metal.reset(false);
    assert(metal.snapshot(true).groups.empty() && !metal.paired_decodes && !metal.tail_decodes);
}
