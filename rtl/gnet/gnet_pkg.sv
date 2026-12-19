// SPDX-License-Identifier: GPL-2.0-or-later
// Sony ZN-2 (COH-3002T) + Taito G-NET FC PCB (K91X0721A/B) shared bus & DDR3 constants.

package gnet_pkg;
/* verilator lint_off UNUSEDPARAM */

    // HPS DDR3 byte addresses (0x2000_0000..0x207F_FFFF reserved for sys_top ascal)
    localparam logic [31:0] DDR3_VRAM_BYTE_BASE     = 32'h3000_0000; // 2 MB CXD8654Q SGRAM
    localparam logic [31:0] DDR3_SPU_BYTE_BASE      = 32'h3030_0000; // 512 KB CXD2925Q DRAM
    localparam logic [31:0] DDR3_FLASH_BYTE_BASE    = 32'h3100_0000; // 10 MB FC NOR Flashes (2 MB stride)
    localparam logic [31:0] DDR3_U30_BYTE_BASE      = 32'h3100_0000; // 2 MB TE28F160S5 Sub-BIOS + Game
    localparam logic [31:0] DDR3_U27_BYTE_BASE      = 32'h3120_0000; // 512 KB E28F400B5 MN10200 Program
    localparam logic [31:0] DDR3_WAVE0_BYTE_BASE    = 32'h3140_0000; // 2 MB TE28F160S5 U56 Wave 0
    localparam logic [31:0] DDR3_WAVE1_BYTE_BASE    = 32'h3160_0000; // 2 MB TE28F160S5 U55 Wave 1
    localparam logic [31:0] DDR3_WAVE2_BYTE_BASE    = 32'h3180_0000; // 2 MB TE28F160S5 U29 Wave 2
    localparam logic [31:0] DDR3_U26_BYTE_BASE      = 32'h31A0_0000; // 1 MB M27C800 JP1 Flasher EPROM
    localparam logic [31:0] DDR3_U30_SEED_BYTE_BASE = 32'h31B0_0000; // 2 MB Factory flash.u30 backup
    localparam logic [31:0] DDR3_CARD_BYTE_BASE     = 32'h3400_0000; // 40.96 MB RO-055A G-Card (80,000 sectors)

    // HPS DDR3 64-bit word addresses (byte_addr[31:3])
    localparam logic [28:0] DDR3_VRAM_WORD_BASE     = DDR3_VRAM_BYTE_BASE[31:3];
    localparam logic [28:0] DDR3_SPU_WORD_BASE      = DDR3_SPU_BYTE_BASE[31:3];
    localparam logic [28:0] DDR3_FLASH_WORD_BASE    = DDR3_FLASH_BYTE_BASE[31:3];
    localparam logic [28:0] DDR3_U30_WORD_BASE      = DDR3_U30_BYTE_BASE[31:3];
    localparam logic [28:0] DDR3_U27_WORD_BASE      = DDR3_U27_BYTE_BASE[31:3];
    localparam logic [28:0] DDR3_WAVE_WORD_BASE     = DDR3_WAVE0_BYTE_BASE[31:3];
    localparam logic [28:0] DDR3_U26_WORD_BASE      = DDR3_U26_BYTE_BASE[31:3];
    localparam logic [28:0] DDR3_U30_SEED_WORD_BASE = DDR3_U30_SEED_BYTE_BASE[31:3];
    localparam logic [28:0] DDR3_CARD_WORD_BASE     = DDR3_CARD_BYTE_BASE[31:3];

    // ioctl_download index 0 stream offsets
    localparam logic [24:0] IOCTL_BIOS_START        = 25'h000_0000; // 512 KB m534002c-60.ic353
    localparam logic [24:0] IOCTL_BIOS_END          = 25'h007_FFFF;
    localparam logic [24:0] IOCTL_TT10_START        = 25'h008_0000; // 8 B CAT702 #1 (ZN-2 IC652)
    localparam logic [24:0] IOCTL_TT16_START        = 25'h008_0008; // 8 B CAT702 #2 (FC PCB U17)
    localparam logic [24:0] IOCTL_META_START        = 25'h008_0010; // 1024 B G-Card metadata
    localparam logic [24:0] IOCTL_META_END          = 25'h008_040F;

    // ZN-2 Board Configuration Register (0x1FA10200): 4 MB Main RAM, 512 KB SPU, 2 MB VRAM, rev 1
    localparam logic [7:0]  ZN2_BOARD_CFG_VAL       = 8'h69;

    // FC PCB Config ID (0x1FB70000): bit 1 polled high by Sub-BIOS
    localparam logic [15:0] FC_CFG_ID_VAL           = 16'h0002;

    // Single-beat / burst 64-bit DDR3 client request & response (synchronous to clk_100m)
    typedef struct packed {
        logic        req;
        logic        we;
        logic [28:0] addr;     // 64-bit DDRAM_ADDR
        logic [7:0]  burstcnt;
        logic [63:0] wdata;
        logic [7:0]  be;
    } ddram_req_t;

    typedef struct packed {
        logic        ack;
        logic        rvalid;
        logic [63:0] rdata;
    } ddram_rsp_t;

    // Active-high cabinet switches passed into gnet_system (inverted internally to active-low JAMMA)
    typedef struct packed {
        logic       p1_up, p1_down, p1_left, p1_right;
        logic       p1_shot, p1_laser, p1_divider;
        logic       p2_up, p2_down, p2_left, p2_right;
        logic       p2_shot, p2_laser, p2_divider;
        logic       start1, start2;
        logic       coin1, coin2;
        logic       test_sw, service1, tilt;
        logic [3:0] dsw_s551; // active-high switch ON bits (1 = ON -> 0 on S551 line)
        logic       jp1_flasher;
    } cabinet_inputs_t;

/* verilator lint_on UNUSEDPARAM */
endpackage
