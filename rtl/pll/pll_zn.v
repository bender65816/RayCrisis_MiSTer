// SPDX-License-Identifier: GPL-2.0-or-later
`timescale 1ns/10ps

module pll_zn (
    input  wire refclk,
    input  wire rst,
    output wire outclk_0, // 33.868800 MHz (0 ps) - CXD2925Q SPU 1x / Root Counters / SIO0
    output wire outclk_1, // 67.737600 MHz (0 ps) - CXD2925Q SPU 2x
    output wire locked
);

    altera_pll #(
        .fractional_vco_multiplier("true"),
        .reference_clock_frequency("50.0 MHz"),
        .operation_mode("direct"),
        .number_of_clocks(2),
        .output_clock_frequency0("33.868800 MHz"),
        .phase_shift0("0 ps"),
        .duty_cycle0(50),
        .output_clock_frequency1("67.737600 MHz"),
        .phase_shift1("0 ps"),
        .duty_cycle1(50),
        .pll_type("General"),
        .pll_subtype("General")
    ) altera_pll_i (
        .rst      (rst),
        .outclk   ({outclk_1, outclk_0}),
        .locked   (locked),
        .fboutclk (),
        .fbclk    (1'b0),
        .refclk   (refclk)
    );

endmodule
