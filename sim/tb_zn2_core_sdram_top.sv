// SPDX-License-Identifier: GPL-2.0-or-later
// Wrapper exposing tristate SDRAM_DQ for Verilator C++ testbench tb_zn2_core_sdram.cpp.

module tb_zn2_core_sdram_top (
    input  logic        clk_100m,
    input  logic        clk_50m,
    input  logic        init,

    input  logic [15:0] sdram_dq_chip_out,
    input  logic        sdram_dq_chip_oe,
    output logic [15:0] sdram_dq_bus,
    output logic        sdram_dq_conflict,

    output logic [12:0] SDRAM_A,
    output logic        SDRAM_DQML,
    output logic        SDRAM_DQMH,
    output logic  [1:0] SDRAM_BA,
    output logic        SDRAM_nCS,
    output logic        SDRAM_nWE,
    output logic        SDRAM_nRAS,
    output logic        SDRAM_nCAS,
    output logic        SDRAM_CKE,

    input  logic        ram_refresh,
    input  logic [31:0] ram_dataWrite,
    output logic [31:0] ram_dataRead32,
    input  logic [24:0] ram_Adr,
    input  logic  [1:0] ram_cntDMA,
    input  logic  [3:0] ram_be,
    input  logic        ram_rnw,
    input  logic        ram_ena,
    input  logic        ram_dma,
    input  logic        ram_cache,
    output logic        ram_done,

    input  logic [22:0] ram_dmafifo_adr,
    input  logic [31:0] ram_dmafifo_data,
    input  logic        ram_dmafifo_empty,
    output logic        ram_dmafifo_read,

    output logic  [3:0] cache_wr,
    output logic [31:0] cache_data,
    output logic  [7:0] cache_addr,

    output logic        dma_wr,
    output logic        dma_reqprocessed,
    output logic [31:0] dma_data,

    input  logic        bios_wr,
    input  logic [17:0] bios_addr,
    input  logic [15:0] bios_data
);

    wire [15:0] SDRAM_DQ;
    assign SDRAM_DQ = sdram_dq_chip_oe ? sdram_dq_chip_out : 16'hZZZZ;
    assign sdram_dq_bus = SDRAM_DQ;
    assign sdram_dq_conflict = sdram_dq_chip_oe && u_dut.sdram_dq_oe;

    sdram_zn2 u_dut (
        .clk_100m          (clk_100m),
        .clk_50m           (clk_50m),
        .init              (init),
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
        .bios_addr         (bios_addr),
        .bios_data         (bios_data)
    );

endmodule
