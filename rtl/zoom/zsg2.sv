// SPDX-License-Identifier: GPL-2.0-or-later
// ZOOM ZSG-2 48-channel wavetable synthesizer (25.000 MHz / 768 = 32,552.0833 Hz).
// 48 voice slots x 16 ce_25m ticks (64 clk cycles/voice) with synchronous M10K storage
// and a single time-multiplexed 18x18 signed DSP multiplier.

module zsg2
    import gnet_pkg::*, zoom_pkg::*;
(
    input  logic               clk,
    input  logic               ce_25m,
    input  logic               ce_12m5,
    input  logic               rst,

    // MN10200 16-bit register interface (0x800000..0x8007FF -> byte addr [10:0])
    input  logic               bus_req,
    input  logic               bus_we,
    input  logic [10:1]        bus_addr,
    input  logic [1:0]         bus_be,
    input  logic [15:0]        bus_wdata,
    output logic [15:0]        bus_rdata,
    output logic               bus_ack,

    // DDR3 64-bit wave memory read port (DDR3_WAVE_WORD_BASE = 0x3140_0000[31:3])
    output ddram_req_t         wave_ddr_req,
    input  ddram_rsp_t         wave_ddr_rsp,

    // 4-bus 16-bit PCM outputs to TMS57002DPHA
    output logic               sample_sync,
    output logic signed [15:0] out_reverb,
    output logic signed [15:0] out_chorus,
    output logic signed [15:0] out_left,
    output logic signed [15:0] out_right
);

    // -------------------------------------------------------------------------
    // Helper functions
    // -------------------------------------------------------------------------
    function automatic logic signed [15:0] clamp16_32(input logic signed [31:0] v);
        if (v > 32'sd32767)
            clamp16_32 = 16'sd32767;
        else if (v < -32'sd32768)
            clamp16_32 = $signed(16'h8000);
        else
            clamp16_32 = v[15:0];
    endfunction

    function automatic logic signed [15:0] clamp16_24(input logic signed [23:0] v);
        if (v > 24'sd32767)
            clamp16_24 = 16'sd32767;
        else if (v < -24'sd32768)
            clamp16_24 = $signed(16'h8000);
        else
            clamp16_24 = v[15:0];
    endfunction

    function automatic logic signed [31:0] clamp32_36(input logic signed [35:0] v);
        if (v > 36'sd2147483647)
            clamp32_36 = 32'sd2147483647;
        else if (v < -36'sd2147483648)
            clamp32_36 = $signed(32'h8000_0000);
        else
            clamp32_36 = v[31:0];
    endfunction

    // 32-entry -1 dB/step bus gain LUT (0 = mute, 31 = 0 dB = 65535)
    function automatic logic [15:0] bus_gain_lut(input logic [4:0] idx);
        case (idx)
            5'd0:  bus_gain_lut = 16'd0;
            5'd1:  bus_gain_lut = 16'd2072;
            5'd2:  bus_gain_lut = 16'd2325;
            5'd3:  bus_gain_lut = 16'd2609;
            5'd4:  bus_gain_lut = 16'd2927;
            5'd5:  bus_gain_lut = 16'd3285;
            5'd6:  bus_gain_lut = 16'd3685;
            5'd7:  bus_gain_lut = 16'd4135;
            5'd8:  bus_gain_lut = 16'd4640;
            5'd9:  bus_gain_lut = 16'd5206;
            5'd10: bus_gain_lut = 16'd5841;
            5'd11: bus_gain_lut = 16'd6554;
            5'd12: bus_gain_lut = 16'd7353;
            5'd13: bus_gain_lut = 16'd8250;
            5'd14: bus_gain_lut = 16'd9257;
            5'd15: bus_gain_lut = 16'd10387;
            5'd16: bus_gain_lut = 16'd11654;
            5'd17: bus_gain_lut = 16'd13076;
            5'd18: bus_gain_lut = 16'd14671;
            5'd19: bus_gain_lut = 16'd16462;
            5'd20: bus_gain_lut = 16'd18470;
            5'd21: bus_gain_lut = 16'd20724;
            5'd22: bus_gain_lut = 16'd23253;
            5'd23: bus_gain_lut = 16'd26090;
            5'd24: bus_gain_lut = 16'd29273;
            5'd25: bus_gain_lut = 16'd32845;
            5'd26: bus_gain_lut = 16'd36853;
            5'd27: bus_gain_lut = 16'd41350;
            5'd28: bus_gain_lut = 16'd46395;
            5'd29: bus_gain_lut = 16'd52056;
            5'd30: bus_gain_lut = 16'd58408;
            5'd31: bus_gain_lut = 16'd65535;
        endcase
    endfunction

    function automatic logic signed [17:0] signed_bus_gain(
        input logic       invert,
        input logic [4:0] gain_idx
    );
        logic [15:0] mag;
        mag = bus_gain_lut(gain_idx);
        if (invert)
            signed_bus_gain = 18'sd0 - $signed({2'b00, mag});
        else
            signed_bus_gain = $signed({2'b00, mag});
    endfunction

    // Exponential volume / cutoff ramp step applied every 2nd audio frame
    function automatic logic [15:0] apply_ramp(
        input logic [15:0] cur_val,
        input logic [15:0] tgt_val,
        input logic [7:0]  rate
    );
        logic signed [4:0]  mant5;
        /* verilator lint_off UNUSEDSIGNAL */
        logic signed [21:0] shifted;
        /* verilator lint_on UNUSEDSIGNAL */
        logic signed [18:0] delta;
        logic signed [18:0] sum;
        logic signed [18:0] cur_s;
        logic signed [18:0] tgt_s;
        mant5   = $signed({rate[3], rate[3:0]}) ^ 5'sb01000;
        shifted = ($signed({{17{mant5[4]}}, mant5}) <<< rate[7:4]) >>> 4;
        delta   = shifted[18:0];
        cur_s   = $signed({3'b000, cur_val});
        tgt_s   = $signed({3'b000, tgt_val});
        sum     = cur_s + delta;

        if (delta > 19'sd0) begin
            if (cur_val < tgt_val)
                apply_ramp = (sum >= tgt_s) ? tgt_val : sum[15:0];
            else
                apply_ramp = cur_val;
        end else if (delta < 19'sd0) begin
            if (cur_val > tgt_val)
                apply_ramp = (sum <= tgt_s) ? tgt_val : sum[15:0];
            else
                apply_ramp = cur_val;
        end else begin
            apply_ramp = cur_val;
        end
    endfunction

    // -------------------------------------------------------------------------
    // Frame / Voice Slot Timing (48 voices x 16 ce_25m ticks = 768 ce_25m)
    // -------------------------------------------------------------------------
    logic       sync_armed;
    logic [5:0] voice_idx;
    logic [3:0] slot_tick;
    logic [1:0] sub_clk;
    logic       frame_parity;
    wire  [5:0] sub_step = {slot_tick, sub_clk};

    always_ff @(posedge clk) begin
        if (rst) begin
            sync_armed   <= 1'b0;
            voice_idx    <= 6'd0;
            slot_tick    <= 4'd0;
            sub_clk      <= 2'd0;
            frame_parity <= 1'b0;
        end else if (!sync_armed) begin
            if (ce_12m5) begin
                sync_armed <= 1'b1;
                voice_idx  <= 6'd0;
                slot_tick  <= 4'd0;
                sub_clk    <= 2'd0;
            end
        end else begin
            if (ce_25m) begin
                sub_clk <= 2'd0;
                if (slot_tick == 4'd15) begin
                    slot_tick <= 4'd0;
                    if (voice_idx == 6'd47) begin
                        voice_idx    <= 6'd0;
                        frame_parity <= ~frame_parity;
                    end else begin
                        voice_idx <= voice_idx + 6'd1;
                    end
                end else begin
                    slot_tick <= slot_tick + 4'd1;
                end
            end else if (sub_clk != 2'd3) begin
                sub_clk <= sub_clk + 2'd1;
            end
        end
    end

    // -------------------------------------------------------------------------
    // Per-Voice Control Flags & Global Registers
    // -------------------------------------------------------------------------
    logic [47:0] active_mask;
    logic [47:0] keyon_pend;
    logic [47:0] keyoff_pend;
    logic [47:0] wave_cache_valid;

    logic [15:0] ctrl_regs [0:12]; // 0x618..0x630
    logic [23:0] wave_rd_addr;     // 0x638 (low 16) / 0x63A (high 8)
    logic [63:0] wave_rd_buf;
    logic [20:0] wave_rd_buf_tag;
    logic        wave_rd_buf_vld;
    logic        wave_rd_pend;
    logic        wave_rd_hit_r;

    // -------------------------------------------------------------------------
    // Synchronous Reset-Free M10K Voice RAMs
    // -------------------------------------------------------------------------
    // Voice register RAM split into byte lanes (1024 x 8 each) for clean M10K inference.
    (* ramstyle = "M10K" *) logic [7:0] reg_ram_lo [0:1023];
    (* ramstyle = "M10K" *) logic [7:0] reg_ram_hi [0:1023];

    logic        cpu_reg_we_lo;
    logic        cpu_reg_we_hi;
    logic [9:0]  cpu_reg_addr;
    logic [7:0]  cpu_reg_wlo;
    logic [7:0]  cpu_reg_whi;
    logic [7:0]  cpu_reg_qlo;
    logic [7:0]  cpu_reg_qhi;

    logic [9:0]  v_reg_raddr;
    logic [7:0]  v_reg_qlo;
    logic [7:0]  v_reg_qhi;

    always_ff @(posedge clk) begin
        if (cpu_reg_we_lo)
            reg_ram_lo[cpu_reg_addr] <= cpu_reg_wlo;
        cpu_reg_qlo <= reg_ram_lo[cpu_reg_addr];
    end

    always_ff @(posedge clk) begin
        if (cpu_reg_we_hi)
            reg_ram_hi[cpu_reg_addr] <= cpu_reg_whi;
        cpu_reg_qhi <= reg_ram_hi[cpu_reg_addr];
    end

    always_ff @(posedge clk) begin
        v_reg_qlo <= reg_ram_lo[v_reg_raddr];
        v_reg_qhi <= reg_ram_hi[v_reg_raddr];
    end

    // Dynamic voice state RAMs (single-writer simple dual-port M10Ks, reset-free reads)
    // pos_ram:  {cur_pos[15:0], step_ptr[15:0]}
    // env_ram:  {cur_cutoff[15:0], cur_vol[15:0]}
    // filt_ram: lp_state[31:0]
    // emph_ram: emph_state[31:0]
    (* ramstyle = "M10K" *) logic [31:0] pos_ram  [0:63];
    (* ramstyle = "M10K" *) logic [31:0] env_ram  [0:63];
    (* ramstyle = "M10K" *) logic [31:0] filt_ram [0:63];
    (* ramstyle = "M10K" *) logic [31:0] emph_ram [0:63];

    logic        pos_we;
    logic [5:0]  pos_waddr;
    logic [31:0] pos_wdata;
    logic [5:0]  pos_raddr;
    logic [31:0] pos_q;

    logic        env_we;
    logic [5:0]  env_waddr;
    logic [31:0] env_wdata;
    logic [5:0]  env_raddr;
    logic [31:0] env_q;

    logic        filt_we;
    logic [5:0]  filt_waddr;
    logic [31:0] filt_wdata;
    logic [5:0]  filt_raddr;
    logic [31:0] filt_q;

    logic        emph_we;
    logic [5:0]  emph_waddr;
    logic [31:0] emph_wdata;
    logic [5:0]  emph_raddr;
    logic [31:0] emph_q;

    always_ff @(posedge clk) begin
        if (pos_we) pos_ram[pos_waddr] <= pos_wdata;
        pos_q <= pos_ram[pos_raddr];
    end

    always_ff @(posedge clk) begin
        if (env_we) env_ram[env_waddr] <= env_wdata;
        env_q <= env_ram[env_raddr];
    end

    always_ff @(posedge clk) begin
        if (filt_we) filt_ram[filt_waddr] <= filt_wdata;
        filt_q <= filt_ram[filt_raddr];
    end

    always_ff @(posedge clk) begin
        if (emph_we) emph_ram[emph_waddr] <= emph_wdata;
        emph_q <= emph_ram[emph_raddr];
    end

    // Decoded 5-sample history RAM: {voice_idx[5:0], smp_idx[2:0]} (512 x 16)
    (* ramstyle = "M10K" *) logic signed [15:0] smp_ram [0:511];
    logic               smp_we;
    logic [8:0]         smp_waddr;
    logic signed [15:0] smp_wdata;
    logic [8:0]         smp_raddr;
    logic signed [15:0] smp_q;

    always_ff @(posedge clk) begin
        if (smp_we) smp_ram[smp_waddr] <= smp_wdata;
        smp_q <= smp_ram[smp_raddr];
    end

    // Per-voice 2-block (64-bit) DDR3 wave prefetch cache + tag RAM
    (* ramstyle = "M10K" *) logic [31:0] wave_cache_lo [0:63];
    (* ramstyle = "M10K" *) logic [31:0] wave_cache_hi [0:63];
    (* ramstyle = "M10K" *) logic [19:0] wave_tag_ram  [0:63];

    logic        wcache_we;
    logic [5:0]  wcache_waddr;
    logic [63:0] wcache_wdata;
    logic [19:0] wcache_wtag;
    logic [5:0]  wcache_raddr;
    logic [31:0] wcache_qlo;
    logic [31:0] wcache_qhi;
    logic [19:0] wcache_qtag;

    always_ff @(posedge clk) begin
        if (wcache_we) begin
            wave_cache_lo[wcache_waddr] <= wcache_wdata[31:0];
            wave_cache_hi[wcache_waddr] <= wcache_wdata[63:32];
            wave_tag_ram[wcache_waddr]  <= wcache_wtag;
        end
        wcache_qlo  <= wave_cache_lo[wcache_raddr];
        wcache_qhi  <= wave_cache_hi[wcache_raddr];
        wcache_qtag <= wave_tag_ram[wcache_raddr];
    end

    // -------------------------------------------------------------------------
    // Voice Slot Working Registers
    // -------------------------------------------------------------------------
    logic               v_do_keyon;
    logic               v_do_keyoff;
    logic               v_active;
    logic               v_ended;
    logic               v_skip_dsp;
    logic               v_wb_en;
    logic               v_cache_vld;
    logic [19:0]        v_cache_tag;
    logic [63:0]        v_cache_data;

    logic [4:0]         v_page;
    logic               v_page_oob;
    logic [15:0]        v_start_pos;
    logic [15:0]        v_step_reg;
    logic [15:0]        v_loop_pos;
    logic [15:0]        v_end_pos;
    logic [15:0]        v_target_cutoff;
    logic [7:0]         v_cutoff_rate;
    logic [15:0]        v_target_vol;
    logic [7:0]         v_vol_rate;
    logic               v_gain0_inv;
    logic [4:0]         v_gain0_idx;
    logic               v_gain1_inv;
    logic [4:0]         v_gain1_idx;
    logic               v_gain2_inv;
    logic [4:0]         v_gain2_idx;
    logic               v_gain3_inv;
    logic [4:0]         v_gain3_idx;

    logic [15:0]        v_cur_pos;
    logic [15:0]        v_step_ptr;
    logic [15:0]        v_prev_cur_pos;
    logic [15:0]        v_prev_step_ptr;
    logic [15:0]        v_cur_cutoff;
    logic [15:0]        v_cur_vol;
    logic signed [31:0] v_lp_state;
    logic signed [31:0] v_emph;

    logic               v_need_decode;
    logic               v_block_ready;
    logic               v_ddr_need;
    logic [19:0]        v_ddr_word_off;
    logic [15:0]        v_target_pos;
    logic [31:0]        v_block_word;

    logic signed [15:0] v_prev_smp4;
    logic signed [15:0] v_dec0;
    logic signed [15:0] v_dec1;
    logic signed [15:0] v_dec2;
    logic signed [15:0] v_dec3;
    logic signed [15:0] v_dec4;
    logic signed [15:0] v_smp_a;
    logic signed [15:0] v_smp_b;

    logic signed [15:0] v_s_interp;
    logic signed [15:0] v_s_filt;
    logic signed [15:0] v_s_vol;

    logic signed [23:0] acc_reverb;
    logic signed [23:0] acc_chorus;
    logic signed [23:0] acc_left;
    logic signed [23:0] acc_right;

    // -------------------------------------------------------------------------
    // Single Time-Multiplexed Signed 18x18 DSP Multiplier
    // -------------------------------------------------------------------------
    logic signed [17:0] mul_a;
    logic signed [17:0] mul_b;
    logic signed [35:0] mul_p;

    always_comb begin
        mul_a = 18'sd0;
        mul_b = 18'sd0;
        case (sub_step)
            6'd52: begin
                mul_a = $signed({{2{v_smp_b[15]}}, v_smp_b}) - $signed({{2{v_smp_a[15]}}, v_smp_a});
                mul_b = $signed({4'd0, v_step_ptr[13:0]});
            end
            6'd54: begin
                mul_a = $signed({{2{v_s_interp[15]}}, v_s_interp}) - $signed({{2{v_lp_state[31]}}, v_lp_state[31:16]});
                mul_b = $signed({2'b00, v_cur_cutoff});
            end
            6'd56: begin
                mul_a = $signed({{2{v_s_filt[15]}}, v_s_filt});
                mul_b = $signed({2'b00, v_cur_vol});
            end
            6'd58: begin
                mul_a = $signed({{2{v_s_vol[15]}}, v_s_vol});
                mul_b = signed_bus_gain(v_gain0_inv, v_gain0_idx);
            end
            6'd59: begin
                mul_a = $signed({{2{v_s_vol[15]}}, v_s_vol});
                mul_b = signed_bus_gain(v_gain1_inv, v_gain1_idx);
            end
            6'd60: begin
                mul_a = $signed({{2{v_s_vol[15]}}, v_s_vol});
                mul_b = signed_bus_gain(v_gain2_inv, v_gain2_idx);
            end
            6'd61: begin
                mul_a = $signed({{2{v_s_vol[15]}}, v_s_vol});
                mul_b = signed_bus_gain(v_gain3_inv, v_gain3_idx);
            end
            default: begin
                mul_a = 18'sd0;
                mul_b = 18'sd0;
            end
        endcase
    end

    always_ff @(posedge clk) begin
        mul_p <= mul_a * mul_b;
    end

    // -------------------------------------------------------------------------
    // DDR3 Wave Memory Arbiter (Voice Prefetch + Non-Blocking CPU 0x63C/0x63E)
    // -------------------------------------------------------------------------
    typedef enum logic [1:0] {
        DDR_IDLE,
        DDR_REQ,
        DDR_WAIT
    } ddr_state_t;

    ddr_state_t  ddr_state;
    logic        ddr_owner_is_cpu;
    logic [5:0]  ddr_owner_voice;
    logic [19:0] ddr_owner_tag;
    logic [28:0] ddr_req_addr;
    logic        ddr_cpu_prio;

    wire wave_rd_busy = wave_rd_pend || (ddr_state != DDR_IDLE && ddr_owner_is_cpu);

    always_comb begin
        wave_ddr_req          = '0;
        wave_ddr_req.req      = (ddr_state == DDR_REQ);
        wave_ddr_req.we       = 1'b0;
        wave_ddr_req.addr     = ddr_req_addr;
        wave_ddr_req.burstcnt = 8'd1;
        wave_ddr_req.wdata    = 64'd0;
        wave_ddr_req.be       = 8'hFF;
    end

    wire voice_ddr_can_issue = sync_armed && v_ddr_need && (sub_step >= 6'd8) && (sub_step <= 6'd42);

    // -------------------------------------------------------------------------
    // CPU Bus Access FSM (0x000..0x63E)
    // -------------------------------------------------------------------------
    typedef enum logic [2:0] {
        CPU_IDLE,
        CPU_RD_WAIT_RAM,
        CPU_RD_ADDR,
        CPU_RD_LATCH,
        CPU_WR_RMW_READ,
        CPU_WR_RMW_WRITE,
        CPU_RD_WAVE_WAIT
    } cpu_state_t;

    cpu_state_t  cpu_state;
    logic [9:0]  cpu_addr_lat;
    logic [1:0]  cpu_be_lat;
    logic [15:0] cpu_wdata_lat;
    logic [5:0]  cpu_ch_lat;
    logic [3:0]  cpu_reg_lat;
    logic        rd_use_live;
    logic        rd_act_bit;

    wire        cpu_is_voice_now = (bus_addr[10:1] < 10'h300);
    wire [5:0]  cpu_ch_now       = bus_addr[10:5];
    wire [3:0]  cpu_reg_now      = bus_addr[4:1];
    wire        voice_reads_ram  = sync_armed && (sub_step == 6'd0);
    wire        voice_writes_ram = sync_armed && (sub_step == 6'd60) && v_wb_en;

    // CPU reg_ram port A (dedicated to CPU)
    always_comb begin
        cpu_reg_addr  = (cpu_state == CPU_IDLE) ? bus_addr[10:1] : cpu_addr_lat;
        cpu_reg_we_lo = (cpu_state == CPU_IDLE) && bus_req && bus_we && cpu_is_voice_now && bus_be[0];
        cpu_reg_we_hi = (cpu_state == CPU_IDLE) && bus_req && bus_we && cpu_is_voice_now && bus_be[1];
        cpu_reg_wlo   = bus_wdata[7:0];
        cpu_reg_whi   = bus_wdata[15:8];
    end

    // Shared pos_ram / env_ram read and write arbitration
    wire [15:0] v_next_cutoff = (frame_parity && v_active && !v_do_keyon && !v_do_keyoff && !v_ended)
                                ? apply_ramp(v_cur_cutoff, v_target_cutoff, v_cutoff_rate)
                                : v_cur_cutoff;
    wire [15:0] v_next_vol    = (frame_parity && v_active && !v_do_keyon && !v_do_keyoff && !v_ended)
                                ? apply_ramp(v_cur_vol, v_target_vol, v_vol_rate)
                                : v_cur_vol;
    logic [15:0] v_next_cutoff_r;
    logic [15:0] v_next_vol_r;

    logic        cpu_env_we;
    logic [5:0]  cpu_env_waddr;
    logic [31:0] cpu_env_wdata;

    always_comb begin
        pos_raddr  = voice_reads_ram ? voice_idx :
                     ((cpu_state == CPU_IDLE) ? cpu_ch_now : cpu_ch_lat);
        env_raddr  = voice_reads_ram ? voice_idx :
                     ((cpu_state == CPU_IDLE) ? cpu_ch_now : cpu_ch_lat);
        filt_raddr = voice_idx;
        emph_raddr = voice_idx;

        pos_we     = voice_writes_ram;
        pos_waddr  = voice_idx;
        pos_wdata  = (v_need_decode && !v_block_ready)
                     ? {v_prev_cur_pos, v_prev_step_ptr}
                     : {v_cur_pos, v_step_ptr};

        filt_we    = voice_writes_ram;
        filt_waddr = voice_idx;
        filt_wdata = v_lp_state;

        emph_we    = voice_writes_ram;
        emph_waddr = voice_idx;
        emph_wdata = v_emph;

        if (voice_writes_ram) begin
            env_we    = 1'b1;
            env_waddr = voice_idx;
            env_wdata = {v_next_cutoff_r, v_next_vol_r};
        end else begin
            env_we    = cpu_env_we;
            env_waddr = cpu_env_waddr;
            env_wdata = cpu_env_wdata;
        end
    end

    // Voice reg_ram port B read schedule
    always_comb begin
        case (sub_step)
            6'd0:    v_reg_raddr = {voice_idx, 4'h0};
            6'd1:    v_reg_raddr = {voice_idx, 4'h1};
            6'd2:    v_reg_raddr = {voice_idx, 4'h4};
            6'd3:    v_reg_raddr = {voice_idx, 4'h5};
            6'd4:    v_reg_raddr = {voice_idx, 4'h6};
            6'd5:    v_reg_raddr = {voice_idx, 4'h7};
            6'd6:    v_reg_raddr = {voice_idx, 4'h8};
            6'd7:    v_reg_raddr = {voice_idx, 4'hA};
            6'd8:    v_reg_raddr = {voice_idx, 4'hC};
            6'd9:    v_reg_raddr = {voice_idx, 4'hD};
            6'd10:   v_reg_raddr = {voice_idx, 4'hE};
            6'd11:   v_reg_raddr = {voice_idx, 4'hF};
            default: v_reg_raddr = {voice_idx, 4'h0};
        endcase
    end

    // Wave cache RAM read / write ports
    always_comb begin
        wcache_raddr = voice_idx;
        wcache_we    = ((ddr_state == DDR_WAIT) || ((ddr_state == DDR_REQ) && wave_ddr_rsp.ack))
                       && wave_ddr_rsp.rvalid && !ddr_owner_is_cpu;
        wcache_waddr = ddr_owner_voice;
        wcache_wdata = wave_ddr_rsp.rdata;
        wcache_wtag  = ddr_owner_tag;
    end

    // -------------------------------------------------------------------------
    // 2:1 Block Decompression Pipelined Barrel Shift + Emphasis (sub_step 46..50)
    // -------------------------------------------------------------------------
    logic signed [6:0]  dec_mant_pre;
    logic signed [15:0] dec_raw;
    logic signed [31:0] dec_emph_next;
    logic signed [15:0] dec_pcm;

    always_comb begin
        case (sub_step)
            6'd46:   dec_mant_pre = $signed(v_block_word[14:8]);
            6'd47:   dec_mant_pre = $signed(v_block_word[22:16]);
            6'd48:   dec_mant_pre = $signed(v_block_word[30:24]);
            default: dec_mant_pre = $signed({v_block_word[15], v_block_word[23], v_block_word[31], v_block_word[3:0]});
        endcase
    end

    always_ff @(posedge clk) begin
        dec_raw <= $signed({dec_mant_pre, 9'd0}) >>> v_block_word[7:4];
    end

    always_comb begin
        dec_emph_next = v_emph + $signed({{16{dec_raw[15]}}, dec_raw})
                        + (~$signed({{6{v_emph[31]}}, v_emph[31:6]}))
                        + $signed({31'd0, ~v_emph[5]});
        dec_pcm       = clamp16_32(dec_emph_next >>> 1);
    end

    // smp_ram read/write control
    always_comb begin
        smp_we    = 1'b0;
        smp_waddr = 9'd0;
        smp_wdata = 16'sd0;
        smp_raddr = {voice_idx, 3'd4};

        if (sync_armed) begin
            if (v_need_decode && v_block_ready) begin
                case (sub_step)
                    6'd47: begin smp_we = 1'b1; smp_waddr = {voice_idx, 3'd1}; smp_wdata = dec_pcm; end
                    6'd48: begin smp_we = 1'b1; smp_waddr = {voice_idx, 3'd2}; smp_wdata = dec_pcm; end
                    6'd49: begin smp_we = 1'b1; smp_waddr = {voice_idx, 3'd3}; smp_wdata = dec_pcm; end
                    6'd50: begin smp_we = 1'b1; smp_waddr = {voice_idx, 3'd4}; smp_wdata = dec_pcm; end
                    6'd51: begin smp_we = 1'b1; smp_waddr = {voice_idx, 3'd0}; smp_wdata = v_dec0;  end
                    default: ;
                endcase
            end else begin
                if (sub_step == 6'd49)
                    smp_raddr = {voice_idx, {1'b0, v_step_ptr[15:14]}};
                else if (sub_step == 6'd50)
                    smp_raddr = {voice_idx, ({1'b0, v_step_ptr[15:14]} + 3'd1)};
            end
        end
    end

    // Helper signals for CPU write/read and voice live bypass
    wire [31:0] wave_rd_word32 = wave_rd_addr[2] ? wave_rd_buf[63:32] : wave_rd_buf[31:0];

    /* verilator lint_off UNUSEDSIGNAL */
    wire  [9:0]  rd_cidx_sub10 = bus_addr[10:1] - 10'h30C;
    /* verilator lint_on UNUSEDSIGNAL */

    // -------------------------------------------------------------------------
    // Main Sequential Logic: Voice Pipeline, DDR3 Arbiter, and CPU Interface
    // -------------------------------------------------------------------------
    always_ff @(posedge clk) begin : proc_zsg2_main
        logic [47:0] active_next;
        logic [47:0] keyon_next;
        logic [47:0] keyoff_next;
        logic [16:0] next_ptr17;
        logic [16:0] next_pos17;
        logic [16:0] end_pos17;
        logic [16:0] loop_pos17;
        logic [19:0] req_word_off;
        /* verilator lint_off UNUSEDSIGNAL */
        logic signed [17:0] interp_sum;
        logic [9:0]  cidx_sub10;
        /* verilator lint_on UNUSEDSIGNAL */
        logic signed [35:0] lp_sum;
        logic signed [31:0] lp_next;
        logic signed [23:0] acc_r_next;
        logic [15:0] wmask_tmp;
        logic [23:0] next_waddr_lo;
        logic [23:0] next_waddr_hi;
        logic [15:0] cur_pos_val;
        logic [7:0]  step_ptr_hi;
        logic [15:0] cur_cut_val;
        logic [12:0] cur_vol_hi;
        logic [15:0] old_cut;
        logic [15:0] old_vol;
        logic [15:0] new_cut;
        logic [15:0] new_vol;
        if (rst) begin
            active_mask      <= 48'd0;
            keyon_pend       <= 48'd0;
            keyoff_pend      <= 48'd0;
            wave_cache_valid <= 48'd0;
            wave_rd_addr     <= 24'd0;
            wave_rd_buf      <= 64'd0;
            wave_rd_buf_tag  <= 21'd0;
            wave_rd_buf_vld  <= 1'b0;
            wave_rd_pend     <= 1'b0;
            wave_rd_hit_r    <= 1'b0;
            for (int i = 0; i < 13; i++)
                ctrl_regs[i] <= 16'd0;

            ddr_state        <= DDR_IDLE;
            ddr_owner_is_cpu <= 1'b0;
            ddr_owner_voice  <= 6'd0;
            ddr_owner_tag    <= 20'd0;
            ddr_req_addr     <= 29'd0;
            ddr_cpu_prio     <= 1'b0;

            cpu_state        <= CPU_IDLE;
            cpu_env_we       <= 1'b0;
            cpu_env_waddr    <= 6'd0;
            cpu_env_wdata    <= 32'd0;
            bus_ack          <= 1'b0;
            bus_rdata        <= 16'd0;

            v_do_keyon       <= 1'b0;
            v_do_keyoff      <= 1'b0;
            v_active         <= 1'b0;
            v_ended          <= 1'b0;
            v_skip_dsp       <= 1'b1;
            v_wb_en          <= 1'b0;
            v_need_decode    <= 1'b0;
            v_block_ready    <= 1'b0;
            v_ddr_need       <= 1'b0;

            acc_reverb       <= 24'sd0;
            acc_chorus       <= 24'sd0;
            acc_left         <= 24'sd0;
            acc_right        <= 24'sd0;
            sample_sync      <= 1'b0;
            out_reverb       <= 16'sd0;
            out_chorus       <= 16'sd0;
            out_left         <= 16'sd0;
            out_right        <= 16'sd0;
        end else begin
            active_next = active_mask;
            keyon_next  = keyon_pend;
            keyoff_next = keyoff_pend;

            // Default single-cycle strobes
            bus_ack    <= 1'b0;
            cpu_env_we <= 1'b0;

            // =================================================================
            // 1. DDR3 Wave Memory Arbiter
            // =================================================================
            case (ddr_state)
                DDR_IDLE: begin
                    if (wave_rd_pend && (!voice_ddr_can_issue || ddr_cpu_prio)) begin
                        wave_rd_pend <= 1'b0;
                        ddr_cpu_prio <= 1'b0;
                        if (wave_rd_addr >= 24'h60_0000) begin
                            // Unpopulated wave Flash space (>= 6 MB) returns open-bus 0xFFFF_FFFF
                            wave_rd_buf     <= 64'hFFFF_FFFF_FFFF_FFFF;
                            wave_rd_buf_tag <= wave_rd_addr[23:3];
                            wave_rd_buf_vld <= 1'b1;
                        end else begin
                            ddr_state        <= DDR_REQ;
                            ddr_owner_is_cpu <= 1'b1;
                            ddr_owner_tag    <= wave_rd_addr[22:3];
                            ddr_req_addr     <= DDR3_WAVE_WORD_BASE + {9'd0, wave_rd_addr[22:3]};
                        end
                    end else if (voice_ddr_can_issue) begin
                        ddr_state        <= DDR_REQ;
                        ddr_owner_is_cpu <= 1'b0;
                        ddr_owner_voice  <= voice_idx;
                        ddr_owner_tag    <= v_ddr_word_off;
                        ddr_req_addr     <= DDR3_WAVE_WORD_BASE + {9'd0, v_ddr_word_off};
                        v_ddr_need       <= 1'b0;
                        if (wave_rd_pend)
                            ddr_cpu_prio <= 1'b1;
                    end
                end

                DDR_REQ: begin
                    if (wave_ddr_rsp.ack) begin
                        if (wave_ddr_rsp.rvalid) begin
                            ddr_state <= DDR_IDLE;
                            if (ddr_owner_is_cpu) begin
                                wave_rd_buf     <= wave_ddr_rsp.rdata;
                                wave_rd_buf_tag <= {1'b0, ddr_owner_tag};
                                wave_rd_buf_vld <= 1'b1;
                            end else begin
                                wave_cache_valid[ddr_owner_voice] <= 1'b1;
                                if (sync_armed && (ddr_owner_voice == voice_idx) && (sub_step <= 6'd45)) begin
                                    v_cache_data  <= wave_ddr_rsp.rdata;
                                    v_block_word  <= v_target_pos[0] ? wave_ddr_rsp.rdata[63:32] : wave_ddr_rsp.rdata[31:0];
                                    v_block_ready <= 1'b1;
                                end
                            end
                        end else begin
                            ddr_state <= DDR_WAIT;
                        end
                    end
                end

                DDR_WAIT: begin
                    if (wave_ddr_rsp.rvalid) begin
                        ddr_state <= DDR_IDLE;
                        if (ddr_owner_is_cpu) begin
                            wave_rd_buf     <= wave_ddr_rsp.rdata;
                            wave_rd_buf_tag <= {1'b0, ddr_owner_tag};
                            wave_rd_buf_vld <= 1'b1;
                        end else begin
                            wave_cache_valid[ddr_owner_voice] <= 1'b1;
                            if (sync_armed && (ddr_owner_voice == voice_idx) && (sub_step <= 6'd46)) begin
                                v_cache_data  <= wave_ddr_rsp.rdata;
                                v_block_word  <= v_target_pos[0] ? wave_ddr_rsp.rdata[63:32] : wave_ddr_rsp.rdata[31:0];
                                v_block_ready <= 1'b1;
                            end
                        end
                    end
                end

                default: ddr_state <= DDR_IDLE;
            endcase

            // =================================================================
            // 2. 48-Voice Hardware Synthesis Pipeline (64 clk / voice)
            // =================================================================
            if (sync_armed) begin
                case (sub_step)
                    6'd0: begin
                        v_do_keyon    <= keyon_pend[voice_idx];
                        v_do_keyoff   <= keyoff_pend[voice_idx];
                        v_active      <= active_mask[voice_idx];
                        v_ended       <= 1'b0;
                        v_cache_vld   <= wave_cache_valid[voice_idx];
                        v_ddr_need    <= 1'b0;
                        v_block_ready <= 1'b0;
                        v_need_decode <= 1'b0;
                        keyon_next[voice_idx]  = 1'b0;
                        keyoff_next[voice_idx] = 1'b0;
                    end

                    6'd1: begin
                        v_start_pos[7:0] <= v_reg_qhi;
                        v_cur_pos        <= pos_q[31:16];
                        v_step_ptr       <= pos_q[15:0];
                        v_cur_cutoff     <= env_q[31:16];
                        v_cur_vol        <= env_q[15:0];
                        v_lp_state       <= $signed(filt_q);
                        v_emph           <= $signed(emph_q);
                        v_cache_tag      <= wcache_qtag;
                        v_cache_data     <= {wcache_qhi, wcache_qlo};
                    end

                    6'd2: begin
                        v_page            <= v_reg_qhi[4:0];
                        v_page_oob        <= (v_reg_qhi >= 8'd24);
                        v_start_pos[15:8] <= v_reg_qlo;
                    end

                    6'd3: begin
                        v_step_reg <= {v_reg_qhi, v_reg_qlo};
                    end

                    6'd4: begin
                        v_gain3_inv     <= v_reg_qhi[7];
                        v_gain3_idx     <= v_reg_qhi[4:0];
                        v_loop_pos[7:0] <= v_reg_qlo;
                    end

                    6'd5: begin
                        v_end_pos <= {v_reg_qhi, v_reg_qlo};
                    end

                    6'd6: begin
                        v_gain2_inv      <= v_reg_qhi[7];
                        v_gain2_idx      <= v_reg_qhi[4:0];
                        v_loop_pos[15:8] <= v_reg_qlo;
                    end

                    6'd7: begin
                        v_prev_cur_pos  <= v_cur_pos;
                        v_prev_step_ptr <= v_step_ptr;

                        if (v_do_keyoff) begin
                            v_active      <= 1'b0;
                            v_cur_vol     <= 16'd0;
                            v_lp_state    <= 32'sd0;
                            v_need_decode <= 1'b0;
                            v_skip_dsp    <= 1'b1;
                            v_wb_en       <= 1'b1;
                        end else if (v_do_keyon) begin
                            v_active      <= 1'b1;
                            v_cur_pos     <= v_start_pos;
                            v_target_pos  <= v_start_pos;
                            v_step_ptr    <= 16'd0;
                            v_emph        <= 32'sd0;
                            v_lp_state    <= 32'sd0;
                            v_cur_cutoff  <= {v_reg_qhi, v_reg_qlo};
                            v_need_decode <= 1'b1;
                            v_skip_dsp    <= 1'b0;
                            v_wb_en       <= 1'b1;
                        end else if (v_active) begin
                            next_ptr17 = {1'b0, v_step_ptr} + {1'b0, v_step_reg} + 17'd1;
                            next_pos17 = {1'b0, v_cur_pos} + 17'd1;
                            end_pos17  = {1'b0, v_end_pos};
                            loop_pos17 = {1'b0, v_loop_pos};
                            v_step_ptr <= next_ptr17[15:0];
                            v_wb_en    <= 1'b1;

                            if (next_ptr17[16]) begin
                                if (next_pos17 >= end_pos17) begin
                                    if ((loop_pos17 >= end_pos17) || ((loop_pos17 + 17'd1) >= end_pos17)) begin
                                        // One-shot sample end
                                        v_active              <= 1'b0;
                                        active_next[voice_idx] = 1'b0;
                                        v_ended               <= 1'b1;
                                        v_cur_vol             <= 16'd0;
                                        v_lp_state            <= 32'sd0;
                                        v_need_decode         <= 1'b0;
                                        v_skip_dsp            <= 1'b1;
                                    end else begin
                                        // Loop wrap (preserve v_emph for DC continuity)
                                        v_cur_pos     <= v_loop_pos;
                                        v_target_pos  <= v_loop_pos;
                                        v_need_decode <= 1'b1;
                                        v_skip_dsp    <= 1'b0;
                                    end
                                end else begin
                                    v_cur_pos     <= next_pos17[15:0];
                                    v_target_pos  <= next_pos17[15:0];
                                    v_need_decode <= 1'b1;
                                    v_skip_dsp    <= 1'b0;
                                end
                            end else begin
                                v_need_decode <= 1'b0;
                                v_skip_dsp    <= 1'b0;
                            end
                        end else begin
                            v_need_decode <= 1'b0;
                            v_skip_dsp    <= 1'b1;
                            v_wb_en       <= 1'b0;
                        end
                    end

                    6'd8: begin
                        if (v_do_keyon)
                            v_cur_vol <= {v_reg_qhi, v_reg_qlo};

                        if (v_need_decode) begin
                            req_word_off = {v_page, v_target_pos[15:1]};
                            if (v_page_oob) begin
                                // Pages 24..255 (>= 6 MB) are unpopulated on FC PCB (open-bus 0xFFFF_FFFF)
                                v_block_word  <= 32'hFFFF_FFFF;
                                v_block_ready <= 1'b1;
                                v_ddr_need    <= 1'b0;
                            end else if (v_cache_vld && (v_cache_tag == req_word_off)) begin
                                v_block_word  <= v_target_pos[0] ? v_cache_data[63:32] : v_cache_data[31:0];
                                v_block_ready <= 1'b1;
                                v_ddr_need    <= 1'b0;
                            end else begin
                                v_block_ready  <= 1'b0;
                                v_ddr_need     <= 1'b1;
                                v_ddr_word_off <= req_word_off;
                            end
                        end
                    end

                    6'd9:  v_target_cutoff <= {v_reg_qhi, v_reg_qlo};
                    6'd10: begin
                        v_gain1_inv   <= v_reg_qhi[7];
                        v_gain1_idx   <= v_reg_qhi[4:0];
                        v_cutoff_rate <= v_reg_qlo;
                    end
                    6'd11: v_target_vol <= {v_reg_qhi, v_reg_qlo};
                    6'd12: begin
                        v_gain0_inv <= v_reg_qhi[7];
                        v_gain0_idx <= v_reg_qhi[4:0];
                        v_vol_rate  <= v_reg_qlo;
                    end
                    6'd13: v_prev_smp4 <= smp_q;

                    // Decompression pipeline (4 samples/block)
                    6'd47: begin
                        if (v_need_decode && v_block_ready) begin
                            v_emph <= dec_emph_next;
                            v_dec1 <= dec_pcm;
                            v_dec0 <= v_do_keyon ? dec_pcm : v_prev_smp4;
                        end
                    end

                    6'd48: begin
                        if (v_need_decode && v_block_ready) begin
                            v_emph <= dec_emph_next;
                            v_dec2 <= dec_pcm;
                        end
                    end

                    6'd49: begin
                        if (v_need_decode && v_block_ready) begin
                            v_emph <= dec_emph_next;
                            v_dec3 <= dec_pcm;
                        end
                    end

                    6'd50: begin
                        if (v_need_decode && v_block_ready) begin
                            v_emph <= dec_emph_next;
                            v_dec4 <= dec_pcm;
                        end else begin
                            v_smp_a <= smp_q;
                        end
                    end

                    6'd51: begin
                        if (v_need_decode && v_block_ready) begin
                            case (v_step_ptr[15:14])
                                2'd0: begin v_smp_a <= v_dec0; v_smp_b <= v_dec1; end
                                2'd1: begin v_smp_a <= v_dec1; v_smp_b <= v_dec2; end
                                2'd2: begin v_smp_a <= v_dec2; v_smp_b <= v_dec3; end
                                2'd3: begin v_smp_a <= v_dec3; v_smp_b <= v_dec4; end
                            endcase
                        end else begin
                            v_smp_b <= smp_q;
                        end
                    end

                    // Single-multiplier DSP chain
                    6'd53: begin
                        interp_sum = $signed({{2{v_smp_a[15]}}, v_smp_a}) + $signed(mul_p[31:14]);
                        v_s_interp <= interp_sum[15:0];
                    end

                    6'd55: begin
                        if (v_cur_cutoff == 16'd0) begin
                            lp_next = v_lp_state >>> 1;
                        end else begin
                            lp_sum  = $signed({{4{v_lp_state[31]}}, v_lp_state}) + mul_p;
                            lp_next = clamp32_36(lp_sum);
                        end
                        if (!v_skip_dsp) begin
                            v_lp_state <= lp_next;
                            v_s_filt   <= clamp16_32(lp_next >>> 16);
                        end else begin
                            v_s_filt   <= 16'sd0;
                        end
                    end

                    6'd57: begin
                        v_s_vol <= v_skip_dsp ? 16'sd0 : $signed(mul_p[31:16]);
                    end

                    6'd59: begin
                        acc_reverb      <= acc_reverb + $signed({{8{mul_p[31]}}, mul_p[31:16]});
                        v_next_cutoff_r <= v_next_cutoff;
                        v_next_vol_r    <= v_next_vol;
                        if (v_do_keyon && v_need_decode && !v_block_ready)
                            keyon_next[voice_idx] = 1'b1;
                    end

                    6'd60: begin
                        acc_chorus <= acc_chorus + $signed({{8{mul_p[31]}}, mul_p[31:16]});
                    end

                    6'd61: begin
                        acc_left <= acc_left + $signed({{8{mul_p[31]}}, mul_p[31:16]});
                    end

                    6'd62: begin
                        acc_r_next = acc_right + $signed({{8{mul_p[31]}}, mul_p[31:16]});
                        if (voice_idx == 6'd47) begin
                            out_reverb  <= clamp16_24(acc_reverb >>> 1);
                            out_chorus  <= clamp16_24(acc_chorus >>> 1);
                            out_left    <= clamp16_24(acc_left);
                            out_right   <= clamp16_24(acc_r_next);
                            sample_sync <= 1'b1;
                            acc_reverb  <= 24'sd0;
                            acc_chorus  <= 24'sd0;
                            acc_left    <= 24'sd0;
                            acc_right   <= 24'sd0;
                        end else begin
                            acc_right <= acc_r_next;
                        end
                    end

                    6'd63: begin
                        sample_sync <= 1'b0;
                    end

                    default: ;
                endcase
            end

            // =================================================================
            // 3. CPU Register Bus FSM (0x000..0x63E)
            // =================================================================
            case (cpu_state)
                CPU_IDLE: begin
                    if (bus_req) begin
                        cpu_addr_lat  <= bus_addr[10:1];
                        cpu_be_lat    <= bus_be;
                        cpu_wdata_lat <= bus_wdata;
                        cpu_ch_lat    <= cpu_ch_now;
                        cpu_reg_lat   <= cpu_reg_now;

                        if (bus_we) begin
                            if (cpu_is_voice_now) begin
                                // reg_ram write happens immediately on Port A.
                                // Live cutoff (0x9) and volume (0xB) also update env_ram via RMW.
                                if (cpu_reg_now == 4'h9 || cpu_reg_now == 4'hB) begin
                                    if (!voice_reads_ram)
                                        cpu_state <= CPU_WR_RMW_WRITE;
                                    else
                                        cpu_state <= CPU_WR_RMW_READ;
                                end else begin
                                    bus_ack <= 1'b1;
                                end
                            end else begin
                                // Global register writes (0x600..0x63E)
                                wmask_tmp = {(bus_be[1] ? bus_wdata[15:8] : 8'd0),
                                             (bus_be[0] ? bus_wdata[7:0]  : 8'd0)};
                                case (bus_addr[10:1])
                                    10'h300: begin // 0x600 Key-On ch 0..15
                                        keyon_next[15:0]  = keyon_next[15:0]  |  wmask_tmp;
                                        keyoff_next[15:0] = keyoff_next[15:0] & ~wmask_tmp;
                                        active_next[15:0] = active_next[15:0] |  wmask_tmp;
                                    end
                                    10'h301: begin // 0x602 Key-On ch 16..31
                                        keyon_next[31:16]  = keyon_next[31:16]  |  wmask_tmp;
                                        keyoff_next[31:16] = keyoff_next[31:16] & ~wmask_tmp;
                                        active_next[31:16] = active_next[31:16] |  wmask_tmp;
                                    end
                                    10'h302: begin // 0x604 Key-On ch 32..47
                                        keyon_next[47:32]  = keyon_next[47:32]  |  wmask_tmp;
                                        keyoff_next[47:32] = keyoff_next[47:32] & ~wmask_tmp;
                                        active_next[47:32] = active_next[47:32] |  wmask_tmp;
                                    end
                                    10'h304: begin // 0x608 Key-Off ch 0..15
                                        keyoff_next[15:0] = keyoff_next[15:0] |  wmask_tmp;
                                        keyon_next[15:0]  = keyon_next[15:0]  & ~wmask_tmp;
                                        active_next[15:0] = active_next[15:0] & ~wmask_tmp;
                                    end
                                    10'h305: begin // 0x60A Key-Off ch 16..31
                                        keyoff_next[31:16] = keyoff_next[31:16] |  wmask_tmp;
                                        keyon_next[31:16]  = keyon_next[31:16]  & ~wmask_tmp;
                                        active_next[31:16] = active_next[31:16] & ~wmask_tmp;
                                    end
                                    10'h306: begin // 0x60C Key-Off ch 32..47
                                        keyoff_next[47:32] = keyoff_next[47:32] |  wmask_tmp;
                                        keyon_next[47:32]  = keyon_next[47:32]  & ~wmask_tmp;
                                        active_next[47:32] = active_next[47:32] & ~wmask_tmp;
                                    end
                                    10'h31C: begin // 0x638 wave readback addr low
                                        next_waddr_lo = wave_rd_addr;
                                        if (bus_be[0]) next_waddr_lo[7:0]  = bus_wdata[7:0];
                                        if (bus_be[1]) next_waddr_lo[15:8] = bus_wdata[15:8];
                                        wave_rd_addr  <= next_waddr_lo;
                                        wave_rd_hit_r <= 1'b0;
                                        if (!wave_rd_buf_vld || (next_waddr_lo[23:3] != wave_rd_buf_tag))
                                            wave_rd_pend <= 1'b1;
                                    end
                                    10'h31D: begin // 0x63A wave readback addr high (triggers fetch)
                                        next_waddr_hi = wave_rd_addr;
                                        if (bus_be[0]) next_waddr_hi[23:16] = bus_wdata[7:0];
                                        wave_rd_addr  <= next_waddr_hi;
                                        wave_rd_hit_r <= 1'b0;
                                        wave_rd_pend  <= 1'b1;
                                    end
                                    default: begin
                                        if (bus_addr[10:1] >= 10'h30C && bus_addr[10:1] <= 10'h318) begin
                                            cidx_sub10 = bus_addr[10:1] - 10'h30C;
                                            if (bus_be[0]) ctrl_regs[cidx_sub10[3:0]][7:0]  <= bus_wdata[7:0];
                                            if (bus_be[1]) ctrl_regs[cidx_sub10[3:0]][15:8] <= bus_wdata[15:8];
                                        end
                                    end
                                endcase
                                bus_ack <= 1'b1;
                            end
                        end else begin
                            // Read path
                            if (cpu_is_voice_now) begin
                                if (!voice_reads_ram) begin
                                    rd_use_live <= sync_armed && (cpu_ch_now == voice_idx) && (sub_step >= 6'd1);
                                    rd_act_bit  <= active_mask[cpu_ch_now];
                                    cpu_state   <= CPU_RD_LATCH;
                                end else begin
                                    cpu_state <= CPU_RD_WAIT_RAM;
                                end
                            end else if (bus_addr[10:1] == 10'h31E || bus_addr[10:1] == 10'h31F) begin
                                // 0x63C / 0x63E wave readback data (evaluated in CPU_RD_WAVE_WAIT)
                                wave_rd_hit_r <= !wave_rd_busy && wave_rd_buf_vld && (wave_rd_addr[23:3] == wave_rd_buf_tag);
                                cpu_state     <= CPU_RD_WAVE_WAIT;
                            end else begin
                                case (bus_addr[10:1])
                                    10'h300: bus_rdata <= active_mask[15:0];
                                    10'h301: bus_rdata <= active_mask[31:16];
                                    10'h302: bus_rdata <= active_mask[47:32];
                                    10'h314: bus_rdata <= {15'd0, wave_rd_busy}; // 0x628 status
                                    10'h31C: bus_rdata <= wave_rd_addr[15:0];
                                    10'h31D: bus_rdata <= {9'd0, wave_rd_addr[22:16]};
                                    default: begin
                                        if (bus_addr[10:1] >= 10'h30C && bus_addr[10:1] <= 10'h318)
                                            bus_rdata <= ctrl_regs[rd_cidx_sub10[3:0]];
                                        else
                                            bus_rdata <= 16'h0000;
                                    end
                                endcase
                                bus_ack <= 1'b1;
                            end
                        end
                    end
                end

                CPU_RD_WAIT_RAM: begin
                    if (!voice_reads_ram)
                        cpu_state <= CPU_RD_ADDR;
                end

                CPU_RD_ADDR: begin
                    rd_use_live <= sync_armed && (cpu_ch_lat == voice_idx) && (sub_step >= 6'd1);
                    rd_act_bit  <= active_mask[cpu_ch_lat];
                    cpu_state   <= CPU_RD_LATCH;
                end

                CPU_RD_LATCH: begin
                    if (rd_use_live) begin
                        cur_pos_val = v_cur_pos;
                        step_ptr_hi = v_step_ptr[15:8];
                        cur_cut_val = v_cur_cutoff;
                        cur_vol_hi  = v_cur_vol[15:3];
                    end else begin
                        cur_pos_val = pos_q[31:16];
                        step_ptr_hi = pos_q[15:8];
                        cur_cut_val = env_q[31:16];
                        cur_vol_hi  = env_q[15:3];
                    end

                    case (cpu_reg_lat)
                        4'h0:    bus_rdata <= {cur_pos_val[7:0], step_ptr_hi};
                        4'h1:    bus_rdata <= {cpu_reg_qhi, cur_pos_val[15:8]};
                        4'h3:    bus_rdata <= {rd_act_bit, cpu_reg_qhi[6:0], cpu_reg_qlo};
                        4'h9:    bus_rdata <= cur_cut_val;
                        // Hardware rule: 0x0B reads return 13-bit (vol >> 3) in 0x0000..0x1FFF
                        4'hB:    bus_rdata <= {3'b000, cur_vol_hi};
                        default: bus_rdata <= {cpu_reg_qhi, cpu_reg_qlo};
                    endcase
                    bus_ack   <= 1'b1;
                    cpu_state <= CPU_IDLE;
                end

                CPU_WR_RMW_READ: begin
                    if (!voice_reads_ram)
                        cpu_state <= CPU_WR_RMW_WRITE;
                end

                CPU_WR_RMW_WRITE: begin
                    if (!voice_writes_ram) begin
                        old_cut = (sync_armed && (cpu_ch_lat == voice_idx) && (sub_step >= 6'd2))
                                  ? v_cur_cutoff : env_q[31:16];
                        old_vol = (sync_armed && (cpu_ch_lat == voice_idx) && (sub_step >= 6'd2))
                                  ? v_cur_vol    : env_q[15:0];

                        new_cut = old_cut;
                        new_vol = old_vol;

                        if (cpu_reg_lat == 4'h9) begin
                            if (cpu_be_lat[0]) new_cut[7:0]  = cpu_wdata_lat[7:0];
                            if (cpu_be_lat[1]) new_cut[15:8] = cpu_wdata_lat[15:8];
                            if (sync_armed && (cpu_ch_lat == voice_idx) && (sub_step >= 6'd1) && (sub_step <= 6'd58))
                                v_cur_cutoff <= new_cut;
                        end else begin
                            if (cpu_be_lat[0]) new_vol[7:0]  = cpu_wdata_lat[7:0];
                            if (cpu_be_lat[1]) new_vol[15:8] = cpu_wdata_lat[15:8];
                            if (sync_armed && (cpu_ch_lat == voice_idx) && (sub_step >= 6'd1) && (sub_step <= 6'd58))
                                v_cur_vol <= new_vol;
                        end

                        cpu_env_we    <= 1'b1;
                        cpu_env_waddr <= cpu_ch_lat;
                        cpu_env_wdata <= {new_cut, new_vol};
                        bus_ack       <= 1'b1;
                        cpu_state     <= CPU_IDLE;
                    end
                end

                CPU_RD_WAVE_WAIT: begin
                    wave_rd_hit_r <= !wave_rd_busy && wave_rd_buf_vld && (wave_rd_addr[23:3] == wave_rd_buf_tag);
                    if (wave_rd_hit_r) begin
                        bus_rdata <= (cpu_addr_lat == 10'h31E)
                                     ? wave_rd_word32[15:0]
                                     : wave_rd_word32[31:16];
                        bus_ack   <= 1'b1;
                        cpu_state <= CPU_IDLE;
                    end else if (!wave_rd_busy && (!wave_rd_buf_vld || (wave_rd_addr[23:3] != wave_rd_buf_tag))) begin
                        wave_rd_pend <= 1'b1;
                    end
                end

                default: cpu_state <= CPU_IDLE;
            endcase

            active_mask <= active_next;
            keyon_pend  <= keyon_next;
            keyoff_pend <= keyoff_next;
        end
    end

endmodule
