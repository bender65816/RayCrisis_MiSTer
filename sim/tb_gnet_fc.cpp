// SPDX-License-Identifier: GPL-2.0-or-later
// Self-checking Verilator testbench for Sony ZN-2 + Taito FC PCB + RO-055A + DDR3 Arbiter.

#include "Vgnet_system.h"
#include "verilated.h"

#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

// DDR3 byte bases matching rtl/gnet/gnet_pkg.sv
constexpr uint32_t DDR3_VRAM_BASE     = 0x30000000u;
constexpr uint32_t DDR3_SPU_BASE      = 0x30300000u;
constexpr uint32_t DDR3_U30_BASE      = 0x31000000u;
constexpr uint32_t DDR3_U27_BASE      = 0x31200000u;
constexpr uint32_t DDR3_WAVE0_BASE    = 0x31400000u;
constexpr uint32_t DDR3_U26_BASE      = 0x31A00000u;
constexpr uint32_t DDR3_U30_SEED_BASE = 0x31B00000u;
constexpr uint32_t DDR3_CARD_BASE     = 0x34000000u;

// Packed cabinet_inputs_t bit positions (MSB->LSB declaration order in gnet_pkg.sv)
struct CabInputs {
    bool p1_up = false, p1_down = false, p1_left = false, p1_right = false;
    bool p1_shot = false, p1_laser = false, p1_divider = false;
    bool p2_up = false, p2_down = false, p2_left = false, p2_right = false;
    bool p2_shot = false, p2_laser = false, p2_divider = false;
    bool start1 = false, start2 = false;
    bool coin1 = false, coin2 = false;
    bool test_sw = false, service1 = false, tilt = false;
    uint8_t dsw_s551 = 0;
    bool jp1_flasher = false;

    uint32_t pack() const {
        uint32_t v = 0;
        auto push = [&](uint32_t bits, int n) { v = (v << n) | (bits & ((1u << n) - 1u)); };
        push(p1_up, 1); push(p1_down, 1); push(p1_left, 1); push(p1_right, 1);
        push(p1_shot, 1); push(p1_laser, 1); push(p1_divider, 1);
        push(p2_up, 1); push(p2_down, 1); push(p2_left, 1); push(p2_right, 1);
        push(p2_shot, 1); push(p2_laser, 1); push(p2_divider, 1);
        push(start1, 1); push(start2, 1);
        push(coin1, 1); push(coin2, 1);
        push(test_sw, 1); push(service1, 1); push(tilt, 1);
        push(dsw_s551, 4);
        push(jp1_flasher, 1);
        return v;
    }
};

std::vector<uint8_t> read_zip_member(const std::string &zip_path, const std::string &member) {
    std::string cmd = "unzip -p \"" + zip_path + "\" \"" + member + "\"";
    FILE *fp = popen(cmd.c_str(), "r");
    if (!fp) {
        fprintf(stderr, "FAIL: popen failed for %s:%s\n", zip_path.c_str(), member.c_str());
        std::exit(1);
    }
    std::vector<uint8_t> out;
    uint8_t buf[4096];
    size_t n = 0;
    while ((n = fread(buf, 1, sizeof(buf), fp)) > 0) {
        out.insert(out.end(), buf, buf + n);
    }
    int rc = pclose(fp);
    if (rc != 0 || out.empty()) {
        fprintf(stderr, "FAIL: unzip -p failed (rc=%d) for %s:%s\n", rc, zip_path.c_str(), member.c_str());
        std::exit(1);
    }
    return out;
}

struct TestBench {
    Vgnet_system *dut = nullptr;
    CabInputs cab;

    // Sparse 64-bit word DDR3 model keyed by 29-bit word address
    std::unordered_map<uint32_t, uint64_t> ddr;
    uint32_t ddr_rd_addr = 0;
    int      ddr_rd_rem  = 0;
    int      ddr_rd_lat  = 0;
    uint32_t ddr_wr_addr = 0;
    int      ddr_wr_rem  = 0;
    bool     inject_busy = false;
    uint64_t cyc_100m    = 0;
    uint64_t cyc_50m     = 0;

    // Mock Zoom M66220FP mailbox + status
    uint8_t  zoom_mbox[256] = {};
    bool     zoom_busy      = false;
    int      zoom_irq0_cnt  = 0;

    // Mock VRAM burst generator state
    bool     vram_active    = false;
    int      vram_drain_cnt = 0;
    int      vram_rd_ok     = 0;
    int      vram_wr_ok     = 0;
    uint32_t vram_next_word = 0;
    int      vram_pending_beats = 0;
    uint32_t vram_expect_addr   = 0;

    // Mock SD virtual drives S0 and S1
    std::unordered_map<uint32_t, std::vector<uint16_t>> sd_img[2];
    int      sd_op_ch    = -1; // -1=idle, 0/1=active
    bool     sd_op_is_wr = false;
    uint32_t sd_op_lba   = 0;
    int      sd_op_idx   = 0;
    int      sd_wr_count[2] = {0, 0};

    explicit TestBench(Vgnet_system *d) : dut(d) {
        dut->clk_50m            = 0;
        dut->clk_100m           = 0;
        dut->host_reset         = 1;
        dut->cold_reinstall_req = 0;
        dut->cab_in             = 0;
        dut->ioctl_download     = 0;
        dut->ioctl_index        = 0;
        dut->ioctl_wr           = 0;
        dut->ioctl_addr         = 0;
        dut->ioctl_dout         = 0;
        dut->ioctl_upload       = 0;
        dut->ioctl_rd           = 0;
        dut->img_mounted        = 0;
        dut->img_readonly       = 0;
        dut->img_size           = 0;
        dut->sd_ack             = 0;
        dut->sd_buff_addr       = 0;
        dut->sd_buff_dout       = 0;
        dut->sd_buff_wr         = 0;
        dut->exp1_addr          = 0;
        dut->exp1_wdata         = 0;
        dut->exp1_width16       = 1;
        dut->exp1_rd            = 0;
        dut->exp1_wr            = 0;
        dut->exp3_addr          = 0;
        dut->exp3_wdata         = 0;
        dut->exp3_width16       = 0;
        dut->exp3_rd            = 0;
        dut->exp3_wr            = 0;
        dut->spu_sync_ready     = 0;
        dut->sio0_sck           = 1;
        dut->sio0_txd           = 1;
        dut->sio0_dtr           = 0;
        dut->zoom_hout          = 0;
        dut->vram_paused        = 1;
        dut->vram_BURSTCNT      = 1;
        dut->vram_ADDR          = 0;
        dut->vram_DIN           = 0;
        dut->vram_BE            = 0xFF;
        dut->vram_WE            = 0;
        dut->vram_RD            = 0;
        dut->spu_ddr_req        = 0;
        dut->spu_ddr_we         = 0;
        dut->spu_ddr_rd         = 0;
        dut->spu_ddr_addr       = 0;
        dut->spu_ddr_din        = 0;
        dut->spu_ddr_be         = 0xFF;
        dut->zoom_u27_req[0]    = 0;
        dut->zoom_u27_req[1]    = 0;
        dut->zoom_u27_req[2]    = 0;
        dut->zoom_u27_req[3]    = 0;
        dut->zoom_wave_req[0]   = 0;
        dut->zoom_wave_req[1]   = 0;
        dut->zoom_wave_req[2]   = 0;
        dut->zoom_wave_req[3]   = 0;
        dut->DDRAM_BUSY         = 0;
        dut->DDRAM_DOUT         = 0;
        dut->DDRAM_DOUT_READY   = 0;
        dut->eval();
    }

    uint64_t ddr_read64(uint32_t word_addr) const {
        auto it = ddr.find(word_addr);
        return (it == ddr.end()) ? 0xFFFFFFFFFFFFFFFFull : it->second;
    }

    void ddr_write64(uint32_t word_addr, uint64_t val, uint8_t be = 0xFF) {
        uint64_t cur = ddr_read64(word_addr);
        uint64_t mask = 0;
        for (int b = 0; b < 8; ++b) {
            if (be & (1u << b))
                mask |= (0xFFull << (b * 8));
        }
        ddr[word_addr] = (cur & ~mask) | (val & mask);
    }

    void ddr_write16_byteaddr(uint32_t byte_addr, uint16_t val) {
        uint32_t wa = byte_addr >> 3;
        int lane = (byte_addr >> 1) & 3;
        uint64_t v = uint64_t(val) << (lane * 16);
        uint8_t be = uint8_t(0x3u << (lane * 2));
        ddr_write64(wa, v, be);
    }

    uint16_t ddr_read16_byteaddr(uint32_t byte_addr) const {
        uint32_t wa = byte_addr >> 3;
        int lane = (byte_addr >> 1) & 3;
        return uint16_t((ddr_read64(wa) >> (lane * 16)) & 0xFFFFu);
    }

    // Step one 100 MHz clock edge (and 50 MHz every 2nd 100 MHz cycle)
    void step_100m(bool rise_50m) {
        dut->cab_in = cab.pack();

        // Update mock Zoom mailbox read output combinationally from zoom_hin
        // zoom_host_in_t: {zoom_rst[1], irq0_pulse[1], mbox_we[1], mbox_addr[8], mbox_wdata[8], vol_left[6], vol_right[6]} = 31 bits
        uint32_t zhin = dut->zoom_hin;
        uint8_t  z_mbox_addr  = (zhin >> 20) & 0xFFu;
        dut->zoom_hout = (uint16_t(zoom_mbox[z_mbox_addr]) << 1) | (zoom_busy ? 1u : 0u);

        // DDRAM_BUSY injection
        bool cur_busy = (ddr_rd_rem > 0) || (inject_busy && ((cyc_100m % 5) == 0));
        dut->DDRAM_BUSY = cur_busy ? 1 : 0;
        dut->eval();

        // Sample DDRAM commands on 100 MHz posedge
        bool next_dout_ready = false;
        uint64_t next_dout = 0;

        if (ddr_rd_rem > 0) {
            if (ddr_rd_lat > 0) {
                --ddr_rd_lat;
            } else {
                next_dout_ready = true;
                next_dout = ddr_read64(ddr_rd_addr);
                ++ddr_rd_addr;
                --ddr_rd_rem;
            }
        } else if (!cur_busy && dut->DDRAM_RD) {
            ddr_rd_addr = dut->DDRAM_ADDR;
            ddr_rd_rem  = (dut->DDRAM_BURSTCNT == 0) ? 1 : dut->DDRAM_BURSTCNT;
            ddr_rd_lat  = 1;
        } else if (!cur_busy && dut->DDRAM_WE) {
            if (ddr_wr_rem == 0) {
                ddr_wr_addr = dut->DDRAM_ADDR;
                ddr_wr_rem  = (dut->DDRAM_BURSTCNT == 0) ? 1 : dut->DDRAM_BURSTCNT;
            }
            ddr_write64(ddr_wr_addr, dut->DDRAM_DIN, dut->DDRAM_BE);
            ++ddr_wr_addr;
            --ddr_wr_rem;
        }

        // Mock VRAM concurrent master (if enabled)
        if (vram_active) {
            if (dut->vram_DOUT_READY) {
                uint64_t exp = ddr_read64((DDR3_VRAM_BASE >> 3) | vram_expect_addr);
                if (dut->vram_DOUT != exp) {
                    fprintf(stderr, "FAIL: VRAM read mismatch @ word 0x%x got 0x%016llx exp 0x%016llx\n",
                            vram_expect_addr, (unsigned long long)dut->vram_DOUT, (unsigned long long)exp);
                    std::exit(1);
                }
                ++vram_expect_addr;
                --vram_pending_beats;
                ++vram_rd_ok;
            }

            // Match gpu.vhd:1686-1724: in-flight vram_RD completes only when vram_BUSY == 0
            if (dut->vram_RD && !dut->vram_BUSY) {
                vram_expect_addr   = vram_next_word & 0x3FFFFu;
                vram_pending_beats = 4;
                vram_next_word     = (vram_next_word + 4) & 0xFFu;
                dut->vram_RD       = 0;
            }

            if (dut->vram_pause) {
                if (!dut->vram_RD && !dut->vram_WE && vram_pending_beats == 0) {
                    if (vram_drain_cnt > 0) {
                        --vram_drain_cnt;
                        dut->vram_paused = 0;
                    } else {
                        dut->vram_paused = 1;
                    }
                } else {
                    dut->vram_paused = 0;
                }
            } else {
                dut->vram_paused = 0;
                vram_drain_cnt = 1;
                if (vram_pending_beats == 0 && !dut->vram_RD) {
                    dut->vram_ADDR     = (vram_next_word & 0x3FFFFu) << 3;
                    dut->vram_BURSTCNT = 4;
                    dut->vram_RD       = 1;
                    dut->vram_WE       = 0;
                }
            }
        } else {
            dut->vram_RD     = 0;
            dut->vram_WE     = 0;
            dut->vram_paused = 1;
        }

        // Mock SD drive state machine on 50 MHz rising edge
        if (rise_50m) {
            dut->sd_buff_wr = 0;
            if (sd_op_ch < 0) {
                dut->sd_ack = 0;
                for (int ch = 0; ch < 2; ++ch) {
                    if ((dut->sd_rd & (1u << ch)) || (dut->sd_wr & (1u << ch))) {
                        sd_op_ch    = ch;
                        sd_op_is_wr = (dut->sd_wr & (1u << ch)) != 0;
                        sd_op_lba   = dut->sd_lba[ch];
                        sd_op_idx   = 0;
                        dut->sd_ack = (1u << ch);
                        if (sd_op_is_wr) {
                            sd_img[ch][sd_op_lba].assign(256, 0);
                            dut->sd_buff_addr = 0;
                        }
                        break;
                    }
                }
            } else {
                int ch = sd_op_ch;
                if (!sd_op_is_wr) {
                    if (sd_op_idx < 256) {
                        auto it = sd_img[ch].find(sd_op_lba);
                        uint16_t w = (it != sd_img[ch].end() && sd_op_idx < (int)it->second.size())
                                         ? it->second[sd_op_idx]
                                         : uint16_t(0xAA00u | (sd_op_idx & 0xFFu));
                        dut->sd_buff_addr = sd_op_idx;
                        dut->sd_buff_dout = w;
                        dut->sd_buff_wr   = 1;
                        ++sd_op_idx;
                    } else {
                        dut->sd_ack = 0;
                        sd_op_ch    = -1;
                    }
                } else {
                    if (sd_op_idx > 0 && sd_op_idx <= 256) {
                        sd_img[ch][sd_op_lba][sd_op_idx - 1] = dut->sd_buff_din[ch];
                    }
                    if (sd_op_idx < 256) {
                        dut->sd_buff_addr = sd_op_idx;
                        ++sd_op_idx;
                    } else {
                        dut->sd_ack = 0;
                        sd_op_ch    = -1;
                        ++sd_wr_count[ch];
                    }
                }
            }
        }

        // Rising edge
        dut->clk_100m = 1;
        if (rise_50m) dut->clk_50m = 1;
        dut->eval();

        // Capture Zoom mailbox writes & IRQ0 pulses on 50 MHz posedge
        if (rise_50m) {
            uint32_t zh = dut->zoom_hin;
            bool mbox_we   = (zh >> 28) & 1u;
            bool irq0_p    = (zh >> 29) & 1u;
            uint8_t maddr  = (zh >> 20) & 0xFFu;
            uint8_t mwdata = (zh >> 12) & 0xFFu;
            if (mbox_we) zoom_mbox[maddr] = mwdata;
            if (irq0_p)  ++zoom_irq0_cnt;
            ++cyc_50m;
        }
        ++cyc_100m;

        // Drive next DDRAM read beat after posedge
        dut->DDRAM_DOUT       = next_dout;
        dut->DDRAM_DOUT_READY = next_dout_ready ? 1 : 0;

        // Falling edge
        dut->clk_100m = 0;
        if (rise_50m) dut->clk_50m = 0;
        dut->eval();
    }

    void tick_50m(int n = 1) {
        for (int i = 0; i < n; ++i) {
            step_100m(false);
            step_100m(true);
        }
    }

    void reset_pulse(int cycles = 16) {
        dut->host_reset = 1;
        tick_50m(cycles);
        dut->host_reset = 0;
        tick_50m(4);
    }

    void ioctl_stream(uint16_t idx, uint32_t byte_base, const std::vector<uint8_t> &data) {
        dut->ioctl_download = 1;
        dut->ioctl_index    = idx;
        for (size_t i = 0; i < data.size(); i += 2) {
            uint16_t w = data[i];
            if (i + 1 < data.size())
                w |= uint16_t(data[i + 1]) << 8;
            dut->ioctl_addr = byte_base + uint32_t(i);
            dut->ioctl_dout = w;
            dut->ioctl_wr   = 1;
            tick_50m(1);
            dut->ioctl_wr   = 0;
            tick_50m(1);
        }
        dut->ioctl_download = 0;
        tick_50m(2);
    }

    void exp3_write(uint32_t phys_addr, uint16_t val, bool w16 = false) {
        dut->exp3_addr    = phys_addr & 0x1FFFFFu;
        dut->exp3_wdata   = val;
        dut->exp3_width16 = w16 ? 1 : 0;
        dut->exp3_wr      = 1;
        dut->exp3_rd      = 0;
        tick_50m(1);
        dut->exp3_wr      = 0;
    }

    uint16_t exp3_read(uint32_t phys_addr, bool w16 = false) {
        dut->exp3_addr    = phys_addr & 0x1FFFFFu;
        dut->exp3_width16 = w16 ? 1 : 0;
        dut->exp3_rd      = 1;
        dut->exp3_wr      = 0;
        tick_50m(1);
        dut->exp3_rd      = 0;
        while (dut->exp3_busy) tick_50m(1);
        return dut->exp3_rdata;
    }

    void exp1_write(uint32_t phys_addr, uint16_t val, bool w16 = true) {
        dut->exp1_addr    = phys_addr & 0x7FFFFFu;
        dut->exp1_wdata   = val;
        dut->exp1_width16 = w16 ? 1 : 0;
        dut->exp1_wr      = 1;
        dut->exp1_rd      = 0;
        tick_50m(1);
        dut->exp1_wr      = 0;
    }

    uint16_t exp1_read(uint32_t phys_addr, bool w16 = true) {
        dut->exp1_addr    = phys_addr & 0x7FFFFFu;
        dut->exp1_width16 = w16 ? 1 : 0;
        dut->exp1_rd      = 1;
        dut->exp1_wr      = 0;
        tick_50m(1);
        dut->exp1_rd      = 0;
        int guard = 0;
        while (dut->exp1_busy) {
            tick_50m(1);
            if (++guard > 5000) {
                fprintf(stderr, "FAIL: exp1_read timeout @ 0x%08x\n", phys_addr);
                std::exit(1);
            }
        }
        return dut->exp1_rdata;
    }

    // Clock one byte over SIO0 (LSB first, falling SCK shifts out, rising SCK samples)
    uint8_t sio0_xfer_byte(uint8_t tx) {
        uint8_t rx = 0;
        for (int b = 0; b < 8; ++b) {
            dut->sio0_txd = (tx >> b) & 1u;
            dut->sio0_sck = 0;
            tick_50m(4);
            dut->sio0_sck = 1;
            tick_50m(2);
            if (dut->sio0_rxd)
                rx |= uint8_t(1u << b);
            tick_50m(2);
        }
        return rx;
    }

    void exca_write(uint8_t reg, uint8_t val) {
        exp3_write(0x1FB003E0u, reg, false);
        exp3_write(0x1FB003E1u, val, false);
    }

    uint8_t exca_read(uint8_t reg) {
        exp3_write(0x1FB003E0u, reg, false);
        return uint8_t(exp3_read(0x1FB003E1u, false) & 0xFFu);
    }

    void wait_ata_not_bsy(uint64_t *cycles_out = nullptr) {
        uint64_t start = cyc_50m;
        while (exp3_read(0x1FB00007u, false) & 0x80u) {
            if (cyc_50m - start > 500000u) {
                fprintf(stderr, "FAIL: ATA BSY timeout\n");
                std::exit(1);
            }
        }
        if (cycles_out) *cycles_out = cyc_50m - start;
    }
};

} // namespace

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    std::string assets_dir = (argc > 1) ? argv[1] : "../.test_assets";

    std::string coh_zip  = assets_dir + "/coh3002t.zip";
    std::string game_zip = assets_dir + "/gnet_raycris.zip";

    auto tt10 = read_zip_member(coh_zip, "tt10.ic652");
    auto tt16 = read_zip_member(coh_zip, "tt16.u17");
    auto bios = read_zip_member(coh_zip, "m534002c-60.ic353");
    auto meta = read_zip_member(game_zip, "raycris.meta");

    assert(tt10.size() == 8);
    assert(tt16.size() == 8);
    assert(bios.size() == 524288);
    assert(meta.size() == 1024);

    Vgnet_system *dut = new Vgnet_system;
    TestBench sim(dut);

    // -----------------------------------------------------------------------
    // 1. ioctl_download of real TT10, TT16, and raycris.meta
    // -----------------------------------------------------------------------
    sim.reset_pulse();
    sim.ioctl_stream(0, 0x080000u, tt10);
    sim.ioctl_stream(0, 0x080008u, tt16);
    sim.ioctl_stream(0, 0x080010u, meta);
    sim.reset_pulse(8);
    printf("[PASS] 1. ioctl_download of TT10 (8B), TT16 (8B), raycris.meta (1024B)\n");

    // -----------------------------------------------------------------------
    // 2. CAT702 TT10 & TT16 challenge-response verified against real COH-3002T BIOS
    // -----------------------------------------------------------------------
    {
        const uint8_t *challenge = &bios[0xBF00];
        const uint8_t *expected  = &bios[0xBA2C];
        sim.exp3_write(0x1FA10300u, 0x88u, false); // Select TT10 (bit2=0, bit3=1, bit7=1)
        sim.tick_50m(4);
        for (int i = 0; i < 50; ++i) {
            uint8_t got = sim.sio0_xfer_byte(challenge[i]);
            if (got != expected[i]) {
                fprintf(stderr, "FAIL: CAT702 TT10 byte %d got 0x%02x exp 0x%02x\n", i, got, expected[i]);
                return 1;
            }
        }
        sim.exp3_write(0x1FA10300u, 0x0Cu, false); // Deselect both CAT702
        sim.tick_50m(4);

        // Verify TT16 produces its distinct verified response
        const uint8_t exp_tt16[8] = {0xEF, 0x3D, 0xCA, 0x37, 0xD6, 0xB5, 0xAA, 0x74};
        sim.exp3_write(0x1FA10300u, 0x84u, false); // Select TT16 (bit3=0, bit2=1, bit7=1)
        sim.tick_50m(4);
        for (int i = 0; i < 8; ++i) {
            uint8_t got = sim.sio0_xfer_byte(challenge[i]);
            if (got != exp_tt16[i]) {
                fprintf(stderr, "FAIL: CAT702 TT16 byte %d got 0x%02x exp 0x%02x\n", i, got, exp_tt16[i]);
                return 1;
            }
        }
        sim.exp3_write(0x1FA10300u, 0x0Cu, false);
        sim.tick_50m(4);
        printf("[PASS] 2. CAT702 TT10 (50/50 bytes vs COH-3002T BIOS) & TT16 verified\n");
    }

    // -----------------------------------------------------------------------
    // 3. uPD78081G503 MCU serial S551 DIP switch readback (znsecsel=0x8C -> pre-byte DSR + {4'd1,~S551}, 0x00)
    // -----------------------------------------------------------------------
    {
        sim.cab.dsw_s551 = 0xAu; // S551-4 and S551-2 ON -> ~0xA = 0x5 -> Byte 0 = 0x15
        // Verify znsecsel=0x0C (bit 7 = 0) keeps MCU deselected/reset even with DTR=1
        sim.exp3_write(0x1FA10300u, 0x0Cu, false);
        dut->sio0_dtr = 1;
        for (int k = 0; k < 40; ++k) {
            sim.tick_50m(1);
            assert(dut->sio0_dsr == 0);
        }
        dut->sio0_dtr = 0;
        sim.tick_50m(4);

        // Select uPD78081 with znsecsel=0x8C (bit 7 = 1, TT10/TT16 deselected)
        sim.exp3_write(0x1FA10300u, 0x8Cu, false);
        dut->sio0_dtr = 1;
        uint64_t t0 = sim.cyc_50m;
        while (!dut->sio0_dsr) {
            sim.tick_50m(1);
            assert(sim.cyc_50m - t0 < 10000u);
        }
        uint64_t dsr_delay = sim.cyc_50m - t0;
        uint64_t t1 = sim.cyc_50m;
        while (dut->sio0_dsr) {
            sim.tick_50m(1);
            assert(sim.cyc_50m - t1 < 2000u);
        }
        uint64_t dsr_width = sim.cyc_50m - t1;
#ifndef GNET_FAST_SIM
        assert(dsr_delay >= 590u && dsr_delay <= 610u);
        assert(dsr_width >= 195u && dsr_width <= 205u);
#else
        assert(dsr_delay >= 20u && dsr_width >= 4u);
#endif
        uint8_t b0 = sim.sio0_xfer_byte(0x00u);
        assert(b0 == 0x15u);

        uint64_t t2 = sim.cyc_50m;
        while (!dut->sio0_dsr) { sim.tick_50m(1); assert(sim.cyc_50m - t2 < 10000u); }
        while (dut->sio0_dsr)  { sim.tick_50m(1); }
        uint8_t b1 = sim.sio0_xfer_byte(0x00u);
        assert(b1 == 0x00u);
        dut->sio0_dtr = 0;
        sim.exp3_write(0x1FA10300u, 0x0Cu, false);
        sim.tick_50m(4);

        // Also verify immediate SCK start on DSR rising edge while DSR pulse is still high
        sim.cab.dsw_s551 = 0x0u; // All S551 switches OFF -> ~0x0 = 0xF -> Byte 0 = 0x1F
        sim.exp3_write(0x1FA10300u, 0x8Cu, false);
        dut->sio0_dtr = 1;
        uint64_t t3 = sim.cyc_50m;
        while (!dut->sio0_dsr) { sim.tick_50m(1); assert(sim.cyc_50m - t3 < 10000u); }
        assert(dut->sio0_dsr == 1);
        uint8_t b0_fast = sim.sio0_xfer_byte(0x00u);
        assert(b0_fast == 0x1Fu);
        uint64_t t4 = sim.cyc_50m;
        while (!dut->sio0_dsr) { sim.tick_50m(1); assert(sim.cyc_50m - t4 < 10000u); }
        uint8_t b1_fast = sim.sio0_xfer_byte(0x00u);
        assert(b1_fast == 0x00u);
        dut->sio0_dtr = 0;
        sim.exp3_write(0x1FA10300u, 0x0Cu, false);
        sim.tick_50m(4);
        printf("[PASS] 3. uPD78081G503 S551 DIP readback @ znsecsel=0x8C (0x%02x/0x%02x, fast=0x%02x/0x%02x; DSR delay=%llu cyc, width=%llu cyc)\n",
               b0, b1, b0_fast, b1_fast, (unsigned long long)dsr_delay, (unsigned long long)dsr_width);
    }

    // -----------------------------------------------------------------------
    // 4. ZN-2 EXP3 I/O, Coin 60ms Jam Protection, SPU Sync, AT28C16 EEPROM
    // -----------------------------------------------------------------------
    {
        assert((sim.exp3_read(0x1FA10200u) & 0xFFu) == 0x69u);
        assert((sim.exp3_read(0x1FA10000u) & 0xFFu) == 0xFFu);
        assert((sim.exp3_read(0x1FA10100u) & 0xFFu) == 0xFFu);
        assert(sim.exp3_read(0x1FA40000u) == 0x0000u);

        sim.cab.p1_up = true; sim.cab.p1_shot = true; sim.cab.start1 = true; sim.cab.test_sw = true;
        sim.tick_50m(1);
        assert((sim.exp3_read(0x1FA00000u) & 0xFFu) == uint8_t(~0x11u));
        assert((sim.exp3_read(0x1FA00200u) & 0xFFu) == uint8_t(~0x01u));
        assert((sim.exp3_read(0x1FA00300u) & 0xFFu) == uint8_t(~0x01u));
        sim.cab.p1_up = false; sim.cab.p1_shot = false; sim.cab.start1 = false; sim.cab.test_sw = false;

        // SPU sync trigger & ready
        dut->spu_sync_ready = 1;
        assert(sim.exp3_read(0x1FA60000u, true) == 0x0008u);
        dut->exp3_addr = 0x1FA51C34u & 0x1FFFFFu;
        dut->exp3_rd   = 1;
        sim.tick_50m(1);
        dut->exp3_rd   = 0;
        assert(dut->spu_sync_trig == 1 && dut->spu_sync_addr == 0x034u);
        sim.tick_50m(1);
        assert(dut->spu_sync_trig == 0);

        // AT28C16 EEPROM write + ~IO7 DATA polling + ioctl_upload_req + ioctl_upload
        sim.exp3_write(0x1FAF0123u, 0xA5u, false);
        uint8_t poll = uint8_t(sim.exp3_read(0x1FAF0123u, false) & 0xFFu);
        assert(poll == 0x25u); // ~IO7 polling: bit 7 inverted!
        bool saw_upload_req = false;
        uint64_t ee_t0 = sim.cyc_50m;
        for (int k = 0; k < 12000; ++k) {
            sim.tick_50m(1);
            if (dut->ioctl_upload_req) {
                saw_upload_req = true;
                break;
            }
        }
        uint64_t ee_cyc = sim.cyc_50m - ee_t0;
        assert(saw_upload_req);
#ifndef GNET_FAST_SIM
        assert(ee_cyc >= 9990u && ee_cyc <= 10010u);
#else
        assert(ee_cyc >= 90u && ee_cyc <= 110u);
#endif
        assert((sim.exp3_read(0x1FAF0123u, false) & 0xFFu) == 0xA5u);

        // Verify ioctl_upload reads back 0xA5 in high byte of word 0x122
        dut->ioctl_upload = 1;
        dut->ioctl_index  = 1;
        dut->ioctl_addr   = 0x0122u;
        sim.tick_50m(2);
        assert(((dut->ioctl_din >> 8) & 0xFFu) == 0xA5u);
        dut->ioctl_upload = 0;
        sim.tick_50m(1);

        // Coin 1 jam protection: hold coin1 HIGH continuously; verify one-shot pulse clears
        sim.exp3_write(0x1FA20000u, 0x22u, false);
        sim.cab.coin1 = true;
        sim.tick_50m(3);
        assert((sim.exp3_read(0x1FA00300u) & 0x10u) == 0x00u); // Active-low coin1 pulse asserted
#ifdef GNET_FAST_SIM
        sim.tick_50m(320);
#else
        sim.tick_50m(3000050);
#endif
        assert((sim.exp3_read(0x1FA00300u) & 0x10u) == 0x10u); // Auto-released while still held!
        sim.cab.coin1 = false;
        sim.tick_50m(4);
        printf("[PASS] 4. ZN-2 EXP3 I/O, 60ms coin jam protection, SPU sync, AT28C16 (~IO7 + upload)\n");
    }

    // -----------------------------------------------------------------------
    // 5. RF5C296 ExCA + RO-055A Type-1 G-Card (CIS, Lock/Unlock, IDENTIFY, CHS==LBA, NAND timing)
    // -----------------------------------------------------------------------
    {
        assert(sim.exca_read(0x00u) == 0x83u);
        assert(sim.exca_read(0x3Au) == 0x32u);
        assert((sim.exca_read(0x01u) & 0x20u) == 0x20u); // READY = 1

        // Ensure Bank 0 (jp1=0, fc_ctrl[2]=0)
        sim.cab.jp1_flasher = false;
        sim.exp3_write(0x1FB40000u, 0x10u, false);

        // CIS Attribute Memory check (0x1F200000 even bytes)
        for (int i = 0; i < 64; ++i) {
            uint8_t got = uint8_t(sim.exp1_read(0x1F200000u + uint32_t(i * 2), false) & 0xFFu);
            if (got != meta[0x200 + i]) {
                fprintf(stderr, "FAIL: CIS[%d] got 0x%02x exp 0x%02x\n", i, got, meta[0x200 + i]);
                return 1;
            }
        }
        assert((sim.exp1_read(0x1F200204u, false) & 0xFFu) == 0x2Eu); // PRR
        assert(sim.exp1_read(0x1F200402u, false) == 0x0001u);         // Type-1 LOCKED

        // Locked ATA command rejection
        sim.exp3_write(0x1FB00007u, 0xECu, false); // IDENTIFY while locked
        assert((sim.exp3_read(0x1FB00007u, false) & 0xFFu) == 0x01u); // ERR=1, DRDY=0
        assert((sim.exp3_read(0x1FB00001u, false) & 0xFFu) == 0x04u); // ABRT

        // Wrong key must stay locked
        for (int i = 0; i < 9; ++i)
            sim.exp1_write(0x1F200500u + uint32_t(i * 2), 0x00u, false);
        assert(sim.exp1_read(0x1F200402u, false) == 0x0001u);

        // Unlock using real raycris.meta 5-byte key (2b 39 f3 48 2d) + 4x 0x00
        for (int i = 0; i < 9; ++i) {
            uint8_t kb = (i < 5) ? meta[0x300 + i] : 0x00u;
            sim.exp1_write(0x1F200500u + uint32_t(i * 2), kb, false);
        }
        assert(sim.exp1_read(0x1F200402u, false) == 0x0000u); // UNLOCKED!

        // IDENTIFY DEVICE (0xEC) via 8-bit PIO (matching flash.u30)
        sim.exp3_write(0x1FB00006u, 0xE0u, false);
        sim.exp3_write(0x1FB00007u, 0xECu, false);
        sim.wait_ata_not_bsy();
        assert((sim.exp3_read(0x1FB00007u, false) & 0x58u) == 0x58u); // DRDY|DSC|DRQ
        for (int i = 0; i < 512; ++i) {
            uint8_t got = uint8_t(sim.exp3_read(0x1FB00000u, false) & 0xFFu);
            if (got != meta[i]) {
                fprintf(stderr, "FAIL: IDENTIFY byte %d got 0x%02x exp 0x%02x\n", i, got, meta[i]);
                return 1;
            }
        }
        assert((sim.exp3_read(0x1FB00007u, false) & 0x08u) == 0x00u); // DRQ cleared

        // Populate DDR3 G-Card sectors LBA 0, LBA 1, and LBA 1332 (CHS 10/3/5 with 625/8/16)
        auto fill_card_sec = [&](uint32_t lba, uint16_t seed) {
            for (int w = 0; w < 256; ++w)
                sim.ddr_write16_byteaddr(DDR3_CARD_BASE + lba * 512u + uint32_t(w * 2), uint16_t(seed ^ (w * 0x101u)));
        };
        fill_card_sec(0, 0x1234u);
        fill_card_sec(1, 0x5678u);
        fill_card_sec(1332, 0xBEEFu);

        // Read LBA 1332 via CHS (cyl=10, head=3, sec=5 -> ((10*8)+3)*16 + (5-1) = 1332)
        sim.exp3_write(0x1FB00002u, 1, false);    // sector count = 1
        sim.exp3_write(0x1FB00003u, 5, false);    // sector = 5
        sim.exp3_write(0x1FB00004u, 10, false);   // cyl_lo = 10
        sim.exp3_write(0x1FB00005u, 0, false);    // cyl_hi = 0
        sim.exp3_write(0x1FB00006u, 0xA3u, false);// CHS mode, head = 3
        sim.exp3_write(0x1FB00007u, 0x20u, false);// READ SECTORS
        uint64_t chs_bsy_cyc = 0;
        sim.wait_ata_not_bsy(&chs_bsy_cyc);
#ifndef GNET_FAST_SIM
        assert(chs_bsy_cyc >= 1100u); // Authentic 22 us TC58V32FT first-sector read latency
#else
        assert(chs_bsy_cyc >= 32u);
#endif
        for (int w = 0; w < 256; ++w) {
            uint16_t got = sim.exp3_read(0x1FB00000u, true); // 16-bit PIO
            uint16_t exp = uint16_t(0xBEEFu ^ (w * 0x101u));
            if (got != exp) {
                fprintf(stderr, "FAIL: CHS LBA 1332 word %d got 0x%04x exp 0x%04x\n", w, got, exp);
                return 1;
            }
        }

        // Read 2 sectors via LBA (LBA 0 and LBA 1) checking sequential 18 us latency
        sim.exp3_write(0x1FB00002u, 2, false);
        sim.exp3_write(0x1FB00003u, 0, false);
        sim.exp3_write(0x1FB00004u, 0, false);
        sim.exp3_write(0x1FB00005u, 0, false);
        sim.exp3_write(0x1FB00006u, 0xE0u, false); // LBA mode
        sim.exp3_write(0x1FB00007u, 0x20u, false);
        uint64_t lba0_cyc = 0, lba1_cyc = 0;
        sim.wait_ata_not_bsy(&lba0_cyc);
        for (int w = 0; w < 256; ++w)
            assert(sim.exp3_read(0x1FB00000u, true) == uint16_t(0x1234u ^ (w * 0x101u)));
        sim.wait_ata_not_bsy(&lba1_cyc);
#ifndef GNET_FAST_SIM
        assert(lba0_cyc >= 1100u && lba1_cyc >= 900u);
#endif
        for (int w = 0; w < 256; ++w)
            assert(sim.exp3_read(0x1FB00000u, true) == uint16_t(0x5678u ^ (w * 0x101u)));

        // Write 1 sector to LBA 42 via WRITE SECTORS (0x30) and check 250 us latency
        sim.exp3_write(0x1FB00002u, 1, false);
        sim.exp3_write(0x1FB00003u, 42, false);
        sim.exp3_write(0x1FB00004u, 0, false);
        sim.exp3_write(0x1FB00005u, 0, false);
        sim.exp3_write(0x1FB00006u, 0xE0u, false);
        sim.exp3_write(0x1FB00007u, 0x30u, false);
        sim.wait_ata_not_bsy();
        for (int w = 0; w < 256; ++w)
            sim.exp3_write(0x1FB00000u, uint16_t(0xC000u + w), true);
        uint64_t wr_cyc = 0;
        sim.wait_ata_not_bsy(&wr_cyc);
#ifndef GNET_FAST_SIM
        assert(wr_cyc >= 12500u); // Authentic 250 us TC58V32FT page program latency
#endif
        for (int w = 0; w < 256; ++w)
            assert(sim.ddr_read16_byteaddr(DDR3_CARD_BASE + 42u * 512u + uint32_t(w * 2)) == uint16_t(0xC000u + w));

        // Verify /CARD_RESET via RF5C296 reg 0x03[6]=0 relocks the card
        sim.exca_write(0x03u, 0x00u);
        assert((sim.exca_read(0x01u) & 0x20u) == 0x00u); // READY low during reset
        sim.exca_write(0x03u, 0x60u);
        assert((sim.exca_read(0x01u) & 0x20u) == 0x20u); // READY restored
        assert(sim.exp1_read(0x1F200402u, false) == 0x0001u); // Relocked!

        printf("[PASS] 5. RF5C296 + RO-055A CIS, Type-1 unlock, IDENTIFY, CHS==LBA, NAND timing (%llu/%llu/%llu cyc)\n",
               (unsigned long long)lba0_cyc, (unsigned long long)lba1_cyc, (unsigned long long)wr_cyc);
    }

    // -----------------------------------------------------------------------
    // 6. 5x FC NOR Flash WSMs (TE28F160S5 + E28F400B5B80) + Bank Decode + U26 EPROM
    // -----------------------------------------------------------------------
    {
        // Bank 0: U30 ID (0x00B0 / 0x00D0) and U27 ID (0x0089 / 0x4471)
        sim.cab.jp1_flasher = false;
        sim.exp3_write(0x1FB40000u, 0x10u, false);
        sim.exp1_write(0x1F000000u, 0x0090u, true);
        assert(sim.exp1_read(0x1F000000u, true) == 0x00B0u);
        assert(sim.exp1_read(0x1F000002u, true) == 0x00D0u);
        sim.exp1_write(0x1F000000u, 0x00FFu, true);

        sim.exp1_write(0x1F300000u, 0x0090u, true);
        assert(sim.exp1_read(0x1F300000u, true) == 0x0089u);
        assert(sim.exp1_read(0x1F300002u, true) == 0x4471u);

        // Falling edge on fc_ctrl[4] (Zoom reset release) resets U27 to Read Array
        sim.ddr_write16_byteaddr(DDR3_U27_BASE + 0x0004u, 0xCAFEu);
        sim.exp3_write(0x1FB40000u, 0x00u, false); // fc_ctrl[4] 1 -> 0
        assert(sim.exp1_read(0x1F300004u, true) == 0xCAFEu);

        // Bank 1 (fc_ctrl[2]=1): U56/U55/U29 IDs
        sim.exp3_write(0x1FB40000u, 0x14u, false);
        sim.exp1_write(0x1F000000u, 0x0090u, true);
        sim.exp1_write(0x1F200000u, 0x0090u, true);
        sim.exp1_write(0x1F400000u, 0x0090u, true);
        assert(sim.exp1_read(0x1F000000u, true) == 0x00B0u && sim.exp1_read(0x1F000002u, true) == 0x00D0u);
        assert(sim.exp1_read(0x1F200000u, true) == 0x00B0u && sim.exp1_read(0x1F200002u, true) == 0x00D0u);
        assert(sim.exp1_read(0x1F400000u, true) == 0x00B0u && sim.exp1_read(0x1F400002u, true) == 0x00D0u);
        sim.exp1_write(0x1F000000u, 0x00FFu, true);
        sim.exp1_write(0x1F200000u, 0x00FFu, true);
        sim.exp1_write(0x1F400000u, 0x00FFu, true);

        // Bank 2 (JP1=1, fc_ctrl[2]=0): U26 read-only M27C800 EPROM
        sim.exp3_write(0x1FB40000u, 0x10u, false);
        sim.cab.jp1_flasher = true;
        sim.tick_50m(1);
        sim.ddr_write16_byteaddr(DDR3_U26_BASE + 0x0010u, 0x7788u);
        assert(sim.exp1_read(0x1F000010u, true) == 0x7788u);
        sim.exp1_write(0x1F000010u, 0x0090u, true); // Must ignore writes on EPROM
        assert(sim.exp1_read(0x1F000010u, true) == 0x7788u);
        sim.cab.jp1_flasher = false;
        sim.tick_50m(1);

        // U30 Word & Byte-lane NOR Program (0x40) with authentic 9.24 us latency
        sim.ddr_write16_byteaddr(DDR3_U30_BASE + 0x0100u, 0xFFFFu);
        sim.exp1_write(0x1F000100u, 0x0040u, true);
        sim.exp1_write(0x1F000100u, 0xABCDu, true);
        uint64_t p_t0 = sim.cyc_50m;
        while ((sim.exp1_read(0x1F000100u, true) & 0x0080u) == 0) {
            assert(sim.cyc_50m - p_t0 < 5000u);
        }
        uint64_t p_s5_cyc = sim.cyc_50m - p_t0;
#ifndef GNET_FAST_SIM
        assert(p_s5_cyc >= 462u);
#endif
        sim.exp1_write(0x1F000100u, 0x00FFu, true);
        assert(sim.exp1_read(0x1F000100u, true) == 0xABCDu);
        // Byte-lane program low byte only (NOR AND semantics: 0xABCD & 0xFF0F = 0xAB0D)
        sim.exp1_write(0x1F000100u, 0x0040u, false);
        sim.exp1_write(0x1F000100u, 0x000Fu, false);
        while ((sim.exp1_read(0x1F000100u, false) & 0x80u) == 0) {}
        sim.exp1_write(0x1F000100u, 0x00FFu, true);
        assert(sim.exp1_read(0x1F000100u, true) == 0xAB0Du);
        // Odd-byte 8-bit read check
        assert(sim.exp1_read(0x1F000101u, false) == 0x00ABu);

        // U27 Word Program (8.5 us latency)
        sim.ddr_write16_byteaddr(DDR3_U27_BASE + 0x0020u, 0xFFFFu);
        sim.exp1_write(0x1F300020u, 0x0040u, true);
        sim.exp1_write(0x1F300020u, 0x1357u, true);
        uint64_t p2_t0 = sim.cyc_50m;
        while ((sim.exp1_read(0x1F300020u, true) & 0x0080u) == 0) {}
        uint64_t p_u27_cyc = sim.cyc_50m - p2_t0;
#ifndef GNET_FAST_SIM
        assert(p_u27_cyc >= 425u);
#endif
        sim.exp1_write(0x1F300020u, 0x00FFu, true);
        assert(sim.exp1_read(0x1F300020u, true) == 0x1357u);

        printf("[PASS] 6. FC NOR Flashes (U30/U27/U56/U55/U29 ID, Bank 0/1/2, U26 RO, Program %llu/%llu cyc)\n",
               (unsigned long long)p_s5_cyc, (unsigned long long)p_u27_cyc);
    }

    // -----------------------------------------------------------------------
    // 7. FC PCB Registers (0x1FB70000, MB87078 Volume, IRQ0, M66220FP Mailbox)
    // -----------------------------------------------------------------------
    {
        assert(sim.exp3_read(0x1FB70000u, true) == 0x0002u);
        sim.exp3_write(0x1FB80002u, 0x0404u, true);
        sim.exp3_write(0x1FB80000u, 0x2A2Au, true);
        sim.exp3_write(0x1FB80002u, 0x0505u, true);
        sim.exp3_write(0x1FB80000u, 0x1515u, true);
        sim.tick_50m(1);
        uint32_t zh = dut->zoom_hin;
        assert(((zh >> 6) & 0x3Fu) == 0x2Au); // vol_left
        assert((zh & 0x3Fu) == 0x15u);        // vol_right

        sim.zoom_busy = true;
        assert(sim.exp3_read(0x1FBC0000u, true) == 0x0001u);
        sim.zoom_busy = false;
        assert(sim.exp3_read(0x1FBC0000u, true) == 0x0000u);

        int prev_irq = sim.zoom_irq0_cnt;
        sim.exp3_write(0x1FBA0000u, 0x0001u, true);
        assert(sim.zoom_irq0_cnt == prev_irq + 1);

        sim.exp3_write(0x1FBE0024u, 0x009Au, false);
        assert(sim.zoom_mbox[0x12] == 0x9Au);
        assert(sim.exp3_read(0x1FBE0024u, false) == 0x009Au);
        printf("[PASS] 7. FC PCB regs (FC_CFG_ID, MB87078 volume, IRQ0, M66220FP mailbox)\n");
    }

    // -----------------------------------------------------------------------
    // 8. 6-Master DDR3 Arbitration under concurrent VRAM 4-beat bursts + DDRAM_BUSY
    // -----------------------------------------------------------------------
    {
        for (uint32_t w = 0; w < 256; ++w)
            sim.ddr_write64((DDR3_VRAM_BASE >> 3) + w, 0xA000000000000000ull | w);
        for (uint32_t w = 0; w < 8; ++w) {
            sim.ddr_write64((DDR3_WAVE0_BASE >> 3) + w, 0xB100000000000000ull | w);
            sim.ddr_write64((DDR3_U27_BASE >> 3)   + w, 0xC200000000000000ull | w);
            sim.ddr_write64((DDR3_SPU_BASE >> 3)   + w, 0xD300000000000000ull | w);
        }

        // Helper to pack ddram_req_t: {req[1], we[1], addr[29], burstcnt[8], wdata[64], be[8]} = 111 bits
        auto set_ddram_req = [](VlWide<4> &out, bool req, bool we, uint32_t addr, uint8_t burst, uint64_t wdata, uint8_t be) {
            // bits [7:0] = be, [71:8] = wdata, [79:72] = burst, [108:80] = addr, [109] = we, [110] = req
            out[0] = uint32_t(be) | uint32_t((wdata & 0xFFFFFFull) << 8);
            out[1] = uint32_t((wdata >> 24) & 0xFFFFFFFFull);
            out[2] = uint32_t((wdata >> 56) & 0xFFull) | (uint32_t(burst) << 8) | ((addr & 0xFFFFu) << 16);
            out[3] = ((addr >> 16) & 0x1FFFu) | (we ? (1u << 13) : 0u) | (req ? (1u << 14) : 0u);
        };
        auto get_rsp_ack    = [](const VlWide<3> &in) -> bool     { return (in[2] >> 1) & 1u; };
        auto get_rsp_rvalid = [](const VlWide<3> &in) -> bool     { return in[2] & 1u; };
        auto get_rsp_rdata  = [](const VlWide<3> &in) -> uint64_t { return uint64_t(in[0]) | (uint64_t(in[1]) << 32); };

        sim.vram_active = true;
        sim.inject_busy = true;
        sim.vram_rd_ok  = 0;

        // Simultaneously request ZSG-2 Wave (4-beat), MN10200 U27 (2-beat), SPU (1-beat), and Flash read!
        set_ddram_req(dut->zoom_wave_req, true, false, DDR3_WAVE0_BASE >> 3, 4, 0, 0xFF);
        set_ddram_req(dut->zoom_u27_req,  true, false, DDR3_U27_BASE >> 3,   2, 0, 0xFF);
        dut->spu_ddr_req  = 1;
        dut->spu_ddr_rd   = 1;
        dut->spu_ddr_we   = 0;
        dut->spu_ddr_addr = 0x00010u; // word 2

        int wave_beats = 0, u27_beats = 0, spu_beats = 0;
        int wave_order = 0, u27_order = 0, spu_order = 0, order_seq = 0;

        for (int cyc = 0; cyc < 400; ++cyc) {
            sim.step_100m((cyc & 1) == 1);
            if (get_rsp_ack(dut->zoom_wave_rsp)) {
                if (!wave_order) wave_order = ++order_seq;
                set_ddram_req(dut->zoom_wave_req, false, false, 0, 1, 0, 0xFF);
            }
            if (get_rsp_rvalid(dut->zoom_wave_rsp)) {
                assert(get_rsp_rdata(dut->zoom_wave_rsp) == (0xB100000000000000ull | uint64_t(wave_beats)));
                ++wave_beats;
            }
            if (get_rsp_ack(dut->zoom_u27_rsp)) {
                if (!u27_order) u27_order = ++order_seq;
                set_ddram_req(dut->zoom_u27_req, false, false, 0, 1, 0, 0xFF);
            }
            if (get_rsp_rvalid(dut->zoom_u27_rsp)) {
                assert(get_rsp_rdata(dut->zoom_u27_rsp) == (0xC200000000000000ull | uint64_t(u27_beats)));
                ++u27_beats;
            }
            if (dut->spu_ddr_ack) {
                if (!spu_order) spu_order = ++order_seq;
                dut->spu_ddr_req = 0;
                dut->spu_ddr_rd  = 0;
            }
            if (dut->spu_ddr_dout_ready) {
                assert(dut->spu_ddr_dout == (0xD300000000000000ull | 2ull));
                ++spu_beats;
            }
            if (wave_beats == 4 && u27_beats == 2 && spu_beats == 1 && sim.vram_rd_ok >= 16)
                break;
        }
        assert(wave_beats == 4 && u27_beats == 2 && spu_beats == 1);
        assert(wave_order == 1 && u27_order == 2 && spu_order == 3); // Strict priority verified!
        assert(sim.vram_rd_ok >= 16);

        // Verify Flash read works cleanly while VRAM is still streaming!
        sim.ddr_write16_byteaddr(DDR3_U30_BASE + 0x0200u, 0x5A3Cu);
        assert(sim.exp1_read(0x1F000200u, true) == 0x5A3Cu);

        sim.vram_active = false;
        sim.inject_busy = false;
        sim.tick_50m(8);
        printf("[PASS] 8. 6-master DDR3 arbiter under concurrent VRAM bursts (VRAM beats=%d, prio order=%d,%d,%d)\n",
               sim.vram_rd_ok, wave_order, u27_order, spu_order);
    }

#ifdef GNET_FAST_SIM
    // -----------------------------------------------------------------------
    // 9. Block Erase (0x20 -> 0xD0) + Suspend/Resume (0xB0/0xD0) on U30 & U27
    // -----------------------------------------------------------------------
    {
        sim.ddr_write16_byteaddr(DDR3_U30_BASE + 0x00000u, 0x1111u);
        sim.ddr_write16_byteaddr(DDR3_U30_BASE + 0x0FFFEu, 0x2222u);
        sim.ddr_write16_byteaddr(DDR3_U30_BASE + 0x10000u, 0x3333u); // Next 64 KB block untouched

        sim.exp1_write(0x1F000000u, 0x0020u, true);
        sim.exp1_write(0x1F000000u, 0x00D0u, true);
        sim.tick_50m(10);
        // Suspend erase -> verify SR[7:6] == 2'b11, then resume (0xD0)
        sim.exp1_write(0x1F000000u, 0x00B0u, true);
        sim.exp1_write(0x1F000000u, 0x0070u, true);
        assert((sim.exp1_read(0x1F000000u, true) & 0x00C0u) == 0x00C0u);
        sim.exp1_write(0x1F000000u, 0x00D0u, true);

        int guard = 0;
        while ((sim.exp1_read(0x1F000000u, true) & 0x0080u) == 0) {
            sim.exp3_write(0x1FB40000u, 0x30u, false);
            sim.exp3_write(0x1FB40000u, 0x10u, false); // Kick MB3773 during erase
            sim.tick_50m(100);
            assert(++guard < 2000);
        }
        sim.exp1_write(0x1F000000u, 0x00FFu, true);
        assert(sim.ddr_read16_byteaddr(DDR3_U30_BASE + 0x00000u) == 0xFFFFu);
        assert(sim.ddr_read16_byteaddr(DDR3_U30_BASE + 0x0FFFEu) == 0xFFFFu);
        assert(sim.ddr_read16_byteaddr(DDR3_U30_BASE + 0x10000u) == 0x3333u);

        // U27 bottom-boot 8 KB param block (0x04000..0x05FFF)
        sim.ddr_write16_byteaddr(DDR3_U27_BASE + 0x03FFEu, 0x4444u); // 16 KB boot untouched
        sim.ddr_write16_byteaddr(DDR3_U27_BASE + 0x04000u, 0x5555u);
        sim.ddr_write16_byteaddr(DDR3_U27_BASE + 0x05FFEu, 0x6666u);
        sim.ddr_write16_byteaddr(DDR3_U27_BASE + 0x06000u, 0x7777u); // param 1 untouched
        sim.exp1_write(0x1F304000u, 0x0020u, true);
        sim.exp1_write(0x1F304000u, 0x00D0u, true);
        guard = 0;
        while ((sim.exp1_read(0x1F304000u, true) & 0x0080u) == 0) {
            sim.exp3_write(0x1FB40000u, 0x30u, false);
            sim.exp3_write(0x1FB40000u, 0x10u, false);
            sim.tick_50m(50);
            assert(++guard < 2000);
        }
        sim.exp1_write(0x1F304000u, 0x00FFu, true);
        assert(sim.ddr_read16_byteaddr(DDR3_U27_BASE + 0x03FFEu) == 0x4444u);
        assert(sim.ddr_read16_byteaddr(DDR3_U27_BASE + 0x04000u) == 0xFFFFu);
        assert(sim.ddr_read16_byteaddr(DDR3_U27_BASE + 0x05FFEu) == 0xFFFFu);
        assert(sim.ddr_read16_byteaddr(DDR3_U27_BASE + 0x06000u) == 0x7777u);
        printf("[PASS] 9. Block Erase + Suspend/Resume (U30 64KB + U27 8KB bottom-boot geometry)\n");
    }

    // -----------------------------------------------------------------------
    // 10. MB3773 Watchdog Kick & 64-Cycle Reset Pulse
    // -----------------------------------------------------------------------
    {
        // Kick fc_ctrl[5] falling edge repeatedly -> must NOT reset
        for (int k = 0; k < 4; ++k) {
            sim.exp3_write(0x1FB40000u, 0x30u, false); // bit 5 = 1
            sim.tick_50m(5000);
            sim.exp3_write(0x1FB40000u, 0x10u, false); // bit 5 = 0 (kick!)
            sim.tick_50m(5000);
            assert(dut->wdog_reset == 0);
        }
        // Stop kicking -> must fire 64-cycle wdog_reset and restore fc_ctrl=0x10
        sim.exp3_write(0x1FB40000u, 0x04u, false);
        int wait_c = 0;
        while (!dut->wdog_reset) {
            sim.tick_50m(1);
            assert(++wait_c < 25000);
        }
        int pulse_c = 0;
        while (dut->wdog_reset) {
            sim.tick_50m(1);
            ++pulse_c;
        }
        assert(pulse_c == 64);
        assert((sim.exp3_read(0x1FB40000u, false) & 0xFFu) == 0x10u);
        printf("[PASS] 10. MB3773 watchdog kick suppression & 64-cycle reset pulse\n");
    }

    // -----------------------------------------------------------------------
    // 11. Cold Reinstall + S0/S1 Mount & Dirty Sector Writeback
    // -----------------------------------------------------------------------
    {
        for (uint32_t w = 0; w < 64; ++w) {
            sim.ddr_write64((DDR3_U30_SEED_BASE >> 3) + w, 0xFEED000000000000ull | w);
            sim.ddr_write64((DDR3_U30_BASE >> 3)      + w, 0x0000000000000000ull);
            sim.ddr_write64((DDR3_U27_BASE >> 3)      + w, 0x123456789ABCDEF0ull);
        }

        dut->cold_reinstall_req = 1;
        sim.tick_50m(2);
        dut->cold_reinstall_req = 0;
        assert(dut->media_busy == 1);
        int guard = 0;
        bool saw_wdog = false;
        while (dut->media_busy || !saw_wdog) {
            sim.tick_50m(1);
            if (dut->wdog_reset) saw_wdog = true;
            assert(++guard < 20000);
        }
        while (dut->wdog_reset) sim.tick_50m(1);
        for (uint32_t w = 0; w < 64; ++w) {
            assert(sim.ddr_read64((DDR3_U30_BASE >> 3) + w) == (0xFEED000000000000ull | w));
            assert(sim.ddr_read64((DDR3_U27_BASE >> 3) + w) == 0xFFFFFFFFFFFFFFFFull);
        }

        // Mount S0 writable (40.96 MB) -> verify mount load into DDR3
        sim.sd_img[0][0].assign(256, 0x3456u);
        dut->img_size     = 40960000ull;
        dut->img_readonly = 0;
        dut->img_mounted  = 1;
        sim.tick_50m(2);
        dut->img_mounted  = 0;
        assert(dut->media_busy == 1);
        guard = 0;
        while (dut->media_busy) { sim.tick_50m(1); assert(++guard < 50000); }
        assert(sim.ddr_read16_byteaddr(DDR3_CARD_BASE) == 0x3456u);

        // Unlock G-Card, write LBA 5, verify background sd_wr flushes LBA 5 to S0!
        for (int i = 0; i < 9; ++i)
            sim.exp1_write(0x1F200500u + uint32_t(i * 2), (i < 5) ? meta[0x300 + i] : 0x00u, false);
        sim.exp3_write(0x1FB00002u, 1, false);
        sim.exp3_write(0x1FB00003u, 5, false);
        sim.exp3_write(0x1FB00004u, 0, false);
        sim.exp3_write(0x1FB00005u, 0, false);
        sim.exp3_write(0x1FB00006u, 0xE0u, false);
        sim.exp3_write(0x1FB00007u, 0x30u, false);
        sim.wait_ata_not_bsy();
        for (int w = 0; w < 256; ++w)
            sim.exp3_write(0x1FB00000u, uint16_t(0x7000u + w), true);
        sim.wait_ata_not_bsy();
        guard = 0;
        while (sim.sd_wr_count[0] == 0) { sim.tick_50m(1); assert(++guard < 50000); }
        assert(sim.sd_img[0][5][0] == 0x7000u && sim.sd_img[0][5][255] == 0x70FFu);

        // Mount S1 writable (10 MB) -> Program U30 sector 1 -> verify background sd_wr flushes to S1!
        dut->img_size     = 10485760ull;
        dut->img_readonly = 0;
        dut->img_mounted  = 2;
        sim.tick_50m(2);
        dut->img_mounted  = 0;
        guard = 0;
        while (dut->media_busy) { sim.tick_50m(1); assert(++guard < 50000); }
        sim.ddr_write16_byteaddr(DDR3_U30_BASE + 512u, 0xFFFFu);
        sim.exp1_write(0x1F000200u, 0x0040u, true);
        sim.exp1_write(0x1F000200u, 0x9876u, true);
        while ((sim.exp1_read(0x1F000200u, true) & 0x0080u) == 0) {}
        guard = 0;
        while (sim.sd_wr_count[1] == 0) { sim.tick_50m(1); assert(++guard < 50000); }
        assert(sim.sd_img[1][1][0] == 0x9876u);

        printf("[PASS] 11. Cold Reinstall + S0/S1 mount load & dirty-sector SD writeback\n");
    }
#endif

    delete dut;
    printf("ALL G-NET FC SUBSYSTEM TESTS PASSED!\n");
    return 0;
}
