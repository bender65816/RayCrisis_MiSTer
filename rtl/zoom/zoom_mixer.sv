// SPDX-License-Identifier: GPL-2.0-or-later
// Dual-DAC audio resampler and cabinet summing mixer:
//   Sony CXD2925Q SPU (44,100.00 Hz on clk_spu)
//   NEC uPD6379GR / ZOOM ZSG-2 + TMS57002 (32,552.0833 Hz on clk_zoom)
// Resamples both asynchronous streams into clk_audio (24.576 MHz) using
// toggle-handshake CDC and fractional-phase linear interpolation with a
// single time-multiplexed 18x18 signed DSP multiplier.

module zoom_mixer (
    input  logic               clk_audio,
    input  logic               rst,
    input  logic               mono_s301,
    input  logic [1:0]         balance_mode,

    input  logic               clk_spu,
    input  logic signed [15:0] spu_l,
    input  logic signed [15:0] spu_r,
    input  logic               spu_valid,

    input  logic               clk_zoom,
    input  logic signed [15:0] zoom_l,
    input  logic signed [15:0] zoom_r,
    input  logic               zoom_valid,

    output logic [15:0]        audio_out_l,
    output logic [15:0]        audio_out_r
);

    // Phase increments per clk_audio (24.576 MHz) in Q0.24:
    //   SPU  44,100.00 Hz      : round(44100 / 24576000 * 2^24)      = 30107
    //   Zoom 32,552.083333 Hz  : round(32552.0833 / 24576000 * 2^24) = 22222
    localparam logic [23:0] SPU_PHASE_INC  = 24'd30107;
    localparam logic [23:0] ZOOM_PHASE_INC = 24'd22222;

    // Q1.15 SPU mix gain relative to unity (32768 = 0 dB)
    localparam logic [15:0] SPU_GAIN_DEFAULT = 16'd32768; //  0.0 dB
    localparam logic [15:0] SPU_GAIN_PLUS3   = 16'd46341; // +3.0 dB
    localparam logic [15:0] SPU_GAIN_MINUS3  = 16'd23170; // -3.0 dB
    localparam logic [15:0] SPU_GAIN_MUTE    = 16'd0;     // Zoom Only

    function automatic logic signed [15:0] sat16(input logic signed [18:0] v);
        if (v > 19'sd32767)
            sat16 = 16'sd32767;
        else if (v < -19'sd32768)
            sat16 = $signed(16'h8000);
        else
            sat16 = v[15:0];
    endfunction

    // -------------------------------------------------------------------------
    // Source Domain Captures (toggle-handshake CDC)
    // -------------------------------------------------------------------------
    logic signed [15:0] spu_hold_l;
    logic signed [15:0] spu_hold_r;
    logic               spu_tog;

    initial begin
        spu_hold_l = 16'sd0;
        spu_hold_r = 16'sd0;
        spu_tog    = 1'b0;
    end

    always @(posedge clk_spu) begin
        if (spu_valid) begin
            spu_hold_l <= spu_l;
            spu_hold_r <= spu_r;
            spu_tog    <= ~spu_tog;
        end
    end

    logic signed [15:0] zoom_hold_l;
    logic signed [15:0] zoom_hold_r;
    logic               zoom_tog;

    initial begin
        zoom_hold_l = 16'sd0;
        zoom_hold_r = 16'sd0;
        zoom_tog    = 1'b0;
    end

    always @(posedge clk_zoom) begin
        if (zoom_valid) begin
            zoom_hold_l <= zoom_l;
            zoom_hold_r <= zoom_r;
            zoom_tog    <= ~zoom_tog;
        end
    end

    // -------------------------------------------------------------------------
    // clk_audio Domain Synchronizers & Fractional-Phase Trackers
    // -------------------------------------------------------------------------
    logic [2:0]         spu_tog_sync;
    logic [2:0]         zoom_tog_sync;

    logic signed [15:0] spu_prev_l, spu_prev_r;
    logic signed [15:0] spu_curr_l, spu_curr_r;
    logic [23:0]        spu_phase;

    logic signed [15:0] zoom_prev_l, zoom_prev_r;
    logic signed [15:0] zoom_curr_l, zoom_curr_r;
    logic [23:0]        zoom_phase;

    // Coherent snapshot for the 8-cycle single-DSP interpolation & mix pipeline
    logic [2:0]         pipe_step;
    logic signed [15:0] s_prev_l, s_prev_r, s_curr_l, s_curr_r;
    logic [15:0]        s_frac;
    logic signed [15:0] z_prev_l, z_prev_r, z_curr_l, z_curr_r;
    logic [15:0]        z_frac;

    logic signed [15:0] spu_int_l, spu_int_r;
    logic signed [15:0] zoom_int_l, zoom_int_r;
    logic signed [17:0] spu_scaled_l;

    logic signed [17:0] mul_a;
    logic signed [17:0] mul_b;
    /* verilator lint_off UNUSEDSIGNAL */
    logic signed [35:0] mul_p;
    /* verilator lint_on UNUSEDSIGNAL */

    logic [15:0]        spu_gain;

    always_comb begin
        case (balance_mode)
            2'd0: spu_gain = SPU_GAIN_DEFAULT;
            2'd1: spu_gain = SPU_GAIN_PLUS3;
            2'd2: spu_gain = SPU_GAIN_MINUS3;
            2'd3: spu_gain = SPU_GAIN_MUTE;
        endcase
    end

    always_comb begin
        mul_a = 18'sd0;
        mul_b = 18'sd0;
        case (pipe_step)
            3'd0: begin
                mul_a = $signed({{2{s_curr_l[15]}}, s_curr_l}) - $signed({{2{s_prev_l[15]}}, s_prev_l});
                mul_b = $signed({2'b00, s_frac});
            end
            3'd1: begin
                mul_a = $signed({{2{s_curr_r[15]}}, s_curr_r}) - $signed({{2{s_prev_r[15]}}, s_prev_r});
                mul_b = $signed({2'b00, s_frac});
            end
            3'd2: begin
                mul_a = $signed({{2{z_curr_l[15]}}, z_curr_l}) - $signed({{2{z_prev_l[15]}}, z_prev_l});
                mul_b = $signed({2'b00, z_frac});
            end
            3'd3: begin
                mul_a = $signed({{2{z_curr_r[15]}}, z_curr_r}) - $signed({{2{z_prev_r[15]}}, z_prev_r});
                mul_b = $signed({2'b00, z_frac});
            end
            3'd4: begin
                mul_a = $signed({{2{spu_int_l[15]}}, spu_int_l});
                mul_b = $signed({2'b00, spu_gain});
            end
            3'd5: begin
                mul_a = $signed({{2{spu_int_r[15]}}, spu_int_r});
                mul_b = $signed({2'b00, spu_gain});
            end
            default: begin
                mul_a = 18'sd0;
                mul_b = 18'sd0;
            end
        endcase
    end

    wire spu_new_sample  = (spu_tog_sync[2]  ^ spu_tog_sync[1]);
    wire zoom_new_sample = (zoom_tog_sync[2] ^ zoom_tog_sync[1]);

    always_ff @(posedge clk_audio) begin : proc_mixer_main
        logic [24:0] spu_ph_next;
        logic [24:0] zoom_ph_next;
        /* verilator lint_off UNUSEDSIGNAL */
        logic signed [17:0] sum_sl, sum_sr, sum_zl, sum_zr, mono_avg18;
        /* verilator lint_on UNUSEDSIGNAL */
        logic signed [17:0] spu_scaled_r;
        logic signed [18:0] mix_sum_l, mix_sum_r;
        logic signed [15:0] sat_l, sat_r;
        if (rst) begin
            spu_tog_sync  <= 3'd0;
            zoom_tog_sync <= 3'd0;
            spu_prev_l    <= 16'sd0;
            spu_prev_r    <= 16'sd0;
            spu_curr_l    <= 16'sd0;
            spu_curr_r    <= 16'sd0;
            spu_phase     <= 24'd0;
            zoom_prev_l   <= 16'sd0;
            zoom_prev_r   <= 16'sd0;
            zoom_curr_l   <= 16'sd0;
            zoom_curr_r   <= 16'sd0;
            zoom_phase    <= 24'd0;
            pipe_step     <= 3'd0;
            s_prev_l      <= 16'sd0;
            s_prev_r      <= 16'sd0;
            s_curr_l      <= 16'sd0;
            s_curr_r      <= 16'sd0;
            s_frac        <= 16'd0;
            z_prev_l      <= 16'sd0;
            z_prev_r      <= 16'sd0;
            z_curr_l      <= 16'sd0;
            z_curr_r      <= 16'sd0;
            z_frac        <= 16'd0;
            spu_int_l     <= 16'sd0;
            spu_int_r     <= 16'sd0;
            zoom_int_l    <= 16'sd0;
            zoom_int_r    <= 16'sd0;
            spu_scaled_l  <= 18'sd0;
            mul_p         <= 36'sd0;
            audio_out_l   <= 16'd0;
            audio_out_r   <= 16'd0;
        end else begin
            // CDC toggle synchronizers
            spu_tog_sync  <= {spu_tog_sync[1:0],  spu_tog};
            zoom_tog_sync <= {zoom_tog_sync[1:0], zoom_tog};

            // SPU sample & fractional-phase update (saturating at 1.0)
            if (spu_new_sample) begin
                spu_prev_l <= spu_curr_l;
                spu_prev_r <= spu_curr_r;
                spu_curr_l <= spu_hold_l;
                spu_curr_r <= spu_hold_r;
                spu_phase  <= 24'd0;
            end else begin
                spu_ph_next = {1'b0, spu_phase} + {1'b0, SPU_PHASE_INC};
                spu_phase   <= spu_ph_next[24] ? 24'hFF_FFFF : spu_ph_next[23:0];
            end

            // Zoom sample & fractional-phase update (saturating at 1.0)
            if (zoom_new_sample) begin
                zoom_prev_l <= zoom_curr_l;
                zoom_prev_r <= zoom_curr_r;
                zoom_curr_l <= zoom_hold_l;
                zoom_curr_r <= zoom_hold_r;
                zoom_phase  <= 24'd0;
            end else begin
                zoom_ph_next = {1'b0, zoom_phase} + {1'b0, ZOOM_PHASE_INC};
                zoom_phase   <= zoom_ph_next[24] ? 24'hFF_FFFF : zoom_ph_next[23:0];
            end

            // Time-multiplexed single-DSP resampler & mixer pipeline
            mul_p     <= mul_a * mul_b;
            pipe_step <= pipe_step + 3'd1;

            case (pipe_step)
                3'd1: begin
                    sum_sl    = $signed({{2{s_prev_l[15]}}, s_prev_l}) + $signed(mul_p[33:16]);
                    spu_int_l <= sum_sl[15:0];
                end

                3'd2: begin
                    sum_sr    = $signed({{2{s_prev_r[15]}}, s_prev_r}) + $signed(mul_p[33:16]);
                    spu_int_r <= sum_sr[15:0];
                end

                3'd3: begin
                    sum_zl     = $signed({{2{z_prev_l[15]}}, z_prev_l}) + $signed(mul_p[33:16]);
                    zoom_int_l <= sum_zl[15:0];
                end

                3'd4: begin
                    sum_zr     = $signed({{2{z_prev_r[15]}}, z_prev_r}) + $signed(mul_p[33:16]);
                    zoom_int_r <= sum_zr[15:0];
                end

                3'd5: begin
                    spu_scaled_l <= $signed(mul_p[32:15]);
                end

                3'd6: begin
                    spu_scaled_r = $signed(mul_p[32:15]);
                    mix_sum_l    = $signed({{3{zoom_int_l[15]}}, zoom_int_l}) + $signed({spu_scaled_l[17], spu_scaled_l});
                    mix_sum_r    = $signed({{3{zoom_int_r[15]}}, zoom_int_r}) + $signed({spu_scaled_r[17], spu_scaled_r});
                    sat_l        = sat16(mix_sum_l);
                    sat_r        = sat16(mix_sum_r);
                    mono_avg18   = ($signed({{2{sat_l[15]}}, sat_l}) + $signed({{2{sat_r[15]}}, sat_r})) >>> 1;

                    if (mono_s301) begin
                        audio_out_l <= mono_avg18[15:0];
                        audio_out_r <= mono_avg18[15:0];
                    end else begin
                        audio_out_l <= sat_l;
                        audio_out_r <= sat_r;
                    end
                end

                3'd7: begin
                    s_prev_l <= spu_prev_l;
                    s_prev_r <= spu_prev_r;
                    s_curr_l <= spu_curr_l;
                    s_curr_r <= spu_curr_r;
                    s_frac   <= spu_phase[23:8];

                    z_prev_l <= zoom_prev_l;
                    z_prev_r <= zoom_prev_r;
                    z_curr_l <= zoom_curr_l;
                    z_curr_r <= zoom_curr_r;
                    z_frac   <= zoom_phase[23:8];
                end

                default: ;
            endcase
        end
    end

endmodule
