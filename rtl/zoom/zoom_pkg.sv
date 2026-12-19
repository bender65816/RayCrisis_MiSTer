// SPDX-License-Identifier: GPL-2.0-or-later
// Taito FC PCB Zoom sound subsystem (MN1020012A + ZSG-2 + TMS57002DPHA + MB87078) shared types.

package zoom_pkg;
/* verilator lint_off UNUSEDPARAM */

    // Master clocks derived synchronously from clk_100m (100.000 MHz):
    //   ZSG-2 master     : 25.000 MHz (clk_100m / 4) -> 16 clocks/voice * 48 = 768 -> 32,552.0833 Hz
    //   TMS57002DPHA     : 12.500 MHz (clk_100m / 8) -> 384 single-cycle instructions / sample
    //   MN1020012A OSCI  : 12.500 MHz (clk_100m / 8) -> 6.250 MHz (clk_100m / 16) machine cycle
    //   Audio serial BCK :  1.5625 MHz (clk_100m / 64)

    localparam int unsigned ZSG2_VOICES          = 48;
    localparam int unsigned ZSG2_CLKS_PER_VOICE  = 16;
    localparam int unsigned TMS57002_CYC_PER_SMP = 384;

    // Host <-> Zoom control & M66220FP mailbox bundle (synchronous to clk_50m / clk_100m)
    typedef struct packed {
        logic       zoom_rst;     // 0x1FB40000[4]: 1 = hold MN10200/ZSG-2/TMS57002 in reset
        logic       irq0_pulse;   // 0x1FBA0000 write pulse -> MN10200 IRQ0
        logic       mbox_we;      // 0x1FBE0000..0x1FBE01FF host write strobe
        logic [7:0] mbox_addr;
        logic [7:0] mbox_wdata;
        logic [5:0] vol_left;     // MB87078 ch 0x04 (0x3F = 0 dB, 0.5 dB/step, 0x00 = mute)
        logic [5:0] vol_right;    // MB87078 ch 0x05
    } zoom_host_in_t;

    typedef struct packed {
        logic [7:0] mbox_rdata;
        logic       status_busy;  // 0x1FBC0000[0] (0 when ready)
    } zoom_host_out_t;

/* verilator lint_on UNUSEDPARAM */
endpackage
