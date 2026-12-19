// SPDX-License-Identifier: GPL-2.0-or-later
// Simulation harness exposing zsg2, zsg2_mb87078, zoom_board, and zoom_mixer
// for self-checking Verilator verification.

module tb_zoom_zsg2_top
    import gnet_pkg::*;
    import zoom_pkg::*;
(
    // ZSG-2 standalone test ports
    input  logic               clk_100m,
    input  logic               clk_50m,
    input  logic               ce_25m,
    input  logic               ce_12m5,
    input  logic               ce_6m25,
    input  logic               rst,

    input  logic               zsg_bus_req,
    input  logic               zsg_bus_we,
    input  logic [10:1]        zsg_bus_addr,
    input  logic [1:0]         zsg_bus_be,
    input  logic [15:0]        zsg_bus_wdata,
    output logic [15:0]        zsg_bus_rdata,
    output logic               zsg_bus_ack,

    output logic               zsg_ddr_req,
    output logic [28:0]        zsg_ddr_addr,
    input  logic               zsg_ddr_ack,
    input  logic               zsg_ddr_rvalid,
    input  logic [63:0]        zsg_ddr_rdata,

    output logic               zsg_sample_sync,
    output logic signed [15:0] zsg_out_reverb,
    output logic signed [15:0] zsg_out_chorus,
    output logic signed [15:0] zsg_out_left,
    output logic signed [15:0] zsg_out_right,

    // MB87078 standalone test ports
    input  logic [5:0]         mb_vol_l,
    input  logic [5:0]         mb_vol_r,
    input  logic               mb_in_valid,
    input  logic signed [15:0] mb_in_l,
    input  logic signed [15:0] mb_in_r,
    output logic signed [15:0] mb_out_l,
    output logic signed [15:0] mb_out_r,
    output logic               mb_out_valid,

    // zoom_board mailbox & host test ports
    input  logic               zb_zoom_rst,
    input  logic               zb_mbox_we,
    input  logic [7:0]         zb_mbox_addr,
    input  logic [7:0]         zb_mbox_wdata,
    output logic [7:0]         zb_mbox_rdata,
    output logic               zb_status_busy,

    // zoom_mixer test ports
    input  logic               clk_audio,
    input  logic               mix_rst,
    input  logic               mix_mono_s301,
    input  logic [1:0]         mix_balance_mode,
    input  logic               clk_spu,
    input  logic signed [15:0] mix_spu_l,
    input  logic signed [15:0] mix_spu_r,
    input  logic               mix_spu_valid,
    input  logic signed [15:0] mix_zoom_l,
    input  logic signed [15:0] mix_zoom_r,
    input  logic               mix_zoom_valid,
    output logic [15:0]        mix_audio_l,
    output logic [15:0]        mix_audio_r
);

    ddram_req_t zsg_req_s;
    ddram_rsp_t zsg_rsp_s;
    assign zsg_ddr_req  = zsg_req_s.req;
    assign zsg_ddr_addr = zsg_req_s.addr;

    always_comb begin
        zsg_rsp_s        = '0;
        zsg_rsp_s.ack    = zsg_ddr_ack;
        zsg_rsp_s.rvalid = zsg_ddr_rvalid;
        zsg_rsp_s.rdata  = zsg_ddr_rdata;
    end

    zsg2 u_zsg2 (
        .clk          (clk_100m),
        .ce_25m       (ce_25m),
        .ce_12m5      (ce_12m5),
        .rst          (rst),

        .bus_req      (zsg_bus_req),
        .bus_we       (zsg_bus_we),
        .bus_addr     (zsg_bus_addr),
        .bus_be       (zsg_bus_be),
        .bus_wdata    (zsg_bus_wdata),
        .bus_rdata    (zsg_bus_rdata),
        .bus_ack      (zsg_bus_ack),

        .wave_ddr_req (zsg_req_s),
        .wave_ddr_rsp (zsg_rsp_s),

        .sample_sync  (zsg_sample_sync),
        .out_reverb   (zsg_out_reverb),
        .out_chorus   (zsg_out_chorus),
        .out_left     (zsg_out_left),
        .out_right    (zsg_out_right)
    );

    zsg2_mb87078 u_mb87078 (
        .clk       (clk_100m),
        .rst       (rst),
        .vol_left  (mb_vol_l),
        .vol_right (mb_vol_r),
        .in_valid  (mb_in_valid),
        .in_left   (mb_in_l),
        .in_right  (mb_in_r),
        .out_left  (mb_out_l),
        .out_right (mb_out_r),
        .out_valid (mb_out_valid)
    );

    zoom_host_in_t  zb_hin;
    zoom_host_out_t zb_hout;
    /* verilator lint_off UNUSEDSIGNAL */
    ddram_req_t     zb_u27_req;
    ddram_req_t     zb_wave_req;
    logic signed [15:0] zb_pcm_l, zb_pcm_r;
    logic           zb_pcm_valid;
    /* verilator lint_on UNUSEDSIGNAL */
    ddram_rsp_t     zb_zero_rsp;
    assign zb_zero_rsp = '0;

    always_comb begin
        zb_hin            = '0;
        zb_hin.zoom_rst   = zb_zoom_rst;
        zb_hin.mbox_we    = zb_mbox_we;
        zb_hin.mbox_addr  = zb_mbox_addr;
        zb_hin.mbox_wdata = zb_mbox_wdata;
        zb_hin.vol_left   = 6'h3F;
        zb_hin.vol_right  = 6'h3F;
    end

    assign zb_mbox_rdata  = zb_hout.mbox_rdata;
    assign zb_status_busy = zb_hout.status_busy;

    zoom_board u_zoom_board (
        .clk_100m     (clk_100m),
        .clk_50m      (clk_50m),
        .ce_25m       (ce_25m),
        .ce_12m5      (ce_12m5),
        .ce_6m25      (ce_6m25),
        .sys_rst      (rst),
        .host_in      (zb_hin),
        .host_out     (zb_hout),
        .u27_ddr_req  (zb_u27_req),
        .u27_ddr_rsp  (zb_zero_rsp),
        .wave_ddr_req (zb_wave_req),
        .wave_ddr_rsp (zb_zero_rsp),
        .pcm_left     (zb_pcm_l),
        .pcm_right    (zb_pcm_r),
        .pcm_valid    (zb_pcm_valid)
    );

    zoom_mixer u_zoom_mixer (
        .clk_audio    (clk_audio),
        .rst          (mix_rst),
        .mono_s301    (mix_mono_s301),
        .balance_mode (mix_balance_mode),
        .clk_spu      (clk_spu),
        .spu_l        (mix_spu_l),
        .spu_r        (mix_spu_r),
        .spu_valid    (mix_spu_valid),
        .clk_zoom     (clk_100m),
        .zoom_l       (mix_zoom_l),
        .zoom_r       (mix_zoom_r),
        .zoom_valid   (mix_zoom_valid),
        .audio_out_l  (mix_audio_l),
        .audio_out_r  (mix_audio_r)
    );

endmodule
