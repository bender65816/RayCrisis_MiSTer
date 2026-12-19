// SPDX-License-Identifier: GPL-2.0-or-later
// Self-checking Verilator C++ testbench for Track 1D:
//   - Panasonic MN1020012A MCU + 32 KB LH52B256N Work SRAM
//   - Texas Instruments TMS57002DPHA DASP + 128 KB LC321664AM-80 Delay DRAM
// References:
//   - Panasonic MN10200 Series User's Manual
//   - Texas Instruments TMS57002 Digital Audio Signal Processor User's Guide (SPNU042)

#include <verilated.h>
#include "Vtb_zoom_cpu_dsp_top.h"

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

namespace {

int g_failures = 0;

#define CHECK_EQ(label, got, exp)                                                      \
    do {                                                                               \
        uint64_t _g = static_cast<uint64_t>(got);                                      \
        uint64_t _e = static_cast<uint64_t>(exp);                                      \
        if (_g != _e) {                                                                \
            std::fprintf(stderr, "[FAIL] %s (line %d): got 0x%llx, expected 0x%llx\n", \
                         (label), __LINE__,                                            \
                         static_cast<unsigned long long>(_g),                          \
                         static_cast<unsigned long long>(_e));                         \
            ++g_failures;                                                              \
        }                                                                              \
    } while (0)

#define CHECK_TRUE(label, cond)                                           \
    do {                                                                  \
        if (!(cond)) {                                                    \
            std::fprintf(stderr, "[FAIL] %s (line %d)\n", (label), __LINE__); \
            ++g_failures;                                                 \
        }                                                                 \
    } while (0)

struct BusTraceEntry {
    uint32_t addr;
    uint8_t  be;
    bool     we;
    uint16_t data;
};

struct Harness {
    Vtb_zoom_cpu_dsp_top dut;

    std::vector<uint8_t>  rom;       // 512 KB at 0x080000..0x0FFFFF
    std::vector<uint8_t>  ext_ram;   // 64 KB test scratch at 0xE00000..0xE0FFFF
    std::vector<uint16_t> zsg_regs;  // 0x800000..0x8007FF (1024 x 16-bit)

    uint64_t clk_ticks   = 0;
    uint64_t ce6m25_cnt  = 0;
    uint64_t ce12m5_cnt  = 0;
    int      wait_cfg    = 0;        // configurable external wait states (in ce_6m25 ticks)
    int      wait_rem    = 0;
    bool     prev_req    = false;

    bool     record_ext  = false;
    std::vector<BusTraceEntry> ext_trace;

    // Coupled TMS57002 write monitor
    uint32_t tms_wr_count = 0;
    bool     saw_port1_30 = false;

    Harness() : rom(0x80000, 0xFF), ext_ram(0x10000, 0x00), zsg_regs(1024, 0) {
        dut.clk              = 0;
        dut.ce_12m5          = 0;
        dut.ce_6m25          = 0;
        dut.coupled_mode     = 0;
        dut.mn_rst           = 1;
        dut.mn_irq0_pulse    = 0;
        dut.mn_tms_empty_ovr = 1;
        dut.mn_ext_rdata     = 0;
        dut.mn_ext_wait      = 0;
        dut.coupled_tms_wr   = 0;
        dut.coupled_tms_din  = 0;
        dut.tms_rst          = 1;
        dut.tms_pload_n      = 1;
        dut.tms_cload_n      = 1;
        dut.tms_host_wr      = 0;
        dut.tms_host_din     = 0;
        dut.tms_host_rd      = 0;
        dut.sample_sync      = 0;
        dut.si_reverb        = 0;
        dut.si_chorus        = 0;
        dut.si_left          = 0;
        dut.si_right         = 0;
        dut.eval();
    }

    uint16_t ext_read_word(uint32_t addr) const {
        uint32_t a = addr & 0xFFFFFEu;
        if (a >= 0x080000u && a < 0x100000u) {
            uint32_t o = a - 0x080000u;
            return static_cast<uint16_t>(rom[o]) | (static_cast<uint16_t>(rom[o + 1]) << 8);
        }
        if (a >= 0x800000u && a < 0x800800u) {
            uint32_t idx = (a - 0x800000u) >> 1;
            // ZSG-2 channel register 0x0B (word offset +0x16 in 32-byte stride) returns vol >> 3
            if ((a & 0x1Fu) == 0x16u) {
                return zsg_regs[idx] >> 3;
            }
            return zsg_regs[idx];
        }
        if (a >= 0xE00000u && a < 0xE10000u) {
            uint32_t o = a - 0xE00000u;
            return static_cast<uint16_t>(ext_ram[o]) | (static_cast<uint16_t>(ext_ram[o + 1]) << 8);
        }
        return 0x0000;
    }

    void ext_write_word(uint32_t addr, uint8_t be, uint16_t wdata) {
        uint32_t a = addr & 0xFFFFFEu;
        if (a >= 0x800000u && a < 0x800800u) {
            uint32_t idx = (a - 0x800000u) >> 1;
            if (be & 1) zsg_regs[idx] = (zsg_regs[idx] & 0xFF00u) | (wdata & 0x00FFu);
            if (be & 2) zsg_regs[idx] = (zsg_regs[idx] & 0x00FFu) | (wdata & 0xFF00u);
        } else if (a >= 0xE00000u && a < 0xE10000u) {
            uint32_t o = a - 0xE00000u;
            if (be & 1) ext_ram[o]     = static_cast<uint8_t>(wdata & 0xFFu);
            if (be & 2) ext_ram[o + 1] = static_cast<uint8_t>((wdata >> 8) & 0xFFu);
        }
    }

    // Advance 1 master 100 MHz clk tick (ce_12m5 = /8, ce_6m25 = /16)
    void tick_clk(bool auto_sample_sync = false) {
        uint64_t phase = clk_ticks & 15ULL;
        bool is_ce12m5 = ((clk_ticks & 7ULL) == 7ULL);
        bool is_ce6m25 = (phase == 15ULL);

        dut.ce_12m5 = is_ce12m5 ? 1 : 0;
        dut.ce_6m25 = is_ce6m25 ? 1 : 0;
        if (auto_sample_sync) {
            dut.sample_sync = ((clk_ticks % 3072ULL) == 7ULL) ? 1 : 0;
        }

        // Prepare external bus response before posedge clk
        dut.coupled_tms_wr = 0;
        if (dut.mn_ext_req) {
            if (!prev_req) {
                wait_rem = wait_cfg;
                prev_req = true;
            }
            dut.mn_ext_wait  = (wait_rem > 0) ? 1 : 0;
            dut.mn_ext_rdata = ext_read_word(dut.mn_ext_addr);

            if (is_ce6m25) {
                if (wait_rem > 0) {
                    --wait_rem;
                } else {
                    if (record_ext && dut.mn_ext_addr >= 0xE00000u) {
                        ext_trace.push_back({dut.mn_ext_addr,
                                             static_cast<uint8_t>(dut.mn_ext_be),
                                             dut.mn_ext_we != 0,
                                             static_cast<uint16_t>(dut.mn_ext_we ? dut.mn_ext_wdata : dut.mn_ext_rdata)});
                    }
                    if (dut.mn_ext_we) {
                        ext_write_word(dut.mn_ext_addr, dut.mn_ext_be, dut.mn_ext_wdata);
                        if (dut.coupled_mode && ((dut.mn_ext_addr & 0xFFFFFEu) == 0xC00000u)) {
                            uint8_t b = (dut.mn_ext_be & 2)
                                      ? static_cast<uint8_t>((dut.mn_ext_wdata >> 8) & 0xFFu)
                                      : static_cast<uint8_t>(dut.mn_ext_wdata & 0xFFu);
                            dut.coupled_tms_wr  = 1;
                            dut.coupled_tms_din = b;
                            ++tms_wr_count;
                        }
                    }
                    prev_req = false;
                }
            }
        } else {
            dut.mn_ext_wait  = 0;
            dut.mn_ext_rdata = 0;
            prev_req         = false;
        }

        dut.clk = 0;
        dut.eval();
        dut.clk = 1;
        dut.eval();

        if ((dut.mn_port1_out & 0x30u) == 0x30u) {
            saw_port1_30 = true;
        }

        if (is_ce12m5) ++ce12m5_cnt;
        if (is_ce6m25) ++ce6m25_cnt;
        ++clk_ticks;

        dut.coupled_tms_wr = 0;
        if (auto_sample_sync) {
            dut.sample_sync = 0;
        }
    }

    void step_mn_cycles(uint64_t n, bool auto_sync = false) {
        uint64_t target = ce6m25_cnt + n;
        while (ce6m25_cnt < target) {
            tick_clk(auto_sync);
        }
    }

    void step_tms_cycles(uint64_t n) {
        uint64_t target = ce12m5_cnt + n;
        while (ce12m5_cnt < target) {
            tick_clk(false);
        }
    }

    void reset_mn() {
        dut.coupled_mode = 0;
        dut.mn_rst       = 1;
        prev_req         = false;
        step_mn_cycles(4);
        dut.mn_rst       = 0;
    }

    void reset_tms() {
        dut.coupled_mode = 0;
        dut.tms_rst      = 1;
        dut.tms_pload_n  = 1;
        dut.tms_cload_n  = 1;
        dut.tms_host_wr  = 0;
        dut.tms_host_rd  = 0;
        dut.sample_sync  = 0;
        step_tms_cycles(6);
        dut.tms_rst      = 0;
        step_tms_cycles(2);
    }

    void tms_write_byte(uint8_t b) {
        dut.tms_host_din = b;
        dut.tms_host_wr  = 1;
        tick_clk(false);
        dut.tms_host_wr  = 0;
        tick_clk(false);
    }

    uint8_t tms_read_byte() {
        dut.eval();
        uint8_t v = dut.tms_host_dout;
        dut.tms_host_rd = 1;
        tick_clk(false);
        dut.tms_host_rd = 0;
        tick_clk(false);
        return v;
    }

    void tms_upload_program(uint32_t st0, uint32_t st1,
                            const std::vector<uint32_t>& pram_words,
                            const std::vector<uint32_t>& cmem_words) {
        dut.tms_pload_n = 0;
        dut.tms_cload_n = 1;
        tick_clk(false);

        auto send24 = [&](uint32_t w) {
            tms_write_byte(static_cast<uint8_t>((w >> 16) & 0xFFu));
            tms_write_byte(static_cast<uint8_t>((w >> 8) & 0xFFu));
            tms_write_byte(static_cast<uint8_t>(w & 0xFFu));
        };
        send24(st0);
        send24(st1);
        for (uint32_t w : pram_words) send24(w);

        dut.tms_cload_n = 0;
        tick_clk(false);
        for (uint32_t cw : cmem_words) {
            tms_write_byte(static_cast<uint8_t>((cw >> 24) & 0xFFu));
            tms_write_byte(static_cast<uint8_t>((cw >> 16) & 0xFFu));
            tms_write_byte(static_cast<uint8_t>((cw >> 8) & 0xFFu));
            tms_write_byte(static_cast<uint8_t>(cw & 0xFFu));
        }

        dut.tms_pload_n = 1;
        dut.tms_cload_n = 1;
        step_tms_cycles(2);
    }

    void tms_run_frame(int16_t rev, int16_t cho, int16_t l, int16_t r,
                       int16_t& out_l, int16_t& out_r, int cyc = 384) {
        dut.si_reverb   = rev;
        dut.si_chorus   = cho;
        dut.si_left     = l;
        dut.si_right    = r;
        dut.sample_sync = 1;
        tick_clk(false);
        dut.sample_sync = 0;

        bool got_valid = (dut.so_valid != 0);
        if (got_valid) {
            out_l = static_cast<int16_t>(dut.so_left);
            out_r = static_cast<int16_t>(dut.so_right);
        }

        uint64_t target = ce12m5_cnt + static_cast<uint64_t>(cyc);
        while (ce12m5_cnt < target) {
            tick_clk(false);
            if (dut.so_valid) {
                got_valid = true;
                out_l     = static_cast<int16_t>(dut.so_left);
                out_r     = static_cast<int16_t>(dut.so_right);
            }
        }
        CHECK_TRUE("TMS57002 so_valid pulsed on sample_sync", got_valid);
    }

    uint16_t read_ext16(uint32_t off) const {
        return static_cast<uint16_t>(ext_ram[off]) |
               (static_cast<uint16_t>(ext_ram[off + 1]) << 8);
    }

    uint32_t read_ext24(uint32_t off) const {
        return static_cast<uint32_t>(ext_ram[off]) |
               (static_cast<uint32_t>(ext_ram[off + 1]) << 8) |
               (static_cast<uint32_t>(ext_ram[off + 2]) << 16);
    }
};

// Compact MN10200 Instruction Emitter for Unit Tests
struct Asm102 {
    std::vector<uint8_t>& m;
    uint32_t              p;

    Asm102(std::vector<uint8_t>& mem, uint32_t start_off = 0) : m(mem), p(start_off) {}

    void b(uint8_t v) { m[p++] = v; }
    void w16(uint16_t v) { b(v & 0xFFu); b((v >> 8) & 0xFFu); }
    void w24(uint32_t v) { b(v & 0xFFu); b((v >> 8) & 0xFFu); b((v >> 16) & 0xFFu); }

    void nop() { b(0xF6); }
    void rts() { b(0xFE); }
    void rti() { b(0xEB); }

    void mov_i24_d(int dn, uint32_t v) { b(0xF4); b(0x70 | dn); w24(v); }
    void mov_i24_a(int an, uint32_t v) { b(0xF4); b(0x74 | an); w24(v); }
    void mov_i16_d(int dn, uint16_t v) { b(0xF8 | dn); w16(v); }
    void mov_i16_a(int an, uint16_t v) { b(0xDC | an); w16(v); }
    void mov_i8_d(int dn, int8_t v)    { b(0x80 | (dn << 2) | dn); b(static_cast<uint8_t>(v)); }

    void add_d_d(int src, int dst)  { b(0x90 | (src << 2) | dst); }
    void sub_d_d(int src, int dst)  { b(0xA0 | (src << 2) | dst); }
    void addc_d_d(int src, int dst) { b(0xF2); b(0x80 | (src << 2) | dst); }
    void subc_d_d(int src, int dst) { b(0xF2); b(0x90 | (src << 2) | dst); }
    void cmp_i8_d(int dn, int8_t v) { b(0xD8 | dn); b(static_cast<uint8_t>(v)); }

    void and_i16_d(int dn, uint16_t v) { b(0xF7); b(0x00 | dn); w16(v); }
    void or_i16_d(int dn, uint16_t v)  { b(0xF7); b(0x40 | dn); w16(v); }
    void xor_i16_d(int dn, uint16_t v) { b(0xF7); b(0x4C | dn); w16(v); }
    void not_d(int dn)                 { b(0xF3); b(0xE4 | dn); }
    void rol_d(int dn)                 { b(0xF3); b(0x30 | dn); }
    void ror_d(int dn)                 { b(0xF3); b(0x34 | dn); }
    void asr_d(int dn)                 { b(0xF3); b(0x38 | dn); }
    void lsr_d(int dn)                 { b(0xF3); b(0x3C | dn); }

    void mul_d_d(int src, int dst)  { b(0xF3); b(0x40 | (src << 2) | dst); }
    void mulu_d_d(int src, int dst) { b(0xF3); b(0x50 | (src << 2) | dst); }
    void divu_d_d(int src, int dst) { b(0xF3); b(0x60 | (src << 2) | dst); }

    void mov_psw_d(int dn)          { b(0xF3); b(0xF0 | dn); }
    void mov_d_psw(int dn)          { b(0xF3); b(0xD0 | (dn << 2)); }
    void mov_mdr_d(int dn)          { b(0xF3); b(0xE0 | dn); }
    void mov_d_mdr(int dn)          { b(0xF3); b(0xC0 | (dn << 2)); }
    void and_psw(uint16_t v)        { b(0xF7); b(0x10); w16(v); }
    void or_psw(uint16_t v)         { b(0xF7); b(0x14); w16(v); }

    void st16_d8(int dm, int8_t d8, int an)  { b(0x40 | (an << 2) | dm); b(static_cast<uint8_t>(d8)); }
    void ld16_d8(int8_t d8, int an, int dm)  { b(0x60 | (an << 2) | dm); b(static_cast<uint8_t>(d8)); }
    void st24x_d8(int dm, int8_t d8, int an) { b(0xF5); b(0x50 | (an << 2) | dm); b(static_cast<uint8_t>(d8)); }
    void ld24x_d8(int8_t d8, int an, int dm) { b(0xF5); b(0x70 | (an << 2) | dm); b(static_cast<uint8_t>(d8)); }
    void st24a_d8(int am, int8_t d8, int an) { b(0x50 | (an << 2) | am); b(static_cast<uint8_t>(d8)); }
    void ld24a_d8(int8_t d8, int an, int am) { b(0x70 | (an << 2) | am); b(static_cast<uint8_t>(d8)); }
    void stb_d8(int dm, int8_t d8, int an)   { b(0xF5); b(0x10 | (an << 2) | dm); b(static_cast<uint8_t>(d8)); }
    void ldbu_d8(int8_t d8, int an, int dm)  { b(0xF5); b(0x30 | (an << 2) | dm); b(static_cast<uint8_t>(d8)); }

    void st16_abs16(int dn, uint16_t a)  { b(0xC0 | dn); w16(a); }
    void stb_abs16(int dn, uint16_t a)   { b(0xC4 | dn); w16(a); }
    void ld16_abs16(uint16_t a, int dn)  { b(0xC8 | dn); w16(a); }
    void ldbu_abs16(uint16_t a, int dn)  { b(0xCC | dn); w16(a); }
    void st16_abs24(int dn, uint32_t a)  { b(0xF4); b(0x40 | dn); w24(a); }

    void bcc(uint8_t cc, int8_t d8)  { b(0xE0 | (cc & 0x0Fu)); b(static_cast<uint8_t>(d8)); }
    void bccx(uint8_t cc, int8_t d8) { b(0xF5); b(0xE0 | (cc & 0x0Fu)); b(static_cast<uint8_t>(d8)); }
    void bra(int8_t d8)              { b(0xEA); b(static_cast<uint8_t>(d8)); }
    void jmp24_abs(uint32_t target)  {
        uint32_t next_pc = 0x080000u + p + 5u;
        uint32_t disp    = (target - next_pc) & 0xFFFFFFu;
        b(0xF4); b(0xE0); w24(disp);
    }
};

// TMS57002 opcode helpers (SPNU042 Chapter 4)
constexpr uint32_t tms_c12(uint8_t fa, uint8_t fb, uint8_t d, uint8_t e, uint8_t f, uint8_t g) {
    return ((static_cast<uint32_t>(fa) & 0x3Fu) << 18) |
           ((static_cast<uint32_t>(fb) & 0x7Fu) << 11) |
           ((static_cast<uint32_t>(d) & 1u) << 10) |
           ((static_cast<uint32_t>(e) & 1u) << 9) |
           ((static_cast<uint32_t>(f) & 1u) << 8) |
           (static_cast<uint32_t>(g) & 0xFFu);
}

constexpr uint32_t tms_c3(uint8_t fb, uint8_t imm8) {
    return (0x3Fu << 18) | ((static_cast<uint32_t>(fb) & 0x7Fu) << 11) | imm8;
}

// TEST 1: MN1020012A 16-bit vs 24-bit ALU Flags, Logic/Shift Upper-Byte
//         Preservation, and Bcc vs BccX Branches
void test_mn10200_alu_flags() {
    std::printf("[TEST 1] MN1020012A ALU 16-bit vs 24-bit PSW flags & Bcc/BccX...\n");
    Harness h;
    std::fill(h.rom.begin(), h.rom.end(), 0xF6);
    std::fill(h.ext_ram.begin(), h.ext_ram.end(), 0x00);

    Asm102 a(h.rom, 0x0000);
    a.mov_i24_a(2, 0xE00000u);

    // 1) 0x007FFF + 0x000001 = 0x008000:
    //    16b: ZF=0, NF=1, CF=0, VF=1 -> 0xA
    //    24b: ZX=0, NX=0, CX=0, VX=0 -> 0x0  => PSW[7:0] = 0x0A
    a.mov_i24_d(0, 0x007FFFu);
    a.mov_i24_d(1, 0x000001u);
    a.add_d_d(1, 0);
    a.mov_psw_d(3);
    a.st16_d8(3, 0, 2);

    // 2) 0x00FFFF + 0x000001 = 0x010000:
    //    16b: ZF=1, NF=0, CF=1, VF=0 -> 0x5
    //    24b: ZX=0, NX=0, CX=0, VX=0 -> 0x0  => PSW[7:0] = 0x05
    //    Also test BEQ (taken) vs BEQX (untaken)
    a.mov_i24_d(0, 0x00FFFFu);
    a.add_d_d(1, 0);
    a.mov_psw_d(3);
    a.st16_d8(3, 2, 2);
    a.mov_i8_d(2, 0);
    a.bccx(0x8, 2);   // BEQX +2 (must NOT branch because ZX=0)
    a.mov_i8_d(2, 0x11);
    a.bcc(0x8, 2);    // BEQ +2  (MUST branch because ZF=1)
    a.mov_i8_d(2, 0x22);
    a.st16_d8(2, 4, 2);

    // 3) 0x7FFFFF + 0x000001 = 0x800000:
    //    16b: ZF=1, NF=0, CF=1, VF=0 -> 0x5
    //    24b: ZX=0, NX=1, CX=0, VX=1 -> 0xA  => PSW[7:0] = 0xA5
    a.mov_i24_d(0, 0x7FFFFFu);
    a.add_d_d(1, 0);
    a.mov_psw_d(3);
    a.st16_d8(3, 6, 2);

    // 4) 0x010000 - 0x000001 = 0x00FFFF:
    //    16b: 0x0000 - 0x0001 => ZF=0, NF=1, CF=1 (borrow), VF=0 -> 0x6
    //    24b: 0x010000 - 1    => ZX=0, NX=0, CX=0 (no borrow), VX=0 -> 0x0 => 0x06
    a.mov_i24_d(0, 0x010000u);
    a.sub_d_d(1, 0);
    a.mov_psw_d(3);
    a.st16_d8(3, 8, 2);

    // 5) 16-bit logic & shifts must preserve D0[23:16] and PSW[7:4]
    a.mov_i24_d(3, 0x0000F0u);
    a.mov_d_psw(3);
    a.mov_i24_d(0, 0xAB8001u);
    a.asr_d(0); // D0[15:0] -> 0xC000, CF=1, NF=1, ZF=0, VF=0; D0[23:16] stays 0xAB; PSW[7:4] stays 0xF
    a.mov_psw_d(3);
    a.st24x_d8(0, 12, 2);
    a.st16_d8(3, 16, 2);

    a.bra(-2);

    h.reset_mn();
    h.step_mn_cycles(200);

    CHECK_EQ("ADD 0x7FFF+1 PSW",     h.read_ext16(0) & 0xFFu,  0x0Au);
    CHECK_EQ("ADD 0xFFFF+1 PSW",     h.read_ext16(2) & 0xFFu,  0x05u);
    CHECK_EQ("BEQ vs BEQX branch",   h.read_ext16(4),          0x0011u);
    CHECK_EQ("ADD 0x7FFFFF+1 PSW",   h.read_ext16(6) & 0xFFu,  0xA5u);
    CHECK_EQ("SUB 0x010000-1 PSW",   h.read_ext16(8) & 0xFFu,  0x06u);
    CHECK_EQ("ASR preserves [23:16]", h.read_ext24(12),        0xABC000u);
    CHECK_EQ("ASR preserves PSW[7:4]", h.read_ext16(16) & 0xFFu, 0xF6u);
}

// TEST 2: MN1020012A MUL, MULU, DIVU Preserving PSW[7:4] & Exact Cycle Counts
void test_mn10200_mul_div_psw() {
    std::printf("[TEST 2] MN1020012A MUL/MULU/DIVU PSW[7:4] preservation & cycle counts...\n");
    Harness h;
    std::fill(h.rom.begin(), h.rom.end(), 0xF6);
    std::fill(h.ext_ram.begin(), h.ext_ram.end(), 0x00);

    Asm102 a(h.rom, 0x0000);
    a.mov_i24_a(2, 0xE00000u);

    // Case A: Signed MUL (-300 * 400 = -120000 = 0xFFFE2B40) with PSW[7:4] = 0xA
    a.mov_i16_d(3, 0x00AFu);
    a.mov_d_psw(3);
    a.mov_i24_d(0, 0x99FED4u); // -300 in low 16b (0xFED4)
    a.mov_i16_d(1, 400);
    a.mul_d_d(1, 0);           // prod = 0xFFFE2B40 -> MDR=0xFFFE, D0=0xFE2B40, NF=1, ZF=0, CF=0, VF=0
    a.mov_psw_d(3);
    a.mov_mdr_d(2);
    a.st24x_d8(0, 0, 2);
    a.st16_d8(2, 4, 2);
    a.st16_d8(3, 6, 2);

    // Case B: Unsigned MULU (0xFFFF * 0xFFFF = 0xFFFE0001) with PSW[7:4] = 0x5
    a.mov_i16_d(3, 0x005Fu);
    a.mov_d_psw(3);
    a.mov_i16_d(0, 0xFFFFu);
    a.mov_i16_d(1, 0xFFFFu);
    a.mulu_d_d(1, 0);          // prod = 0xFFFE0001 -> MDR=0xFFFE, D0=0xFE0001, NF=1, ZF=0
    a.mov_psw_d(3);
    a.mov_mdr_d(2);
    a.st24x_d8(0, 8, 2);
    a.st16_d8(2, 12, 2);
    a.st16_d8(3, 14, 2);

    // Case C: DIVU normal (0x12345678 / 0x2345 = quot 0x8421, rem 0x0123) with PSW[7:4] = 0xC
    a.mov_i16_d(3, 0x00CFu);
    a.mov_d_psw(3);
    a.mov_i16_d(0, 0x1234u);
    a.mov_d_mdr(0);
    a.mov_i24_d(0, 0x775678u);
    a.mov_i16_d(1, 0x2345u);
    a.divu_d_d(1, 0);
    a.mov_psw_d(3);
    a.mov_mdr_d(2);
    a.st24x_d8(0, 16, 2);
    a.st16_d8(2, 20, 2);
    a.st16_d8(3, 22, 2);

    // Case D: DIVU divide-by-zero (VF=1, CF=0, PSW[7:4]=0x9 untouched)
    a.mov_i16_d(3, 0x0093u);
    a.mov_d_psw(3);
    a.mov_i16_d(0, 0x0000u);
    a.mov_d_mdr(0);
    a.mov_i16_d(0, 0x1234u);
    a.mov_i16_d(1, 0x0000u);
    a.divu_d_d(1, 0);
    a.mov_psw_d(3);
    a.st16_d8(3, 24, 2);

    // Case E: DIVU 16-bit quotient overflow MDR >= Dn (VF=1, PSW[7:4]=0x6 untouched)
    a.mov_i16_d(3, 0x0063u);
    a.mov_d_psw(3);
    a.mov_i16_d(0, 0x3000u);
    a.mov_d_mdr(0);
    a.mov_i16_d(0, 0x0001u);
    a.mov_i16_d(1, 0x3000u);
    a.divu_d_d(1, 0);
    a.mov_psw_d(3);
    a.st16_d8(3, 26, 2);

    // Case F: Measure live Timer 0 counter delta across MUL (12 cyc) and DIVU (13 cyc)
    // Start Prescaler 0 (/1) and Timer 0 (base 0xFF, /1)
    a.mov_i8_d(0, 0x0F);
    a.stb_abs16(0, 0xFE1Au);
    a.mov_i8_d(0, 0x40);
    a.stb_abs16(0, 0xFE2Au);
    a.mov_i16_d(0, 0x0080u);
    a.stb_abs16(0, 0xFE2Au);
    a.mov_i8_d(0, 0x00);
    a.stb_abs16(0, 0xFE1Au);
    a.mov_i16_d(0, 0x00FFu);
    a.stb_abs16(0, 0xFE10u);
    a.mov_i8_d(0, 0x42);
    a.stb_abs16(0, 0xFE20u);
    a.mov_i16_d(0, 0x0082u);
    a.stb_abs16(0, 0xFE20u);
    for (int k = 0; k < 20; ++k) a.nop(); // let PS0 reach /1 steady state

    a.mov_i16_d(1, 3);
    a.ldbu_abs16(0xFE00u, 2); // t0 before MUL
    a.mul_d_d(1, 0);
    a.ldbu_abs16(0xFE00u, 3); // t1 after MUL
    a.sub_d_d(3, 2);          // delta = (t0 - t1) = ldbu(1..2) + MUL(12)
    a.st16_d8(2, 28, 2);

    a.mov_i8_d(0, 0);
    a.mov_d_mdr(0);
    a.mov_i16_d(0, 100);
    a.mov_i16_d(1, 7);
    a.ldbu_abs16(0xFE00u, 2); // t0 before DIVU
    a.divu_d_d(1, 0);
    a.ldbu_abs16(0xFE00u, 3); // t1 after DIVU
    a.sub_d_d(3, 2);
    a.st16_d8(2, 30, 2);

    a.bra(-2);

    h.reset_mn();
    h.step_mn_cycles(450);

    CHECK_EQ("MUL D0[23:0]",       h.read_ext24(0),  0xFE2B40u);
    CHECK_EQ("MUL MDR",            h.read_ext16(4),  0xFFFEu);
    CHECK_EQ("MUL PSW[7:0]",       h.read_ext16(6) & 0xFFu, 0xA2u);

    CHECK_EQ("MULU D0[23:0]",      h.read_ext24(8),  0xFE0001u);
    CHECK_EQ("MULU MDR",           h.read_ext16(12), 0xFFFEu);
    CHECK_EQ("MULU PSW[7:0]",      h.read_ext16(14) & 0xFFu, 0x52u);

    CHECK_EQ("DIVU quot D0[23:0]", h.read_ext24(16), (0x12345678u / 0x2345u));
    CHECK_EQ("DIVU rem MDR",       h.read_ext16(20), (0x12345678u % 0x2345u));
    CHECK_EQ("DIVU PSW[7:0]",      h.read_ext16(22) & 0xFFu, 0xC2u);

    CHECK_EQ("DIVU div-by-zero PSW[7:4]=0x9 VF=1", h.read_ext16(24) & 0xFFu, 0x98u);
    CHECK_EQ("DIVU overflow PSW[7:4]=0x6 VF=1",    h.read_ext16(26) & 0xFFu, 0x68u);

    uint16_t mul_span = h.read_ext16(28) & 0xFFu;
    uint16_t div_span = h.read_ext16(30) & 0xFFu;
    CHECK_EQ("DIVU takes 1 cycle longer than MUL (13 vs 12)", div_span - mul_span, 1u);
    CHECK_TRUE("MUL cycle span >= 13 (12 MUL + read)", mul_span >= 13u && mul_span <= 15u);
}

// TEST 3: MN1020012A Odd-Address Unaligned 16-bit & 24-bit Bus Splits,
//         Internal 32 KB Work SRAM Mirroring, and ext_wait Stalls
void test_mn10200_unaligned_and_sram() {
    std::printf("[TEST 3] MN1020012A odd-address unaligned 16/24-bit splits & 32 KB SRAM...\n");
    Harness h;
    std::fill(h.rom.begin(), h.rom.end(), 0xF6);
    std::fill(h.ext_ram.begin(), h.ext_ram.end(), 0xCC);
    h.wait_cfg   = 2; // verify multi-cycle ext_wait stall too
    h.record_ext = true;

    Asm102 a(h.rom, 0x0000);

    // Part A: Internal 32 KB SRAM (0x400000, mirrored at +0x8000 = 0x408000)
    a.mov_i24_a(0, 0x400100u);
    a.mov_i24_a(1, 0x408100u); // mirror of 0x400100
    a.mov_i8_d(0, 0x5A);
    a.stb_d8(0, 0, 0);         // canary at 0x400100 = 0x5A
    a.stb_d8(0, 3, 0);         // canary at 0x400103 = 0x5A
    a.stb_d8(0, 4, 0);         // canary at 0x400104 = 0x5A
    a.stb_d8(0, 8, 0);         // canary at 0x400108 = 0x5A

    // Odd-address 16-bit store at 0x400101 (bytes 1..2 = 0xBEEF -> -0x4111 sign-ext)
    a.mov_i16_d(1, 0xBEEFu);
    a.st16_d8(1, 1, 0);
    // Odd-address 24-bit MOVX store at 0x400105 (bytes 5..7 = 0xC3B2A1)
    a.mov_i24_d(2, 0xC3B2A1u);
    a.st24x_d8(2, 5, 0);

    // Read back via mirror 0x408100
    a.mov_i24_a(2, 0xE00100u);
    a.ld16_d8(1, 1, 3);        // odd 16-bit load from 0x408101 -> 0xFFBEEF
    a.st24x_d8(3, 0, 2);       // aligned write to ext_ram[0x100..0x102]
    a.ld24x_d8(5, 1, 3);       // odd 24-bit load from 0x408105 -> 0xC3B2A1
    a.st24x_d8(3, 4, 2);       // aligned write to ext_ram[0x104..0x106]
    a.ldbu_d8(0, 1, 3);        // canary 0x408100
    a.stb_d8(3, 8, 2);
    a.ldbu_d8(3, 1, 3);        // canary 0x408103
    a.stb_d8(3, 9, 2);
    a.ldbu_d8(4, 1, 3);        // canary 0x408104
    a.stb_d8(3, 10, 2);
    a.ldbu_d8(8, 1, 3);        // canary 0x408108
    a.stb_d8(3, 11, 2);

    // Part B: External Bus odd-address 16-bit (0xE00011) & 24-bit (0xE00021) stores + loads
    a.mov_i24_a(0, 0xE00010u);
    a.mov_i16_d(1, 0x4321u);
    a.st16_d8(1, 1, 0);        // odd 16-bit store at 0xE00011: be=2'b10@0xE00010, be=2'b01@0xE00012
    a.ld16_d8(1, 0, 3);        // odd 16-bit load  at 0xE00011
    a.st16_d8(3, 4, 0);        // aligned store at 0xE00014

    a.mov_i24_a(0, 0xE00020u);
    a.mov_i24_a(1, 0x987654u);
    a.st24a_d8(1, 1, 0);       // odd 24-bit MOV Am,(1,A0) at 0xE00021: be=10@20, 01@22, 10@22
    a.mov_i16_a(1, 0);
    a.ld24a_d8(1, 0, 1);       // odd 24-bit MOV (1,A0),A1
    a.st24a_d8(1, 8, 0);       // aligned store at 0xE00028
    a.bra(-2);

    h.reset_mn();
    h.step_mn_cycles(600);

    // Check internal SRAM odd load/store + mirror + canaries
    CHECK_EQ("SRAM odd 16-bit sign-ext load via mirror", h.read_ext24(0x100), 0xFFBEEFu);
    CHECK_EQ("SRAM odd 24-bit MOVX load via mirror",     h.read_ext24(0x104), 0xC3B2A1u);
    CHECK_EQ("SRAM canary 0 untouched",                  h.ext_ram[0x108],    0x5Au);
    CHECK_EQ("SRAM canary 3 untouched",                  h.ext_ram[0x109],    0x5Au);
    CHECK_EQ("SRAM canary 4 untouched",                  h.ext_ram[0x10A],    0x5Au);
    CHECK_EQ("SRAM canary 8 untouched",                  h.ext_ram[0x10B],    0x5Au);

    // Check external odd 16-bit & 24-bit bytes and neighbor canaries (0xCC)
    CHECK_EQ("Ext canary 0xE00010 untouched", h.ext_ram[0x10],     0xCCu);
    CHECK_EQ("Ext odd 16-bit store @0xE00011", h.read_ext16(0x11), 0x4321u);
    CHECK_EQ("Ext canary 0xE00013 untouched", h.ext_ram[0x13],     0xCCu);
    CHECK_EQ("Ext odd 16-bit load roundtrip",  h.read_ext16(0x14), 0x4321u);

    CHECK_EQ("Ext canary 0xE00020 untouched", h.ext_ram[0x20],     0xCCu);
    CHECK_EQ("Ext odd 24-bit store @0xE00021", h.read_ext24(0x21), 0x987654u);
    CHECK_EQ("Ext canary 0xE00024 untouched", h.ext_ram[0x24],     0xCCu);
    CHECK_EQ("Ext odd 24-bit load roundtrip",  h.read_ext24(0x28), 0x987654u);

    // Verify exact split bus traces for 0xE00011 (16-bit) and 0xE00021 (24-bit)
    bool saw_16_split = false;
    bool saw_24_split = false;
    for (size_t i = 0; i + 1 < h.ext_trace.size(); ++i) {
        if (h.ext_trace[i].we && h.ext_trace[i].addr == 0xE00010u && h.ext_trace[i].be == 0x2 &&
            h.ext_trace[i + 1].we && h.ext_trace[i + 1].addr == 0xE00012u && h.ext_trace[i + 1].be == 0x1) {
            saw_16_split = true;
        }
        if (i + 2 < h.ext_trace.size() &&
            h.ext_trace[i].we && h.ext_trace[i].addr == 0xE00020u && h.ext_trace[i].be == 0x2 &&
            h.ext_trace[i + 1].we && h.ext_trace[i + 1].addr == 0xE00022u && h.ext_trace[i + 1].be == 0x1 &&
            h.ext_trace[i + 2].we && h.ext_trace[i + 2].addr == 0xE00022u && h.ext_trace[i + 2].be == 0x2) {
            saw_24_split = true;
        }
    }
    CHECK_TRUE("Observed exact 2-phase ext_be (10 -> 01) on odd 16-bit store", saw_16_split);
    CHECK_TRUE("Observed exact 3-phase ext_be (10 -> 01 -> 10) on odd 24-bit store", saw_24_split);
}

// TEST 4: MN1020012A Retirement-Boundary IRQ Dispatch (OR/AND imm16, PSW),
//         IAGR = best_group << 1, EXTIRQ0 1-clk Pulse, and EXTIRQ1 Modes
void test_mn10200_irq_and_timers() {
    std::printf("[TEST 4] MN1020012A immediate PSW unmask IRQ dispatch & live TMnBC timers...\n");
    Harness h;
    std::fill(h.rom.begin(), h.rom.end(), 0xF6);
    std::fill(h.ext_ram.begin(), h.ext_ram.end(), 0x00);

    // Reset vector at 0x080000 -> 0x080100
    {
        Asm102 v0(h.rom, 0x0000);
        v0.jmp24_abs(0x080100u);
    }

    // IRQ handler at 0x080008:
    //   Reads IAGR (0xFC0E), logs IAGR and current D2 ("post-unmask marker") to 0xE00000+,
    //   clears Group 1 (0xFC42), Group 4 (0xFC48), and Group 8 (0xFC50) IRFs, increments IRQ count D1
    {
        Asm102 isr(h.rom, 0x0008);
        isr.ld16_abs16(0xFC0Eu, 0);    // D0 = IAGR
        isr.st16_d8(0, 0, 2);          // store IAGR at (A2 + 0)
        isr.st16_d8(3, 2, 2);          // store marker D3 at (A2 + 2): MUST be 0 if taken before next inst
        isr.mov_i16_d(0, 0x2000u);     // keep IEN/ILV or clear IRF via write-AND
        isr.ld16_abs16(0xFC42u, 0);
        isr.and_i16_d(0, 0xFF0Fu);
        isr.st16_abs16(0, 0xFC42u);
        isr.ld16_abs16(0xFC48u, 0);
        isr.and_i16_d(0, 0xFF0Fu);
        isr.st16_abs16(0, 0xFC48u);
        isr.ld16_abs16(0xFC50u, 0);
        isr.and_i16_d(0, 0xFF0Fu);
        isr.st16_abs16(0, 0xFC50u);
        // Advance log pointer A2 += 4 and count++ at 0xE000F0
        isr.mov_i24_a(1, 0xE000F0u);
        isr.ld16_d8(0, 1, 0);
        isr.mov_i8_d(3, 1);
        isr.add_d_d(3, 0);
        isr.st16_d8(0, 0, 1);
        isr.mov_i8_d(3, 0);
        isr.mov_i16_d(0, 4);
        isr.b(0xD2); isr.b(0x04);      // ADD 4, A2
        isr.rti();
    }

    // Main test program at 0x080100:
    {
        Asm102 m(h.rom, 0x0100);
        m.mov_i24_a(3, 0x407F00u);     // SP in internal 32 KB Work SRAM
        m.mov_i24_a(2, 0xE00000u);     // Log pointer

        // A) Verify LIVE decrementing TM0BC readback (0xFE00) + Prescaler 0
        m.mov_i8_d(0, 0x00);
        m.stb_abs16(0, 0xFE1Au);       // PS0BR = 0 (/1)
        m.mov_i8_d(0, 0x40);
        m.stb_abs16(0, 0xFE2Au);       // load PS0
        m.mov_i16_d(0, 0x0080u);
        m.stb_abs16(0, 0xFE2Au);       // enable PS0
        m.mov_i16_d(0, 0x00C8u);       // TM0BR = 200
        m.stb_abs16(0, 0xFE10u);
        m.mov_i8_d(0, 0x42);           // load TM0BC = 200
        m.stb_abs16(0, 0xFE20u);
        m.mov_i16_d(0, 0x0082u);       // start TM0
        m.stb_abs16(0, 0xFE20u);

        m.ldbu_abs16(0xFE00u, 0);      // live read #1
        m.nop(); m.nop(); m.nop(); m.nop();
        m.ldbu_abs16(0xFE00u, 1);      // live read #2 (must be strictly < read #1 and < 200)
        m.st16_abs24(0, 0xE00080u);
        m.st16_abs24(1, 0xE00082u);

        // Let TM0 underflow once while PSW.IE = 0, THEN STOP TM0 so NO further timer ticks happen
        for (int k = 0; k < 220; ++k) m.nop();
        m.mov_i8_d(0, 0x00);
        m.stb_abs16(0, 0xFE20u);       // STOP TM0 completely IRF[0] in G1ICR (0xFC42) is now latched=1
        m.mov_i16_d(0, 0x2100u);       // G1ICR: ILV=2, IEN[0]=1 (keep IRF[0] via byte write to ICRH 0xFC43)
        m.mov_i8_d(0, 0x21);
        m.stb_abs16(0, 0xFC43u);       // write ICRH[1] only so IRF[0] stays 1

        // B) Unmask pending Group 1 IRQ via OR imm16, PSW (IE=1, IM=7);
        //    ISR must dispatch on instruction retirement before next instruction executes.
        m.mov_i8_d(3, 0);              // D3 = 0 (becomes 0x77 only after ISR returns)
        m.or_psw(0x0F00u);             // unmasks Group 1 (ILV=2 < IM=7, IE=1)
        m.mov_i8_d(3, 0x77);

        // C) Trigger 16-bit Timer 10 compare-A (Group 4, 0xFC48) while IE=0, then unmask
        //    G4ICR (0xFC49) with IE=1 and verify immediate retirement-boundary IRQ dispatch.
        m.and_psw(0xF0FFu);            // IE=0
        m.mov_i16_d(0, 0x0004u);       // TM10CA = 4
        m.st16_abs16(0, 0xFE34u);
        m.mov_i16_d(0, 0xC012u);       // TM10MD: EN=1, NLD=1, LP=1, SYSCLK
        m.st16_abs16(0, 0xFE30u);
        m.nop(); m.nop();
        m.ld16_abs16(0xFE32u, 0);      // read live TM10BC
        m.st16_abs24(0, 0xE00084u);
        for (int k = 0; k < 10; ++k) m.nop();
        m.mov_i16_d(0, 0x0000u);       // stop TM10 with Group 4 IRF[0] latched
        m.st16_abs16(0, 0xFE30u);
        m.mov_i8_d(3, 0);
        m.or_psw(0x3F00u);             // IE=1, IM=7 (G4 IEN still 0)
        m.mov_i8_d(0, 0x11);           // G4ICR high: ILV=1, IEN[0]=1
        m.stb_abs16(0, 0xFC49u);       // unmasks Group 4 -> dispatches before next instruction
        m.mov_i8_d(3, 0x66);

        // Also test EXTMDL=0x02 (IRQ0 falling edge, IRQ1 low level) + Group 8 (0xFC50)
        m.mov_i8_d(3, 0);
        m.mov_i16_d(0, 0x0002u);
        m.st16_abs16(0, 0xFC56u);      // EXTMDL = 0x02
        m.ld16_abs16(0xFC56u, 0);      // read {EXTMDH, EXTMDL}: tms_empty_ovr=1 -> bit 13 (0x2000) MUST be 1
        m.st16_abs24(0, 0xE00086u);
        m.mov_i8_d(0, 0x13);           // G8ICRH: ILV=1, IEN[1:0]=2'b11
        m.stb_abs16(0, 0xFC51u);
        m.and_psw(0x0FFFu);            // keep IE=1, IM=7 across AND imm16, PSW

        m.bra(-2);
    }

    h.reset_mn();
    h.step_mn_cycles(600);

    uint16_t tm0_r1 = h.read_ext16(0x80);
    uint16_t tm0_r2 = h.read_ext16(0x82);
    CHECK_TRUE("TM0BC live read #1 < 200 and > 0", tm0_r1 < 200u && tm0_r1 > 150u);
    CHECK_TRUE("TM0BC live read #2 strictly decremented", tm0_r2 < tm0_r1);
    CHECK_TRUE("TM10BC live readback > 0", h.read_ext16(0x84) > 0u);
    CHECK_EQ("EXTMDH bit 13 reflects tms_empty=1", (h.read_ext16(0x86) >> 13) & 1u, 1u);

    // Verify IRQ #1 (Group 1 -> IAGR = 1<<1 = 2) and IRQ #2 (Group 4 -> IAGR = 4<<1 = 8)
    CHECK_EQ("IRQ count after Group 1 & Group 4", h.read_ext16(0xF0), 2u);
    CHECK_EQ("IRQ #1 IAGR == Group 1 << 1 (2)",   h.read_ext16(0x00), 2u);
    CHECK_EQ("IRQ #1 dispatched immediately (D3==0)", h.read_ext16(0x02), 0u);
    CHECK_EQ("IRQ #2 IAGR == Group 4 << 1 (8)",   h.read_ext16(0x04), 8u);
    CHECK_EQ("IRQ #2 dispatched immediately (D3==0)", h.read_ext16(0x06), 0u);

    // Now pulse 1-clk `mn_irq0_pulse` on an intermediate clk cycle (NOT on ce_6m25)
    h.dut.mn_irq0_pulse = 1;
    h.tick_clk(false); // 1 single 100 MHz clk cycle
    h.dut.mn_irq0_pulse = 0;
    h.step_mn_cycles(60);

    CHECK_EQ("1-clk irq0_pulse dispatched Group 8 IRQ", h.read_ext16(0xF0), 3u);
    CHECK_EQ("IRQ #3 IAGR == Group 8 << 1 (16)",        h.read_ext16(0x08), 16u);

    // Now drop `mn_tms_empty_ovr = 0` (active low level on EXTIRQ1, EXTMDL[3:2]=00) for 1 machine cycle
    h.dut.mn_tms_empty_ovr = 0;
    h.step_mn_cycles(2);
    h.dut.mn_tms_empty_ovr = 1;
    h.step_mn_cycles(60);

    CHECK_EQ("EXTIRQ1 (~tms_empty) low-level dispatched Group 8 IRQ", h.read_ext16(0xF0), 4u);
    CHECK_EQ("IRQ #4 IAGR == Group 8 << 1 (16)",                      h.read_ext16(0x0C), 16u);
}

// TEST 5: TMS57002DPHA Bit-Exact Unit Tests:
//   - 2-stage MACC pipeline (`mw` vs `macc`) & `LMHD` direct load
//   - `CRM` (`32b`, `16H`, `16L`), `SFMA`, `SFMO`, `RND`, `MOVM`, `SAOM`/`RAOM`
//   - `RPTK`/`RPTC` hardware repeat loop & `DMEM1`/`BA1` circular bank
//   - 6-cycle 128 KB `LC321664` external DRAM (`WRE`, `RDE`, `SRBD`, `XBA`, `XOA`)
//   - `/CLOAD` 16-entry deferred FIFO replacement + aborted-load clean reset
void test_tms57002_bit_exact() {
    std::printf("[TEST 5] TMS57002DPHA bit-exact MACC pipeline, CRM, RND, RPTC, DMEM1, 128KB DRAM, CLOAD FIFO...\n");
    Harness h;

    // 5A) 2-Stage MACC Pipeline + CRM (32b / 16H / 16L) + SFMO + RND + LMHD
    {
        h.reset_tms();
        std::vector<uint32_t> pram;
        // CMEM[0] = 0x4000E000 (+0.5 in 16H, -0.25 in 16L, +0x4000E000 in 32b)
        // CMEM[1] = 0x20000000 (+0.25)
        std::vector<uint32_t> cmem = {0x4000E000u, 0x20000000u};

        // PC=0: DIS 2, D(0)            ; D(0) = si_left = +0.5 (0x4000 -> 0x400000)
        pram.push_back(tms_c12(0x00, 0x12, 0, 0, 1, 0x00));
        // PC=1: MPY D(0), C* | SCRM 1 (16H): macc <= 0x400000 * 0x4000E000 (32b), CRM becomes 16H
        pram.push_back(tms_c12(0x21, 0x49, 0, 0, 1, 0x00));
        // PC=2: MPY D(0), C* | SCRM 2 (16L): macc <= 0x400000 * 0x40000000 (+0.25), mw gets PC=1 result, CRM becomes 16L
        pram.push_back(tms_c12(0x21, 0x4A, 0, 0, 1, 0x00));
        // PC=3: NOP1 | SMHD D(1):
        //   - SMHD D(1) reads `mw` = PC=1's 32b product (0x400000 * 0x4000E000 >> 23 = 0x200070)
        //   - `mw` advances to PC=2's 16H product (+0.25 = 0x200000 -> 0x2000 in 16-bit)
        pram.push_back(tms_c12(0x00, 0x03, 0, 0, 1, 0x01));
        // PC=4: MPY D(0), C* | DOMH 2 (SO1_L):
        //   - DOMH 2 reads `mw` = PC=2's 16H product (+0.25 -> 0x2000 in 16-bit)
        //   - MPY computes 16L: D(0) (+0.5) * C* 16L (-0.25) = -0.125 (0xF000)
        pram.push_back(tms_c12(0x21, 0x22, 0, 0, 1, 0x00));
        // PC=5: NOP1 (`mw` advances to PC=4's 16L product -0.125 = 0xF000)
        pram.push_back(tms_c12(0x00, 0x00, 0, 0, 0, 0x00));
        // PC=6: NOP1 | DOMH 3 (SO1_R): reads `mw` = PC=4's 16L product (-0.125 = 0xF000) with SFMO=0
        pram.push_back(tms_c12(0x00, 0x23, 0, 0, 0, 0x00));
        // PC=7: NOP1 | LPD D(1) (read back 24-bit D(1) = 0x200070 over host_dout)
        pram.push_back(tms_c12(0x00, 0x30, 0, 0, 1, 0x01));
        // PC=8: IDLE
        pram.push_back(tms_c3(0x08, 0x00));

        // ST0 = 0x0084AA (SIM=1, SOM=2), ST1 = 0x008020 (RND=1 32b, MOVM=1)
        h.tms_upload_program(0x0084AAu, 0x008020u, pram, cmem);

        int16_t ol = 0, orr = 0;
        h.tms_run_frame(0, 0, 0x4000, 0, ol, orr, 40); // Frame 0 computes
        h.tms_run_frame(0, 0, 0x4000, 0, ol, orr, 40); // Frame 1 latches Frame 0's SO1

        CHECK_EQ("2-stage MACC + CRM 16H (+0.5 * +0.5 = +0.25 = 0x2000)", static_cast<uint16_t>(ol),  0x2000u);
        CHECK_EQ("2-stage MACC + CRM 16L (+0.5 * -0.25 = -0.125 = 0xF000)", static_cast<uint16_t>(orr), 0xF000u);

        // Verify LPD 24-bit host readback of D(1) = 0x200070 (32b product of 0x400000 * 0x4000E000)
        uint8_t hb0 = h.tms_read_byte();
        uint8_t hb1 = h.tms_read_byte();
        uint8_t hb2 = h.tms_read_byte();
        (void)h.tms_read_byte();
        uint32_t d1_24 = (static_cast<uint32_t>(hb0) << 16) | (static_cast<uint32_t>(hb1) << 8) | hb2;
        CHECK_EQ("2-stage MACC 1st MPY (CRM 32b) exact 24-bit D(1)", d1_24, 0x200070u);
    }

    // 5B) LMHD immediate availability + SFMO (+2) + RND 16 + MOVM saturation + SAOM/RAOM
    {
        h.reset_tms();
        std::vector<uint32_t> pram;
        std::vector<uint32_t> cmem = {0x60000000u, 0x50000000u};

        // PC=0: LACC C(0) | SAOM        ; AACC = 0x60000000, AOVM = 1
        pram.push_back(tms_c12(0x12, 0x3D, 1, 0, 1, 0x00));
        // PC=1: ADD C(1), A | RAOM      ; 0x60000000 + 0x50000000 saturates to 0x7FFFFFFF, AOVM <= 0
        pram.push_back(tms_c12(0x04, 0x3C, 1, 0, 1, 0x01));
        // PC=2: NOP1 | SACD D(0)        ; D(0) = 0x7FFFFF
        pram.push_back(tms_c12(0x00, 0x02, 0, 0, 1, 0x00));
        // PC=3: LMHD D(0) | SFMO 2      ; direct load 0x7FFFFF into macc & mw, SFMO <= +2
        pram.push_back(tms_c12(0x31, 0x61, 0, 0, 1, 0x00));
        // PC=4: NOP1 | DOMH 2           ; reads LMHD on next cycle with SFMO=+2 -> clips to +0x7FFF (RND 16)
        pram.push_back(tms_c12(0x00, 0x22, 0, 0, 0, 0x00));
        // PC=5: DIS 3, D(1) | SFMO 0    ; D(1) = {si_right, 8'h00} = 0x246900
        pram.push_back(tms_c12(0x00, 0x13, 0, 0, 1, 0x01));
        // PC=6: LMHD D(1) | SFMO 0      ; D(1) = 0x246900 -> SFMR -> 0x123480 -> RND 16 rounds +0.5 LSB to 0x1235
        pram.push_back(tms_c12(0x31, 0x60, 0, 0, 1, 0x01));
        // PC=7: SFMR
        pram.push_back(tms_c12(0x35, 0x00, 0, 0, 0, 0x00));
        // PC=8: NOP1
        pram.push_back(tms_c12(0x00, 0x00, 0, 0, 0, 0x00));
        // PC=9: NOP1 | DOMH 3
        pram.push_back(tms_c12(0x00, 0x23, 0, 0, 0, 0x00));
        // PC=10: IDLE
        pram.push_back(tms_c3(0x08, 0x00));

        // ST1: RND = 4 (RND 16 -> 4 << 15 = 0x020000) | MOVM (0x000020) = 0x020020
        h.tms_upload_program(0x0084AAu, 0x020020u, pram, cmem);

        int16_t ol = 0, orr = 0;
        h.tms_run_frame(0, 0, 0, 0x2469, ol, orr, 40);
        h.tms_run_frame(0, 0, 0, 0x2469, ol, orr, 40);

        CHECK_EQ("SAOM + LMHD immediate + SFMO(+2) + MOVM + RND16 saturation", ol,  0x7FFF);
        CHECK_EQ("SFMR + RND 16 half-LSB rounding (0x2469>>1 = 0x1234.8 -> 0x1235)", orr, 0x1235);
    }

    // 5C) RPTK / RPTC Single-Instruction Repeat Loop + DMEM1 / BA1 + 6-Cycle 128 KB DRAM
    {
        h.reset_tms();
        std::vector<uint32_t> pram;
        // CMEM[0..3]: 4 FIR tap weights = 0.25 each (0x20000000)
        // CMEM[4] = 0 (write offset XOA = 0)
        // CMEM[5] = 3 (read delay offset XOA = 3 samples ago in 128 KB external DRAM)
        std::vector<uint32_t> cmem = {
            0x20000000u, 0x20000000u, 0x20000000u, 0x20000000u,
            0x00000000u, 0x00000003u
        };

        // PC=0: DIS 2, D(0)                 ; store newest si_left into DMEM0[BA0 + 0]
        pram.push_back(tms_c12(0x00, 0x12, 0, 0, 1, 0x00));
        // PC=1: NOP1 | LD0T D(0)            ; TREG <= DMEM0[BA0 + 0]
        pram.push_back(tms_c12(0x00, 0x0C, 0, 0, 1, 0x00));
        // PC=2: LIRK 3 (DMEM1 BA1 increments each frame per SPNU042 Sec 3.4.2; entry tap of 4-tap window is BA1 + 3)
        pram.push_back(tms_c3(0x20, 0x03));
        // PC=3: NOP1 | STD1 D*              ; DMEM1[BA1 + 3] <= TREG (tests DMEM1 + BA1++)
        pram.push_back(tms_c12(0x00, 0x0D, 0, 0, 0, 0x00));
        // PC=3b: LIRK 0                     ; reset ID=0 for 4-tap RPTK MAC across DMEM1[BA1 + 0..3]
        pram.push_back(tms_c3(0x20, 0x00));
        // PC=4: ZMAC | LDPK 1               ; clear MACC, switch DBP=1 (DMEM1)
        pram.push_back(tms_c12(0x30, 0x45, 0, 0, 0, 0x00));
        // PC=5: LCAK 0
        pram.push_back(tms_c3(0x18, 0x00));
        // PC=6: RPTK 3                      ; execute next MAC 4 times (N+1 = 4)
        pram.push_back(tms_c3(0x10, 0x03));
        // PC=7: MAC D*+, C*+                ; sums 4 samples from DMEM1 * 0.25
        pram.push_back(tms_c12(0x24, 0x00, 0, 1, 0, 0x80));
        // PC=8: NOP1 | LDPK 0               ; switch DBP=0 back to DMEM0, wait 1 cycle for mw
        pram.push_back(tms_c12(0x00, 0x44, 0, 0, 0, 0x00));
        // PC=9: NOP1 | DOMH 2               ; SO1_L = 4-tap moving average from DMEM1
        pram.push_back(tms_c12(0x00, 0x22, 0, 0, 0, 0x00));

        // External 128 KB LC321664 DRAM 6-cycle test:
        pram.push_back(tms_c3(0x18, 0x04));                  // PC=10: LCAK 4
        pram.push_back(tms_c12(0x38, 0x00, 0, 1, 1, 0x00));  // PC=11: WRE D(0), C*+ (writes D(0) at XBA + 0; busy for PC=12..16)
        for (int n = 0; n < 5; ++n)                          // PC=12..16: 5 NOPs (total 6 cycles for WRE)
            pram.push_back(tms_c12(0x00, 0x00, 0, 0, 0, 0x00));
        pram.push_back(tms_c12(0x39, 0x00, 1, 0, 0, 0x00));  // PC=17: RDE C* (CA=5 -> XOA=3: reads sample from 3 frames ago)
        // Test early SRBD at PC=19 (2 cycles after RDE, while DRAM is still busy -> gets prior frame's XRD, proving 6-cycle busy),
        // and valid SRBD at PC=23 (6 cycles after PC=17 -> gets THIS frame's completed XRD)
        pram.push_back(tms_c12(0x00, 0x00, 0, 0, 0, 0x00));  // PC=18: NOP
        pram.push_back(tms_c12(0x00, 0x0F, 0, 0, 1, 0x10));  // PC=19: SRBD D(0x10) (early busy read)
        pram.push_back(tms_c12(0x00, 0x00, 0, 0, 0, 0x00));  // PC=20: NOP
        pram.push_back(tms_c12(0x00, 0x00, 0, 0, 0, 0x00));  // PC=21: NOP
        pram.push_back(tms_c12(0x00, 0x00, 0, 0, 0, 0x00));  // PC=22: NOP (6th cycle completes RDE)
        pram.push_back(tms_c12(0x00, 0x0F, 0, 0, 1, 0x11));  // PC=23: SRBD D(0x11) (completed XRD)
        pram.push_back(tms_c12(0x00, 0x1F, 0, 0, 1, 0x11));  // PC=24: DOS 3, D(0x11) -> SO1_R
        pram.push_back(tms_c3(0x08, 0x00));                  // PC=25: IDLE

        // ST0 = 0x0084AA (INCS=0 so BA0--, BA1++, XBA--; 64K 16-bit 8-bit port -> 6-cycle DRAM)
        // ST1 = 0x008020 | 0x200000 (CAS=1 so DMEM1 indirect uses BA1 + ID) = 0x208020
        h.tms_upload_program(0x0084AAu, 0x208020u, pram, cmem);

        const int16_t seq[8] = {4000, 8000, 12000, 16000, 0, 0, 0, 0};
        int16_t out_l[8] = {}, out_r[8] = {};
        for (int f = 0; f < 8; ++f) {
            h.tms_run_frame(0, 0, seq[f], 0, out_l[f], out_r[f], 60);
        }
        // Frame f's SO1 output is latched on Frame f+1's sample_sync.
        // Moving average of {4000, 8000, 12000, 16000} * 0.25:
        //   Frame 0 -> out_l[1] = 1000
        //   Frame 1 -> out_l[2] = 3000
        //   Frame 2 -> out_l[3] = 6000
        //   Frame 3 -> out_l[4] = 10000
        CHECK_EQ("RPTC + DMEM1/BA1 4-tap avg frame 0", out_l[1], 1000);
        CHECK_EQ("RPTC + DMEM1/BA1 4-tap avg frame 1", out_l[2], 3000);
        CHECK_EQ("RPTC + DMEM1/BA1 4-tap avg frame 2", out_l[3], 6000);
        CHECK_EQ("RPTC + DMEM1/BA1 4-tap avg frame 3", out_l[4], 10000);

        // 128 KB DRAM 3-sample delay line:
        //   Frame 3 reads Frame 0 (4000) -> latched at out_r[4]
        //   Frame 4 reads Frame 1 (8000) -> latched at out_r[5]
        //   Frame 5 reads Frame 2 (12000) -> latched at out_r[6]
        //   Frame 6 reads Frame 3 (16000) -> latched at out_r[7]
        CHECK_EQ("6-cycle 128KB DRAM delay=3 tap0", out_r[4], 4000);
        CHECK_EQ("6-cycle 128KB DRAM delay=3 tap1", out_r[5], 8000);
        CHECK_EQ("6-cycle 128KB DRAM delay=3 tap2", out_r[6], 12000);
        CHECK_EQ("6-cycle 128KB DRAM delay=3 tap3", out_r[7], 16000);

        // 5D) /CLOAD 16-Entry Deferred Coefficient FIFO + Aborted Load Reset
        CHECK_EQ("FIFO initially empty", h.dut.tms_empty, 1u);

        // Start an aborted partial /CLOAD (SA + 2 bytes only), then abort and restart /CLOAD
        h.dut.tms_cload_n = 0;
        h.tick_clk(false);
        h.tms_write_byte(0x99); // bogus SA
        h.tms_write_byte(0xAA);
        h.tms_write_byte(0xBB);
        h.dut.tms_cload_n = 1;
        h.tick_clk(false);

        // Clean restart on falling edge of /CLOAD: update CMEM[0..3] from 0.25 to 0.5 (0x40000000)
        h.dut.tms_cload_n = 0;
        h.tick_clk(false);
        CHECK_EQ("Aborted /CLOAD cleanly reset empty=1 on falling edge", h.dut.tms_empty, 1u);

        h.tms_write_byte(0x00); // SA = 0
        for (int k = 0; k < 4; ++k) {
            h.tms_write_byte(0x40);
            h.tms_write_byte(0x00);
            h.tms_write_byte(0x00);
            h.tms_write_byte(0x00);
        }
        CHECK_EQ("FIFO non-empty (empty=0) after pushing 4 words", h.dut.tms_empty, 0u);

        // While /CLOAD is STILL LOW (0), deferred replacement MUST NOT trigger yet
        int16_t pre_l = 0, pre_r = 0;
        h.tms_run_frame(0, 0, 0, 0, pre_l, pre_r, 60); // clear old taps
        h.tms_run_frame(0, 0, 4000, 0, pre_l, pre_r, 60);
        CHECK_EQ("Deferred replacement held off while /CLOAD=0", h.dut.tms_empty, 0u);
        h.tms_run_frame(0, 0, 0, 0, pre_l, pre_r, 60);
        CHECK_EQ("Old coefficient 0.25 used while /CLOAD=0 (4000*0.25=1000)", pre_l, 1000);
        h.tms_run_frame(0, 0, 0, 0, pre_l, pre_r, 60);
        h.tms_run_frame(0, 0, 0, 0, pre_l, pre_r, 60);

        // Now return /CLOAD HIGH (1): next frame hits CA=0..3 in RPTK loop and replaces all 4 coefficients
        h.dut.tms_cload_n = 1;
        h.tick_clk(false);
        h.tms_run_frame(0, 0, 4000, 0, pre_l, pre_r, 60);
        CHECK_EQ("FIFO drained (empty=1) after DSP hit CA == SA", h.dut.tms_empty, 1u);
        h.tms_run_frame(0, 0, 0, 0, pre_l, pre_r, 60);
        CHECK_EQ("New coefficient 0.50 active (4000*0.50=2000)", pre_l, 2000);
    }
}

// TEST 6 & 7: Boot REAL RayCrisis U27 Firmware on Coupled MN1020012A + TMS57002DPHA
//             AND Execute Real RayCrisis TMS57002 DSP Program on Audio Impulses
void test_raycrisis_u27_firmware_and_dsp(const char* u27_path) {
    std::printf("[TEST 6] Booting REAL RayCrisis U27 firmware (%s) on coupled MN1020012A + TMS57002DPHA...\n",
                u27_path);

    FILE* fp = std::fopen(u27_path, "rb");
    if (!fp) {
        std::fprintf(stderr, "[FAIL] Could not open U27 firmware binary: %s\n", u27_path);
        ++g_failures;
        return;
    }

    Harness h;
    size_t nread = std::fread(h.rom.data(), 1, h.rom.size(), fp);
    std::fclose(fp);
    CHECK_EQ("Loaded full 512 KB RayCrisis U27 image", nread, 0x80000u);

    // Boot coupled MN1020012A + TMS57002DPHA with 0 external wait states and real 32.552 kHz sample_sync
    h.wait_cfg         = 0;
    h.dut.coupled_mode = 1;
    h.dut.mn_rst       = 1;
    h.dut.tms_rst      = 1;
    h.step_mn_cycles(8, false);
    h.dut.mn_rst       = 0;
    h.dut.tms_rst      = 0;

    // Phase 1: Run 120,000 ce_6m25 cycles (~19.2 ms) — covers SRAM clear, SFR/Timer init,
    //          ZSG-2 init, full TMS57002 /PLOAD + /CLOAD upload of DSP_Prog0_0x088516
    //          (ST0 + ST1 + 232 PRAM words = 234*3 = 702 bytes, plus 85 CMEM words = 340 bytes -> 1042 bytes),
    //          and `OR 0x0F00, PSW` entering the 1000-ms Timer 2/3 wait loop at 0x0807e9
    h.step_mn_cycles(120000, true);

    std::printf("  After 120k MN10200 cycles: tms_wr_count=%u, port1_out=0x%02x, port1_dir=0x%02x, tms_empty=%u\n",
                h.tms_wr_count, h.dut.mn_port1_out, h.dut.mn_port1_dir, h.dut.tms_empty);

    CHECK_EQ("Port 1 direction initialized to 0x7F by U27", h.dut.mn_port1_dir, 0x7Fu);
    CHECK_TRUE("U27 uploaded >= 1042 bytes (/PLOAD + /CLOAD) to TMS57002 at 0xC00000",
               h.tms_wr_count >= 1042u);

    // Phase 2: Complete the 1000-tick (1.000 s = 6,250,000 ce_6m25 cycles) cascaded Timer 2+3 delay
    //          so U27 calls `0x083f8d` (runtime CLOAD updates polling 0xFC56 & 0x2000),
    //          toggles port1_out[5:4] at 0x080803..0x08081d, and enters the main loop at 0x080820
    uint32_t wr_before_cload = h.tms_wr_count;
    h.saw_port1_30           = false;
    for (int chunk = 0; chunk < 630; ++chunk) {
        h.step_mn_cycles(10000, true);
        if (h.saw_port1_30 && h.tms_wr_count > wr_before_cload + 20u && h.dut.tms_empty) {
            // Give 50,000 more cycles to settle solidly inside main IRQ loop 0x080820
            h.step_mn_cycles(50000, true);
            break;
        }
    }
    bool saw_p1_ready_pulse = h.saw_port1_30;

    std::printf("  After 1.0s Timer 2/3 boot wait: tms_wr_count=%u (boot CLOAD delta=%u), port1_out=0x%02x, tms_empty=%u\n",
                h.tms_wr_count, h.tms_wr_count - wr_before_cload, h.dut.mn_port1_out, h.dut.tms_empty);

    CHECK_TRUE("Cascaded 16-bit Timer 2+3 counted 1000 x 1ms IRQs & pulsed Port 1 ready",
               saw_p1_ready_pulse);
    CHECK_TRUE("U27 executed post-delay runtime CLOAD coefficient updates & drained FIFO",
               (h.tms_wr_count > wr_before_cload) && (h.dut.tms_empty == 1u));

    // Phase 3: Fire a 1-clk host `irq0_pulse` (simulating ZN-2 host write to 0x1FBA0000)
    //          Group 8 ISR at 0x0804e7 pulses `port1_out[4]` LOW (`& 0xEF`) then HIGH (`| 0x10`)
    bool saw_irq0_ack_low = false;
    h.dut.mn_irq0_pulse = 1;
    h.tick_clk(true);
    h.dut.mn_irq0_pulse = 0;
    for (int c = 0; c < 400; ++c) {
        h.step_mn_cycles(1, true);
        if ((h.dut.mn_port1_out & 0x10u) == 0x00u) {
            saw_irq0_ack_low = true;
        }
    }
    CHECK_TRUE("Real U27 Group 8 ISR serviced host irq0_pulse and pulsed port1_out[4]",
               saw_irq0_ack_low && ((h.dut.mn_port1_out & 0x10u) != 0u));

    // [TEST 7] Execute the Actual Uploaded RayCrisis TMS57002 DSP Program on
    //          Test Audio Impulses (Dry Stereo + Chorus + Reverb via 128KB DRAM)
    std::printf("[TEST 7] Running uploaded RayCrisis TMS57002 DSP microcode on test audio impulses...\n");

    // Switch to standalone DSP control (preserving the exact PRAM & CMEM uploaded by U27)
    // and send a /CLOAD master-volume ramp step (SA = 0x1E, +0x02000000) to verify direct C(0x1E) SA match
    // and saturate C(0x1F) at full volume.
    h.dut.coupled_mode = 0;
    h.dut.tms_pload_n  = 1;
    h.dut.tms_cload_n  = 0;
    h.tick_clk(false);
    h.tms_write_byte(0x1Eu);
    h.tms_write_byte(0x02u);
    h.tms_write_byte(0x00u);
    h.tms_write_byte(0x00u);
    h.tms_write_byte(0x00u);
    h.dut.tms_cload_n  = 1;
    h.tick_clk(false);

    int16_t sl = 0, sr = 0;
    for (int f = 0; f < 128; ++f) {
        h.tms_run_frame(0, 0, 0, 0, sl, sr, 384);
    }
    CHECK_EQ("RayCrisis CLOAD unmute drained via direct C(0x1E) SA match", h.dut.tms_empty, 1u);

    // 7A) Dry stereo impulse response (SI1_L = +16000, SI1_R = -12000)
    int32_t peak_dry_l = 0;
    int32_t peak_dry_r = 0;
    for (int f = 0; f < 64; ++f) {
        int16_t in_l = (f < 4) ? 16000 : 0;
        int16_t in_r = (f < 4) ? -12000 : 0;
        h.tms_run_frame(0, 0, in_l, in_r, sl, sr, 384);
        int32_t al = std::abs(static_cast<int32_t>(sl));
        int32_t ar = std::abs(static_cast<int32_t>(sr));
        if (al > peak_dry_l) peak_dry_l = al;
        if (ar > peak_dry_r) peak_dry_r = ar;
    }

    // 7B) Modulated stereo Chorus impulse response via 128 KB DRAM (SI0_R = si_chorus)
    //     Boot preset sets chorus base delay CMEM[0x52] = 0x03E0 (992 samples) + LFO depth 0..248 samples.
    int32_t peak_cho_pre = 0;
    int32_t peak_cho_tap = 0;
    for (int f = 0; f < 1400; ++f) {
        int16_t in_cho = (f < 4) ? 16000 : 0;
        h.tms_run_frame(0, in_cho, 0, 0, sl, sr, 384);
        int32_t al = std::abs(static_cast<int32_t>(sl));
        int32_t ar = std::abs(static_cast<int32_t>(sr));
        int32_t m  = (al > ar) ? al : ar;
        if (f >= 30 && f < 900) {
            if (m > peak_cho_pre) peak_cho_pre = m;
        } else if (f >= 980 && f < 1300) {
            if (m > peak_cho_tap) peak_cho_tap = m;
        }
    }

    // Flush chorus line before isolated hall reverb impulse test
    for (int f = 0; f < 400; ++f) {
        h.tms_run_frame(0, 0, 0, 0, sl, sr, 384);
    }

    // 7C) Stereo Hall Reverb tail via 64Kx16 (128 KB) LC321664AM-80 DRAM (SI0_L = si_reverb)
    //     All-pass + 8-comb FDN spans delays 0x08E2..0x7B42 (~20,800..31,554 samples) in 128 KB DRAM.
    int32_t peak_rev_tail = 0;
    for (int f = 0; f < 26000; ++f) {
        int16_t in_rev = (f < 8) ? 16000 : 0;
        h.tms_run_frame(in_rev, 0, 0, 0, sl, sr, 384);
        if (f >= 20000) {
            int32_t al = std::abs(static_cast<int32_t>(sl));
            int32_t ar = std::abs(static_cast<int32_t>(sr));
            int32_t m  = (al > ar) ? al : ar;
            if (m > peak_rev_tail) peak_rev_tail = m;
        }
    }

    std::printf("  RayCrisis DSP peaks: dry_L=%d, dry_R=%d, chorus_pre=%d, chorus_tap=%d, reverb_tail=%d\n",
                peak_dry_l, peak_dry_r, peak_cho_pre, peak_cho_tap, peak_rev_tail);

    CHECK_TRUE("RayCrisis DSP produced strong dry Left impulse output",           peak_dry_l > 5000);
    CHECK_TRUE("RayCrisis DSP produced strong dry Right impulse output",          peak_dry_r > 4000);
    CHECK_TRUE("RayCrisis DSP chorus silent before 992-sample DRAM delay",        peak_cho_pre < 10);
    CHECK_TRUE("RayCrisis DSP produced 128KB DRAM LFO-modulated chorus echo tap", peak_cho_tap > 4000);
    CHECK_TRUE("RayCrisis DSP produced 128KB DRAM hall reverb tail",              peak_rev_tail > 100);
}

} // namespace

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);

    test_mn10200_alu_flags();
    test_mn10200_mul_div_psw();
    test_mn10200_unaligned_and_sram();
    test_mn10200_irq_and_timers();
    test_tms57002_bit_exact();

    const char* u27_path = (argc > 1) ? argv[1] : std::getenv("RAYCRIS_U27_BIN");
    if (u27_path && u27_path[0] != '\0') {
        test_raycrisis_u27_firmware_and_dsp(u27_path);
    } else {
        std::fprintf(stderr, "[FAIL] Missing RayCrisis U27 binary path argument!\n");
        ++g_failures;
    }

    if (g_failures == 0) {
        std::printf("\nALL TRACK 1D (MN1020012A + TMS57002DPHA) TESTS PASSED (0 failures)!\n");
        return 0;
    }
    std::fprintf(stderr, "\nTRACK 1D TESTS FAILED (%d failure(s))!\n", g_failures);
    return 1;
}
