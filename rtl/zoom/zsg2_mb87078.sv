// SPDX-License-Identifier: GPL-2.0-or-later
// Fujitsu MB87078 6-bit stereo electronic volume attenuator (0.5 dB/step, 0x00 = mute, 0x3F = 0 dB).
// Uses a single time-multiplexed 18x18 signed DSP multiplier across left and right channels.

module zsg2_mb87078 (
    input  logic               clk,
    input  logic               rst,
    input  logic [5:0]         vol_left,
    input  logic [5:0]         vol_right,

    input  logic               in_valid,
    input  logic signed [15:0] in_left,
    input  logic signed [15:0] in_right,

    output logic signed [15:0] out_left,
    output logic signed [15:0] out_right,
    output logic               out_valid
);

    // 64-entry 0.5 dB/step attenuation LUT: 0x00 = mute, 0x01..0x3F = round(32767 * 10^(-0.5*(63-v)/20))
    function automatic logic [15:0] atten_lut(input logic [5:0] v);
        case (v)
            6'd0:  atten_lut = 16'd0;
            6'd1:  atten_lut = 16'd923;
            6'd2:  atten_lut = 16'd978;
            6'd3:  atten_lut = 16'd1036;
            6'd4:  atten_lut = 16'd1098;
            6'd5:  atten_lut = 16'd1163;
            6'd6:  atten_lut = 16'd1232;
            6'd7:  atten_lut = 16'd1304;
            6'd8:  atten_lut = 16'd1382;
            6'd9:  atten_lut = 16'd1464;
            6'd10: atten_lut = 16'd1550;
            6'd11: atten_lut = 16'd1642;
            6'd12: atten_lut = 16'd1740;
            6'd13: atten_lut = 16'd1843;
            6'd14: atten_lut = 16'd1952;
            6'd15: atten_lut = 16'd2067;
            6'd16: atten_lut = 16'd2190;
            6'd17: atten_lut = 16'd2320;
            6'd18: atten_lut = 16'd2457;
            6'd19: atten_lut = 16'd2603;
            6'd20: atten_lut = 16'd2757;
            6'd21: atten_lut = 16'd2920;
            6'd22: atten_lut = 16'd3093;
            6'd23: atten_lut = 16'd3277;
            6'd24: atten_lut = 16'd3471;
            6'd25: atten_lut = 16'd3677;
            6'd26: atten_lut = 16'd3894;
            6'd27: atten_lut = 16'd4125;
            6'd28: atten_lut = 16'd4370;
            6'd29: atten_lut = 16'd4628;
            6'd30: atten_lut = 16'd4903;
            6'd31: atten_lut = 16'd5193;
            6'd32: atten_lut = 16'd5501;
            6'd33: atten_lut = 16'd5827;
            6'd34: atten_lut = 16'd6172;
            6'd35: atten_lut = 16'd6538;
            6'd36: atten_lut = 16'd6925;
            6'd37: atten_lut = 16'd7336;
            6'd38: atten_lut = 16'd7770;
            6'd39: atten_lut = 16'd8231;
            6'd40: atten_lut = 16'd8718;
            6'd41: atten_lut = 16'd9235;
            6'd42: atten_lut = 16'd9782;
            6'd43: atten_lut = 16'd10362;
            6'd44: atten_lut = 16'd10976;
            6'd45: atten_lut = 16'd11626;
            6'd46: atten_lut = 16'd12315;
            6'd47: atten_lut = 16'd13045;
            6'd48: atten_lut = 16'd13818;
            6'd49: atten_lut = 16'd14636;
            6'd50: atten_lut = 16'd15504;
            6'd51: atten_lut = 16'd16422;
            6'd52: atten_lut = 16'd17395;
            6'd53: atten_lut = 16'd18426;
            6'd54: atten_lut = 16'd19518;
            6'd55: atten_lut = 16'd20675;
            6'd56: atten_lut = 16'd21900;
            6'd57: atten_lut = 16'd23197;
            6'd58: atten_lut = 16'd24572;
            6'd59: atten_lut = 16'd26028;
            6'd60: atten_lut = 16'd27570;
            6'd61: atten_lut = 16'd29204;
            6'd62: atten_lut = 16'd30934;
            6'd63: atten_lut = 16'd32767;
        endcase
    endfunction

    typedef enum logic [1:0] {
        ST_IDLE,
        ST_MUL_R,
        ST_WAIT,
        ST_OUT
    } state_t;

    state_t             state;
    logic signed [15:0] lat_right;
    logic [5:0]         lat_vol_r;
    logic signed [17:0] mul_a;
    logic signed [17:0] mul_b;
    logic signed [35:0] mul_p;
    logic signed [15:0] scaled_l;

    /* verilator lint_off UNUSEDSIGNAL */
    wire signed [35:0] mul_rounded = mul_p + 36'sd16384;
    /* verilator lint_on UNUSEDSIGNAL */

    always_ff @(posedge clk) begin
        if (rst) begin
            state     <= ST_IDLE;
            lat_right <= 16'sd0;
            lat_vol_r <= 6'd0;
            mul_a     <= 18'sd0;
            mul_b     <= 18'sd0;
            mul_p     <= 36'sd0;
            scaled_l  <= 16'sd0;
            out_left  <= 16'sd0;
            out_right <= 16'sd0;
            out_valid <= 1'b0;
        end else begin
            out_valid <= 1'b0;
            mul_p     <= mul_a * mul_b;

            case (state)
                ST_IDLE: begin
                    if (in_valid) begin
                        mul_a     <= $signed({{2{in_left[15]}}, in_left});
                        mul_b     <= $signed({2'b00, atten_lut(vol_left)});
                        lat_right <= in_right;
                        lat_vol_r <= vol_right;
                        state     <= ST_MUL_R;
                    end
                end

                ST_MUL_R: begin
                    mul_a <= $signed({{2{lat_right[15]}}, lat_right});
                    mul_b <= $signed({2'b00, atten_lut(lat_vol_r)});
                    state <= ST_WAIT;
                end

                ST_WAIT: begin
                    scaled_l <= $signed(mul_rounded[30:15]);
                    state    <= ST_OUT;
                end

                ST_OUT: begin
                    out_left  <= scaled_l;
                    out_right <= $signed(mul_rounded[30:15]);
                    out_valid <= 1'b1;
                    state     <= ST_IDLE;
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

endmodule
