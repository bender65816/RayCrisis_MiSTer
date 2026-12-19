// SPDX-License-Identifier: GPL-2.0-or-later
// Taito FC PCB EXP3 registers (0x1FB40000..0x1FBE01FF): MB3773 watchdog, MB87078 volume, M66220FP mailbox.

module gnet_fc_regs
    import gnet_pkg::*, zoom_pkg::*;
(
    input  logic           clk_50m,
    input  logic           host_reset,
    input  logic           ioctl_download,
    input  logic           media_busy,
    input  logic           reinstall_wdog_pulse,

    input  logic [19:0]    addr,
    input  logic [15:0]    wdata,
    input  logic           rd,
    input  logic           wr,
    output logic [15:0]    rdata,

    output logic  [7:0]    fc_ctrl,
    output logic           wdog_reset,

    output zoom_host_in_t  zoom_hin,
    input  zoom_host_out_t zoom_hout
);

`ifdef GNET_FAST_SIM
    localparam int unsigned WDOG_TIMEOUT_CYC = 20000;
`else
    localparam int unsigned WDOG_TIMEOUT_CYC = 325000000; // 6.5 s at 50 MHz (MB3773)
`endif
    localparam int unsigned WDOG_PULSE_CYC   = 64;

    logic  [7:0] fc_ctrl_r;
    logic [15:0] fc_reg6_r;
    logic  [7:0] mb87078_addr_r;
    logic  [5:0] vol_left_r;
    logic  [5:0] vol_right_r;

    logic [28:0] wdog_cnt;
    logic  [6:0] wdog_pulse_cnt;

    logic        irq0_pulse_r;
    logic        mbox_we_r;
    logic  [7:0] mbox_addr_r;
    logic  [7:0] mbox_wdata_r;
    logic        rd_was_mbox;
    logic [15:0] rdata_r;

    initial begin
        fc_ctrl_r      = 8'h10;
        fc_reg6_r      = 16'h0000;
        mb87078_addr_r = 8'h00;
        vol_left_r     = 6'h3F;
        vol_right_r    = 6'h3F;
        wdog_cnt       = 29'd0;
        wdog_pulse_cnt = 7'd0;
        irq0_pulse_r   = 1'b0;
        mbox_we_r      = 1'b0;
        mbox_addr_r    = 8'd0;
        mbox_wdata_r   = 8'd0;
        rd_was_mbox    = 1'b0;
        rdata_r        = 16'hFFFF;
    end

    wire mbox_sel = (addr[19:9] == 11'h700); // 0x1FBE0000..0x1FBE01FF (offset 0xE0000..0xE01FF)
    wire wdog_en  = !host_reset && !ioctl_download && !media_busy;

    always @(posedge clk_50m) begin
        irq0_pulse_r <= 1'b0;
        mbox_we_r    <= 1'b0;

        if (host_reset) begin
            fc_ctrl_r      <= 8'h10;
            fc_reg6_r      <= 16'h0000;
            mb87078_addr_r <= 8'h00;
            vol_left_r     <= 6'h3F;
            vol_right_r    <= 6'h3F;
            wdog_cnt       <= 29'd0;
            wdog_pulse_cnt <= 7'd0;
            rd_was_mbox    <= 1'b0;
            rdata_r        <= 16'hFFFF;
        end else begin
            // MB3773 watchdog pulse generator & timeout counter
            if (reinstall_wdog_pulse) begin
                wdog_pulse_cnt <= WDOG_PULSE_CYC[6:0];
                wdog_cnt       <= 29'd0;
                fc_ctrl_r      <= 8'h10;
            end else if (wdog_pulse_cnt != 7'd0) begin
                wdog_pulse_cnt <= wdog_pulse_cnt - 7'd1;
                wdog_cnt       <= 29'd0;
            end else if (!wdog_en) begin
                wdog_cnt <= 29'd0;
            end else if (wr && (addr[19:16] == 4'h4) && fc_ctrl_r[5] && !wdata[5]) begin
                // Falling edge on fc_ctrl[5] kicks MB3773 watchdog
                wdog_cnt <= 29'd0;
            end else if (wdog_cnt >= (WDOG_TIMEOUT_CYC[28:0] - 29'd1)) begin
                wdog_pulse_cnt <= WDOG_PULSE_CYC[6:0];
                wdog_cnt       <= 29'd0;
                fc_ctrl_r      <= 8'h10;
            end else begin
                wdog_cnt <= wdog_cnt + 29'd1;
            end

            if (wr && (wdog_pulse_cnt == 7'd0)) begin
                if (mbox_sel) begin
                    mbox_addr_r  <= addr[8:1];
                    mbox_wdata_r <= wdata[7:0];
                    mbox_we_r    <= 1'b1;
                end else begin
                    case (addr[19:16])
                        4'h4: fc_ctrl_r <= wdata[7:0];
                        4'h6: fc_reg6_r <= wdata;
                        4'h8: begin
                            if (!addr[1]) begin
                                // 0x1FB80000: MB87078 6-bit volume data
                                if (mb87078_addr_r == 8'h04)
                                    vol_left_r <= wdata[5:0];
                                else if (mb87078_addr_r == 8'h05)
                                    vol_right_r <= wdata[5:0];
                            end else begin
                                // 0x1FB80002: MB87078 channel address (0x04=L, 0x05=R)
                                mb87078_addr_r <= wdata[7:0];
                            end
                        end
                        4'hA: irq0_pulse_r <= 1'b1;
                        default: ;
                    endcase
                end
            end

            if (rd) begin
                rd_was_mbox <= mbox_sel;
                if (mbox_sel) begin
                    mbox_addr_r <= addr[8:1];
                end else begin
                    case (addr[19:16])
                        4'h4:    rdata_r <= {8'h00, fc_ctrl_r};
                        4'h6:    rdata_r <= fc_reg6_r;
                        4'h7:    rdata_r <= FC_CFG_ID_VAL;
                        4'h8:    rdata_r <= {8'h00, mb87078_addr_r};
                        4'hC:    rdata_r <= {15'd0, zoom_hout.status_busy};
                        default: rdata_r <= 16'hFFFF;
                    endcase
                end
            end
        end
    end

    assign fc_ctrl    = fc_ctrl_r;
    assign wdog_reset = (wdog_pulse_cnt != 7'd0);
    assign rdata      = rd_was_mbox ? {8'h00, zoom_hout.mbox_rdata} : rdata_r;

    assign zoom_hin.zoom_rst   = fc_ctrl_r[4];
    assign zoom_hin.irq0_pulse = irq0_pulse_r;
    assign zoom_hin.mbox_we    = mbox_we_r;
    assign zoom_hin.mbox_addr  = (rd && mbox_sel) ? addr[8:1] : mbox_addr_r;
    assign zoom_hin.mbox_wdata = mbox_wdata_r;
    assign zoom_hin.vol_left   = vol_left_r;
    assign zoom_hin.vol_right  = vol_right_r;

    wire _unused_ok = &{1'b0, addr[0]};

endmodule
