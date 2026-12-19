// SPDX-License-Identifier: GPL-2.0-or-later
// NEC uPD78081G503 ZN-2 I/O MCU (SIO0 synchronous DIP switch S551 & analog/trackball reader).
// Selected when znsecsel[7]=1 with TT10/TT16 deselected (znsecsel[3:2]=2'b11) and SIO0 DTR=1;
// znsecsel[7]=0 (0x0C) resets/deselects the MCU. Pulses DSR before each byte:
// - Byte 0: {following_byte_count[3:0], ~dsw_s551[3:0]} (1 in digital mode, 6 in analog, 8 in trackball)
// - Bytes 1..N: 0x00 neutral axis / padding bytes.

module gnet_upd78081 (
    input  logic       clk_50m,
    input  logic       reset,

    input  logic [7:0] znsecsel,
    input  logic [3:0] dsw_s551,

    input  logic       sio0_sck,
    input  logic       sio0_dtr,
    output logic       sio0_rxd,
    output logic       sio0_dsr
);

`ifdef GNET_FAST_SIM
    localparam int unsigned DSR_DELAY_CYC = 25;
    localparam int unsigned DSR_PULSE_CYC = 5;
`else
    localparam int unsigned DSR_DELAY_CYC = 600; // 12 us at 50 MHz
    localparam int unsigned DSR_PULSE_CYC = 200; //  4 us at 50 MHz
`endif

    logic [1:0]  sck_sync;
    logic [1:0]  dtr_sync;

    // Selected when TT10/TT16 are deselected (bits 2,3 high), bit 7 high (0x8C), and SIO0 DTR asserted
    wire mcu_sel = znsecsel[2] && znsecsel[3] && znsecsel[7] && dtr_sync[1];

    typedef enum logic [2:0] {
        ST_IDLE      = 3'd0,
        ST_WAIT_DSR  = 3'd1,
        ST_PULSE_DSR = 3'd2,
        ST_SHIFT     = 3'd3,
        ST_DONE      = 3'd4
    } state_t;

    state_t      st;
    logic [11:0] timer;
    logic [3:0]  byte_idx;
    logic [3:0]  byte_cnt;
    logic [2:0]  bit_idx;
    logic [7:0]  tx_byte;
    logic        sck_d;
    logic        rxd_r;
    logic        dsr_r;

    initial begin
        st       = ST_IDLE;
        timer    = 12'd0;
        byte_idx = 4'd0;
        byte_cnt = 4'd2;
        bit_idx  = 3'd0;
        tx_byte  = 8'hFF;
        sck_sync = 2'b11;
        dtr_sync = 2'b00;
        sck_d    = 1'b1;
        rxd_r    = 1'b1;
        dsr_r    = 1'b0;
    end

    function automatic logic [3:0] following_bytes(input logic [1:0] mode_bits);
        if (mode_bits[0])
            return 4'd8;
        else if (mode_bits[1])
            return 4'd6;
        else
            return 4'd1;
    endfunction

    function automatic logic [7:0] next_mcu_byte(
        input logic [1:0] mode_bits,
        input logic [3:0] dip,
        input logic [3:0] idx
    );
        if (idx == 4'd0)
            return {following_bytes(mode_bits), ~dip};
        else
            return 8'h00;
    endfunction

    always @(posedge clk_50m) begin
        if (reset) begin
            st       <= ST_IDLE;
            timer    <= 12'd0;
            byte_idx <= 4'd0;
            byte_cnt <= 4'd2;
            bit_idx  <= 3'd0;
            tx_byte  <= 8'hFF;
            sck_sync <= 2'b11;
            dtr_sync <= 2'b00;
            sck_d    <= 1'b1;
            rxd_r    <= 1'b1;
            dsr_r    <= 1'b0;
        end else begin
            sck_sync <= {sck_sync[0], sio0_sck};
            dtr_sync <= {dtr_sync[0], sio0_dtr};
            sck_d    <= sck_sync[1];

            if (!mcu_sel) begin
                st       <= ST_IDLE;
                timer    <= 12'd0;
                byte_idx <= 4'd0;
                bit_idx  <= 3'd0;
                rxd_r    <= 1'b1;
                dsr_r    <= 1'b0;
            end else begin
                case (st)
                    ST_IDLE: begin
                        byte_idx <= 4'd0;
                        byte_cnt <= following_bytes(znsecsel[5:4]) + 4'd1;
                        bit_idx  <= 3'd0;
                        tx_byte  <= next_mcu_byte(znsecsel[5:4], dsw_s551, 4'd0);
                        timer    <= 12'd0;
                        dsr_r    <= 1'b0;
                        rxd_r    <= 1'b1;
                        st       <= ST_WAIT_DSR;
                    end

                    ST_WAIT_DSR: begin
                        if (timer >= (DSR_DELAY_CYC[11:0] - 12'd1)) begin
                            timer   <= 12'd0;
                            dsr_r   <= 1'b1;
                            bit_idx <= 3'd0;
                            rxd_r   <= tx_byte[0];
                            st      <= ST_PULSE_DSR;
                        end else begin
                            timer <= timer + 12'd1;
                        end
                    end

                    ST_PULSE_DSR: begin
                        if ((sck_d && !sck_sync[1]) || (timer >= (DSR_PULSE_CYC[11:0] - 12'd1))) begin
                            timer   <= 12'd0;
                            dsr_r   <= 1'b0;
                            bit_idx <= 3'd0;
                            rxd_r   <= tx_byte[0];
                            st      <= ST_SHIFT;
                        end else begin
                            timer <= timer + 12'd1;
                        end
                    end

                    ST_SHIFT: begin
                        if (sck_d && !sck_sync[1]) begin
                            rxd_r <= tx_byte[bit_idx];
                        end
                        if (!sck_d && sck_sync[1]) begin
                            if (bit_idx == 3'd7) begin
                                bit_idx <= 3'd0;
                                if ((byte_idx + 4'd1) >= byte_cnt) begin
                                    st <= ST_DONE;
                                end else begin
                                    byte_idx <= byte_idx + 4'd1;
                                    tx_byte  <= next_mcu_byte(znsecsel[5:4], dsw_s551, byte_idx + 4'd1);
                                    timer    <= 12'd0;
                                    st       <= ST_WAIT_DSR;
                                end
                            end else begin
                                bit_idx <= bit_idx + 3'd1;
                            end
                        end
                    end

                    ST_DONE: begin
                        dsr_r <= 1'b0;
                    end

                    default: st <= ST_IDLE;
                endcase
            end
        end
    end

    assign sio0_rxd = mcu_sel ? rxd_r : 1'b1;
    assign sio0_dsr = mcu_sel ? dsr_r : 1'b0;

    wire _unused_ok = &{1'b0, znsecsel[6], znsecsel[1:0]};

endmodule
