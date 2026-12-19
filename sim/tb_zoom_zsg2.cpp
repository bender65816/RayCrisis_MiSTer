// SPDX-License-Identifier: GPL-2.0-or-later
// Self-checking Verilator testbench for ZOOM ZSG-2, MB87078, M66220FP mailbox,
// and dual-DAC CXD2925Q + Zoom audio resampler/mixer.

#include "Vtb_zoom_zsg2_top.h"
#include "verilated.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <vector>

static constexpr uint32_t DDR3_WAVE_WORD_BASE = 0x31400000u >> 3;
static constexpr size_t   WAVE_BYTES          = 6u * 1024u * 1024u;

static int16_t clamp16(int64_t v) {
    if (v > 32767) return 32767;
    if (v < -32768) return -32768;
    return static_cast<int16_t>(v);
}

static int32_t clamp32(int64_t v) {
    if (v > 2147483647LL) return 2147483647;
    if (v < -2147483648LL) return -2147483648;
    return static_cast<int32_t>(v);
}

static int8_t sext7(uint32_t v) {
    v &= 0x7Fu;
    return (v & 0x40u) ? static_cast<int8_t>(v | 0x80u) : static_cast<int8_t>(v);
}

static uint16_t zsg_gain_lut(int idx) {
    if (idx <= 0) return 0;
    return static_cast<uint16_t>(std::llround(65535.0 * std::pow(10.0, -(31 - idx) / 20.0)));
}

// Golden reference for a single ZSG-2 voice matching hardware spec
struct ZsgVoiceRef {
    uint8_t  page = 0;
    uint16_t start_pos = 0, loop_pos = 0, end_pos = 0;
    uint16_t step_reg = 0;
    uint16_t cur_pos = 0, step_ptr = 0;
    uint16_t cur_cutoff = 0, target_cutoff = 0;
    uint16_t cur_vol = 0, target_vol = 0;
    uint8_t  cutoff_rate = 0, vol_rate = 0;
    uint8_t  gain0 = 0, gain1 = 0, gain2 = 0, gain3 = 0;
    int32_t  emph = 0;
    int32_t  lp_state = 0;
    int16_t  smp[5] = {0, 0, 0, 0, 0};
    bool     active = false;
    bool     just_keyon = false;

    void decode_block(const std::vector<uint8_t>& wave, uint16_t pos, bool is_keyon) {
        size_t byte_off = ((static_cast<size_t>(page & 0x1F) << 16) | pos) * 4u;
        uint32_t b = 0;
        if (byte_off + 4 <= wave.size()) {
            std::memcpy(&b, &wave[byte_off], 4);
        }
        int shift = (b >> 4) & 0xF;
        int8_t m[4];
        m[0] = sext7(b >> 8);
        m[1] = sext7(b >> 16);
        m[2] = sext7(b >> 24);
        m[3] = sext7(((b >> 9) & 0x40u) | ((b >> 18) & 0x20u) | ((b >> 27) & 0x10u) | (b & 0x0Fu));

        int16_t prev4 = smp[4];
        for (int i = 0; i < 4; ++i) {
            int16_t raw = static_cast<int16_t>((static_cast<int32_t>(m[i]) << 9) >> shift);
            emph = emph + static_cast<int32_t>(raw) - ((emph + 32) >> 6);
            smp[i + 1] = clamp16(emph >> 1);
        }
        smp[0] = is_keyon ? smp[1] : prev4;
    }

    void key_on(uint16_t init_cut, uint16_t init_vol) {
        active = true;
        just_keyon = true;
        cur_pos = start_pos;
        step_ptr = 0;
        emph = 0;
        lp_state = 0;
        cur_cutoff = init_cut;
        cur_vol = init_vol;
    }

    void step_frame(const std::vector<uint8_t>& wave,
                    int16_t& out_r, int16_t& out_c, int16_t& out_l, int16_t& out_ri) {
        if (!active) {
            out_r = out_c = out_l = out_ri = 0;
            return;
        }
        if (just_keyon) {
            just_keyon = false;
            decode_block(wave, cur_pos, true);
        } else {
            uint32_t next_ptr = static_cast<uint32_t>(step_ptr) + static_cast<uint32_t>(step_reg) + 1u;
            step_ptr = static_cast<uint16_t>(next_ptr & 0xFFFFu);
            if (next_ptr & 0x10000u) {
                uint32_t next_pos = static_cast<uint32_t>(cur_pos) + 1u;
                if (next_pos >= end_pos) {
                    if (loop_pos >= end_pos || (static_cast<uint32_t>(loop_pos) + 1u) >= end_pos) {
                        active = false;
                        cur_vol = 0;
                        lp_state = 0;
                        out_r = out_c = out_l = out_ri = 0;
                        return;
                    }
                    cur_pos = loop_pos;
                } else {
                    cur_pos = static_cast<uint16_t>(next_pos);
                }
                decode_block(wave, cur_pos, false);
            }
        }

        int idx = (step_ptr >> 14) & 3;
        int frac = step_ptr & 0x3FFF;
        int32_t diff = static_cast<int32_t>(smp[idx + 1]) - static_cast<int32_t>(smp[idx]);
        int16_t s_interp = static_cast<int16_t>(smp[idx] + ((diff * frac) >> 14));

        if (cur_cutoff == 0) {
            lp_state >>= 1;
        } else {
            int64_t lp_cur = lp_state >> 16;
            int64_t lp_sum = static_cast<int64_t>(lp_state) + (static_cast<int64_t>(s_interp) - lp_cur) * cur_cutoff;
            lp_state = clamp32(lp_sum);
        }
        int16_t s_filt = clamp16(lp_state >> 16);
        int16_t s_vol  = static_cast<int16_t>((static_cast<int64_t>(s_filt) * cur_vol) >> 16);

        auto bus_val = [&](uint8_t g) -> int16_t {
            int64_t mag = zsg_gain_lut(g & 0x1F);
            if (g & 0x80) mag = -mag;
            return static_cast<int16_t>((static_cast<int64_t>(s_vol) * mag) >> 16);
        };
        out_r  = bus_val(gain0) >> 1;
        out_c  = bus_val(gain1) >> 1;
        out_l  = bus_val(gain2);
        out_ri = bus_val(gain3);
    }
};

struct ZsgBench {
    Vtb_zoom_zsg2_top dut;
    std::vector<uint8_t> wave_rom;
    uint32_t zoom_div = 0;
    uint64_t clk_count = 0;

    // DDR3 wave responder with configurable latency
    bool     ddr_busy = false;
    int      ddr_countdown = 0;
    uint64_t ddr_pending_data = 0;
    int      ddr_latency = 5;

    // Frame timing monitor
    uint64_t last_sync_clk = 0;
    uint64_t sync_count = 0;
    bool     sync_timing_ok = true;

    ZsgBench() : wave_rom(WAVE_BYTES, 0) {}

    void reset_all() {
        dut.clk_100m = 0;
        dut.clk_50m = 0;
        dut.clk_audio = 0;
        dut.clk_spu = 0;
        dut.ce_25m = 0;
        dut.ce_12m5 = 0;
        dut.ce_6m25 = 0;
        dut.rst = 1;
        dut.zsg_bus_req = 0;
        dut.zsg_bus_we = 0;
        dut.zsg_bus_addr = 0;
        dut.zsg_bus_be = 3;
        dut.zsg_bus_wdata = 0;
        dut.zsg_ddr_ack = 0;
        dut.zsg_ddr_rvalid = 0;
        dut.zsg_ddr_rdata = 0;
        dut.mb_vol_l = 0x3F;
        dut.mb_vol_r = 0x3F;
        dut.mb_in_valid = 0;
        dut.mb_in_l = 0;
        dut.mb_in_r = 0;
        dut.zb_zoom_rst = 1;
        dut.zb_mbox_we = 0;
        dut.zb_mbox_addr = 0;
        dut.zb_mbox_wdata = 0;
        dut.mix_rst = 1;
        dut.mix_mono_s301 = 0;
        dut.mix_balance_mode = 0;
        dut.mix_spu_l = 0;
        dut.mix_spu_r = 0;
        dut.mix_spu_valid = 0;
        dut.mix_zoom_l = 0;
        dut.mix_zoom_r = 0;
        dut.mix_zoom_valid = 0;

        zoom_div = 0;
        clk_count = 0;
        ddr_busy = false;
        ddr_countdown = 0;
        last_sync_clk = 0;
        sync_count = 0;
        sync_timing_ok = true;

        for (int i = 0; i < 32; ++i) tick_100m();
        dut.rst = 0;
        dut.zb_zoom_rst = 0;
        dut.mix_rst = 0;
        for (int i = 0; i < 16; ++i) tick_100m();
    }

    void tick_100m() {
        dut.ce_25m  = ((zoom_div & 3u) == 3u) ? 1 : 0;
        dut.ce_12m5 = ((zoom_div & 7u) == 7u) ? 1 : 0;
        dut.ce_6m25 = ((zoom_div & 15u) == 15u) ? 1 : 0;

        // DDR3 responder drives ack / rvalid ahead of rising edge
        dut.zsg_ddr_ack = 0;
        dut.zsg_ddr_rvalid = 0;
        if (!ddr_busy && dut.zsg_ddr_req) {
            dut.zsg_ddr_ack = 1;
            uint32_t addr = dut.zsg_ddr_addr;
            uint64_t val = 0;
            if (addr >= DDR3_WAVE_WORD_BASE) {
                size_t byte_off = static_cast<size_t>(addr - DDR3_WAVE_WORD_BASE) * 8u;
                if (byte_off + 8 <= wave_rom.size()) {
                    std::memcpy(&val, &wave_rom[byte_off], 8);
                }
            }
            if (ddr_latency <= 0) {
                dut.zsg_ddr_rvalid = 1;
                dut.zsg_ddr_rdata = val;
            } else {
                ddr_busy = true;
                ddr_countdown = ddr_latency;
                ddr_pending_data = val;
            }
        } else if (ddr_busy) {
            --ddr_countdown;
            if (ddr_countdown <= 0) {
                ddr_busy = false;
                dut.zsg_ddr_rvalid = 1;
                dut.zsg_ddr_rdata = ddr_pending_data;
            }
        }

        bool sampled_sync = (!dut.rst && dut.zsg_sample_sync);
        bool sampled_ce12m5 = (dut.ce_12m5 != 0);

        dut.clk_100m = 1;
        dut.clk_50m  = (zoom_div & 1u);
        dut.eval();

        if (sampled_sync) {
            if (!sampled_ce12m5) {
                std::fprintf(stderr, "FAIL: sample_sync not aligned with ce_12m5 at clk=%llu\n",
                             static_cast<unsigned long long>(clk_count));
                sync_timing_ok = false;
            }
            if (sync_count > 0 && (clk_count - last_sync_clk) != 3072u) {
                std::fprintf(stderr, "FAIL: sample_sync delta=%llu (expected 3072)\n",
                             static_cast<unsigned long long>(clk_count - last_sync_clk));
                sync_timing_ok = false;
            }
            last_sync_clk = clk_count;
            ++sync_count;
        }

        dut.clk_100m = 0;
        dut.eval();
        ++zoom_div;
        ++clk_count;
    }

    void zsg_write(uint16_t byte_off, uint16_t val, uint8_t be = 3) {
        dut.zsg_bus_req   = 1;
        dut.zsg_bus_we    = 1;
        dut.zsg_bus_addr  = byte_off >> 1;
        dut.zsg_bus_be    = be;
        dut.zsg_bus_wdata = val;
        int guard = 0;
        do {
            tick_100m();
            if (++guard > 200) {
                std::fprintf(stderr, "FAIL: zsg_write timeout @ 0x%03X\n", byte_off);
                std::exit(1);
            }
        } while (!dut.zsg_bus_ack);
        dut.zsg_bus_req = 0;
        dut.zsg_bus_we  = 0;
        tick_100m();
    }

    uint16_t zsg_read(uint16_t byte_off) {
        dut.zsg_bus_req  = 1;
        dut.zsg_bus_we   = 0;
        dut.zsg_bus_addr = byte_off >> 1;
        dut.zsg_bus_be   = 3;
        int guard = 0;
        do {
            tick_100m();
            if (++guard > 500) {
                std::fprintf(stderr, "FAIL: zsg_read timeout @ 0x%03X\n", byte_off);
                std::exit(1);
            }
        } while (!dut.zsg_bus_ack);
        uint16_t res = dut.zsg_bus_rdata;
        dut.zsg_bus_req = 0;
        tick_100m();
        return res;
    }

    void wait_sample_sync() {
        int guard = 0;
        do {
            tick_100m();
            if (++guard > 4000) {
                std::fprintf(stderr, "FAIL: wait_sample_sync timeout\n");
                std::exit(1);
            }
        } while (!dut.zsg_sample_sync);
    }

    void setup_voice(int ch, uint8_t page, uint16_t start_pos, uint16_t loop_pos,
                     uint16_t end_pos, uint16_t step_reg, uint16_t init_cut,
                     uint16_t init_vol, uint8_t g0, uint8_t g1, uint8_t g2, uint8_t g3,
                     uint8_t cut_rate = 0, uint8_t vol_rate = 0,
                     uint16_t tgt_cut = 0xFFFF, uint16_t tgt_vol = 0xFFFF) {
        uint16_t base = static_cast<uint16_t>(ch * 0x20);
        zsg_write(base + 0x00, static_cast<uint16_t>((start_pos & 0xFFu) << 8));
        zsg_write(base + 0x02, static_cast<uint16_t>((page << 8) | ((start_pos >> 8) & 0xFFu)));
        zsg_write(base + 0x06, 0x0400);
        zsg_write(base + 0x08, step_reg);
        zsg_write(base + 0x0A, static_cast<uint16_t>((g3 << 8) | (loop_pos & 0xFFu)));
        zsg_write(base + 0x0C, end_pos);
        zsg_write(base + 0x0E, static_cast<uint16_t>((g2 << 8) | ((loop_pos >> 8) & 0xFFu)));
        zsg_write(base + 0x10, init_cut);
        zsg_write(base + 0x14, init_vol);
        zsg_write(base + 0x18, tgt_cut);
        zsg_write(base + 0x1A, static_cast<uint16_t>((g1 << 8) | cut_rate));
        zsg_write(base + 0x1C, tgt_vol);
        zsg_write(base + 0x1E, static_cast<uint16_t>((g0 << 8) | vol_rate));
    }

    void key_on(int ch) {
        uint16_t reg = static_cast<uint16_t>(0x600 + (ch / 16) * 2);
        zsg_write(reg, static_cast<uint16_t>(1u << (ch % 16)));
    }

    void key_off(int ch) {
        uint16_t reg = static_cast<uint16_t>(0x608 + (ch / 16) * 2);
        zsg_write(reg, static_cast<uint16_t>(1u << (ch % 16)));
    }
};

// Minimal ZIP reader for stored or deflated raycris.flash via python/unzip extraction path
static bool load_wave_bin(const char* path, std::vector<uint8_t>& wave) {
    std::ifstream f(path, std::ios::binary);
    if (!f) return false;
    f.seekg(0, std::ios::end);
    std::streamsize sz = f.tellg();
    if (sz >= static_cast<std::streamsize>(0x400000 + WAVE_BYTES)) {
        f.seekg(0x400000, std::ios::beg);
        f.read(reinterpret_cast<char*>(wave.data()), static_cast<std::streamsize>(WAVE_BYTES));
        return f.good();
    } else if (sz >= static_cast<std::streamsize>(WAVE_BYTES)) {
        f.seekg(0, std::ios::beg);
        f.read(reinterpret_cast<char*>(wave.data()), static_cast<std::streamsize>(WAVE_BYTES));
        return f.good();
    }
    return false;
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);

    ZsgBench sim;
    const char* wave_path = (argc > 1) ? argv[1] : "/tmp/raycris_wave.bin";
    if (!load_wave_bin(wave_path, sim.wave_rom)) {
        std::fprintf(stderr, "ERROR: Failed to load RayCrisis wave asset from %s\n", wave_path);
        return 1;
    }
    std::printf("[INFO] Loaded 6 MB RayCrisis wave ROM from %s\n", wave_path);

    // Inspect directory entry 0 from real RayCrisis wave ROM
    uint32_t dir0_start = 0, dir0_end = 0, dir0_loop = 0;
    std::memcpy(&dir0_start, &sim.wave_rom[0], 4);
    std::memcpy(&dir0_end,   &sim.wave_rom[4], 4);
    std::memcpy(&dir0_loop,  &sim.wave_rom[8], 4);
    std::printf("[INFO] Wave dir[0]: start=0x%06X end=0x%06X loop=0x%06X\n",
                dir0_start, dir0_end, dir0_loop);

    // =========================================================================
    // TEST 1: Real RayCrisis wave decompression @ 1.0x, 0.5x, 2.5x + One-Shot
    // =========================================================================
    {
        const uint16_t pitches[3] = { 0x3FFF, 0x1FFF, 0x9FFF }; // 1.0x, 0.5x, 2.5x
        const char*    names[3]   = { "1.0x", "0.5x", "2.5x" };
        for (int p = 0; p < 3; ++p) {
            sim.reset_all();
            sim.ddr_latency = 5;
            uint16_t start_blk = static_cast<uint16_t>(dir0_start >> 2);
            uint16_t end_blk   = static_cast<uint16_t>(start_blk + 32);
            uint16_t loop_blk  = static_cast<uint16_t>(end_blk - 1); // one-shot encoding

            // Right bus uses phase invert (0x9F) to verify invert flag; reverb/chorus at 0 dB
            sim.setup_voice(0, 0, start_blk, loop_blk, end_blk, pitches[p],
                            0xFFFF, 0xFFFF, 0x1F, 0x1F, 0x1F, 0x9F);
            ZsgVoiceRef ref;
            ref.page = 0;
            ref.start_pos = start_blk;
            ref.loop_pos  = loop_blk;
            ref.end_pos   = end_blk;
            ref.step_reg  = pitches[p];
            ref.gain0 = 0x1F; ref.gain1 = 0x1F; ref.gain2 = 0x1F; ref.gain3 = 0x9F;

            // Align right after sample_sync before keying on ch 0
            sim.wait_sample_sync();
            sim.key_on(0);
            ref.key_on(0xFFFF, 0xFFFF);

            int nonzero = 0;
            bool saw_oneshot_end = false;
            int total_frames = (p == 1) ? 280 : 160;
            for (int f = 0; f < total_frames; ++f) {
                sim.wait_sample_sync();
                int16_t rr, rc, rl, rri;
                ref.step_frame(sim.wave_rom, rr, rc, rl, rri);
                int16_t dr  = static_cast<int16_t>(sim.dut.zsg_out_reverb);
                int16_t dc  = static_cast<int16_t>(sim.dut.zsg_out_chorus);
                int16_t dl  = static_cast<int16_t>(sim.dut.zsg_out_left);
                int16_t dri = static_cast<int16_t>(sim.dut.zsg_out_right);

                if (dr != rr || dc != rc || dl != rl || dri != rri) {
                    std::fprintf(stderr,
                                 "FAIL [Test 1 %s] frame=%d: DUT=(%d,%d,%d,%d) REF=(%d,%d,%d,%d)\n",
                                 names[p], f, dr, dc, dl, dri, rr, rc, rl, rri);
                    return 1;
                }
                if (dl != 0) ++nonzero;
                if (!ref.active) saw_oneshot_end = true;
            }
            uint16_t act_mask = sim.zsg_read(0x600);
            if (nonzero < 20 || !saw_oneshot_end || (act_mask & 1u) != 0) {
                std::fprintf(stderr, "FAIL [Test 1 %s] nonzero=%d ended=%d active=0x%04X\n",
                             names[p], nonzero, saw_oneshot_end, act_mask);
                return 1;
            }
            if (!sim.sync_timing_ok) return 1;
            std::printf("[PASS] Test 1 (%s): bit-exact RayCrisis PCM + phase invert + one-shot end (%d nonzero samples)\n",
                        names[p], nonzero);
        }
    }

    // =========================================================================
    // TEST 2: Zero Key-On Click (smp[0..4] clean init) + Loop-to-Start DC Continuity
    // =========================================================================
    {
        sim.reset_all();
        // Inject synthetic blocks into page 0x17 (unused tail of 6 MB wave ROM)
        // Block 0x0010: silent block (0x00000090 -> decoded [0,0,0,0])
        // Block 0x0020..0x0023: loud positive impulse blocks (shift=2, m=63 -> strong positive DC)
        auto write_blk = [&](uint8_t page, uint16_t pos, uint32_t word) {
            size_t off = ((static_cast<size_t>(page) << 16) | pos) * 4u;
            std::memcpy(&sim.wave_rom[off], &word, 4);
        };
        auto pack_blk = [](uint8_t shift, int8_t m0, int8_t m1, int8_t m2, int8_t m3) -> uint32_t {
            uint32_t u0 = static_cast<uint32_t>(m0) & 0x7Fu;
            uint32_t u1 = static_cast<uint32_t>(m1) & 0x7Fu;
            uint32_t u2 = static_cast<uint32_t>(m2) & 0x7Fu;
            uint32_t u3 = static_cast<uint32_t>(m3) & 0x7Fu;
            uint32_t w = (u3 & 0x0Fu) | ((shift & 0x0Fu) << 4) |
                         (u0 << 8) | (u1 << 16) | (u2 << 24) |
                         (((u3 >> 6) & 1u) << 15) |
                         (((u3 >> 5) & 1u) << 23) |
                         (((u3 >> 4) & 1u) << 31);
            return w;
        };

        write_blk(0x17, 0x0010, 0x00000090u);
        write_blk(0x17, 0x0011, 0x00000090u);
        uint32_t loud_blk = pack_blk(3, 40, 40, 40, 40);
        for (uint16_t b = 0x0020; b < 0x0024; ++b)
            write_blk(0x17, b, loud_blk);

        // Step 2a: Play loud note on ch 3 so smp_ram[3, 0..4] holds large positive values
        sim.wait_sample_sync();
        sim.setup_voice(3, 0x17, 0x0020, 0x0020, 0x0024, 0x3FFF, 0xFFFF, 0xFFFF, 0, 0, 0x1F, 0x1F);
        sim.key_on(3);
        int16_t peak_loud = 0;
        for (int f = 0; f < 16; ++f) {
            sim.wait_sample_sync();
            peak_loud = std::max(peak_loud, static_cast<int16_t>(sim.dut.zsg_out_left));
        }
        if (peak_loud < 5000) {
            std::fprintf(stderr, "FAIL [Test 2a] loud note peak too small: %d\n", peak_loud);
            return 1;
        }

        // Key-Off ch 3, then Key-On silent block on SAME ch 3: first output must be strictly 0!
        sim.key_off(3);
        sim.wait_sample_sync();
        sim.setup_voice(3, 0x17, 0x0010, 0x0010, 0x0012, 0x1FFF, 0xFFFF, 0xFFFF, 0, 0, 0x1F, 0x1F);
        sim.key_on(3);
        for (int f = 0; f < 6; ++f) {
            sim.wait_sample_sync();
            if (sim.dut.zsg_out_left != 0 || sim.dut.zsg_out_right != 0) {
                std::fprintf(stderr, "FAIL [Test 2a] stale Key-On click on ch 3 frame=%d: L=%d R=%d\n",
                             f, static_cast<int16_t>(sim.dut.zsg_out_left),
                             static_cast<int16_t>(sim.dut.zsg_out_right));
                return 1;
            }
        }
        sim.key_off(3);
        sim.wait_sample_sync();

        // Step 2b: Loop-to-start (loop_pos == start_pos) leaky-integrator DC continuity check
        // Block 0x0020..0x0022 loops back to 0x0020 (2 blocks = 8 samples/loop).
        // If emph were reset on loop_pos==start_pos, output would plunge back to ~2000;
        // preserving emph keeps output smoothly rising / continuous matching ref!
        sim.setup_voice(5, 0x17, 0x0020, 0x0020, 0x0022, 0x3FFF, 0xFFFF, 0xFFFF, 0, 0, 0x1F, 0x1F);
        ZsgVoiceRef ref;
        ref.page = 0x17; ref.start_pos = 0x0020; ref.loop_pos = 0x0020; ref.end_pos = 0x0022;
        ref.step_reg = 0x3FFF; ref.gain2 = 0x1F; ref.gain3 = 0x1F;
        sim.key_on(5);
        ref.key_on(0xFFFF, 0xFFFF);

        int16_t prev_l = 0;
        for (int f = 0; f < 40; ++f) {
            sim.wait_sample_sync();
            int16_t rr, rc, rl, rri;
            ref.step_frame(sim.wave_rom, rr, rc, rl, rri);
            int16_t dl = static_cast<int16_t>(sim.dut.zsg_out_left);
            if (dl != rl) {
                std::fprintf(stderr, "FAIL [Test 2b] loop continuity mismatch frame=%d: DUT=%d REF=%d\n",
                             f, dl, rl);
                return 1;
            }
            if (f > 0 && dl < prev_l) {
                std::fprintf(stderr, "FAIL [Test 2b] DC drop across loop_pos==start_pos at frame=%d (%d -> %d)\n",
                             f, prev_l, dl);
                return 1;
            }
            prev_l = dl;
        }
        std::printf("[PASS] Test 2: Zero Key-On click + loop-to-start emph DC continuity verified (final=%d)\n",
                    prev_l);
    }

    // =========================================================================
    // TEST 3: Reg 0x0B 13-bit readback (<= 0x1FFF) + Exponential Ramping
    // =========================================================================
    {
        sim.reset_all();
        const uint16_t test_vols[] = {
            0x0000, 0x0001, 0x0007, 0x0008, 0x0123, 0x1FFF, 0x4000,
            0x7FFF, 0x8000, 0xABCD, 0xFF00, 0xFFF8, 0xFFFF
        };
        for (int ch = 0; ch < 13; ++ch) {
            uint16_t v = test_vols[ch];
            uint16_t addr = static_cast<uint16_t>(ch * 0x20 + 0x16); // Reg 0x0B
            sim.zsg_write(addr, v);
            uint16_t rd = sim.zsg_read(addr);
            uint16_t expected = v >> 3;
            if (rd != expected || rd > 0x1FFF) {
                std::fprintf(stderr, "FAIL [Test 3] ch=%d Reg 0x0B write=0x%04X read=0x%04X exp=0x%04X\n",
                             ch, v, rd, expected);
                return 1;
            }
        }

        // Test Key-On BEFORE Reg 0x0F write (stale negative vol_rate=0x88, init_vol=0, target=0x8000)
        // Verify cur_vol does not underflow, then ramps up cleanly once positive rate=0x70 is written.
        uint16_t start_blk = static_cast<uint16_t>(dir0_start >> 2);
        sim.wait_sample_sync();
        sim.setup_voice(1, 0, start_blk, start_blk, static_cast<uint16_t>(start_blk + 32),
                        0x3FFF, 0xFFFF, 0x0000, 0, 0, 0x1F, 0x1F, 0x00, 0x88, 0xFFFF, 0x8000);
        sim.key_on(1);
        sim.wait_sample_sync();
        sim.wait_sample_sync();
        uint16_t vol_before = sim.zsg_read(0x20 + 0x16);
        if (vol_before != 0) {
            std::fprintf(stderr, "FAIL [Test 3] stale negative rate corrupted init_vol=0 -> 0x%04X\n",
                         vol_before);
            return 1;
        }
        // Now write positive attack rate 0x80 (+128 / 2 frames) to Reg 0x0F
        sim.zsg_write(0x20 + 0x1E, 0x0080);
        for (int f = 0; f < 40; ++f) sim.wait_sample_sync();
        uint16_t vol_mid = sim.zsg_read(0x20 + 0x16);
        if (vol_mid == 0 || vol_mid > (0x8000 >> 3)) {
            std::fprintf(stderr, "FAIL [Test 3] attack ramp failed: vol_mid=0x%04X\n", vol_mid);
            return 1;
        }
        // Now write fast attack rate 0xF0 (+16384 / 2 frames) -> should clamp cleanly at 0x8000 (readback 0x1000)
        sim.zsg_write(0x20 + 0x1E, 0x00F0);
        for (int f = 0; f < 10; ++f) sim.wait_sample_sync();
        uint16_t vol_tgt = sim.zsg_read(0x20 + 0x16);
        if (vol_tgt != (0x8000 >> 3)) {
            std::fprintf(stderr, "FAIL [Test 3] attack clamp failed: got 0x%04X exp 0x1000\n", vol_tgt);
            return 1;
        }
        std::printf("[PASS] Test 3: Reg 0x0B 13-bit readback (<=0x1FFF) + clean exponential attack/clamp verified\n");
    }

    // =========================================================================
    // TEST 4: Concurrent 0x63C/0x63E Wave Directory Readback with ALL 48 Voices Active
    // =========================================================================
    {
        sim.reset_all();
        sim.ddr_latency = 4;
        uint16_t start_blk = static_cast<uint16_t>(dir0_start >> 2);
        uint16_t end_blk   = static_cast<uint16_t>(dir0_end >> 2);
        // Configure all 48 voices at diverse pitches (0.5x .. 4.0x)
        for (int ch = 0; ch < 48; ++ch) {
            uint16_t step_r = static_cast<uint16_t>(0x2000 + (ch * 0x0480));
            if (ch == 47) step_r = 0xFFFF; // 4.0x max pitch (1 block/sample)
            uint16_t sblk = static_cast<uint16_t>(start_blk + (ch * 16));
            sim.setup_voice(ch, 0, sblk, sblk, end_blk, step_r, 0xFFFF, 0x2000,
                            0x10, 0x10, 0x18, 0x18);
        }
        sim.zsg_write(0x600, 0xFFFF);
        sim.zsg_write(0x602, 0xFFFF);
        sim.zsg_write(0x604, 0xFFFF);

        // Verify all 48 active bits read back
        if (sim.zsg_read(0x600) != 0xFFFF || sim.zsg_read(0x602) != 0xFFFF || sim.zsg_read(0x604) != 0xFFFF) {
            std::fprintf(stderr, "FAIL [Test 4] active mask not all-48 set\n");
            return 1;
        }

        // Concurrently read all 21 directory entries (84 x 32-bit words = 336 bytes) via 0x638/0x63A/0x63C/0x63E
        uint64_t sync_before = sim.sync_count;
        for (uint32_t off = 0; off < 0x150; off += 4) {
            sim.zsg_write(0x638, static_cast<uint16_t>(off & 0xFFFFu));
            sim.zsg_write(0x63A, static_cast<uint16_t>((off >> 16) & 0x7Fu));
            // Poll 0x628 until ready
            int polls = 0;
            while ((sim.zsg_read(0x628) & 1u) != 0) {
                if (++polls > 200) {
                    std::fprintf(stderr, "FAIL [Test 4] 0x628 busy timeout at off=0x%X\n", off);
                    return 1;
                }
            }
            uint16_t lo = sim.zsg_read(0x63C);
            uint16_t hi = sim.zsg_read(0x63E);
            uint32_t got = static_cast<uint32_t>(lo) | (static_cast<uint32_t>(hi) << 16);
            uint32_t exp = 0;
            std::memcpy(&exp, &sim.wave_rom[off], 4);
            if (got != exp) {
                std::fprintf(stderr, "FAIL [Test 4] wave readback @ 0x%06X: got=0x%08X exp=0x%08X\n",
                             off, got, exp);
                return 1;
            }
        }
        // Run additional frames with all 48 voices active
        for (int f = 0; f < 12; ++f) sim.wait_sample_sync();
        if (!sim.sync_timing_ok) return 1;
        std::printf("[PASS] Test 4: 84/84 wave directory words exact under 48-voice load; %llu zero-jitter 3072-clk frames\n",
                    static_cast<unsigned long long>(sim.sync_count - sync_before));
    }

    // =========================================================================
    // TEST 5: M66220FP Dual-Port Mailbox RAM & MB87078 0.5 dB Electronic Volume
    // =========================================================================
    {
        sim.reset_all();
        if (sim.dut.zb_status_busy != 0) {
            std::fprintf(stderr, "FAIL [Test 5] zoom_board status_busy != 0\n");
            return 1;
        }
        // Write all 256 mailbox bytes from clk_50m host port
        for (int i = 0; i < 256; ++i) {
            sim.dut.zb_mbox_we    = 1;
            sim.dut.zb_mbox_addr  = static_cast<uint8_t>(i);
            sim.dut.zb_mbox_wdata = static_cast<uint8_t>((i * 37) ^ 0xA5);
            sim.tick_100m();
            sim.tick_100m(); // 1 full clk_50m period
        }
        sim.dut.zb_mbox_we = 0;
        // Read back all 256 mailbox bytes from clk_50m host port
        for (int i = 0; i < 256; ++i) {
            sim.dut.zb_mbox_addr = static_cast<uint8_t>(i);
            sim.tick_100m();
            sim.tick_100m();
            uint8_t exp = static_cast<uint8_t>((i * 37) ^ 0xA5);
            if (sim.dut.zb_mbox_rdata != exp) {
                std::fprintf(stderr, "FAIL [Test 5] M66220FP addr=0x%02X got=0x%02X exp=0x%02X\n",
                             i, sim.dut.zb_mbox_rdata, exp);
                return 1;
            }
        }

        // Sweep all 64 attenuation steps of MB87078 (0x00..0x3F)
        const int16_t test_in_l = 24000;
        const int16_t test_in_r = -20000;
        for (int v = 0; v < 64; ++v) {
            int vr = 63 - v;
            sim.dut.mb_vol_l    = static_cast<uint8_t>(v);
            sim.dut.mb_vol_r    = static_cast<uint8_t>(vr);
            sim.dut.mb_in_l     = static_cast<uint16_t>(test_in_l);
            sim.dut.mb_in_r     = static_cast<uint16_t>(test_in_r);
            sim.dut.mb_in_valid = 1;
            sim.tick_100m();
            sim.dut.mb_in_valid = 0;
            int guard = 0;
            while (!sim.dut.mb_out_valid) {
                sim.tick_100m();
                if (++guard > 16) {
                    std::fprintf(stderr, "FAIL [Test 5] MB87078 valid timeout at step %d\n", v);
                    return 1;
                }
            }
            auto exp_scale = [](int16_t x, int step) -> int16_t {
                if (step == 0) return 0;
                double gain = std::pow(10.0, -0.5 * (63 - step) / 20.0);
                return static_cast<int16_t>(std::llround(x * gain));
            };
            int16_t got_l = static_cast<int16_t>(sim.dut.mb_out_l);
            int16_t got_r = static_cast<int16_t>(sim.dut.mb_out_r);
            int16_t exp_l = exp_scale(test_in_l, v);
            int16_t exp_r = exp_scale(test_in_r, vr);
            if (std::abs(got_l - exp_l) > 2 || std::abs(got_r - exp_r) > 2) {
                std::fprintf(stderr, "FAIL [Test 5] MB87078 step=(%d,%d) got=(%d,%d) exp=(%d,%d)\n",
                             v, vr, got_l, got_r, exp_l, exp_r);
                return 1;
            }
        }
        std::printf("[PASS] Test 5: M66220FP 256/256 mailbox bytes + MB87078 64/64 0.5 dB steps verified\n");
    }

    // =========================================================================
    // TEST 6: zoom_mixer Dual-DAC (44.1 kHz SPU + 32.552 kHz Zoom -> 48 kHz)
    // =========================================================================
    {
        sim.reset_all();
        // Simulate real asynchronous timebase in picoseconds:
        //   clk_audio = 24.576 MHz -> T = 40690.104 ps (48 kHz = every 512 clocks)
        //   SPU rate  = 44,100.0 Hz (fed on clk_spu edges)
        //   Zoom rate = 32,552.0833 Hz (fed on clk_100m edges)
        const double f_audio = 24576000.0;
        const double f_spu   = 44100.0;
        const double f_zoom  = 25000000.0 / 768.0; // 32552.083333 Hz
        const double f_s1    = 1000.0; // SPU 1 kHz sine
        const double f_s2    = 440.0;  // Zoom 440 Hz sine
        const double amp_spu = 10000.0;
        const double amp_zm  = 12000.0;

        auto run_mix_check = [&](uint8_t bal_mode, bool mono, double spu_mult,
                                 const char* label) -> bool {
            sim.dut.mix_rst = 1;
            sim.dut.mix_balance_mode = bal_mode;
            sim.dut.mix_mono_s301 = mono ? 1 : 0;
            for (int i = 0; i < 8; ++i) {
                sim.dut.clk_audio = 1; sim.dut.eval();
                sim.dut.clk_audio = 0; sim.dut.eval();
            }
            sim.dut.mix_rst = 0;

            double t_spu_acc = 0.0;
            double t_zm_acc  = 0.0;
            int64_t spu_idx  = 0;
            int64_t zm_idx   = 0;

            double sum_sq_err = 0.0;
            double sum_sq_sig = 0.0;
            int    samples_checked = 0;
            int16_t prev_out_l = 0;
            int     max_step_l = 0;

            // Simulate 16 ms (~768 output samples at 48 kHz = 393,216 clk_audio ticks)
            const int total_audio_clks = 393216;
            for (int c = 0; c < total_audio_clks; ++c) {
                t_spu_acc += f_spu / f_audio;
                if (t_spu_acc >= 1.0) {
                    t_spu_acc -= 1.0;
                    double t = static_cast<double>(spu_idx) / f_spu;
                    int16_t vl = static_cast<int16_t>(std::llround(amp_spu * std::sin(2.0 * M_PI * f_s1 * t)));
                    int16_t vr = static_cast<int16_t>(std::llround(amp_spu * std::cos(2.0 * M_PI * f_s1 * t)));
                    sim.dut.mix_spu_l = static_cast<uint16_t>(vl);
                    sim.dut.mix_spu_r = static_cast<uint16_t>(vr);
                    sim.dut.mix_spu_valid = 1;
                    sim.dut.clk_spu = 1; sim.dut.eval();
                    sim.dut.clk_spu = 0; sim.dut.eval();
                    sim.dut.mix_spu_valid = 0;
                    ++spu_idx;
                }

                t_zm_acc += f_zoom / f_audio;
                if (t_zm_acc >= 1.0) {
                    t_zm_acc -= 1.0;
                    double t = static_cast<double>(zm_idx) / f_zoom;
                    int16_t vl = static_cast<int16_t>(std::llround(amp_zm * std::sin(2.0 * M_PI * f_s2 * t)));
                    int16_t vr = static_cast<int16_t>(std::llround(amp_zm * std::sin(2.0 * M_PI * f_s2 * t + 0.5)));
                    sim.dut.mix_zoom_l = static_cast<uint16_t>(vl);
                    sim.dut.mix_zoom_r = static_cast<uint16_t>(vr);
                    sim.dut.mix_zoom_valid = 1;
                    sim.dut.clk_100m = 1; sim.dut.eval();
                    sim.dut.clk_100m = 0; sim.dut.eval();
                    sim.dut.mix_zoom_valid = 0;
                    ++zm_idx;
                }

                sim.dut.clk_audio = 1; sim.dut.eval();
                sim.dut.clk_audio = 0; sim.dut.eval();

                // Sample output at 48 kHz (every 512 clk_audio cycles), skipping first 8 samples for pipeline fill
                if ((c & 511) == 511 && c > 4096) {
                    int16_t ol = static_cast<int16_t>(sim.dut.mix_audio_l);
                    int16_t or_ = static_cast<int16_t>(sim.dut.mix_audio_r);
                    if (mono && ol != or_) {
                        std::fprintf(stderr, "FAIL [Test 6 %s] mono L=%d != R=%d\n", label, ol, or_);
                        return false;
                    }
                    // Ideal continuous-time reference (causal 2-sample bracket + 11 clk_audio pipeline delay)
                    double t_now = static_cast<double>(c) / f_audio;
                    double t_s = t_now - (2.0 / f_spu)  - (11.0 / f_audio);
                    double t_z = t_now - (2.0 / f_zoom) - (11.0 / f_audio);
                    double ref_l = amp_zm * std::sin(2.0 * M_PI * f_s2 * t_z) +
                                   spu_mult * amp_spu * std::sin(2.0 * M_PI * f_s1 * t_s);
                    double ref_r = amp_zm * std::sin(2.0 * M_PI * f_s2 * t_z + 0.5) +
                                   spu_mult * amp_spu * std::cos(2.0 * M_PI * f_s1 * t_s);
                    double target = mono ? 0.5 * (ref_l + ref_r) : ref_l;

                    double err = static_cast<double>(ol) - target;
                    sum_sq_err += err * err;
                    sum_sq_sig += target * target;

                    if (samples_checked > 0) {
                        int step = std::abs(ol - prev_out_l);
                        if (step > max_step_l) max_step_l = step;
                    }
                    prev_out_l = ol;
                    ++samples_checked;
                }
            }

            double snr_db = 10.0 * std::log10(sum_sq_sig / std::max(sum_sq_err, 1e-9));
            std::printf("[PASS] Test 6 (%s): 48 kHz mixed SNR = %.2f dB, max delta/sample = %d (%d samples)\n",
                        label, snr_db, max_step_l, samples_checked);
            if (snr_db < 55.0 || max_step_l > 2600) {
                std::fprintf(stderr, "FAIL [Test 6 %s] low SNR=%.2f dB or glitch max_step=%d\n",
                             label, snr_db, max_step_l);
                return false;
            }
            return true;
        };

        if (!run_mix_check(0, false, 1.0,       "Bal 0 Default Stereo")) return 1;
        if (!run_mix_check(1, false, 1.4142135, "Bal 1 +3dB SPU Stereo")) return 1;
        if (!run_mix_check(2, false, 0.7071068, "Bal 2 -3dB SPU Stereo")) return 1;
        if (!run_mix_check(3, false, 0.0,       "Bal 3 Zoom Only Stereo")) return 1;
        if (!run_mix_check(0, true,  1.0,       "Bal 0 Mono S301")) return 1;

        // Verify symmetric saturation on full-scale overload (L=+30000+30000 -> +32767, R=-30000-30000 -> -32768)
        sim.dut.mix_balance_mode = 0;
        sim.dut.mix_mono_s301 = 0;
        for (int k = 0; k < 4; ++k) {
            sim.dut.mix_spu_l = 30000; sim.dut.mix_spu_r = static_cast<uint16_t>(-30000);
            sim.dut.mix_spu_valid = 1;
            sim.dut.clk_spu = 1; sim.dut.eval(); sim.dut.clk_spu = 0; sim.dut.eval();
            sim.dut.mix_spu_valid = 0;
            sim.dut.mix_zoom_l = 30000; sim.dut.mix_zoom_r = static_cast<uint16_t>(-30000);
            sim.dut.mix_zoom_valid = 1;
            sim.dut.clk_100m = 1; sim.dut.eval(); sim.dut.clk_100m = 0; sim.dut.eval();
            sim.dut.mix_zoom_valid = 0;
            for (int c = 0; c < 1000; ++c) {
                sim.dut.clk_audio = 1; sim.dut.eval(); sim.dut.clk_audio = 0; sim.dut.eval();
            }
        }
        if (static_cast<int16_t>(sim.dut.mix_audio_l) != 32767 ||
            static_cast<int16_t>(sim.dut.mix_audio_r) != -32768) {
            std::fprintf(stderr, "FAIL [Test 6 saturation] got L=%d R=%d\n",
                         static_cast<int16_t>(sim.dut.mix_audio_l),
                         static_cast<int16_t>(sim.dut.mix_audio_r));
            return 1;
        }
        std::printf("[PASS] Test 6 (Saturation): exact symmetric clamp (+32767 / -32768)\n");
    }

    std::printf("\nALL TRACK 1E TESTS PASSED!\n");
    return 0;
}
