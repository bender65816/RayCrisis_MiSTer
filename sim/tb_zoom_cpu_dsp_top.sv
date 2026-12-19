// SPDX-License-Identifier: GPL-2.0-or-later
// Track 1D Verilator testbench harness for Panasonic MN1020012A and TI TMS57002DPHA

module tb_zoom_cpu_dsp_top (
    input  logic               clk,
    input  logic               ce_12m5,
    input  logic               ce_6m25,

    // Mode select: 0 = standalone unit-test control of TMS57002, 1 = coupled to MN1020012A
    input  logic               coupled_mode,

    // MN1020012A controls & external bus
    input  logic               mn_rst,
    input  logic               mn_irq0_pulse,
    input  logic               mn_tms_empty_ovr,
    output logic [7:0]         mn_port1_out,
    output logic [7:0]         mn_port1_dir,

    output logic               mn_ext_req,
    output logic               mn_ext_we,
    output logic [23:0]        mn_ext_addr,
    output logic [1:0]         mn_ext_be,
    output logic [15:0]        mn_ext_wdata,
    input  logic [15:0]        mn_ext_rdata,
    input  logic               mn_ext_wait,

    // Coupled-mode 1-clk strobe when MN1020012A writes 0xC00000
    input  logic               coupled_tms_wr,
    input  logic [7:0]         coupled_tms_din,

    // TMS57002DPHA standalone controls & audio I/O
    input  logic               tms_rst,
    input  logic               tms_pload_n,
    input  logic               tms_cload_n,
    input  logic               tms_host_wr,
    input  logic [7:0]         tms_host_din,
    input  logic               tms_host_rd,
    output logic [7:0]         tms_host_dout,
    output logic               tms_empty,

    input  logic               sample_sync,
    input  logic signed [15:0] si_reverb,
    input  logic signed [15:0] si_chorus,
    input  logic signed [15:0] si_left,
    input  logic signed [15:0] si_right,

    output logic signed [15:0] so_left,
    output logic signed [15:0] so_right,
    output logic               so_valid
);

    wire       eff_tms_InputEmpty = coupled_mode ? tms_empty       : mn_tms_empty_ovr;
    wire       eff_tms_rst        = tms_rst;
    wire       eff_pload_n        = coupled_mode ? mn_port1_out[0] : tms_pload_n;
    wire       eff_cload_n        = coupled_mode ? mn_port1_out[1] : tms_cload_n;
    wire       eff_host_wr        = coupled_mode ? coupled_tms_wr  : tms_host_wr;
    wire [7:0] eff_host_din       = coupled_mode ? coupled_tms_din : tms_host_din;

    mn1020012a u_mn10200 (
        .clk        (clk),
        .ce_6m25    (ce_6m25),
        .rst        (mn_rst),
        .irq0_pulse (mn_irq0_pulse),
        .tms_empty  (eff_tms_InputEmpty),
        .port1_out  (mn_port1_out),
        .port1_dir  (mn_port1_dir),
        .ext_req    (mn_ext_req),
        .ext_we     (mn_ext_we),
        .ext_addr   (mn_ext_addr),
        .ext_be     (mn_ext_be),
        .ext_wdata  (mn_ext_wdata),
        .ext_rdata  (mn_ext_rdata),
        .ext_wait   (mn_ext_wait)
    );

    tms57002dpha u_tms57002 (
        .clk         (clk),
        .ce_12m5     (ce_12m5),
        .rst         (eff_tms_rst),
        .pload_n     (eff_pload_n),
        .cload_n     (eff_cload_n),
        .host_wr     (eff_host_wr),
        .host_din    (eff_host_din),
        .host_rd     (tms_host_rd),
        .host_dout   (tms_host_dout),
        .empty       (tms_empty),
        .sample_sync (sample_sync),
        .si_reverb   (si_reverb),
        .si_chorus   (si_chorus),
        .si_left     (si_left),
        .si_right    (si_right),
        .so_left     (so_left),
        .so_right    (so_right),
        .so_valid    (so_valid)
    );

endmodule
