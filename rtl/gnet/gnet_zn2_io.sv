// SPDX-License-Identifier: GPL-2.0-or-later
// Sony ZN-2 motherboard EXP3 I/O registers (0x1FA00000..0x1FAF07FF) and Atmel AT28C16 2 KB EEPROM.

module gnet_zn2_io
    import gnet_pkg::*;
(
    input  logic            clk_50m,
    input  logic            reset,

    input  cabinet_inputs_t cab_in,

    input  logic [19:0]     addr,
    input  logic [15:0]     wdata,
    input  logic            width16,
    input  logic            rd,
    input  logic            wr,
    output logic [15:0]     rdata,

    output logic  [7:0]     znsecsel,

    output logic            spu_sync_trig,
    output logic  [9:0]     spu_sync_addr,
    input  logic            spu_sync_ready,

    input  logic            ioctl_download,
    input  logic [15:0]     ioctl_index,
    input  logic            ioctl_wr,
    input  logic [24:0]     ioctl_addr,
    input  logic [15:0]     ioctl_dout,
    input  logic            ioctl_upload,
    output logic            ioctl_upload_req,
    output logic [15:0]     ioctl_din
);

`ifdef GNET_FAST_SIM
    localparam int unsigned COIN_PULSE_CYC = 300;
    localparam int unsigned EE_WRITE_CYC   = 100;
`else
    localparam int unsigned COIN_PULSE_CYC = 3000000; // 60 ms at 50 MHz
    localparam int unsigned EE_WRITE_CYC   = 10000;   // 200 us at 50 MHz
`endif

    // AT28C16 2 KB parallel EEPROM split into even/odd 1024x8 M10Ks for 16-bit ioctl + 8-bit CPU
    (* ramstyle = "M10K" *) logic [7:0] ee_lo [0:1023];
    (* ramstyle = "M10K" *) logic [7:0] ee_hi [0:1023];

    logic [7:0]  ee_q_lo;
    logic [7:0]  ee_q_hi;

    logic [7:0]  znsecsel_r;
    logic [7:0]  coin_ctrl_r;
    logic [7:0]  fc_ctrl3_r;

    logic        coin1_d;
    logic        coin2_d;
    logic [21:0] coin1_cnt;
    logic [21:0] coin2_cnt;

    logic [13:0] ee_wr_cnt;
    logic [7:0]  ee_wr_last;
    logic        ee_wr_busy;

    logic        rd_was_ee;
    logic        rd_ee_odd;
    logic        rd_ee_w16;
    logic [15:0] reg_rdata_r;

    initial begin
        for (int i = 0; i < 1024; i = i + 1) begin
            ee_lo[i] = 8'hFF;
            ee_hi[i] = 8'hFF;
        end
        ee_q_lo          = 8'h00;
        ee_q_hi          = 8'h00;
        znsecsel_r       = 8'h0C;
        coin_ctrl_r      = 8'h00;
        fc_ctrl3_r       = 8'h00;
        coin1_d          = 1'b0;
        coin2_d          = 1'b0;
        coin1_cnt        = 22'd0;
        coin2_cnt        = 22'd0;
        ee_wr_cnt        = 14'd0;
        ee_wr_last       = 8'hFF;
        ee_wr_busy       = 1'b0;
        rd_was_ee        = 1'b0;
        rd_ee_odd        = 1'b0;
        rd_ee_w16        = 1'b0;
        reg_rdata_r      = 16'hFFFF;
        spu_sync_trig    = 1'b0;
        spu_sync_addr    = 10'd0;
        ioctl_upload_req = 1'b0;
    end

    wire ee_sel        = (addr[19:11] == 9'h1E0);
    wire ee_ioctl_wr   = ioctl_download && (ioctl_index == 16'd1) && ioctl_wr && (ioctl_addr[24:11] == 14'd0);
    wire ee_cpu_wr_lo  = wr && ee_sel && (!addr[0] || width16);
    wire ee_cpu_wr_hi  = wr && ee_sel && ( addr[0] || width16);
    wire [9:0] ee_addr = (ioctl_download || ioctl_upload) ? ioctl_addr[10:1] : addr[10:1];

    wire [7:0] ee_wdata_lo = ee_ioctl_wr ? ioctl_dout[7:0]  : wdata[7:0];
    wire [7:0] ee_wdata_hi = ee_ioctl_wr ? ioctl_dout[15:8] : (width16 ? wdata[15:8] : wdata[7:0]);

    // Reset-free M10K read/write blocks for Cyclone V inference
    always @(posedge clk_50m) begin
        if (ee_ioctl_wr || ee_cpu_wr_lo)
            ee_lo[ee_addr] <= ee_wdata_lo;
        ee_q_lo <= ee_lo[ee_addr];
    end

    always @(posedge clk_50m) begin
        if (ee_ioctl_wr || ee_cpu_wr_hi)
            ee_hi[ee_addr] <= ee_wdata_hi;
        ee_q_hi <= ee_hi[ee_addr];
    end

    assign ioctl_din = {ee_q_hi, ee_q_lo};
    assign znsecsel  = znsecsel_r;

    wire coin1_pulse = (coin1_cnt != 22'd0);
    wire coin2_pulse = (coin2_cnt != 22'd0);

    wire [7:0] p1_byte  = {1'b1, ~cab_in.p1_divider, ~cab_in.p1_laser, ~cab_in.p1_shot,
                           ~cab_in.p1_right, ~cab_in.p1_left, ~cab_in.p1_down, ~cab_in.p1_up};
    wire [7:0] p2_byte  = {1'b1, ~cab_in.p2_divider, ~cab_in.p2_laser, ~cab_in.p2_shot,
                           ~cab_in.p2_right, ~cab_in.p2_left, ~cab_in.p2_down, ~cab_in.p2_up};
    wire [7:0] svc_byte = {5'b11111, ~cab_in.tilt, ~cab_in.service1, ~cab_in.test_sw};
    wire [7:0] sys_byte = {2'b11, ~coin2_pulse, ~coin1_pulse, 2'b11, ~cab_in.start2, ~cab_in.start1};

    wire spu_sync_sel = (addr[19:9] == 11'h28E); // 0x1FA51C00..0x1FA51DFF

    always @(posedge clk_50m) begin
        spu_sync_trig    <= 1'b0;
        ioctl_upload_req <= 1'b0;

        if (reset) begin
            znsecsel_r  <= 8'h0C;
            coin_ctrl_r <= 8'h00;
            fc_ctrl3_r  <= 8'h00;
            coin1_d     <= 1'b0;
            coin2_d     <= 1'b0;
            coin1_cnt   <= 22'd0;
            coin2_cnt   <= 22'd0;
            ee_wr_cnt   <= 14'd0;
            ee_wr_busy  <= 1'b0;
            rd_was_ee   <= 1'b0;
            reg_rdata_r <= 16'hFFFF;
        end else begin
            // Non-retriggerable 60 ms coin jam protection one-shots
            coin1_d <= cab_in.coin1;
            coin2_d <= cab_in.coin2;

            if (coin1_cnt != 22'd0)
                coin1_cnt <= coin1_cnt - 22'd1;
            else if (!coin1_d && cab_in.coin1)
                coin1_cnt <= COIN_PULSE_CYC[21:0];

            if (coin2_cnt != 22'd0)
                coin2_cnt <= coin2_cnt - 22'd1;
            else if (!coin2_d && cab_in.coin2)
                coin2_cnt <= COIN_PULSE_CYC[21:0];

            // AT28C16 self-timed write cycle (~IO7 DATA polling)
            if (ee_wr_busy) begin
                if (ee_wr_cnt <= 14'd1) begin
                    ee_wr_busy       <= 1'b0;
                    ee_wr_cnt        <= 14'd0;
                    ioctl_upload_req <= 1'b1;
                end else begin
                    ee_wr_cnt <= ee_wr_cnt - 14'd1;
                end
            end

            if (wr) begin
                if (ee_sel) begin
                    ee_wr_busy <= 1'b1;
                    ee_wr_cnt  <= EE_WRITE_CYC[13:0];
                    ee_wr_last <= wdata[7:0];
                end else if (spu_sync_sel) begin
                    spu_sync_trig <= 1'b1;
                    spu_sync_addr <= addr[9:0];
                end else begin
                    case (addr[19:8])
                        12'h103: znsecsel_r  <= wdata[7:0];
                        12'h200: coin_ctrl_r <= wdata[7:0];
                        12'h300: fc_ctrl3_r  <= wdata[7:0];
                        default: ;
                    endcase
                end
            end

            if (rd) begin
                rd_was_ee <= ee_sel;
                rd_ee_odd <= addr[0];
                rd_ee_w16 <= width16;

                if (spu_sync_sel) begin
                    spu_sync_trig <= 1'b1;
                    spu_sync_addr <= addr[9:0];
                    reg_rdata_r   <= 16'h0000;
                end else begin
                    case (addr[19:8])
                        12'h000: reg_rdata_r <= {8'h00, p1_byte};
                        12'h001: reg_rdata_r <= {8'h00, p2_byte};
                        12'h002: reg_rdata_r <= {8'h00, svc_byte};
                        12'h003: reg_rdata_r <= {8'h00, sys_byte};
                        12'h100: reg_rdata_r <= 16'h00FF;
                        12'h101: reg_rdata_r <= 16'h00FF;
                        12'h102: reg_rdata_r <= {8'h00, ZN2_BOARD_CFG_VAL};
                        12'h103: reg_rdata_r <= {8'h00, znsecsel_r};
                        12'h200: reg_rdata_r <= {8'h00, coin_ctrl_r};
                        12'h300: reg_rdata_r <= {8'h00, fc_ctrl3_r};
                        12'h400: reg_rdata_r <= 16'h0000;
                        12'h600: reg_rdata_r <= {12'd0, spu_sync_ready, 3'd0};
                        default: reg_rdata_r <= 16'hFFFF;
                    endcase
                end
            end
        end
    end

    logic [7:0] ee_poll_byte;
    assign ee_poll_byte = {~ee_wr_last[7], ee_wr_last[6:0]};

    always_comb begin
        if (rd_was_ee) begin
            if (ee_wr_busy) begin
                rdata = rd_ee_w16 ? {ee_poll_byte, ee_poll_byte} : {8'h00, ee_poll_byte};
            end else if (rd_ee_w16) begin
                rdata = {ee_q_hi, ee_q_lo};
            end else begin
                rdata = {8'h00, rd_ee_odd ? ee_q_hi : ee_q_lo};
            end
        end else begin
            rdata = reg_rdata_r;
        end
    end

    wire _unused_ok = &{1'b0, cab_in.dsw_s551, cab_in.jp1_flasher, ioctl_addr[0]};

endmodule
