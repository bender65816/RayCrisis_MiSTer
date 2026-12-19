// SPDX-License-Identifier: GPL-2.0-or-later
// Self-checking Verilator C++ testbench for rtl/sdram_zn2.sv:
// Models a JEDEC CL2 4-bank SDR SDRAM (4 banks x 8192 rows x 256 cols x 16-bit) with strict
// AC timing enforcement (CL=2, tRCD>=2, tRP>=2, tRAS>=5, tWR>=2, tRFC>=7, A10==0 open-page).

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <vector>

#include "Vtb_zn2_core_sdram_top.h"
#include "verilated.h"

struct SdramChipModel {
    static constexpr int NUM_BANKS = 4;
    static constexpr int NUM_ROWS  = 8192;
    static constexpr int NUM_COLS  = 256;

    std::vector<uint16_t> mem;
    bool     bank_active[NUM_BANKS]{};
    uint16_t active_row[NUM_BANKS]{};
    int64_t  last_act_clk[NUM_BANKS]{};
    int64_t  last_pre_clk[NUM_BANKS]{};
    int64_t  last_wr_clk[NUM_BANKS]{};
    int64_t  last_ref_clk = -100;

    bool     mrs_done     = false;
    int      cas_latency  = 2;

    // CL=2 output pipeline: command sampled at edge k drives DQ after edge k+1 (sampled by host at edge k+2)
    bool     pipe_valid[2]{};
    uint16_t pipe_data[2]{};
    bool      pipe_dqm_l[2]{};
    bool     pipe_dqm_h[2]{};

    // Statistics for open-page verification
    uint64_t cnt_act       = 0;
    uint64_t cnt_pre_one   = 0;
    uint64_t cnt_pre_all   = 0;
    uint64_t cnt_read      = 0;
    uint64_t cnt_write     = 0;
    uint64_t cnt_refresh   = 0;
    uint64_t cnt_autopre   = 0;
    uint64_t timing_errors = 0;

    SdramChipModel() : mem(static_cast<size_t>(NUM_BANKS) * NUM_ROWS * NUM_COLS, 0xFFFFu) {
        for (int b = 0; b < NUM_BANKS; b++) {
            bank_active[b]  = false;
            active_row[b]   = 0;
            last_act_clk[b] = -100;
            last_pre_clk[b] = -100;
            last_wr_clk[b]  = -100;
        }
    }

    size_t idx(int bank, int row, int col) const {
        return (static_cast<size_t>(bank) * NUM_ROWS + static_cast<size_t>(row)) * NUM_COLS + static_cast<size_t>(col);
    }

    // Evaluate SDRAM chip on rising edge of 100 MHz SDRAM clock using pre-edge pin values
    void step(int64_t clk,
              uint8_t ncs, uint8_t nras, uint8_t ncas, uint8_t nwe,
              uint8_t ba, uint16_t addr, uint8_t dqml, uint8_t dqmh,
              uint16_t dq_in,
              uint16_t &dq_out, uint8_t &dq_oe) {
        // Advance CL=2 data output stage: command from clk-1 becomes active on DQ after clk
        bool     out_v = pipe_valid[0];
        uint16_t out_d = pipe_data[0];
        if (pipe_dqm_l[0]) out_d &= 0xFF00u;
        if (pipe_dqm_h[0]) out_d &= 0x00FFu;

        pipe_valid[0] = false;
        pipe_data[0]  = 0;
        pipe_dqm_l[0] = (dqml != 0);
        pipe_dqm_h[0] = (dqmh != 0);

        if (clk - last_ref_clk < 7 && !(ncs == 1 || (nras == 1 && ncas == 1 && nwe == 1))) {
            std::printf("[FAIL] SDRAM command issued during tRFC window at clk=%lld\n",
                        static_cast<long long>(clk));
            timing_errors++;
        }

        if (ncs == 0) {
            uint8_t cmd = static_cast<uint8_t>((nras << 2) | (ncas << 1) | nwe);
            switch (cmd) {
                case 0b111: // NOP
                    break;

                case 0b011: { // ACTIVATE
                    if (bank_active[ba]) {
                        std::printf("[FAIL] ACTIVATE on already-open bank %u at clk=%lld\n",
                                    ba, static_cast<long long>(clk));
                        timing_errors++;
                    }
                    if (clk - last_pre_clk[ba] < 2) {
                        std::printf("[FAIL] tRP violation on bank %u at clk=%lld\n",
                                    ba, static_cast<long long>(clk));
                        timing_errors++;
                    }
                    bank_active[ba]  = true;
                    active_row[ba]   = addr & 0x1FFFu;
                    last_act_clk[ba] = clk;
                    cnt_act++;
                    break;
                }

                case 0b101: { // READ
                    if (!bank_active[ba]) {
                        std::printf("[FAIL] READ on closed bank %u at clk=%lld\n",
                                    ba, static_cast<long long>(clk));
                        timing_errors++;
                    }
                    if (clk - last_act_clk[ba] < 2) {
                        std::printf("[FAIL] tRCD violation on READ bank %u at clk=%lld\n",
                                    ba, static_cast<long long>(clk));
                        timing_errors++;
                    }
                    if ((addr >> 10) & 1u) {
                        cnt_autopre++;
                    }
                    uint8_t col   = static_cast<uint8_t>(addr & 0xFFu);
                    pipe_valid[0] = true;
                    pipe_data[0]  = mem[idx(ba, active_row[ba], col)];
                    cnt_read++;
                    break;
                }

                case 0b100: { // WRITE
                    if (!bank_active[ba]) {
                        std::printf("[FAIL] WRITE on closed bank %u at clk=%lld\n",
                                    ba, static_cast<long long>(clk));
                        timing_errors++;
                    }
                    if (clk - last_act_clk[ba] < 2) {
                        std::printf("[FAIL] tRCD violation on WRITE bank %u at clk=%lld\n",
                                    ba, static_cast<long long>(clk));
                        timing_errors++;
                    }
                    if ((addr >> 10) & 1u) {
                        cnt_autopre++;
                    }
                    uint8_t  col = static_cast<uint8_t>(addr & 0xFFu);
                    uint16_t cur = mem[idx(ba, active_row[ba], col)];
                    if (!dqml) cur = static_cast<uint16_t>((cur & 0xFF00u) | (dq_in & 0x00FFu));
                    if (!dqmh) cur = static_cast<uint16_t>((cur & 0x00FFu) | (dq_in & 0xFF00u));
                    mem[idx(ba, active_row[ba], col)] = cur;
                    last_wr_clk[ba] = clk;
                    cnt_write++;
                    break;
                }

                case 0b010: { // PRECHARGE
                    bool all = ((addr >> 10) & 1u) != 0;
                    if (all) {
                        for (int b = 0; b < NUM_BANKS; b++) {
                            if (bank_active[b]) {
                                if (clk - last_act_clk[b] < 5) {
                                    std::printf("[FAIL] tRAS violation on PRECHARGE ALL bank %d at clk=%lld\n",
                                                b, static_cast<long long>(clk));
                                    timing_errors++;
                                }
                                if (clk - last_wr_clk[b] < 2) {
                                    std::printf("[FAIL] tWR violation on PRECHARGE ALL bank %d at clk=%lld\n",
                                                b, static_cast<long long>(clk));
                                    timing_errors++;
                                }
                            }
                            bank_active[b]  = false;
                            last_pre_clk[b] = clk;
                        }
                        cnt_pre_all++;
                    } else {
                        if (bank_active[ba]) {
                            if (clk - last_act_clk[ba] < 5) {
                                std::printf("[FAIL] tRAS violation on PRECHARGE bank %u at clk=%lld\n",
                                            ba, static_cast<long long>(clk));
                                timing_errors++;
                            }
                            if (clk - last_wr_clk[ba] < 2) {
                                std::printf("[FAIL] tWR violation on PRECHARGE bank %u at clk=%lld\n",
                                            ba, static_cast<long long>(clk));
                                timing_errors++;
                            }
                        }
                        bank_active[ba]  = false;
                        last_pre_clk[ba] = clk;
                        cnt_pre_one++;
                    }
                    break;
                }

                case 0b001: { // AUTO REFRESH
                    for (int b = 0; b < NUM_BANKS; b++) {
                        if (bank_active[b]) {
                            std::printf("[FAIL] AUTO REFRESH while bank %d still open at clk=%lld\n",
                                        b, static_cast<long long>(clk));
                            timing_errors++;
                        }
                        if (clk - last_pre_clk[b] < 2) {
                            std::printf("[FAIL] tRP violation before AUTO REFRESH on bank %d at clk=%lld\n",
                                        b, static_cast<long long>(clk));
                            timing_errors++;
                        }
                    }
                    last_ref_clk = clk;
                    cnt_refresh++;
                    break;
                }

                case 0b000: { // LOAD MODE REGISTER
                    cas_latency = (addr >> 4) & 0x7;
                    mrs_done    = true;
                    break;
                }

                default:
                    break;
            }
        }

        dq_oe  = out_v ? 1 : 0;
        dq_out = out_d;
    }
};

struct DmaFifoEntry {
    uint32_t adr;
    uint32_t data;
};

struct TbHarness {
    Vtb_zn2_core_sdram_top dut;
    SdramChipModel         sdram;
    SdramChipModel         sdram_rank1;
    int64_t                clk100_cnt = 0;
    std::deque<DmaFifoEntry> dmafifo;
    bool                   pop_pending = false;

    // Captured I-cache writes on clk_100m
    uint32_t icache_line[4]{};
    uint8_t  icache_seen_mask = 0;
    uint8_t  icache_last_addr = 0;

    // Captured DMA read words on clk_50m
    std::vector<uint32_t> dma_rx_words;
    int                   dma_reqproc_pulses = 0;

    TbHarness() {
        dut.clk_100m          = 0;
        dut.clk_50m           = 0;
        dut.init              = 1;
        dut.sdram_dq_chip_out = 0;
        dut.sdram_dq_chip_oe  = 0;
        dut.ram_refresh       = 0;
        dut.ram_dataWrite     = 0;
        dut.ram_Adr           = 0;
        dut.ram_cntDMA        = 0;
        dut.ram_be            = 0xF;
        dut.ram_rnw           = 1;
        dut.ram_ena           = 0;
        dut.ram_dma           = 0;
        dut.ram_cache         = 0;
        dut.ram_dmafifo_adr   = 0;
        dut.ram_dmafifo_data  = 0;
        dut.ram_dmafifo_empty = 1;
        dut.bios_wr           = 0;
        dut.bios_addr         = 0;
        dut.bios_data         = 0;
        dut.eval();
    }

    void update_dmafifo_outputs() {
        if (dmafifo.empty()) {
            dut.ram_dmafifo_empty = 1;
            dut.ram_dmafifo_adr   = 0;
            dut.ram_dmafifo_data  = 0;
        } else {
            dut.ram_dmafifo_empty = 0;
            dut.ram_dmafifo_adr   = dmafifo.front().adr & 0x7FFFFCu;
            dut.ram_dmafifo_data  = dmafifo.front().data;
        }
    }

    // Advance one 100 MHz clock cycle (every even clk100_cnt is also a rising edge of clk_50m)
    void tick100() {
        dut.clk_100m = 0;
        if ((clk100_cnt & 1) == 1) {
            dut.clk_50m = 0;
        }
        dut.eval();

        // Capture pre-edge SDRAM pins
        uint8_t  ncs   = dut.SDRAM_nCS;
        uint8_t  nras  = dut.SDRAM_nRAS;
        uint8_t  ncas  = dut.SDRAM_nCAS;
        uint8_t  nwe   = dut.SDRAM_nWE;
        uint8_t  ba    = dut.SDRAM_BA;
        uint16_t addr  = dut.SDRAM_A;
        uint8_t  dqml  = dut.SDRAM_DQML;
        uint8_t  dqmh  = dut.SDRAM_DQMH;
        uint16_t dqin  = dut.sdram_dq_bus;
        uint8_t  rdpop = dut.ram_dmafifo_read;

        bool rising_50m = ((clk100_cnt & 1) == 0);
        if (rising_50m && dut.dma_wr) {
            dma_rx_words.push_back(dut.dma_data);
        }
        if (rising_50m && dut.dma_reqprocessed) {
            dma_reqproc_pulses++;
        }

        // Rising edge of clk_100m (and clk_50m on even ticks)
        dut.clk_100m = 1;
        if (rising_50m) {
            dut.clk_50m = 1;
        }
        dut.eval();

        if (dut.sdram_dq_conflict) {
            std::printf("[FAIL] SDRAM_DQ bus contention at clk=%lld\n",
                        static_cast<long long>(clk100_cnt));
            sdram.timing_errors++;
        }

        // Capture clk_100m I-cache writes
        if (dut.cache_wr) {
            for (int w = 0; w < 4; w++) {
                if ((dut.cache_wr >> w) & 1u) {
                    icache_line[w]    = dut.cache_data;
                    icache_seen_mask |= static_cast<uint8_t>(1u << w);
                    icache_last_addr  = dut.cache_addr;
                }
            }
        }

        // Fallthrough FIFO pop modeled synchronously to clk_100m
        if (rdpop && !dmafifo.empty()) {
            dmafifo.pop_front();
        }
        update_dmafifo_outputs();

        // Step dual-rank SDRAM chip models using MiSTer XS-D A[12:11]={DQMH,DQML} wiring
        uint8_t a_dqml = static_cast<uint8_t>((addr >> 11) & 1u);
        uint8_t a_dqmh = static_cast<uint8_t>((addr >> 12) & 1u);
        uint8_t cmd3   = static_cast<uint8_t>((nras << 2) | (ncas << 1) | nwe);
        if (ncs == 0 && (cmd3 == 0b101 || cmd3 == 0b100)) {
            if (a_dqml != dqml || a_dqmh != dqmh) {
                std::printf("[FAIL] SDRAM_A[12:11] (%u%u) != {DQMH,DQML} (%u%u) on %s at clk=%lld\n",
                            a_dqmh, a_dqml, dqmh, dqml,
                            (cmd3 == 0b100) ? "WRITE" : "READ",
                            static_cast<long long>(clk100_cnt));
                sdram.timing_errors++;
            }
        }

        uint16_t chip0_dq = 0, chip1_dq = 0;
        uint8_t  chip0_oe = 0, chip1_oe = 0;
        sdram.step(clk100_cnt, ncs, nras, ncas, nwe, ba, addr, a_dqml, a_dqmh, dqin, chip0_dq, chip0_oe);
        sdram_rank1.step(clk100_cnt, static_cast<uint8_t>(ncs ^ 1u), nras, ncas, nwe, ba, addr, a_dqml, a_dqmh, dqin, chip1_dq, chip1_oe);
        if (chip0_oe && chip1_oe) {
            std::printf("[FAIL] Dual-rank SDRAM_DQ contention between Rank 0 and Rank 1 at clk=%lld\n",
                        static_cast<long long>(clk100_cnt));
            sdram.timing_errors++;
        }
        dut.sdram_dq_chip_out = chip1_oe ? chip1_dq : chip0_dq;
        dut.sdram_dq_chip_oe  = static_cast<uint8_t>(chip0_oe | chip1_oe);
        dut.eval();

        clk100_cnt++;
    }

    // Advance one full 50 MHz cycle (2 x 100 MHz clocks), starting right after posedge clk_50m
    void tick50() {
        if ((clk100_cnt & 1) != 0) {
            tick100();
        }
        tick100();
        tick100();
    }

    void cpu_write(uint32_t addr25, uint32_t data, uint8_t be) {
        dut.ram_Adr       = addr25 & 0x1FFFFFFu;
        dut.ram_dataWrite = data;
        dut.ram_be        = be & 0xFu;
        dut.ram_rnw       = 0;
        dut.ram_dma       = 0;
        dut.ram_cache     = 0;
        dut.ram_ena       = 1;
        tick50();
        dut.ram_ena       = 0;

        int timeout = 0;
        while (!dut.ram_done) {
            tick50();
            if (++timeout > 200) {
                std::printf("[FAIL] Timeout on cpu_write(0x%07X)\n", addr25);
                std::exit(1);
            }
        }
        tick50();
    }

    uint32_t cpu_read(uint32_t addr25, bool is_cache = false, int *cycles_out = nullptr) {
        dut.ram_Adr   = addr25 & 0x1FFFFFFu;
        dut.ram_be    = 0xFu;
        dut.ram_rnw   = 1;
        dut.ram_dma   = 0;
        dut.ram_cache = is_cache ? 1 : 0;
        dut.ram_ena   = 1;

        int cyc = 1;
        tick50();
        dut.ram_ena   = 0;
        dut.ram_cache = 0;

        while (!dut.ram_done) {
            tick50();
            cyc++;
            if (cyc > 200) {
                std::printf("[FAIL] Timeout on cpu_read(0x%07X)\n", addr25);
                std::exit(1);
            }
        }
        uint32_t val = dut.ram_dataRead32;
        if (cycles_out) *cycles_out = cyc;
        tick50();
        return val;
    }
};

static void check_eq(const char *label, uint32_t got, uint32_t exp) {
    if (got != exp) {
        std::printf("[FAIL] %s: got 0x%08X, expected 0x%08X\n", label, got, exp);
        std::exit(1);
    }
}

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    TbHarness tb;

    // 1. Release init and wait for JEDEC initialization (10,000 pause + PRE + 8xREF + MRS)
    tb.tick50();
    tb.tick50();
    tb.dut.init = 0;
    for (int i = 0; i < 5200; i++) {
        tb.tick50();
    }
    if (!tb.sdram.mrs_done || tb.sdram.cas_latency != 2 || tb.sdram.cnt_refresh < 8 ||
        !tb.sdram_rank1.mrs_done || tb.sdram_rank1.cas_latency != 2 || tb.sdram_rank1.cnt_refresh < 8) {
        std::printf("[FAIL] JEDEC dual-rank initialization incomplete (r0 mrs=%d/ref=%llu, r1 mrs=%d/ref=%llu)\n",
                    tb.sdram.mrs_done, static_cast<unsigned long long>(tb.sdram.cnt_refresh),
                    tb.sdram_rank1.mrs_done, static_cast<unsigned long long>(tb.sdram_rank1.cnt_refresh));
        return 1;
    }
    std::printf("[PASS] 1. JEDEC CL2 dual-rank initialization (Rank 0 & Rank 1 8x AUTO REFRESH + MRS CL=2)\n");

    // 2. 512 KB BIOS ioctl download (Bank 2) + CPU BIOS read verification across full 512 KB
    struct BiosSample {
        uint32_t byte_off;
        uint32_t word_val;
    };
    const BiosSample bios_samples[] = {
        {0x00000u, 0x3C08BFC0u}, // Reset vector 0xBFC00000
        {0x00004u, 0x35080150u},
        {0x001FCu, 0x11223344u}, // End of row 0
        {0x00200u, 0x55667788u}, // Start of row 1
        {0x3AFC0u, 0xCAFE1234u}, // Mid-ROM
        {0x7FFF8u, 0xDEAD5678u}, // Near end of 512 KB BIOS
        {0x7FFFCu, 0xBEEF9ABCu}, // Last 32-bit word of 512 KB BIOS
    };
    for (const auto &s : bios_samples) {
        // Low 16-bit halfword
        tb.dut.bios_addr = (s.byte_off >> 1) & 0x3FFFFu;
        tb.dut.bios_data = static_cast<uint16_t>(s.word_val & 0xFFFFu);
        tb.dut.bios_wr   = 1;
        tb.tick50();
        tb.dut.bios_wr   = 0;
        tb.tick50();

        // High 16-bit halfword
        tb.dut.bios_addr = ((s.byte_off + 2u) >> 1) & 0x3FFFFu;
        tb.dut.bios_data = static_cast<uint16_t>((s.word_val >> 16) & 0xFFFFu);
        tb.dut.bios_wr   = 1;
        tb.tick50();
        tb.dut.bios_wr   = 0;
        tb.tick50();
    }
    for (int i = 0; i < 10; i++) tb.tick50();

    for (const auto &s : bios_samples) {
        uint32_t got = tb.cpu_read((1u << 23) | s.byte_off);
        check_eq("512 KB BIOS readback", got, s.word_val);
    }
    std::printf("[PASS] 2. 512 KB BIOS ioctl load & Bank 2 readback (0x00000..0x7FFFC)\n");

    // 3. Open-row hit & 4 MB (Banks 0 & 1) independent open-page row tracking
    // Write word 0 in Bank 0 Row 5 (0x000A00) and Bank 1 Row 9 (0x201200)
    tb.cpu_write(0x000A00u, 0xA0A00001u, 0xFu);
    tb.cpu_write(0x201200u, 0xB1B10001u, 0xFu); // Bank 1 (<4 MB, >2 MB)

    uint64_t act_before = tb.sdram.cnt_act;
    uint64_t pre_before = tb.sdram.cnt_pre_one + tb.sdram.cnt_pre_all;

    // Sequential accesses in ALREADY OPEN Bank 0 Row 5 AND Bank 1 Row 9 must cause 0 ACT and 0 PRE!
    tb.cpu_write(0x000A04u, 0xA0A00002u, 0xFu);
    tb.cpu_write(0x201204u, 0xB1B10002u, 0xFu);
    check_eq("Bank 0 open-row hit read 0", tb.cpu_read(0x000A00u), 0xA0A00001u);
    check_eq("Bank 0 open-row hit read 1", tb.cpu_read(0x000A04u), 0xA0A00002u);
    check_eq("Bank 1 (4 MB upper) open-row hit read 0", tb.cpu_read(0x201200u), 0xB1B10001u);
    check_eq("Bank 1 (4 MB upper) open-row hit read 1", tb.cpu_read(0x201204u), 0xB1B10002u);

    if (tb.sdram.cnt_act != act_before || (tb.sdram.cnt_pre_one + tb.sdram.cnt_pre_all) != pre_before) {
        std::printf("[FAIL] Open-row hit issued unexpected ACT/PRE (act %llu->%llu, pre %llu->%llu)\n",
                    static_cast<unsigned long long>(act_before),
                    static_cast<unsigned long long>(tb.sdram.cnt_act),
                    static_cast<unsigned long long>(pre_before),
                    static_cast<unsigned long long>(tb.sdram.cnt_pre_one + tb.sdram.cnt_pre_all));
        return 1;
    }
    if (tb.sdram.cnt_autopre != 0) {
        std::printf("[FAIL] Auto-precharge (A10=1) was used on READ/WRITE!\n");
        return 1;
    }
    std::printf("[PASS] 3. 4-bank open-row hit streaming (0 PRE / 0 ACT across Banks 0 & 1, A10=0)\n");

    // 4. Row miss single-bank PRECHARGE + ACTIVATE (Bank 0 misses to Row 6, Bank 1 Row 9 stays open!)
    uint64_t pre_one_before = tb.sdram.cnt_pre_one;
    tb.cpu_write(0x000C00u, 0xA0A00600u, 0xFu); // Bank 0 Row 6 -> row miss on Bank 0 only!
    if (tb.sdram.cnt_pre_one != pre_one_before + 1 || !tb.sdram.bank_active[1] || tb.sdram.active_row[1] != 9) {
        std::printf("[FAIL] Single-bank row miss failed to preserve Bank 1 open row!\n");
        return 1;
    }
    check_eq("Bank 0 Row 6 readback", tb.cpu_read(0x000C00u), 0xA0A00600u);
    check_eq("Bank 1 Row 9 still open hit", tb.cpu_read(0x201200u), 0xB1B10001u);
    // Also verify top of 4 MB Main RAM (0x3FFFFC) does NOT alias 0x1FFFFC!
    tb.cpu_write(0x1FFFFCu, 0x11112222u, 0xFu);
    tb.cpu_write(0x3FFFFCu, 0x33334444u, 0xFu);
    check_eq("2 MB boundary word 0x1FFFFC", tb.cpu_read(0x1FFFFCu), 0x11112222u);
    check_eq("4 MB boundary word 0x3FFFFC", tb.cpu_read(0x3FFFFCu), 0x33334444u);
    std::printf("[PASS] 4. Single-bank row miss PRECHARGE+ACTIVATE & 4 MB non-aliasing\n");

    // 5. Byte-masked CPU writes (SB / SH byte enables via DQML/DQMH)
    tb.cpu_write(0x001000u, 0x12345678u, 0xFu);
    tb.cpu_write(0x001000u, 0x000000AAu, 0x1u); // byte 0
    check_eq("Byte mask 0001", tb.cpu_read(0x001000u), 0x123456AAu);
    tb.cpu_write(0x001000u, 0x0000BB00u, 0x2u); // byte 1
    check_eq("Byte mask 0010", tb.cpu_read(0x001000u), 0x1234BBAAu);
    tb.cpu_write(0x001000u, 0x00CC0000u, 0x4u); // byte 2
    check_eq("Byte mask 0100", tb.cpu_read(0x001000u), 0x12CCBBAAu);
    tb.cpu_write(0x001000u, 0xDD000000u, 0x8u); // byte 3
    check_eq("Byte mask 1000", tb.cpu_read(0x001000u), 0xDDCCBBAAu);
    tb.cpu_write(0x001000u, 0xCAFE0000u, 0xCu); // upper halfword
    check_eq("Byte mask 1100", tb.cpu_read(0x001000u), 0xCAFEBBAAu);
    // Row-miss byte-masked writes in upper half of Bank 0 (addr[20]=1 -> row[11]=1)
    tb.cpu_write(0x101400u, 0x89ABCDEFu, 0xFu);
    tb.cpu_write(0x001000u, 0xCAFEBBAAu, 0xFu); // force Bank 0 back to row 2
    tb.cpu_write(0x101400u, 0x00000011u, 0x1u); // row-miss ST_WRITE_LO byte 0
    tb.cpu_write(0x001000u, 0xCAFEBBAAu, 0xFu);
    tb.cpu_write(0x101400u, 0x00220000u, 0x4u); // row-miss ST_WRITE_HI byte 2
    check_eq("Row-miss byte mask 0001+0100 (addr[20]=1)", tb.cpu_read(0x101400u), 0x8922CD11u);
    std::printf("[PASS] 5. Byte-masked CPU writes via SDRAM_A[12:11]={DQMH,DQML} (open-row & row-miss)\n");

    // 6. 4-word I-cache line burst refill (open-row streaming)
    const uint32_t ic_base = 0x002450u; // cache_addr = 0x45
    tb.cpu_write(ic_base + 0x0u, 0x8F801000u, 0xFu);
    tb.cpu_write(ic_base + 0x4u, 0x8F811004u, 0xFu);
    tb.cpu_write(ic_base + 0x8u, 0x8F821008u, 0xFu);
    tb.cpu_write(ic_base + 0xCu, 0x8F83100Cu, 0xFu);

    tb.icache_seen_mask = 0;
    uint32_t first_ic   = tb.cpu_read(ic_base + 0x0u, true);
    check_eq("I-cache burst return word 0", first_ic, 0x8F801000u);
    check_eq("I-cache write mask (full 4 words)", tb.icache_seen_mask, 0xFu);
    check_eq("I-cache line index", tb.icache_last_addr, 0x45u);
    check_eq("I-cache word 0", tb.icache_line[0], 0x8F801000u);
    check_eq("I-cache word 1", tb.icache_line[1], 0x8F811004u);
    check_eq("I-cache word 2", tb.icache_line[2], 0x8F821008u);
    check_eq("I-cache word 3", tb.icache_line[3], 0x8F83100Cu);

    // Mid-line I-cache miss at word 2 (fills words 2 & 3, returns word 2)
    tb.icache_seen_mask = 0;
    uint32_t mid_ic     = tb.cpu_read(ic_base + 0x8u, true);
    check_eq("I-cache mid-line return word 2", mid_ic, 0x8F821008u);
    check_eq("I-cache mid-line write mask (1100)", tb.icache_seen_mask, 0xCu);
    std::printf("[PASS] 6. 4-word & mid-line I-cache burst refill\n");

    // 7. DMA FIFO write streaming + DMA multi-word read burst (4 words back-to-back)
    const uint32_t dma_base = 0x240100u; // Bank 1
    for (uint32_t i = 0; i < 8; i++) {
        tb.dmafifo.push_back({dma_base + i * 4u, 0xD4A00000u + i});
    }
    tb.update_dmafifo_outputs();
    int drain_guard = 0;
    while (!tb.dmafifo.empty()) {
        tb.tick100();
        if (++drain_guard > 400) {
            std::printf("[FAIL] Timeout draining DMA write FIFO\n");
            return 1;
        }
    }
    for (int i = 0; i < 6; i++) tb.tick50();

    // Perform two 4-word DMA read bursts (ram_dma=1, ram_cntDMA=3)
    tb.dma_rx_words.clear();
    tb.dma_reqproc_pulses = 0;
    for (int burst = 0; burst < 2; burst++) {
        tb.dut.ram_Adr    = dma_base + static_cast<uint32_t>(burst * 16);
        tb.dut.ram_cntDMA = 3;
        tb.dut.ram_rnw    = 1;
        tb.dut.ram_dma    = 1;
        tb.dut.ram_cache  = 0;
        tb.dut.ram_ena    = 1;
        tb.tick50();
        tb.dut.ram_ena    = 0;

        int guard = 0;
        while (tb.dma_reqproc_pulses < burst + 1) {
            tb.tick50();
            if (++guard > 200) {
                std::printf("[FAIL] Timeout on DMA multi-word read burst %d\n", burst);
                return 1;
            }
        }
    }
    tb.dut.ram_dma = 0;
    tb.tick50();

    check_eq("DMA total words read", static_cast<uint32_t>(tb.dma_rx_words.size()), 8u);
    for (uint32_t i = 0; i < 8; i++) {
        check_eq("DMA burst word", tb.dma_rx_words[i], 0xD4A00000u + i);
    }
    std::printf("[PASS] 7. DMA FIFO write streaming & 4-word DMA burst reads\n");

    // 8. Auto-refresh row close (idle >= 780 clk_100m cycles -> PRECHARGE ALL + AUTO REFRESH)
    uint64_t ref_before     = tb.sdram.cnt_refresh;
    uint64_t pre_all_before = tb.sdram.cnt_pre_all;
    for (int i = 0; i < 450; i++) { // 900 clk_100m cycles (> 780)
        tb.tick50();
    }
    if (tb.sdram.cnt_refresh <= ref_before || tb.sdram.cnt_pre_all <= pre_all_before) {
        std::printf("[FAIL] Periodic AUTO REFRESH + PRECHARGE ALL did not fire!\n");
        return 1;
    }
    if (tb.sdram.bank_active[0] || tb.sdram.bank_active[1] || tb.sdram.bank_active[2] || tb.sdram.bank_active[3]) {
        std::printf("[FAIL] Banks remained open after PRECHARGE ALL + AUTO REFRESH!\n");
        return 1;
    }
    // Verify seamless re-activation after auto-refresh row close
    check_eq("Post-refresh RAM readback", tb.cpu_read(dma_base + 12u), 0xD4A00003u);
    check_eq("Post-refresh BIOS readback", tb.cpu_read((1u << 23) | 0x00000u), 0x3C08BFC0u);
    std::printf("[PASS] 8. Auto-refresh PRECHARGE ALL row close & post-refresh recovery\n");

    if (tb.sdram.timing_errors != 0 || tb.sdram_rank1.timing_errors != 0) {
        std::printf("[FAIL] Total SDRAM AC timing violations: r0=%llu, r1=%llu\n",
                    static_cast<unsigned long long>(tb.sdram.timing_errors),
                    static_cast<unsigned long long>(tb.sdram_rank1.timing_errors));
        return 1;
    }

    std::printf("ALL SDRAM_ZN2 TESTS PASSED (0 AC timing violations, act=%llu, pre1=%llu, preAll=%llu, rd=%llu, wr=%llu, ref=%llu)\n",
                static_cast<unsigned long long>(tb.sdram.cnt_act),
                static_cast<unsigned long long>(tb.sdram.cnt_pre_one),
                static_cast<unsigned long long>(tb.sdram.cnt_pre_all),
                static_cast<unsigned long long>(tb.sdram.cnt_read),
                static_cast<unsigned long long>(tb.sdram.cnt_write),
                static_cast<unsigned long long>(tb.sdram.cnt_refresh));
    return 0;
}
