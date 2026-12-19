// SPDX-License-Identifier: GPL-2.0-or-later
`timescale 1ns/10ps

module pll_sys (
    input  wire refclk,
    input  wire rst,
    output wire outclk_0, // 50.000000 MHz (0 ps) - CXD8661R / CXD8654Q / FC PCB 1x
    output wire outclk_1, // 100.000000 MHz (0 ps) - 2x fabric / SDRAM / DDRAM / Zoom strobes
    output wire outclk_2, // 100.000000 MHz (+4000 ps) - SDRAM_CLK DDIO pad output
    output wire locked
);

    altera_pll #(
        .fractional_vco_multiplier("false"),
        .reference_clock_frequency("50.0 MHz"),
        .operation_mode("direct"),
        .number_of_clocks(3),
        .output_clock_frequency0("50.000000 MHz"),
        .phase_shift0("0 ps"),
        .duty_cycle0(50),
        .output_clock_frequency1("100.000000 MHz"),
        .phase_shift1("0 ps"),
        .duty_cycle1(50),
        .output_clock_frequency2("100.000000 MHz"),
        .phase_shift2("4000 ps"),
        .duty_cycle2(50),
        .pll_type("General"),
        .pll_subtype("General")
    ) altera_pll_i (
        .rst      (rst),
        .outclk   ({outclk_2, outclk_1, outclk_0}),
        .locked   (locked),
        .fboutclk (),
        .fbclk    (1'b0),
        .refclk   (refclk)
    );

endmodule
