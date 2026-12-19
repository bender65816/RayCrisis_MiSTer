// SPDX-License-Identifier: GPL-2.0-or-later
`timescale 1ns/10ps

module pll_vid (
    input  wire refclk,
    input  wire rst,
    output wire outclk_0, // 53.693175 MHz (0 ps) - CXD8654Q VCLKN (15 * NTSC Fsc)
    output wire locked
);

    altera_pll #(
        .fractional_vco_multiplier("true"),
        .reference_clock_frequency("50.0 MHz"),
        .operation_mode("direct"),
        .number_of_clocks(1),
        .output_clock_frequency0("53.693175 MHz"),
        .phase_shift0("0 ps"),
        .duty_cycle0(50),
        .pll_type("General"),
        .pll_subtype("General")
    ) altera_pll_i (
        .rst      (rst),
        .outclk   (outclk_0),
        .locked   (locked),
        .fboutclk (),
        .fbclk    (1'b0),
        .refclk   (refclk)
    );

endmodule
