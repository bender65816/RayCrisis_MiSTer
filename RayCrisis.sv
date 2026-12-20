// SPDX-License-Identifier: GPL-2.0-or-later
// Top-level MiSTer wrapper for Taito RayCrisis (1998, Sony ZN-2 / Taito G-NET).

module emu
(
    `include "sys/emu_ports.vh"
);

import gnet_pkg::*;
import zoom_pkg::*;

assign ADC_BUS  = 'Z;
assign USER_OUT = '1;
assign {UART_RTS, UART_TXD, UART_DTR} = 0;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;

assign VGA_SCALER     = 0;
assign VGA_DISABLE    = 0;
assign HDMI_FREEZE    = 0;
assign HDMI_BLACKOUT  = 0;
assign HDMI_BOB_DEINT = 0;

assign AUDIO_S   = 1'b1;
assign AUDIO_MIX = 2'd0;

assign LED_POWER = 2'b00;
assign BUTTONS   = 2'b00;

`include "build_id.v"
localparam CONF_STR = {
    "A.RAYCRISIS;;",
    "-;",
    "O[2:1],Aspect Ratio,Original 4:3,Full Screen,[ARC1],[ARC2];",
    "O[4:3],Scanlines,Off,25%,50%,75%;",
    "O[13],Fixed HBlank,On,Off;",
    "-;",
    "O[5],Audio Output,Stereo (CN504),Mono (JAMMA S301);",
    "O[7:6],SPU/Zoom Balance,Cabinet Default,+3 dB SPU,-3 dB SPU,Zoom Only;",
    "-;",
    "O[8],Test Menu (S551-4),Off,On;",
    "O[9],BIOS Diag (S551-2),Off,On;",
    "O[10],Pause,Off,On;",
    "-;",
    "P1,Storage & Factory Flash;",
    "P1-;",
    "P1S0,IMG,G-Card Write Overlay;",
    "P1S1,FLASHBIN,FC NOR Flash Image;",
    "P1O[11],JP1 Flasher Mode,Open (Normal),Closed (U26);",
    "P1T[12],Cold Reinstall FC Flash;",
    "-;",
    "T[0],Reset;",
    "J1,Shot,Lock-On Laser,Round Divider,Start,Coin,Test,Service;",
    "jn,A,B,X,Start,Select,R,L;",
    "V,v",`BUILD_DATE
};

// ---------------------------------------------------------------------------
// Clocks: 3 Hardware Crystal Domains
// ---------------------------------------------------------------------------
wire clk_50m;
wire clk_100m_sys;
wire clk_sdram_pin;
wire pll_sys_locked;

wire clk_50m_pllref;
cyclonev_clkena #(
    .clock_type         ("Global Clock"),
    .ena_register_mode  ("always enabled"),
    .lpm_type           ("cyclonev_clkena")
) u_pll_sys_refbuf (
    .inclk  (CLK_50M),
    .ena    (1'b1),
    .outclk (clk_50m_pllref)
);

pll_sys u_pll_sys (
    .refclk   (clk_50m_pllref),
    .rst      (1'b0),
    .outclk_0 (clk_50m),
    .outclk_1 (clk_100m_sys),
    .outclk_2 (clk_sdram_pin),
    .locked   (pll_sys_locked)
);

altddio_out #(
    .extend_oe_disable      ("OFF"),
    .intended_device_family ("Cyclone V"),
    .invert_output          ("OFF"),
    .lpm_hint               ("UNUSED"),
    .lpm_type               ("altddio_out"),
    .oe_reg                 ("UNREGISTERED"),
    .power_up_high          ("OFF"),
    .width                  (1)
) u_sdram_clk_ddio (
    .datain_h   (1'b1),
    .datain_l   (1'b0),
    .outclock   (clk_sdram_pin),
    .dataout    (SDRAM_CLK),
    .aclr       (1'b0),
    .aset       (1'b0),
    .oe         (1'b1),
    .outclocken (1'b1),
    .sclr       (1'b0),
    .sset       (1'b0)
);
assign DDRAM_CLK = clk_100m_sys;

wire clk_spu1x;
wire clk_spu2x;
wire pll_zn_locked;

pll_zn u_pll_zn (
    .refclk   (CLK_50M),
    .rst      (1'b0),
    .outclk_0 (clk_spu1x),
    .outclk_1 (clk_spu2x),
    .locked   (pll_zn_locked)
);

wire clk_vid;
wire pll_vid_locked;

pll_vid u_pll_vid (
    .refclk   (CLK_50M),
    .rst      (1'b0),
    .outclk_0 (clk_vid),
    .locked   (pll_vid_locked)
);

assign CLK_VIDEO = clk_vid;

// Synchronous Zoom sub-board clock enables from 100.000 MHz
logic [3:0] zoom_div;
initial zoom_div = 4'd0;
always @(posedge clk_100m_sys) begin
    zoom_div <= zoom_div + 4'd1;
end

wire ce_25m  = (zoom_div[1:0] == 2'b11);   // 25.000 MHz (ZSG-2)
wire ce_12m5 = (zoom_div[2:0] == 3'b111);  // 12.500 MHz (TMS57002DPHA / MN10200 OSCI)
wire ce_6m25 = (zoom_div[3:0] == 4'b1111); //  6.250 MHz (MN1020012A machine cycle)

// ---------------------------------------------------------------------------
// HPS I/O (WIDE=1 16-bit, VDNUM=2: S0 G-Card overlay, S1 FC Flash persistence)
// ---------------------------------------------------------------------------
wire        forced_scandoubler;
wire  [1:0] buttons;
wire [127:0] status;
wire [10:0] ps2_key;
wire [21:0] gamma_bus;

wire [31:0] joystick_0;
wire [31:0] joystick_1;

wire  [1:0] img_mounted;
wire        img_readonly;
wire [63:0] img_size;
wire [31:0] sd_lba[2];
wire  [5:0] sd_blk_cnt[2];
wire  [1:0] sd_rd;
wire  [1:0] sd_wr;
wire  [1:0] sd_ack;
wire [12:0] sd_buff_addr;
wire [15:0] sd_buff_dout;
wire [15:0] sd_buff_din[2];
wire        sd_buff_wr;

wire        ioctl_download;
wire [15:0] ioctl_index;
wire        ioctl_wr;
wire [26:0] ioctl_addr;
wire [15:0] ioctl_dout;
wire        ioctl_upload;
wire        ioctl_upload_req;
wire  [7:0] ioctl_upload_index;
wire [15:0] ioctl_din;
wire        ioctl_rd;
wire        ioctl_wait;

hps_io #(
    .CONF_STR (CONF_STR),
    .WIDE     (1),
    .VDNUM    (2),
    .BLKSZ    (2)
) u_hps_io (
    .clk_sys            (clk_50m),
    .HPS_BUS            (HPS_BUS),
    .EXT_BUS            (),
    .gamma_bus          (gamma_bus),
    .forced_scandoubler (forced_scandoubler),
    .buttons            (buttons),
    .status             (status),
    .status_menumask    (16'h0000),
    .ps2_key            (ps2_key),
    .joystick_0         (joystick_0),
    .joystick_1         (joystick_1),

    .img_mounted        (img_mounted),
    .img_readonly       (img_readonly),
    .img_size           (img_size),
    .sd_lba             (sd_lba),
    .sd_blk_cnt         (sd_blk_cnt),
    .sd_rd              (sd_rd),
    .sd_wr              (sd_wr),
    .sd_ack             (sd_ack),
    .sd_buff_addr       (sd_buff_addr),
    .sd_buff_dout       (sd_buff_dout),
    .sd_buff_din        (sd_buff_din),
    .sd_buff_wr         (sd_buff_wr),

    .ioctl_download     (ioctl_download),
    .ioctl_index        (ioctl_index),
    .ioctl_wr           (ioctl_wr),
    .ioctl_addr         (ioctl_addr),
    .ioctl_dout         (ioctl_dout),
    .ioctl_upload       (ioctl_upload),
    .ioctl_upload_req   (ioctl_upload_req),
    .ioctl_upload_index (ioctl_upload_index),
    .ioctl_din          (ioctl_din),
    .ioctl_rd           (ioctl_rd),
    .ioctl_wait         (ioctl_wait)
);

// ---------------------------------------------------------------------------
// Keyboard & Joystick Cabinet Controls
// ---------------------------------------------------------------------------
logic k_up, k_down, k_left, k_right;
logic k_p1_b1, k_p1_b2, k_p1_b3, k_start1, k_coin1;
logic k_p2_up, k_p2_down, k_p2_left, k_p2_right;
logic k_p2_b1, k_p2_b2, k_p2_b3, k_start2, k_coin2;
logic k_test, k_service, k_tilt;
logic old_key_stb;

initial begin
    k_up = 0; k_down = 0; k_left = 0; k_right = 0;
    k_p1_b1 = 0; k_p1_b2 = 0; k_p1_b3 = 0; k_start1 = 0; k_coin1 = 0;
    k_p2_up = 0; k_p2_down = 0; k_p2_left = 0; k_p2_right = 0;
    k_p2_b1 = 0; k_p2_b2 = 0; k_p2_b3 = 0; k_start2 = 0; k_coin2 = 0;
    k_test = 0; k_service = 0; k_tilt = 0;
    old_key_stb = 0;
end

always_ff @(posedge clk_50m) begin
    old_key_stb <= ps2_key[10];
    if (old_key_stb != ps2_key[10]) begin
        case (ps2_key[8:0])
            9'h175: k_up      <= ps2_key[9]; // Up Arrow
            9'h172: k_down    <= ps2_key[9]; // Down Arrow
            9'h16B: k_left    <= ps2_key[9]; // Left Arrow
            9'h174: k_right   <= ps2_key[9]; // Right Arrow
            9'h014: k_p1_b1   <= ps2_key[9]; // LCtrl - Shot
            9'h011: k_p1_b2   <= ps2_key[9]; // LAlt  - Lock-On Laser
            9'h029: k_p1_b3   <= ps2_key[9]; // Space - Round Divider
            9'h016: k_start1  <= ps2_key[9]; // 1     - P1 Start
            9'h02E: k_coin1   <= ps2_key[9]; // 5     - Coin 1

            9'h02D: k_p2_up   <= ps2_key[9]; // R
            9'h02B: k_p2_down <= ps2_key[9]; // F
            9'h023: k_p2_left <= ps2_key[9]; // D
            9'h034: k_p2_right<= ps2_key[9]; // G
            9'h01C: k_p2_b1   <= ps2_key[9]; // A
            9'h01B: k_p2_b2   <= ps2_key[9]; // S
            9'h015: k_p2_b3   <= ps2_key[9]; // Q
            9'h01E: k_start2  <= ps2_key[9]; // 2     - P2 Start
            9'h036: k_coin2   <= ps2_key[9]; // 6     - Coin 2

            9'h006: k_test    <= ps2_key[9]; // F2    - Test Switch
            9'h046: k_service <= ps2_key[9]; // 9     - Service 1
            9'h02C: k_tilt    <= ps2_key[9]; // T     - Tilt
            default: ;
        endcase
    end
end

cabinet_inputs_t cab_in;
always_comb begin
    cab_in.p1_up       = joystick_0[3]  | k_up;
    cab_in.p1_down     = joystick_0[2]  | k_down;
    cab_in.p1_left     = joystick_0[1]  | k_left;
    cab_in.p1_right    = joystick_0[0]  | k_right;
    cab_in.p1_shot     = joystick_0[4]  | k_p1_b1;
    cab_in.p1_laser    = joystick_0[5]  | k_p1_b2;
    cab_in.p1_divider  = joystick_0[6]  | k_p1_b3;

    cab_in.p2_up       = joystick_1[3]  | k_p2_up;
    cab_in.p2_down     = joystick_1[2]  | k_p2_down;
    cab_in.p2_left     = joystick_1[1]  | k_p2_left;
    cab_in.p2_right    = joystick_1[0]  | k_p2_right;
    cab_in.p2_shot     = joystick_1[4]  | k_p2_b1;
    cab_in.p2_laser    = joystick_1[5]  | k_p2_b2;
    cab_in.p2_divider  = joystick_1[6]  | k_p2_b3;

    cab_in.start1      = joystick_0[7]  | k_start1;
    cab_in.start2      = joystick_1[7]  | k_start2;
    cab_in.coin1       = joystick_0[8]  | k_coin1;
    cab_in.coin2       = joystick_1[8]  | k_coin2;
    cab_in.test_sw     = joystick_0[9]  | joystick_1[9]  | k_test;
    cab_in.service1    = joystick_0[10] | joystick_1[10] | k_service;
    cab_in.tilt        = k_tilt;

    // S551 4-switch DIP: bit 3 = S551-4 (Test Menu), bit 1 = S551-2 (BIOS Diag)
    cab_in.dsw_s551    = {status[8], 1'b0, status[9], 1'b0};
    cab_in.jp1_flasher = status[11];
end

// ---------------------------------------------------------------------------
// Reset & Watchdog Coordination
// ---------------------------------------------------------------------------
wire plls_locked = pll_sys_locked & pll_zn_locked & pll_vid_locked;
wire host_reset  = RESET | status[0] | buttons[1] | ~plls_locked;
wire media_busy;
wire wdog_reset;
wire core_reset  = host_reset | ioctl_download | media_busy | wdog_reset;

wire bios_wr    = ioctl_download && (ioctl_index == 16'd0) && ioctl_wr && (ioctl_addr[24:0] <= IOCTL_BIOS_END);
wire card_act;
assign LED_USER = ioctl_download | media_busy | card_act;
assign LED_DISK = {1'b1, card_act};

// ---------------------------------------------------------------------------
// Interconnect Signals: ZN-2 Core <-> SDRAM / G-NET / Zoom
// ---------------------------------------------------------------------------
wire        ram_refresh;
wire [31:0] ram_dataWrite;
wire [31:0] ram_dataRead32;
wire [24:0] ram_Adr;
wire  [1:0] ram_cntDMA;
wire  [3:0] ram_be;
wire        ram_rnw;
wire        ram_ena;
wire        ram_dma;
wire        ram_cache;
wire        ram_done;
wire [22:0] ram_dmafifo_adr;
wire [31:0] ram_dmafifo_data;
wire        ram_dmafifo_empty;
wire        ram_dmafifo_read;
wire  [3:0] cache_wr;
wire [31:0] cache_data;
wire  [7:0] cache_addr;
wire        dma_wr;
wire        dma_reqprocessed;
wire [31:0] dma_data;

wire        vram_pause;
wire        vram_paused;
wire        vram_BUSY;
wire [63:0] vram_DOUT;
wire        vram_DOUT_READY;
wire  [7:0] vram_BURSTCNT;
wire [20:0] vram_ADDR;
wire [63:0] vram_DIN;
wire  [7:0] vram_BE;
wire        vram_WE;
wire        vram_RD;

wire        spu_ddr_req;
wire        spu_ddr_ack;
wire        spu_ddr_we;
wire        spu_ddr_rd;
wire [19:0] spu_ddr_addr;
wire [63:0] spu_ddr_din;
wire  [7:0] spu_ddr_be;
wire [63:0] spu_ddr_dout;
wire        spu_ddr_dout_ready;

wire [22:0] exp1_addr;
wire [15:0] exp1_wdata;
wire        exp1_width16;
wire        exp1_rd;
wire        exp1_wr;
wire [15:0] exp1_rdata;
wire        exp1_busy;

wire [20:0] exp3_addr;
wire [15:0] exp3_wdata;
wire        exp3_width16;
wire        exp3_rd;
wire        exp3_wr;
wire [15:0] exp3_rdata;
wire        exp3_busy;

wire        spu_sync_trig;
wire  [9:0] spu_sync_addr;
wire        spu_sync_ready;

wire        sio0_sck;
wire        sio0_txd;
wire        sio0_dtr;
wire        sio0_rxd;
wire        sio0_dsr;

wire        vid_hs, vid_vs, vid_hb, vid_vb, vid_ce, vid_interlace;
wire  [7:0] vid_r, vid_g, vid_b;
wire  [2:0] vid_hres;

wire signed [15:0] spu_audio_l;
wire signed [15:0] spu_audio_r;
wire               spu_audio_tick;

ddram_req_t zoom_u27_req;
ddram_rsp_t zoom_u27_rsp;
ddram_req_t zoom_wave_req;
ddram_rsp_t zoom_wave_rsp;

zoom_host_in_t  zoom_hin;
zoom_host_out_t zoom_hout;

wire signed [15:0] zoom_pcm_l;
wire signed [15:0] zoom_pcm_r;
wire               zoom_pcm_valid;

// ---------------------------------------------------------------------------
// Sony ZN-2 Base Complex (CXD8661R 50 MHz + CXD8654Q 2 MB GPU + CXD2925Q SPU)
// ---------------------------------------------------------------------------
psx_mister u_zn2_core (
    .clk_50m            (clk_50m),
    .clk_100m           (clk_100m_sys),
    .clk_spu1x          (clk_spu1x),
    .clk_spu2x          (clk_spu2x),
    .clk_vid            (clk_vid),
    .reset              (core_reset),
    .pause              (status[10]),

    .ram_refresh        (ram_refresh),
    .ram_dataWrite      (ram_dataWrite),
    .ram_dataRead32     (ram_dataRead32),
    .ram_Adr            (ram_Adr),
    .ram_cntDMA         (ram_cntDMA),
    .ram_be             (ram_be),
    .ram_rnw            (ram_rnw),
    .ram_ena            (ram_ena),
    .ram_dma            (ram_dma),
    .ram_cache          (ram_cache),
    .ram_done           (ram_done),
    .ram_dmafifo_adr    (ram_dmafifo_adr),
    .ram_dmafifo_data   (ram_dmafifo_data),
    .ram_dmafifo_empty  (ram_dmafifo_empty),
    .ram_dmafifo_read   (ram_dmafifo_read),
    .cache_wr           (cache_wr),
    .cache_data         (cache_data),
    .cache_addr         (cache_addr),
    .dma_wr             (dma_wr),
    .dma_reqprocessed   (dma_reqprocessed),
    .dma_data           (dma_data),

    .vram_pause         (vram_pause),
    .vram_paused        (vram_paused),
    .vram_BUSY          (vram_BUSY),
    .vram_DOUT          (vram_DOUT),
    .vram_DOUT_READY    (vram_DOUT_READY),
    .vram_BURSTCNT      (vram_BURSTCNT),
    .vram_ADDR          (vram_ADDR),
    .vram_DIN           (vram_DIN),
    .vram_BE            (vram_BE),
    .vram_WE            (vram_WE),
    .vram_RD            (vram_RD),

    .spu_ddr_req        (spu_ddr_req),
    .spu_ddr_ack        (spu_ddr_ack),
    .spu_ddr_we         (spu_ddr_we),
    .spu_ddr_rd         (spu_ddr_rd),
    .spu_ddr_addr       (spu_ddr_addr),
    .spu_ddr_din        (spu_ddr_din),
    .spu_ddr_be         (spu_ddr_be),
    .spu_ddr_dout       (spu_ddr_dout),
    .spu_ddr_dout_ready (spu_ddr_dout_ready),

    .exp1_addr          (exp1_addr),
    .exp1_wdata         (exp1_wdata),
    .exp1_width16       (exp1_width16),
    .exp1_rd            (exp1_rd),
    .exp1_wr            (exp1_wr),
    .exp1_rdata         (exp1_rdata),
    .exp1_busy          (exp1_busy),

    .exp3_addr          (exp3_addr),
    .exp3_wdata         (exp3_wdata),
    .exp3_width16       (exp3_width16),
    .exp3_rd            (exp3_rd),
    .exp3_wr            (exp3_wr),
    .exp3_rdata         (exp3_rdata),
    .exp3_busy          (exp3_busy),

    .spu_sync_trig      (spu_sync_trig),
    .spu_sync_addr      (spu_sync_addr),
    .spu_sync_ready     (spu_sync_ready),

    .sio0_sck           (sio0_sck),
    .sio0_txd           (sio0_txd),
    .sio0_dtr           (sio0_dtr),
    .sio0_rxd           (sio0_rxd),
    .sio0_dsr           (sio0_dsr),

    .hsync              (vid_hs),
    .vsync              (vid_vs),
    .hblank             (vid_hb),
    .vblank             (vid_vb),
    .video_ce           (vid_ce),
    .video_interlace    (vid_interlace),
    .video_r            (vid_r),
    .video_g            (vid_g),
    .video_b            (vid_b),
    .video_hResMode     (vid_hres),

    .spu_audio_l        (spu_audio_l),
    .spu_audio_r        (spu_audio_r),
    .spu_audio_tick     (spu_audio_tick)
);

// ---------------------------------------------------------------------------
// 100 MHz CL2 4-Bank Open-Page SDR SDRAM (4 MB EDO Main RAM + 512 KB BIOS)
// ---------------------------------------------------------------------------
sdram_zn2 u_sdram_zn2 (
    .clk_100m          (clk_100m_sys),
    .clk_50m           (clk_50m),
    .init              (~pll_sys_locked),

    .SDRAM_DQ          (SDRAM_DQ),
    .SDRAM_A           (SDRAM_A),
    .SDRAM_DQML        (SDRAM_DQML),
    .SDRAM_DQMH        (SDRAM_DQMH),
    .SDRAM_BA          (SDRAM_BA),
    .SDRAM_nCS         (SDRAM_nCS),
    .SDRAM_nWE         (SDRAM_nWE),
    .SDRAM_nRAS        (SDRAM_nRAS),
    .SDRAM_nCAS        (SDRAM_nCAS),
    .SDRAM_CKE         (SDRAM_CKE),

    .ram_refresh       (ram_refresh),
    .ram_dataWrite     (ram_dataWrite),
    .ram_dataRead32    (ram_dataRead32),
    .ram_Adr           (ram_Adr),
    .ram_cntDMA        (ram_cntDMA),
    .ram_be            (ram_be),
    .ram_rnw           (ram_rnw),
    .ram_ena           (ram_ena),
    .ram_dma           (ram_dma),
    .ram_cache         (ram_cache),
    .ram_done          (ram_done),

    .ram_dmafifo_adr   (ram_dmafifo_adr),
    .ram_dmafifo_data  (ram_dmafifo_data),
    .ram_dmafifo_empty (ram_dmafifo_empty),
    .ram_dmafifo_read  (ram_dmafifo_read),

    .cache_wr          (cache_wr),
    .cache_data        (cache_data),
    .cache_addr        (cache_addr),

    .dma_wr            (dma_wr),
    .dma_reqprocessed  (dma_reqprocessed),
    .dma_data          (dma_data),

    .bios_wr           (bios_wr),
    .bios_addr         (ioctl_addr[18:1]),
    .bios_data         (ioctl_dout)
);

// ---------------------------------------------------------------------------
// ZN-2 Arcade I/O + Taito FC PCB + PCMCIA RO-055A G-Card + DDR3 Arbiter
// ---------------------------------------------------------------------------
gnet_system u_gnet_sys (
    .clk_50m            (clk_50m),
    .clk_100m           (clk_100m_sys),
    .host_reset         (host_reset),
    .cold_reinstall_req (status[12]),
    .media_busy         (media_busy),
    .wdog_reset         (wdog_reset),
    .card_activity      (card_act),

    .cab_in             (cab_in),

    .ioctl_download     (ioctl_download),
    .ioctl_index        (ioctl_index),
    .ioctl_wr           (ioctl_wr),
    .ioctl_addr         (ioctl_addr),
    .ioctl_dout         (ioctl_dout),
    .ioctl_upload       (ioctl_upload),
    .ioctl_upload_req   (ioctl_upload_req),
    .ioctl_upload_index (ioctl_upload_index),
    .ioctl_din          (ioctl_din),
    .ioctl_rd           (ioctl_rd),
    .ioctl_wait         (ioctl_wait),

    .img_mounted        (img_mounted),
    .img_readonly       (img_readonly),
    .img_size           (img_size),
    .sd_lba             (sd_lba),
    .sd_blk_cnt         (sd_blk_cnt),
    .sd_rd              (sd_rd),
    .sd_wr              (sd_wr),
    .sd_ack             (sd_ack),
    .sd_buff_addr       (sd_buff_addr),
    .sd_buff_dout       (sd_buff_dout),
    .sd_buff_din        (sd_buff_din),
    .sd_buff_wr         (sd_buff_wr),

    .exp1_addr          (exp1_addr),
    .exp1_wdata         (exp1_wdata),
    .exp1_width16       (exp1_width16),
    .exp1_rd            (exp1_rd),
    .exp1_wr            (exp1_wr),
    .exp1_rdata         (exp1_rdata),
    .exp1_busy          (exp1_busy),

    .exp3_addr          (exp3_addr),
    .exp3_wdata         (exp3_wdata),
    .exp3_width16       (exp3_width16),
    .exp3_rd            (exp3_rd),
    .exp3_wr            (exp3_wr),
    .exp3_rdata         (exp3_rdata),
    .exp3_busy          (exp3_busy),

    .spu_sync_trig      (spu_sync_trig),
    .spu_sync_addr      (spu_sync_addr),
    .spu_sync_ready     (spu_sync_ready),

    .sio0_sck           (sio0_sck),
    .sio0_txd           (sio0_txd),
    .sio0_dtr           (sio0_dtr),
    .sio0_rxd           (sio0_rxd),
    .sio0_dsr           (sio0_dsr),

    .zoom_hin           (zoom_hin),
    .zoom_hout          (zoom_hout),

    .vram_pause         (vram_pause),
    .vram_paused        (vram_paused),
    .vram_BUSY          (vram_BUSY),
    .vram_DOUT          (vram_DOUT),
    .vram_DOUT_READY    (vram_DOUT_READY),
    .vram_BURSTCNT      (vram_BURSTCNT),
    .vram_ADDR          (vram_ADDR),
    .vram_DIN           (vram_DIN),
    .vram_BE            (vram_BE),
    .vram_WE            (vram_WE),
    .vram_RD            (vram_RD),

    .spu_ddr_req        (spu_ddr_req),
    .spu_ddr_ack        (spu_ddr_ack),
    .spu_ddr_we         (spu_ddr_we),
    .spu_ddr_rd         (spu_ddr_rd),
    .spu_ddr_addr       (spu_ddr_addr),
    .spu_ddr_din        (spu_ddr_din),
    .spu_ddr_be         (spu_ddr_be),
    .spu_ddr_dout       (spu_ddr_dout),
    .spu_ddr_dout_ready (spu_ddr_dout_ready),

    .zoom_u27_req       (zoom_u27_req),
    .zoom_u27_rsp       (zoom_u27_rsp),
    .zoom_wave_req      (zoom_wave_req),
    .zoom_wave_rsp      (zoom_wave_rsp),

    .DDRAM_BUSY         (DDRAM_BUSY),
    .DDRAM_BURSTCNT     (DDRAM_BURSTCNT),
    .DDRAM_ADDR         (DDRAM_ADDR),
    .DDRAM_DOUT         (DDRAM_DOUT),
    .DDRAM_DOUT_READY   (DDRAM_DOUT_READY),
    .DDRAM_RD           (DDRAM_RD),
    .DDRAM_DIN          (DDRAM_DIN),
    .DDRAM_BE           (DDRAM_BE),
    .DDRAM_WE           (DDRAM_WE)
);

// ---------------------------------------------------------------------------
// Taito FC PCB Zoom Sound Subsystem (MN1020012A + ZSG-2 + TMS57002DPHA)
// ---------------------------------------------------------------------------
zoom_board u_zoom_board (
    .clk_100m     (clk_100m_sys),
    .clk_50m      (clk_50m),
    .ce_25m       (ce_25m),
    .ce_12m5      (ce_12m5),
    .ce_6m25      (ce_6m25),
    .sys_rst      (core_reset),

    .host_in      (zoom_hin),
    .host_out     (zoom_hout),

    .u27_ddr_req  (zoom_u27_req),
    .u27_ddr_rsp  (zoom_u27_rsp),
    .wave_ddr_req (zoom_wave_req),
    .wave_ddr_rsp (zoom_wave_rsp),

    .pcm_left     (zoom_pcm_l),
    .pcm_right    (zoom_pcm_r),
    .pcm_valid    (zoom_pcm_valid)
);

// ---------------------------------------------------------------------------
// Dual-DAC Audio Summing & Resampler (CXD2925Q 44.1 kHz + Zoom 32.552 kHz)
// ---------------------------------------------------------------------------
zoom_mixer u_zoom_mixer (
    .clk_audio      (CLK_AUDIO),
    .rst            (core_reset),
    .mono_s301      (status[5]),
    .balance_mode   (status[7:6]),

    .clk_spu        (clk_spu1x),
    .spu_l          (spu_audio_l),
    .spu_r          (spu_audio_r),
    .spu_valid      (spu_audio_tick),

    .clk_zoom       (clk_100m_sys),
    .zoom_l         (zoom_pcm_l),
    .zoom_r         (zoom_pcm_r),
    .zoom_valid     (zoom_pcm_valid),

    .audio_out_l    (AUDIO_L),
    .audio_out_r    (AUDIO_R)
);

// ---------------------------------------------------------------------------
// Dynamic 240p / 480i Video Output Chain (256 / 320 / 368 / 512 / 640 @ 15.732 kHz)
// ---------------------------------------------------------------------------
logic [11:0] hb_start, hb_end;
always_comb begin
    case (vid_hres)
        3'd0: begin hb_start = 12'd63; hb_end = 12'd767; end // 640px (/4)
        3'd1: begin hb_start = 12'd50; hb_end = 12'd613; end // 512px (/5)
        3'd2: begin hb_start = 12'd36; hb_end = 12'd441; end // 368px (/7)
        3'd3: begin hb_start = 12'd31; hb_end = 12'd383; end // 320px (/8)
        3'd4: begin hb_start = 12'd24; hb_end = 12'd305; end // 256px (/10)
        default: begin hb_start = 12'd0; hb_end = 12'd0; end
    endcase
end

logic [11:0] h_pos;
logic  [8:0] vb_pos;
logic        old_vid_vb;
logic  [7:0] va_r, va_g, va_b;
logic        va_hs, va_vs, va_hb, va_vb, va_interlace;
logic        f1_d1, f1_gamma;

initial begin
    h_pos        = 12'd0;
    vb_pos       = 9'd0;
    old_vid_vb   = 1'b1;
    va_r         = 8'd0;
    va_g         = 8'd0;
    va_b         = 8'd0;
    va_hs        = 1'b0;
    va_vs        = 1'b0;
    va_hb        = 1'b1;
    va_vb        = 1'b1;
    va_interlace = 1'b0;
    f1_d1        = 1'b0;
    f1_gamma     = 1'b0;
end

always_ff @(posedge CLK_VIDEO) begin
    if (CE_PIXEL) begin
        old_vid_vb   <= vid_vb;
        va_hs        <= vid_hs;
        va_vs        <= vid_vs;
        va_vb        <= vid_vb;
        va_interlace <= vid_interlace;
        f1_d1        <= va_interlace;
        f1_gamma     <= f1_d1;
        va_r         <= (vid_vb || vid_hb) ? 8'd0 : vid_r;
        va_g         <= (vid_vb || vid_hb) ? 8'd0 : vid_g;
        va_b         <= (vid_vb || vid_hb) ? 8'd0 : vid_b;

        h_pos <= h_pos + 12'd1;
        if (!old_vid_vb && vid_vb)
            vb_pos <= 9'd0;

        if (va_hs && !vid_hs) begin
            h_pos <= 12'd0;
            if (vid_vb && (vb_pos != 9'h1FF))
                vb_pos <= vb_pos + 9'd1;
        end

        if (vb_pos > 9'd135)
            va_vb <= 1'b0;

        if (h_pos == hb_start)
            va_hb <= 1'b0;
        if (h_pos == hb_end)
            va_hb <= 1'b1;
        if (status[13])
            va_hb <= vid_hb;
    end
end

wire [23:0] rgb_gamma;
wire        hs_gamma, vs_gamma, hb_gamma, vb_gamma;

assign gamma_bus[21] = 1'b1;
gamma_corr u_gamma (
    .clk_sys       (gamma_bus[20]),
    .clk_vid       (CLK_VIDEO),
    .ce_pix        (CE_PIXEL),
    .gamma_en      (gamma_bus[19]),
    .gamma_wr      (gamma_bus[18]),
    .gamma_wr_addr (gamma_bus[17:8]),
    .gamma_value   (gamma_bus[7:0]),
    .HSync         (va_hs),
    .VSync         (va_vs),
    .HBlank        (va_hb),
    .VBlank        (va_vb),
    .RGB_in        ({va_r, va_g, va_b}),
    .HSync_out     (hs_gamma),
    .VSync_out     (vs_gamma),
    .HBlank_out    (hb_gamma),
    .VBlank_out    (vb_gamma),
    .RGB_out       (rgb_gamma)
);

assign CE_PIXEL = vid_ce;
assign {VGA_R, VGA_G, VGA_B} = rgb_gamma;
assign VGA_HS   = hs_gamma;
assign VGA_VS   = vs_gamma;
assign VGA_DE   = ~(hb_gamma | vb_gamma);
assign VGA_F1   = f1_gamma;
assign VGA_SL   = forced_scandoubler ? status[4:3] : 2'd0;

wire [1:0] ar = status[2:1];
video_freak u_video_freak (
    .CLK_VIDEO  (CLK_VIDEO),
    .CE_PIXEL   (CE_PIXEL),
    .VGA_VS     (VGA_VS),
    .HDMI_WIDTH (HDMI_WIDTH),
    .HDMI_HEIGHT(HDMI_HEIGHT),
    .VGA_DE     (),
    .VIDEO_ARX  (VIDEO_ARX),
    .VIDEO_ARY  (VIDEO_ARY),
    .VGA_DE_IN  (VGA_DE),
    .ARX        ((!ar) ? 12'd4 : (ar - 1'd1)),
    .ARY        ((!ar) ? 12'd3 : 12'd0),
    .CROP_SIZE  (12'd0),
    .CROP_OFF   (5'd0),
    .SCALE      (2'd0)
);

endmodule
