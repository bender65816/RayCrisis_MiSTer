// SPDX-License-Identifier: GPL-2.0-or-later
// Texas Instruments TMS57002DPHA DASP + 128 KB LC321664AM-80 External Delay DRAM
// Reference: Texas Instruments TMS57002 Digital Audio Signal Processor User's Guide (SPNU042)

module tms57002dpha (
    input  logic               clk,
    input  logic               ce_12m5,
    input  logic               rst,

    input  logic               pload_n,
    input  logic               cload_n,
    input  logic               host_wr,
    input  logic [7:0]         host_din,
    input  logic               host_rd,
    output logic [7:0]         host_dout,
    output logic               empty,

    input  logic               sample_sync,
    input  logic signed [15:0] si_reverb,
    input  logic signed [15:0] si_chorus,
    input  logic signed [15:0] si_left,
    input  logic signed [15:0] si_right,

    (* preserve *) output logic signed [15:0] so_left,
    (* preserve *) output logic signed [15:0] so_right,
    output logic               so_valid
);

    // ST0 & ST1 Bit Indices (SPNU042 Section 3.6.3, Table 3-4)
    // ST0: [0] INCS, [3] SIM, [10:9] SOM, [14] WORD, [15] SEL, [17:16] M, [21] SRAM
    // ST1: [0] AOV, [1] SFAI, [2] SFAO, [3] AOVM, [5] MOVM, [6] MOV,
    //      [8:7] SFMA, [12:11] SFMO, [17:15] RND, [19:18] CRM, [20] DBP, [21] CAS
    localparam logic [23:0] ST0_RST_MASK = 24'hFFC010;
    localparam logic [23:0] ST1_RST_MASK = 24'hEC6610;

    // On-Chip Memories & External 128 KB (64K x 16) LC321664AM-80 Delay DRAM
    // All RAMs use reset-free synchronous always_ff @(posedge clk) for M10K inference.
    (* ramstyle = "M10K" *) logic [23:0] pram    [0:255];
    (* ramstyle = "M10K" *) logic [31:0] cmem    [0:255];
    (* ramstyle = "M10K" *) logic [23:0] dmem0   [0:255];
    (* ramstyle = "M10K" *) logic [23:0] dmem1   [0:31];
    (* ramstyle = "M10K" *) logic [7:0]  dram_lo [0:65535];
    (* ramstyle = "M10K" *) logic [7:0]  dram_hi [0:65535];

    logic [23:0] pram_q;
    logic [31:0] cmem_q;
    logic [23:0] dmem0_q;
    logic [23:0] dmem1_q;
    logic [15:0] dram_q;

    logic [7:0]  pram_raddr;
    logic        pram_we;
    logic [7:0]  pram_waddr;
    logic [23:0] pram_wdata;

    logic [7:0]  cmem_raddr;
    logic        cmem_we;
    logic [7:0]  cmem_waddr;
    logic [31:0] cmem_wdata;

    logic [7:0]  dmem0_raddr;
    logic        dmem0_we;
    logic [7:0]  dmem0_waddr;
    logic [23:0] dmem0_wdata;

    logic [4:0]  dmem1_raddr;
    logic        dmem1_we;
    logic [4:0]  dmem1_waddr;
    logic [23:0] dmem1_wdata;

    logic [15:0] dram_addr;
    logic        dram_we_lo;
    logic        dram_we_hi;
    logic [15:0] dram_wdata;

    always_ff @(posedge clk) begin
        pram_q <= pram[pram_raddr];
        if (pram_we) pram[pram_waddr] <= pram_wdata;
    end

    always_ff @(posedge clk) begin
        cmem_q <= cmem[cmem_raddr];
        if (cmem_we) cmem[cmem_waddr] <= cmem_wdata;
    end

    always_ff @(posedge clk) begin
        dmem0_q <= dmem0[dmem0_raddr];
        if (dmem0_we) dmem0[dmem0_waddr] <= dmem0_wdata;
    end

    always_ff @(posedge clk) begin
        dmem1_q <= dmem1[dmem1_raddr];
        if (dmem1_we) dmem1[dmem1_waddr] <= dmem1_wdata;
    end

    always_ff @(posedge clk) begin
        dram_q <= {dram_hi[dram_addr], dram_lo[dram_addr]};
        if (dram_we_lo) dram_lo[dram_addr] <= dram_wdata[7:0];
        if (dram_we_hi) dram_hi[dram_addr] <= dram_wdata[15:8];
    end

    // Architectural State Registers
    (* preserve *) logic [23:0]        st0;
    (* preserve *) logic [23:0]        st1;
    (* preserve *) logic [7:0]         pc;
    (* preserve *) logic [7:0]         ca;
    (* preserve *) logic [7:0]         id;
    (* preserve *) logic [7:0]         ba0;
    (* preserve *) logic [4:0]         ba1;
    (* preserve *) logic [7:0]         rptc;
    (* preserve *) logic               halted;
    (* preserve *) logic [1:0]         br_flush;

    (* preserve *) logic [31:0]        aacc;
    (* preserve *) logic signed [51:0] macc;
    (* preserve *) logic signed [51:0] mw;
    (* preserve *) logic [31:0]        creg;
    (* preserve *) logic [23:0]        treg;

    (* preserve *) logic [23:0]        si_reg [0:3];
    (* preserve *) logic [23:0]        so_reg [0:3];

    // External DRAM interface registers (XBA, XOA, XRD, XWR + busy state machine)
    (* preserve *) logic [15:0]        xba;
    (* preserve *) logic [15:0]        xoa;
    (* preserve *) logic [23:0]        xrd;
    (* preserve *) logic [23:0]        xwr;
    (* preserve *) logic [3:0]         xm_busy_cnt;
    (* preserve *) logic               xm_is_rd;
    (* preserve *) logic               xm_is_wr;
    logic [15:0]                       xm_rd_w0;
    logic [7:0]                        xm_rd_b0;

    // Host interface & 16-entry deferred coefficient update FIFO
    logic               pload_n_prev;
    logic               cload_n_prev;
    logic [7:0]         host_in_buf [0:2];
    logic [1:0]         hidx;
    logic [1:0]         pload_stage;
    logic [7:0]         pload_pc;
    logic               expect_sa;
    logic [7:0]         sa_reg;

    (* ramstyle = "logic" *) logic [31:0] upd_fifo [0:15];
    logic [3:0]         upd_head;
    logic [3:0]         upd_tail;
    logic [4:0]         upd_cnt;
    logic               upd_active;

    (* preserve *) logic [7:0]         host_out_buf [0:3];
    logic [1:0]         host_rd_idx;
    logic               host_rd_avail;

    assign host_dout = host_out_buf[host_rd_idx];
    assign empty     = (upd_cnt == 5'd0);

    // Sample sync catcher between ce_12m5 ticks
    logic               sync_pend;
    logic signed [15:0] sync_si_lat [0:3];

    // Sub-cycle counter across the 8 clk cycles between ce_12m5 edges
    logic [2:0]         sub_cyc;

    initial begin
        for (int i = 0; i < 16; i++) upd_fifo[i] = 32'd0;
    end

    // Instruction Decode & Memory Address Generation (from pram_q)
    assign pram_raddr = pc;

    wire [23:0] ins   = pram_q;
    wire [5:0]  fa    = ins[23:18];
    wire [6:0]  fb    = ins[17:11];
    wire        is_c3 = (fa == 6'h3F);

    logic cat1_reads_cmem;
    logic cat1_reads_dmem;
    logic cat1_is_dual_fir;
    logic cat2_reads_cmem;
    logic cat2_writes_cmem;
    logic cat2_reads_dmem;
    logic cat2_writes_dmem;

    always_comb begin
        cat1_reads_cmem  = 1'b0;
        cat1_reads_dmem  = 1'b0;
        cat1_is_dual_fir = 1'b0;
        if (!is_c3) begin
            case (fa)
                6'h03, 6'h05, 6'h09, 6'h0B, 6'h11, 6'h14, 6'h17, 6'h1A,
                6'h23, 6'h25, 6'h2A, 6'h31, 6'h32: begin
                    cat1_reads_dmem = 1'b1;
                end
                6'h04, 6'h06, 6'h0A, 6'h0C, 6'h12, 6'h15, 6'h18, 6'h1B,
                6'h22, 6'h26, 6'h2E, 6'h33, 6'h39: begin
                    cat1_reads_cmem = 1'b1;
                end
                6'h07, 6'h0D, 6'h16, 6'h19, 6'h1C,
                6'h21, 6'h24, 6'h28, 6'h29, 6'h38: begin
                    cat1_reads_cmem = 1'b1;
                    cat1_reads_dmem = 1'b1;
                end
                6'h08: begin
                    cat1_reads_dmem  = 1'b1;
                    cat1_is_dual_fir = 1'b1;
                end
                6'h2C, 6'h2D: begin
                    cat1_reads_cmem  = 1'b1;
                    cat1_reads_dmem  = 1'b1;
                    cat1_is_dual_fir = 1'b1;
                end
                default: ;
            endcase
        end

        cat2_reads_cmem  = !is_c3 && (fb == 7'h31);
        cat2_writes_cmem = !is_c3 && ((fb == 7'h01) || (fb == 7'h05));
        cat2_reads_dmem  = !is_c3 && ((fb == 7'h0C) || (fb[6:2] == 5'b00111) || (fb == 7'h30));
        cat2_writes_dmem = !is_c3 && ((fb == 7'h02) || (fb == 7'h03) || (fb == 7'h04) ||
                                      (fb == 7'h06) || (fb == 7'h07) || (fb == 7'h0D) ||
                                      (fb == 7'h0F) || (fb[6:2] == 5'b00100));
    end

    wire uses_cmem       = cat1_reads_cmem || cat2_reads_cmem || cat2_writes_cmem;
    wire inst_reads_cmem = cat1_reads_cmem || cat2_reads_cmem;
    wire uses_dmem       = cat1_reads_dmem || cat2_reads_dmem || cat2_writes_dmem;

    // SPNU042 Section 4.2.1 Memory X / Memory Y address & post-increment decode
    logic [7:0] cma_calc;
    logic       inc_ca;
    logic [7:0] dma_off;
    logic       dma_is_dir;
    logic       inc_id;

    always_comb begin
        if (ins[10]) begin
            // Memory X = CMEM, Memory Y = DMEM
            if (ins[8]) begin
                cma_calc = ins[7:0];
                inc_ca   = 1'b0;
            end else begin
                cma_calc = ca;
                inc_ca   = ins[7];
            end
            dma_off    = id;
            dma_is_dir = 1'b0;
            inc_id     = ins[9];
        end else begin
            // Memory X = DMEM, Memory Y = CMEM
            if (ins[8]) begin
                dma_off    = ins[7:0];
                dma_is_dir = 1'b1;
                inc_id     = 1'b0;
            end else begin
                dma_off    = id;
                dma_is_dir = 1'b0;
                inc_id     = ins[7];
            end
            cma_calc = ca;
            inc_ca   = ins[9];
        end
    end

    assign cmem_raddr  = cma_calc;
    assign dmem0_raddr = ba0 + dma_off;

    // DMEM1 address: ADDS/AMPY/AMAC/STD1 or (CAS=1 & indirect) use BA1 + ID; else BA0 + off
    wire use_ba1_addr = cat1_is_dual_fir || (!is_c3 && (fb == 7'h0D)) || (st1[21] && !dma_is_dir);
    wire [4:0] dma1_calc = use_ba1_addr ? (ba1 + id[4:0]) : (ba0[4:0] + dma_off[4:0]);
    assign dmem1_raddr = dma1_calc;

    // ALU & MACC Shifters, Rounder, Saturation, and Bus Forwarding (SPNU042)
    wire        st1_sfai = st1[1];
    wire        st1_sfao = st1[2];
    wire        st1_aovm = st1[3];
    wire        st1_movm = st1[5];
    wire [1:0]  st1_sfma = st1[8:7];
    wire [1:0]  st1_sfmo = st1[12:11];
    wire [2:0]  st1_rnd  = st1[17:15];
    wire [1:0]  st1_crm  = st1[19:18];
    wire        st1_dbp  = st1[20];

    // AACC output shifter (SFAO: 0 or +7 logical left)
    wire [31:0] a_out = st1_sfao ? {aacc[24:0], 7'h00} : aacc;

    // MACC accumulation shifter (SFMA: 0, +2, +4, -16)
    logic signed [51:0] macc_sfma;
    always_comb begin
        case (st1_sfma)
            2'd0: macc_sfma = macc;
            2'd1: macc_sfma = {macc[49:0], 2'b00};
            2'd2: macc_sfma = {macc[47:0], 4'b0000};
            2'd3: macc_sfma = {{16{macc[51]}}, macc[51:16]};
        endcase
    end

    // MACC 2-stage pipeline output register `mw` -> Output Shifter (SFMO) -> Output Rounder (RND)
    logic [51:15] mw_shifted;
    logic         mw_ov_shift_c;
    always_comb begin
        case (st1_sfmo)
            2'd0: begin
                mw_shifted    = mw[51:15];
                mw_ov_shift_c = (mw[51:47] != {5{mw[51]}});
            end
            2'd1: begin
                mw_shifted    = mw[49:13];
                mw_ov_shift_c = (mw[51:45] != {7{mw[51]}});
            end
            2'd2: begin
                mw_shifted    = mw[47:11];
                mw_ov_shift_c = (mw[51:43] != {9{mw[51]}});
            end
            2'd3: begin
                mw_shifted    = {{8{mw[51]}}, mw[51:23]};
                mw_ov_shift_c = 1'b0;
            end
        endcase
    end

    logic [51:16] mw_rnd_hi;
    logic [31:0]  rnd_mask32;
    always_comb begin
        case (st1_rnd)
            3'd1: begin // RND 32
                mw_rnd_hi  = mw_shifted[51:16] + {35'd0, mw_shifted[15]};
                rnd_mask32 = 32'hFFFF_FFFF;
            end
            3'd2: begin // RND 24
                mw_rnd_hi  = (mw_shifted[51:16] + 36'h0_0000_0080) & 36'hF_FFFF_FF00;
                rnd_mask32 = 32'hFFFF_FF00;
            end
            3'd3: begin // RND 20
                mw_rnd_hi  = (mw_shifted[51:16] + 36'h0_0000_0800) & 36'hF_FFFF_F000;
                rnd_mask32 = 32'hFFFF_F000;
            end
            3'd4: begin // RND 16
                mw_rnd_hi  = (mw_shifted[51:16] + 36'h0_0000_8000) & 36'hF_FFFF_0000;
                rnd_mask32 = 32'hFFFF_0000;
            end
            default: begin // RND 48 (0, 5..7: no rounding)
                mw_rnd_hi  = mw_shifted[51:16];
                rnd_mask32 = 32'hFFFF_FFFF;
            end
        endcase
    end

    wire mw_ov_round   = (st1_sfmo != 2'd3) && (mw_rnd_hi[51:47] != {5{mw_rnd_hi[51]}});
    wire mw_ov_total_c = mw_ov_shift_c | mw_ov_round;

    wire [31:0] m_out32_c = (st1_movm && mw_ov_total_c)
                          ? (mw[51] ? 32'h8000_0000 : (32'h7FFF_FFFF & rnd_mask32))
                          : mw_rnd_hi[47:16];

    wire [47:0] m_raw48_c = (st1_movm && mw_ov_shift_c)
                          ? (mw[51] ? 48'h8000_0000_0000 : 48'h7FFF_FFFF_FFFF)
                          : mw[47:0];

    (* preserve, dont_merge *) logic        mw_ov_shift;
    (* preserve, dont_merge *) logic        mw_ov_total;
    (* preserve *) logic [31:0]             m_out32;
    (* preserve *) logic [47:0]             m_raw48;
    always_ff @(posedge clk) begin
        if (!ce_12m5 && (sub_cyc == 3'd1)) begin
            mw_ov_shift <= mw_ov_shift_c;
            mw_ov_total <= mw_ov_total_c;
            m_out32     <= m_out32_c;
            m_raw48     <= m_raw48_c;
        end
    end

    // Secondary (Category 2) D-Bus / C-Bus write data & bus precedence forwarding (SPNU042 Sec 4.1)
    logic        cat2_drives_dbus;
    logic [23:0] cat2_d_wdata;
    logic        cat2_drives_cbus;
    logic [31:0] cat2_c_wdata;

    always_comb begin
        cat2_drives_dbus = 1'b0;
        cat2_d_wdata     = 24'd0;
        cat2_drives_cbus = 1'b0;
        cat2_c_wdata     = 32'd0;

        if (!is_c3) begin
            case (fb)
                7'h01: begin cat2_drives_cbus = 1'b1; cat2_c_wdata = a_out; end
                7'h05: begin cat2_drives_cbus = 1'b1; cat2_c_wdata = m_out32; end
                7'h02: begin cat2_drives_dbus = 1'b1; cat2_d_wdata = a_out[31:8]; end
                7'h03: begin cat2_drives_dbus = 1'b1; cat2_d_wdata = m_out32[31:8]; end
                7'h04: begin cat2_drives_dbus = 1'b1; cat2_d_wdata = m_raw48[23:0]; end
                7'h06: begin cat2_drives_dbus = 1'b1; cat2_d_wdata = {m_raw48[47:32], 8'h00}; end
                7'h07: begin cat2_drives_dbus = 1'b1; cat2_d_wdata = m_raw48[31:8]; end
                7'h0F: begin cat2_drives_dbus = 1'b1; cat2_d_wdata = xrd; end
                7'h10, 7'h11, 7'h12, 7'h13: begin
                    cat2_drives_dbus = 1'b1;
                    cat2_d_wdata     = si_reg[fb[1:0]];
                end
                default: ;
            endcase
        end
    end

    wire [23:0] d_bank_q = st1_dbp ? dmem1_q : dmem0_q;
    wire [23:0] d24      = cat2_drives_dbus ? cat2_d_wdata : d_bank_q;

    // Deferred CLOAD update hit & CRM formatting (SPNU042 Fig 3-5, Fig 3-6, Sec 3.7.3)
    wire dsp_exec_active = !halted && (br_flush == 2'd0) && pload_n;
    wire upd_hit_now     = dsp_exec_active && inst_reads_cmem && cload_n &&
                           (upd_cnt != 5'd0) && (upd_active || (cmem_raddr == sa_reg));

    logic [31:0] c_crm_val;
    always_comb begin
        case (st1_crm)
            2'd1:    c_crm_val = {cmem_q[31:16], 16'h0000};
            2'd2:    c_crm_val = {cmem_q[15:0],  16'h0000};
            default: c_crm_val = cmem_q;
        endcase
    end

    wire [31:0] c_val = upd_hit_now      ? upd_fifo[upd_head] :
                        cat2_drives_cbus ? cat2_c_wdata       :
                                           c_crm_val;

    // Time-Multiplexed SINGLE Cyclone V DSP Multiplier (1 DSP Block Total)
    // Computes exact signed 25-bit x signed 32-bit -> signed 57-bit across
    // intermediate 100 MHz clk cycles between 12.5 MHz ce_12m5 pulses.
    logic signed [24:0] mac_d_op;
    logic signed [31:0] mac_c_op;

    always_comb begin
        mac_d_op = {d24[23], d24};
        mac_c_op = $signed(c_val);

        if (!is_c3) begin
            case (fa)
                6'h21, 6'h24: begin // MPY D,C / MAC D,C
                    mac_d_op = $signed({d24[23], d24});
                    mac_c_op = $signed(c_val);
                end
                6'h22, 6'h26: begin // MPY C,A / MAC C,A (B-Bus 24-bit AACC[31:8])
                    mac_d_op = $signed({a_out[31], a_out[31:8]});
                    mac_c_op = $signed(c_val);
                end
                6'h23: begin // MPY CREG,D
                    mac_d_op = $signed({d24[23], d24});
                    mac_c_op = $signed(creg);
                end
                6'h25: begin // MAC A,D (C-Bus 32-bit AACC, D-Bus 24-bit DMEM)
                    mac_d_op = $signed({d24[23], d24});
                    mac_c_op = $signed(a_out);
                end
                6'h28, 6'h29: begin // MPYU D,C / MACU D,C (unsigned 24-bit DMEM)
                    mac_d_op = $signed({1'b0, d24});
                    mac_c_op = $signed(c_val);
                end
                6'h2A: begin // MACU A,D (C-Bus 32-bit AACC, unsigned 24-bit DMEM)
                    mac_d_op = $signed({1'b0, d24});
                    mac_c_op = $signed(a_out);
                end
                6'h2C, 6'h2D, 6'h2E: begin // AMPY / AMAC / MACS (SFMI=1 25-bit AACC[31:7])
                    mac_d_op = $signed(a_out[31:7]);
                    mac_c_op = $signed(c_val);
                end
                default: ;
            endcase
        end
    end

    (* preserve *) logic signed [24:0] mac_d_reg;
    (* preserve *) logic signed [31:0] mac_c_reg;
    (* preserve *) logic [31:0]        alu_c_reg;
    (* preserve *) logic [23:0]        alu_d24_reg;
    (* preserve *) logic signed [31:0] alu_fir_reg;
    (* preserve *) logic               upd_hit_reg;
    (* preserve *) logic [31:0]        upd_val_reg;
    (* preserve *) logic [7:0]         cma_reg;
    (* preserve *) logic [7:0]         dma0_reg;
    (* preserve *) logic [4:0]         dma1_reg;
    (* preserve *) logic [31:0]        cat2_c_reg;
    (* preserve *) logic [23:0]        cat2_d_reg;
    logic signed [24:0] mul_a;
    logic signed [16:0] mul_b;
    logic signed [41:0] mul_p;
    logic signed [34:0] prod_lo_hi;
    logic signed [51:0] prod52;

    wire signed [31:0] fir_sum_c = $signed({dmem0_q[23], dmem0_q, 7'h00}) +
                                   $signed({dmem1_q[23], dmem1_q, 7'h00});

    // Dedicated single-multiplier block -> infers 1 Cyclone V 27x27 DSP block
    always_ff @(posedge clk) begin
        if (!ce_12m5 && (sub_cyc == 3'd2)) begin
            mac_d_reg   <= mac_d_op;
            mac_c_reg   <= mac_c_op;
            alu_c_reg   <= c_val;
            alu_d24_reg <= d24;
            alu_fir_reg <= fir_sum_c;
            upd_hit_reg <= upd_hit_now;
            upd_val_reg <= upd_fifo[upd_head];
            cma_reg     <= cmem_raddr;
            dma0_reg    <= dmem0_raddr;
            dma1_reg    <= dmem1_raddr;
            cat2_c_reg  <= cat2_c_wdata;
            cat2_d_reg  <= cat2_d_wdata;
        end
        mul_p <= mul_a * mul_b;
    end

    wire signed [49:0] p50_comb =
        $signed({mul_p[40:0], 9'd0}) +
        $signed({{15{prod_lo_hi[34]}}, prod_lo_hi});

    // External DRAM Address & Busy Cycle Count (SPNU042 Table 3-16 / 3-18 / 3-19)
    wire st0_word = st0[14];
    wire st0_sel  = st0[15];
    wire st0_sram = st0[21];

    logic [3:0] xm_req_cycles;
    always_comb begin
        if (st0_sram) begin
            xm_req_cycles = st0_word ? 4'd15 : 4'd11;
        end else begin
            case ({st0_word, st0_sel})
                2'b01: xm_req_cycles = 4'd6;  // 16-bit data, 8-bit port: 2*(2+1) = 6 cycles
                2'b11: xm_req_cycles = 4'd8;  // 24-bit data, 8-bit port: 2*(3+1) = 8 cycles
                2'b00: xm_req_cycles = 4'd10; // 16-bit data, 4-bit port: 2*(4+1) = 10 cycles
                2'b10: xm_req_cycles = 4'd14; // 24-bit data, 4-bit port: 2*(6+1) = 14 cycles
            endcase
        end
    end

    logic [15:0] xm_sum;
    always_ff @(posedge clk) begin
        xm_sum <= xba + xoa;
    end
    wire [15:0] xm_waddr0 = st0_word ? {xm_sum[14:0], 1'b0} : xm_sum;
    wire [15:0] xm_waddr1 = {xm_sum[14:0], 1'b1};

    always_ff @(posedge clk) begin
        dram_we_lo <= 1'b0;
        dram_we_hi <= 1'b0;
        if (!ce_12m5 && (sub_cyc == 3'd1)) begin
            dram_addr  <= xm_waddr0;
            dram_wdata <= xwr[23:8];
            if ((xm_busy_cnt != 4'd0) && xm_is_wr) begin
                dram_we_lo <= 1'b1;
                dram_we_hi <= 1'b1;
            end
        end else if (!ce_12m5 && (sub_cyc == 3'd2)) begin
            dram_addr  <= xm_waddr1;
            dram_wdata <= {8'h00, xwr[7:0]};
            if ((xm_busy_cnt != 4'd0) && xm_is_wr && st0_word) begin
                dram_we_lo <= 1'b1;
            end
        end
    end

    // Combinational Write-Port Multiplexers for PRAM, CMEM, DMEM0, DMEM1
    always_comb begin
        pram_we    = 1'b0;
        pram_waddr = pload_pc;
        pram_wdata = {host_in_buf[0], host_in_buf[1], host_din};

        if (!rst && host_wr && !pload_n && cload_n && (hidx == 2'd2) && (pload_stage == 2'd2)) begin
            pram_we = 1'b1;
        end
    end

    always_comb begin
        cmem_we    = 1'b0;
        cmem_waddr = cma_reg;
        cmem_wdata = cat2_c_reg;

        if (!rst) begin
            if (!pload_n && !cload_n && host_wr && (hidx == 2'd3)) begin
                cmem_we    = 1'b1;
                cmem_waddr = ca;
                cmem_wdata = {host_in_buf[0], host_in_buf[1], host_in_buf[2], host_din};
            end else if (ce_12m5 && dsp_exec_active) begin
                if (upd_hit_reg) begin
                    cmem_we    = 1'b1;
                    cmem_waddr = cma_reg;
                    cmem_wdata = upd_val_reg;
                end else if (cat2_writes_cmem) begin
                    cmem_we    = 1'b1;
                    cmem_waddr = cma_reg;
                    cmem_wdata = cat2_c_reg;
                end
            end
        end
    end

    always_comb begin
        dmem0_we    = 1'b0;
        dmem0_waddr = dma0_reg;
        dmem0_wdata = cat2_d_reg;

        dmem1_we    = 1'b0;
        dmem1_waddr = dma1_reg;
        dmem1_wdata = (fb == 7'h0D) ? treg : cat2_d_reg;

        if (!rst && ce_12m5 && dsp_exec_active && cat2_writes_dmem) begin
            if (fb == 7'h0D) begin
                dmem1_we = 1'b1; // STD1 always writes DMEM1
            end else if (st1_dbp) begin
                dmem1_we = 1'b1;
            end else begin
                dmem0_we = 1'b1;
            end
        end
    end

    // ALU Add / Sub Saturation Helpers
    function automatic logic [32:0] alu_add_sat(
        input logic [31:0] op_a,
        input logic [31:0] op_b,
        input logic        sat_en
    );
        logic [31:0] s;
        logic        ov;
        begin
            s  = op_a + op_b;
            ov = ~(op_a[31] ^ op_b[31]) & (op_a[31] ^ s[31]);
            if (ov && sat_en)
                alu_add_sat = {1'b1, op_a[31] ? 32'h8000_0000 : 32'h7FFF_FFFF};
            else
                alu_add_sat = {ov, s};
        end
    endfunction

    function automatic logic [32:0] alu_sub_sat(
        input logic [31:0] op_a,
        input logic [31:0] op_b,
        input logic        sat_en
    );
        logic [31:0] d;
        logic        ov;
        begin
            d  = op_a - op_b;
            ov = (op_a[31] ^ op_b[31]) & (op_a[31] ^ d[31]);
            if (ov && sat_en)
                alu_sub_sat = {1'b1, op_a[31] ? 32'h8000_0000 : 32'h7FFF_FFFF};
            else
                alu_sub_sat = {ov, d};
        end
    endfunction

    // Combinational Helpers for Single-Cycle Commit & Audio Frame Sync
    wire               sync_now   = sample_sync | sync_pend;
    wire signed [15:0] sync_s0    = sample_sync ? si_reverb : sync_si_lat[0];
    wire signed [15:0] sync_s1    = sample_sync ? si_chorus : sync_si_lat[1];
    wire signed [15:0] sync_s2    = sample_sync ? si_left   : sync_si_lat[2];
    wire signed [15:0] sync_s3    = sample_sync ? si_right  : sync_si_lat[3];
    wire               repeatable = !is_c3;
    wire [7:0]         br_tpc     = ins[7:0];
    wire [23:0]        dim_sv      = si_reg[fb[1:0]];
    wire [31:0]        alu_d_sfai  = st1_sfai ? {alu_d24_reg[23], alu_d24_reg, 7'h00} : {alu_d24_reg, 8'h00};
    wire signed [31:0] fir_sum     = alu_fir_reg;

    logic        took_br;
    logic [32:0] alu_res;
    logic [15:0] next_so2_hi;
    logic [15:0] next_so3_hi;

    always_comb begin
        took_br = 1'b0;
        if (is_c3) begin
            case (fb)
                7'h48: took_br = 1'b1;
                7'h50: took_br = (!aacc[31] && (aacc != 32'd0));
                7'h58: took_br = aacc[31];
                7'h60: took_br = (aacc != 32'd0);
                7'h68: took_br = (aacc == 32'd0);
                7'h70: took_br = 1'b0;
                7'h78: took_br = st1[0];
                default: ;
            endcase
        end

        alu_res = 33'd0;
        if (!is_c3) begin
            case (fa)
                6'h03: alu_res = alu_add_sat(alu_d_sfai, a_out,     st1_aovm);
                6'h04: alu_res = alu_add_sat(alu_c_reg,  a_out,     st1_aovm);
                6'h05: alu_res = alu_add_sat(alu_d_sfai, m_out32,   st1_aovm);
                6'h06: alu_res = alu_add_sat(alu_c_reg,  m_out32,   st1_aovm);
                6'h07: alu_res = alu_add_sat(alu_d_sfai, alu_c_reg, st1_aovm);
                6'h09: alu_res = alu_sub_sat(alu_d_sfai, a_out,     st1_aovm);
                6'h0A: alu_res = alu_sub_sat(alu_c_reg,  a_out,     st1_aovm);
                6'h0B: alu_res = alu_sub_sat(alu_d_sfai, m_out32,   st1_aovm);
                6'h0C: alu_res = alu_sub_sat(alu_c_reg,  m_out32,   st1_aovm);
                6'h0D: alu_res = alu_sub_sat(alu_d_sfai, alu_c_reg, st1_aovm);
                default: ;
            endcase
        end

        next_so2_hi = so_reg[2][23:8];
        next_so3_hi = so_reg[3][23:8];
        if (dsp_exec_active && !is_c3) begin
            case (fb)
                7'h1E: next_so2_hi = alu_d24_reg[23:8];
                7'h1F: next_so3_hi = alu_d24_reg[23:8];
                7'h22: next_so2_hi = m_out32[31:16];
                7'h23: next_so3_hi = m_out32[31:16];
                7'h26: next_so2_hi = m_raw48[23:8];
                7'h27: next_so3_hi = m_raw48[23:8];
                default: ;
            endcase
        end
    end

    // Main Sequential State Machine (100 MHz clk + 12.5 MHz ce_12m5)
    always_ff @(posedge clk) begin : proc_main
        if (rst) begin
            st0           <= st0 & ST0_RST_MASK;
            st1           <= st1 & ST1_RST_MASK;
            pc            <= 8'd0;
            ca            <= 8'd0;
            id            <= 8'd0;
            ba0           <= 8'd0;
            ba1           <= 5'd0;
            rptc          <= 8'd0;
            halted        <= 1'b1;
            br_flush      <= 2'd0;

            aacc          <= 32'd0;
            macc          <= 52'sd0;
            mw            <= 52'sd0;
            creg          <= 32'd0;
            treg          <= 24'd0;

            for (int k = 0; k < 4; k++) begin
                si_reg[k]       <= 24'd0;
                so_reg[k]       <= 24'd0;
                sync_si_lat[k]  <= 16'sd0;
                host_out_buf[k] <= 8'h00;
            end
            so_left       <= 16'sd0;
            so_right      <= 16'sd0;
            so_valid      <= 1'b0;

            xba           <= 16'd0;
            xoa           <= 16'd0;
            xrd           <= 24'd0;
            xwr           <= 24'd0;
            xm_busy_cnt   <= 4'd0;
            xm_is_rd      <= 1'b0;
            xm_is_wr      <= 1'b0;
            xm_rd_w0      <= 16'd0;
            xm_rd_b0      <= 8'd0;

            pload_n_prev  <= 1'b1;
            cload_n_prev  <= 1'b1;
            for (int b = 0; b < 3; b++) host_in_buf[b] <= 8'h00;
            hidx          <= 2'd0;
            pload_stage   <= 2'd0;
            pload_pc      <= 8'd0;
            expect_sa     <= 1'b0;
            sa_reg        <= 8'd0;
            upd_head      <= 4'd0;
            upd_tail      <= 4'd0;
            upd_cnt       <= 5'd0;
            upd_active    <= 1'b0;
            host_rd_idx   <= 2'd0;
            host_rd_avail <= 1'b0;

            sync_pend     <= 1'b0;
            sub_cyc       <= 3'd0;
            mul_a         <= 25'sd0;
            mul_b         <= 17'sd0;
            prod_lo_hi    <= 35'sd0;
            prod52        <= 52'sd0;
        end else begin
            so_valid     <= 1'b0;
            pload_n_prev <= pload_n;
            cload_n_prev <= cload_n;

            // Catch sample_sync & input samples on any 100 MHz clk edge
            if (sample_sync) begin
                sync_pend      <= 1'b1;
                sync_si_lat[0] <= si_reverb;
                sync_si_lat[1] <= si_chorus;
                sync_si_lat[2] <= si_left;
                sync_si_lat[3] <= si_right;
            end

            // Host /PLOAD & /CLOAD Edge Resets and Byte Streaming
            if (pload_n_prev && !pload_n) begin
                hidx        <= 2'd0;
                pload_stage <= 2'd0;
                pload_pc    <= 8'd0;
                pc          <= 8'd0;
                ca          <= 8'd0;
                rptc        <= 8'd0;
                halted      <= 1'b1;
            end

            if (cload_n_prev && !cload_n) begin
                hidx       <= 2'd0;
                expect_sa  <= pload_n;
                upd_head   <= 4'd0;
                upd_tail   <= 4'd0;
                upd_cnt    <= 5'd0;
                upd_active <= 1'b0;
                if (!pload_n)
                    ca <= 8'd0;
            end

            if (!pload_n_prev && pload_n) begin
                hidx   <= 2'd0;
                ca     <= 8'd0;
                pc     <= 8'd0;
                halted <= 1'b1;
            end

            if (host_wr) begin
                if (!pload_n && cload_n) begin
                    if (hidx < 2'd2) begin
                        host_in_buf[hidx] <= host_din;
                        hidx              <= hidx + 2'd1;
                    end else begin
                        hidx <= 2'd0;
                        if (pload_stage == 2'd0) begin
                            st0         <= {host_in_buf[0], host_in_buf[1], host_din};
                            pload_stage <= 2'd1;
                        end else if (pload_stage == 2'd1) begin
                            st1         <= {host_in_buf[0], host_in_buf[1], host_din};
                            pload_stage <= 2'd2;
                            pload_pc    <= 8'd0;
                        end else begin
                            pload_pc    <= pload_pc + 8'd1;
                        end
                    end
                end else if (!pload_n && !cload_n) begin
                    if (hidx < 2'd3) begin
                        host_in_buf[hidx] <= host_din;
                        hidx              <= hidx + 2'd1;
                    end else begin
                        hidx <= 2'd0;
                        ca   <= ca + 8'd1;
                    end
                end else if (pload_n && !cload_n) begin
                    if (expect_sa) begin
                        sa_reg    <= host_din;
                        expect_sa <= 1'b0;
                        hidx      <= 2'd0;
                    end else if (hidx < 2'd3) begin
                        host_in_buf[hidx] <= host_din;
                        hidx              <= hidx + 2'd1;
                    end else begin
                        hidx <= 2'd0;
                        if (upd_cnt < 5'd16) begin
                            upd_fifo[upd_tail] <= {host_in_buf[0], host_in_buf[1], host_in_buf[2], host_din};
                            upd_tail           <= upd_tail + 4'd1;
                            upd_cnt            <= upd_cnt + 5'd1;
                        end
                    end
                end
            end

            if (host_rd && host_rd_avail) begin
                if (host_rd_idx == 2'd3) begin
                    host_rd_idx   <= 2'd0;
                    host_rd_avail <= 1'b0;
                end else begin
                    host_rd_idx <= host_rd_idx + 2'd1;
                end
            end

            // Intermediate 100 MHz Sub-Cycle Time-Multiplexed Multiplier & DRAM
            if (!ce_12m5) begin
                if (sub_cyc != 3'd7)
                    sub_cyc <= sub_cyc + 3'd1;

                case (sub_cyc)
                    3'd3: begin
                        mul_a    <= mac_d_reg;
                        mul_b    <= $signed({1'b0, mac_c_reg[15:0]});
                        xm_rd_w0 <= dram_q;
                    end
                    3'd4: begin
                        mul_a    <= mac_d_reg;
                        mul_b    <= $signed({mac_c_reg[31], mac_c_reg[31:16]});
                        xm_rd_b0 <= dram_q[7:0];
                    end
                    3'd5: begin
                        prod_lo_hi <= mul_p[41:7];
                    end
                    3'd6: begin
                        prod52 <= {{2{p50_comb[49]}}, p50_comb};
                    end
                    default: ;
                endcase
            end else begin
                // 12.500 MHz (ce_12m5) Single-Cycle DSP Instruction Commit
                sub_cyc <= 3'd0;

                // External 128 KB DRAM busy countdown & XRD latch completion
                if (xm_busy_cnt != 4'd0) begin
                    xm_busy_cnt <= xm_busy_cnt - 4'd1;
                    if (xm_busy_cnt == 4'd1) begin
                        if (xm_is_rd)
                            xrd <= st0_word ? {xm_rd_w0, xm_rd_b0} : {xm_rd_w0, 8'h00};
                        xm_is_rd <= 1'b0;
                        xm_is_wr <= 1'b0;
                    end
                end

                // Branch flush pipeline cycles (3 cycles total on taken branch)
                if (!halted && pload_n && (br_flush != 2'd0)) begin
                    br_flush <= br_flush - 2'd1;
                end else if (dsp_exec_active) begin
                    // Default 2-stage MACC pipeline advance: mw <= macc
                    mw <= macc;

                    // Deferred CLOAD FIFO pop when matched
                    if (upd_hit_reg) begin
                        upd_head   <= upd_head + 4'd1;
                        upd_cnt    <= upd_cnt - 5'd1;
                        upd_active <= (upd_cnt > 5'd1);
                    end

                    if (is_c3) begin
                        // Category 3: Immediate & Branch instructions
                        rptc <= 8'd0;
                        case (fb)
                            7'h00, 7'h08: halted <= 1'b1;   // IDLE
                            7'h10:        rptc   <= ins[7:0]; // RPTK
                            7'h18:        ca     <= ins[7:0]; // LCAK
                            7'h20:        id     <= ins[7:0]; // LIRK
                            7'h28:        ba0    <= ins[7:0]; // LBRK
                            7'h40: begin                      // LCAC
                                if (!aacc[31])
                                    ca <= ins[7:0];
                            end
                            7'h78: begin                      // BV
                                if (st1[0])
                                    st1[0] <= 1'b0;
                            end
                            default: ;
                        endcase
                    end else begin
                        // Category 1 (Primary ALU / MAC / External RAM)
                        case (fa)
                            6'h00: ; // NOP1
                            6'h01: begin // ABS
                                if (a_out == 32'h8000_0000) begin
                                    st1[0] <= 1'b1;
                                    aacc   <= st1_aovm ? 32'h7FFF_FFFF : 32'h8000_0000;
                                end else if (a_out[31]) begin
                                    aacc <= 32'd0 - a_out;
                                end else begin
                                    aacc <= a_out;
                                end
                            end
                            6'h02: begin // NEG
                                if (a_out == 32'h8000_0000) begin
                                    st1[0] <= 1'b1;
                                    aacc   <= st1_aovm ? 32'h7FFF_FFFF : 32'h8000_0000;
                                end else begin
                                    aacc <= 32'd0 - a_out;
                                end
                            end
                            6'h03, 6'h04, 6'h07,
                            6'h09, 6'h0A, 6'h0D: begin // ADD/SUB D/C, A/C
                                aacc <= alu_res[31:0];
                                if (alu_res[32]) st1[0] <= 1'b1;
                            end
                            6'h05, 6'h06,
                            6'h0B, 6'h0C: begin // ADD/SUB D/C, M
                                aacc <= alu_res[31:0];
                                if (alu_res[32]) st1[0] <= 1'b1;
                                if (mw_ov_total) st1[6] <= 1'b1;
                            end
                            6'h08: begin // ADDS
                                aacc <= fir_sum;
                            end
                            6'h10: aacc <= 32'd0;                  // ZACC
                            6'h11: aacc <= alu_d_sfai;             // LACD
                            6'h12: aacc <= alu_c_reg;              // LACC
                            6'h13: aacc <= ~a_out;                 // CMPL
                            6'h14: aacc <= alu_d_sfai & a_out;     // AND D, A
                            6'h15: aacc <= alu_c_reg  & a_out;     // AND C, A
                            6'h16: aacc <= alu_d_sfai & alu_c_reg; // AND D, C
                            6'h17: aacc <= alu_d_sfai | a_out;     // OR  D, A
                            6'h18: aacc <= alu_c_reg  | a_out;     // OR  C, A
                            6'h19: aacc <= alu_d_sfai | alu_c_reg; // OR  D, C
                            6'h1A: aacc <= alu_d_sfai ^ a_out;     // XOR D, A
                            6'h1B: aacc <= alu_c_reg  ^ a_out;     // XOR C, A
                            6'h1C: aacc <= alu_d_sfai ^ alu_c_reg; // XOR D, C

                            6'h21, 6'h22, 6'h28: begin // MPY D,C / MPY C,A / MPYU D,C
                                creg <= alu_c_reg;
                                macc <= prod52;
                            end
                            6'h23: begin // MPY CREG, D
                                macc <= prod52;
                            end
                            6'h24, 6'h26, 6'h29, 6'h2E: begin // MAC D,C / MAC C,A / MACU D,C / MACS
                                creg <= alu_c_reg;
                                macc <= prod52 + macc_sfma;
                            end
                            6'h25, 6'h2A: begin // MAC A,D / MACU A,D
                                creg <= a_out;
                                macc <= prod52 + macc_sfma;
                            end
                            6'h2C: begin // AMPY
                                creg <= alu_c_reg;
                                macc <= prod52;
                                aacc <= fir_sum;
                            end
                            6'h2D: begin // AMAC
                                creg <= alu_c_reg;
                                macc <= prod52 + macc_sfma;
                                aacc <= fir_sum;
                            end

                            // Direct MACC load instructions (Class 1: update both macc & mw)
                            6'h30: begin // ZMAC
                                macc <= 52'sd0;
                                mw   <= 52'sd0;
                            end
                            6'h31: begin // LMHD
                                macc <= $signed({{4{alu_d24_reg[23]}}, alu_d24_reg, 24'd0});
                                mw   <= $signed({{4{alu_d24_reg[23]}}, alu_d24_reg, 24'd0});
                            end
                            6'h32: begin // LMLD
                                macc <= $signed({macc[51:24], alu_d24_reg});
                                mw   <= $signed({macc[51:24], alu_d24_reg});
                            end
                            6'h33: begin // LMHC
                                macc <= $signed({{4{alu_c_reg[31]}}, alu_c_reg, 16'd0});
                                mw   <= $signed({{4{alu_c_reg[31]}}, alu_c_reg, 16'd0});
                            end

                            // Pipelined MACC 1-bit shifts (Class 3: update macc, mw gets old macc)
                            6'h34: begin // SFML
                                macc <= $signed({macc[51], macc[49:0], 1'b0});
                            end
                            6'h35: begin // SFMR
                                macc <= $signed({macc[51], macc[51:1]});
                            end

                            // External 128 KB Delay DRAM WRE / RDE (ignored while DRAM busy)
                            6'h38: begin // WRE
                                if (xm_busy_cnt == 4'd0) begin
                                    xwr         <= alu_d24_reg;
                                    xoa         <= alu_c_reg[15:0];
                                    xm_busy_cnt <= xm_req_cycles - 4'd1;
                                    xm_is_wr    <= 1'b1;
                                    xm_is_rd    <= 1'b0;
                                end
                            end
                            6'h39: begin // RDE
                                if (xm_busy_cnt == 4'd0) begin
                                    xoa         <= alu_c_reg[15:0];
                                    xm_busy_cnt <= xm_req_cycles - 4'd1;
                                    xm_is_rd    <= 1'b1;
                                    xm_is_wr    <= 1'b0;
                                end
                            end
                            default: ;
                        endcase

                        // Category 2 (Secondary Data Transfer / I/O / Mode)
                        case (fb)
                            7'h00: ; // NOP2
                            7'h01, 7'h02, 7'h0D, 7'h0F,
                            7'h10, 7'h11, 7'h12, 7'h13: ; // Handled via CMEM/DMEM write mux
                            7'h03, 7'h05: begin // SMHD / SMHC
                                if (mw_ov_total) st1[6] <= 1'b1;
                            end
                            7'h04, 7'h06, 7'h07: begin // SMLD / SLMH / SLML
                                if (mw_ov_shift) st1[6] <= 1'b1;
                            end
                            7'h08: ca <= a_out[31:24]; // LCAA
                            7'h09: id <= a_out[31:24]; // LIRA
                            7'h0C: treg <= dmem0_q;    // LD0T
                            7'h0E: begin               // REF (3 cycles total)
                                if (xm_busy_cnt == 4'd0) begin
                                    xm_busy_cnt <= 4'd2;
                                    xm_is_rd    <= 1'b0;
                                    xm_is_wr    <= 1'b0;
                                end
                            end
                            7'h14, 7'h15, 7'h16, 7'h17: begin // DIMH 0..3
                                macc <= $signed({{4{dim_sv[23]}}, dim_sv, 24'd0});
                                mw   <= $signed({{4{dim_sv[23]}}, dim_sv, 24'd0});
                            end
                            7'h18, 7'h19, 7'h1A, 7'h1B: begin // DIML 0..3
                                macc <= $signed({macc[51:24], dim_sv});
                                mw   <= $signed({macc[51:24], dim_sv});
                            end
                            7'h1C, 7'h1D, 7'h1E, 7'h1F: begin // DOS 0..3
                                so_reg[fb[1:0]] <= alu_d24_reg;
                            end
                            7'h20, 7'h21, 7'h22, 7'h23: begin // DOMH 0..3
                                so_reg[fb[1:0]] <= m_out32[31:8];
                                if (mw_ov_total) st1[6] <= 1'b1;
                            end
                            7'h24, 7'h25, 7'h26, 7'h27: begin // DOML 0..3
                                so_reg[fb[1:0]] <= m_raw48[23:0];
                                if (mw_ov_shift) st1[6] <= 1'b1;
                            end
                            7'h30: begin // LPD
                                if (!host_rd_avail) begin
                                    host_out_buf[0] <= alu_d24_reg[23:16];
                                    host_out_buf[1] <= alu_d24_reg[15:8];
                                    host_out_buf[2] <= alu_d24_reg[7:0];
                                    host_out_buf[3] <= 8'h00;
                                    host_rd_idx     <= 2'd0;
                                    host_rd_avail   <= 1'b1;
                                end
                            end
                            7'h31: begin // LPC
                                if (!host_rd_avail) begin
                                    host_out_buf[0] <= alu_c_reg[31:24];
                                    host_out_buf[1] <= alu_c_reg[23:16];
                                    host_out_buf[2] <= alu_c_reg[15:8];
                                    host_out_buf[3] <= alu_c_reg[7:0];
                                    host_rd_idx     <= 2'd0;
                                    host_rd_avail   <= 1'b1;
                                end
                            end
                            7'h38: st1[0] <= 1'b0; // RAOV
                            7'h3A: st1[6] <= 1'b0; // RMOV
                            7'h3C: st1[3] <= 1'b0; // RAOM
                            7'h3D: st1[3] <= 1'b1; // SAOM
                            7'h40: st1[5] <= 1'b0; // RMOM
                            7'h41: st1[5] <= 1'b1; // SMOM
                            7'h42: begin           // INCD
                                ba0    <= ba0 - 8'd1;
                                ba1    <= ba1 + 5'd1;
                                st1[0] <= 1'b0;
                                st1[6] <= 1'b0;
                            end
                            7'h44, 7'h45: st1[20]    <= fb[0];   // LDPK
                            7'h48, 7'h49,
                            7'h4A, 7'h4B: st1[19:18] <= fb[1:0]; // SCRM
                            7'h50, 7'h51: st1[2]     <= fb[0];   // SFAO
                            7'h54, 7'h55: st1[1]     <= fb[0];   // SFAI
                            7'h58, 7'h59,
                            7'h5A, 7'h5B: st1[8:7]   <= fb[1:0]; // SFMA
                            7'h60, 7'h61,
                            7'h62, 7'h63: st1[12:11] <= fb[1:0]; // SFMO
                            7'h68, 7'h69,
                            7'h6A, 7'h6B,
                            7'h6C, 7'h6D,
                            7'h6E, 7'h6F: st1[17:15] <= fb[2:0]; // RND
                            default: ;
                        endcase

                        // Post-increment CA and ID after instruction execution
                        if (uses_cmem && inc_ca)
                            ca <= ca + 8'd1;
                        if (uses_dmem && inc_id)
                            id <= id + 8'd1;
                    end

                    // Advance PC / Repeat Counter / Branch Flush
                    if (took_br) begin
                        pc       <= br_tpc;
                        br_flush <= 2'd2;
                    end else if (repeatable && (rptc != 8'd0)) begin
                        rptc <= rptc - 8'd1;
                    end else begin
                        pc <= pc + 8'd1;
                    end
                end

                // Audio Serial Frame Synchronization (sample_sync)
                if (sync_now) begin
                    sync_pend <= 1'b0;

                    si_reg[0] <= {sync_s0, 8'h00};
                    si_reg[1] <= {sync_s1, 8'h00};
                    si_reg[2] <= {sync_s2, 8'h00};
                    si_reg[3] <= {sync_s3, 8'h00};

                    if (st0[13]) begin
                        // CNS=1 suppresses right channel
                        so_left  <= $signed(next_so2_hi);
                        so_right <= 16'sd0;
                    end else begin
                        so_left  <= $signed(next_so2_hi);
                        so_right <= $signed(next_so3_hi);
                    end
                    so_valid <= 1'b1;

                    if (pload_n) begin
                        if (!st0[0]) begin
                            ba0 <= ba0 - 8'd1;
                            ba1 <= ba1 + 5'd1;
                        end
                        xba      <= xba - 16'd1;
                        ca       <= 8'd0;
                        id       <= 8'd0;
                        rptc     <= 8'd0;
                        st1[0]   <= 1'b0;
                        st1[6]   <= 1'b0;
                        pc       <= 8'd0;
                        br_flush <= 2'd0;
                        halted   <= 1'b0;
                    end else begin
                        halted   <= 1'b1;
                    end
                end
            end
        end
    end

endmodule
