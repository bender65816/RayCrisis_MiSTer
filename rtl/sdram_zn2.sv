// SPDX-License-Identifier: GPL-2.0-or-later
// 100.000 MHz CL2 4-bank open-page SDR SDRAM controller for Sony ZN-2:
// - Banks 0 & 1: 4 MB Main DRAM (0x000000..0x3FFFFF, Row = addr[20:9], Col = addr[8:1])
// - Bank 2:      512 KB BIOS ROM (Row = addr[18:9], Col = addr[8:1])
// Timing at 100 MHz (10 ns): CL = 2, tRCD = 2, tRP = 2, tRAS = 5, tWR = 2, tRFC = 7, tREFI = 7.8 us (780 clks).

module sdram_zn2 (
    input  logic        clk_100m,
    input  logic        clk_50m,
    input  logic        init,

    inout  wire  [15:0] SDRAM_DQ,
    output logic [12:0] SDRAM_A,
    output logic        SDRAM_DQML,
    output logic        SDRAM_DQMH,
    output logic  [1:0] SDRAM_BA,
    output logic        SDRAM_nCS,
    output logic        SDRAM_nWE,
    output logic        SDRAM_nRAS,
    output logic        SDRAM_nCAS,
    output logic        SDRAM_CKE,

    input  logic        ram_refresh,
    input  logic [31:0] ram_dataWrite,
    output logic [31:0] ram_dataRead32,
    input  logic [24:0] ram_Adr,
    input  logic  [1:0] ram_cntDMA,
    input  logic  [3:0] ram_be,
    input  logic        ram_rnw,
    input  logic        ram_ena,
    input  logic        ram_dma,
    input  logic        ram_cache,
    output logic        ram_done,

    input  logic [22:0] ram_dmafifo_adr,
    input  logic [31:0] ram_dmafifo_data,
    input  logic        ram_dmafifo_empty,
    output logic        ram_dmafifo_read,

    output logic  [3:0] cache_wr,
    output logic [31:0] cache_data,
    output logic  [7:0] cache_addr,

    output logic        dma_wr,
    output logic        dma_reqprocessed,
    output logic [31:0] dma_data,

    input  logic        bios_wr,
    input  logic [17:0] bios_addr,
    input  logic [15:0] bios_data
);

    // SDR SDRAM commands: {nCS, nRAS, nCAS, nWE}
    localparam logic [3:0] CMD_NOP   = 4'b0111;
    localparam logic [3:0] CMD_ACT   = 4'b0011;
    localparam logic [3:0] CMD_READ  = 4'b0101;
    localparam logic [3:0] CMD_WRITE = 4'b0100;
    localparam logic [3:0] CMD_PRE   = 4'b0010;
    localparam logic [3:0] CMD_REF   = 4'b0001;
    localparam logic [3:0] CMD_MRS   = 4'b0000;

    // Mode Register: Write-Burst=Single(A9=1), CL=2(A6:4=010), Sequential(A3=0), BL=1(A2:0=000)
    localparam logic [12:0] MODE_REG = 13'b000_1_00_010_0_000;

    localparam logic [13:0] INIT_PAUSE_CLKS = 14'd10000; // 100 us at 100 MHz
    localparam logic  [9:0] REFRESH_PERIOD  = 10'd780;   // 7.8 us at 100 MHz

    typedef enum logic [3:0] {
        ST_INIT_WAIT,
        ST_INIT_PRE,
        ST_INIT_REF,
        ST_INIT_MRS,
        ST_IDLE,
        ST_PRE_WAIT,
        ST_ACT_ISSUE,
        ST_ACT_WAIT,
        ST_READ_STREAM,
        ST_WRITE_LO,
        ST_WRITE_HI,
        ST_REF_PRE_WAIT,
        ST_REF_WAIT
    } state_t;

    typedef enum logic [1:0] {
        REQ_CPU_SINGLE = 2'd0,
        REQ_ICACHE     = 2'd1,
        REQ_DMA_RD     = 2'd2,
        REQ_DMA_FIFO   = 2'd3
    } req_kind_t;

    typedef enum logic [1:0] {
        RSP_CPU_RD = 2'd0,
        RSP_CPU_WR = 2'd1,
        RSP_DMA_RD = 2'd2
    } rsp_kind_t;

    // Pad registers & pure wire-only core-to-pad staging registers
    logic [15:0] sdram_dq_out;
    logic        sdram_dq_oe;
    logic [15:0] dq_in;

    (* preserve, dont_merge *) logic  [3:0] pad_cmd;
    (* preserve, dont_merge *) logic  [1:0] pad_ba;
    (* preserve, dont_merge *) logic [12:0] pad_a;
    (* preserve, dont_merge *) logic        pad_dqml;
    (* preserve, dont_merge *) logic        pad_dqmh;
    (* preserve, dont_merge *) logic [15:0] pad_dq_out;
    (* preserve, dont_merge *) logic        pad_dq_oe;

    assign SDRAM_DQ = sdram_dq_oe ? sdram_dq_out : 16'hZZZZ;

    // 50 MHz / 100 MHz synchronous 1:2 phase detection
    logic clk50_tog;
    logic clk50_tog_d;
    wire  clk50_sample = (clk50_tog != clk50_tog_d);

    // 4-bank open-page tracking
    logic  [3:0] bank_open;
    logic [12:0] open_row [4];
    logic  [2:0] tras_cnt [4];
    logic  [1:0] twr_cnt;
    logic  [2:0] dq_rd_hold;

    // Refresh scheduler
    logic  [9:0] ref_timer;
    logic  [2:0] ref_pending;

    // Initialization counters
    state_t      state;
    logic        init_rank;
    logic [13:0] init_cnt;
    logic  [3:0] wait_cnt;
    logic  [3:0] init_ref_cnt;

    // 16-entry BIOS ioctl write queue
    logic        bios_wr_in_r;
    logic [17:0] bios_addr_in_r;
    logic [15:0] bios_data_in_r;
    (* ramstyle = "MLAB, no_rw_check" *) logic [17:0] bios_q_addr [16];
    (* ramstyle = "MLAB, no_rw_check" *) logic [15:0] bios_q_data [16];
    logic  [3:0] bios_q_wptr;
    logic  [3:0] bios_q_rptr;
    logic  [4:0] bios_q_cnt;
    logic        bios_wr_d;
    logic [17:0] bios_addr_d;

    // CPU / DMA read-or-write request capture from clk_50m
    logic        cpu_req_pending;
    logic        cpu_req_active;
    logic        lat_rnw;
    logic        lat_dma;
    logic        lat_cache;
    logic  [1:0] lat_bank;
    logic [12:0] lat_row;
    logic  [7:0] lat_col;
    logic [11:2] lat_word_addr;
    logic  [1:0] lat_cnt_dma;
    logic  [3:0] lat_be;
    logic [31:0] lat_wdata;

    // Active transaction registers
    req_kind_t   act_kind;
    logic        act_rnw;
    logic        act_is_bios_wr;
    logic  [1:0] act_bank;
    logic [12:0] act_row;
    logic  [7:0] act_col;
    logic        act_haddr_lsb;
    logic  [3:0] act_be;
    logic [31:0] act_wdata;
    logic  [3:0] act_hwords_rem;
    logic        act_first_sent;
    logic  [1:0] act_word_idx;
    logic  [7:0] act_cache_line;

    // 1-cycle fallthrough FIFO pop guard for DMAfifoOut
    logic        dmafifo_pop_d;

    // CL=2 + 1 pad-out FF + 1 pad-in FF read return shift register (5 stages: 0..4)
    logic  [4:0] rpipe_valid;
    logic  [4:0] rpipe_hi;
    req_kind_t   rpipe_kind   [5];
    logic  [1:0] rpipe_widx   [5];
    logic  [7:0] rpipe_cline  [5];
    logic  [4:0] rpipe_first;
    logic  [4:0] rpipe_last;

    logic [15:0] rd_low16;
    logic [31:0] icache_first_word;

    // 8-entry response queue synced to clk_50m phase
    (* ramstyle = "MLAB, no_rw_check" *) rsp_kind_t   rsp_q_kind [8];
    (* ramstyle = "MLAB, no_rw_check" *) logic [31:0] rsp_q_data [8];
    (* ramstyle = "MLAB, no_rw_check" *) logic        rsp_q_last [8];
    logic  [2:0] rsp_q_wptr;
    logic  [2:0] rsp_q_rptr;
    logic  [3:0] rsp_q_cnt;

    wire _unused_ok = &{1'b0, ram_refresh, ram_Adr[24], ram_Adr[22], ram_Adr[1:0], ram_dmafifo_adr[22], ram_dmafifo_adr[1:0]};

    // Address decomposition helper signals for active halfword address
    wire  [1:0] cur_bank = act_bank;
    wire [12:0] cur_row  = act_row;
    wire  [7:0] cur_col  = act_col;

    wire [17:0] bq_head_addr = bios_q_addr[bios_q_rptr];
    wire [15:0] bq_head_data = bios_q_data[bios_q_rptr];

    initial begin
        SDRAM_A          = 13'd0;
        SDRAM_DQML       = 1'b1;
        SDRAM_DQMH       = 1'b1;
        SDRAM_BA         = 2'd0;
        SDRAM_nCS        = 1'b0;
        SDRAM_nRAS       = 1'b1;
        SDRAM_nCAS       = 1'b1;
        SDRAM_nWE        = 1'b1;
        SDRAM_CKE        = 1'b1;
        sdram_dq_out     = 16'd0;
        sdram_dq_oe      = 1'b0;
        dq_in            = 16'd0;
        pad_cmd          = CMD_NOP;
        pad_ba           = 2'd0;
        pad_a            = 13'h1800;
        pad_dqml         = 1'b1;
        pad_dqmh         = 1'b1;
        pad_dq_out       = 16'd0;
        pad_dq_oe        = 1'b0;

        clk50_tog        = 1'b0;
        clk50_tog_d      = 1'b0;

        bank_open        = 4'b0000;
        open_row[0]      = 13'd0;
        open_row[1]      = 13'd0;
        open_row[2]      = 13'd0;
        open_row[3]      = 13'd0;
        tras_cnt[0]      = 3'd0;
        tras_cnt[1]      = 3'd0;
        tras_cnt[2]      = 3'd0;
        tras_cnt[3]      = 3'd0;
        twr_cnt          = 2'd0;
        dq_rd_hold       = 3'd0;

        ref_timer        = 10'd0;
        ref_pending      = 3'd0;

        state            = ST_INIT_WAIT;
        init_rank        = 1'b0;
        init_cnt         = 14'd0;
        wait_cnt         = 4'd0;
        init_ref_cnt     = 4'd0;

        bios_wr_in_r     = 1'b0;
        bios_addr_in_r   = 18'd0;
        bios_data_in_r   = 16'd0;
        bios_q_wptr      = 4'd0;
        bios_q_rptr      = 4'd0;
        bios_q_cnt       = 5'd0;
        bios_wr_d        = 1'b0;
        bios_addr_d      = 18'd0;

        cpu_req_pending  = 1'b0;
        cpu_req_active   = 1'b0;
        lat_rnw          = 1'b1;
        lat_dma          = 1'b0;
        lat_cache        = 1'b0;
        lat_bank         = 2'd0;
        lat_row          = 13'd0;
        lat_col          = 8'd0;
        lat_word_addr    = 10'd0;
        lat_cnt_dma      = 2'd0;
        lat_be           = 4'd0;
        lat_wdata        = 32'd0;

        act_kind         = REQ_CPU_SINGLE;
        act_rnw          = 1'b1;
        act_is_bios_wr   = 1'b0;
        act_bank         = 2'd0;
        act_row          = 13'd0;
        act_col          = 8'd0;
        act_haddr_lsb    = 1'b0;
        act_be           = 4'd0;
        act_wdata        = 32'd0;
        act_hwords_rem   = 4'd0;
        act_first_sent   = 1'b0;
        act_word_idx     = 2'd0;
        act_cache_line   = 8'd0;

        dmafifo_pop_d    = 1'b0;

        rpipe_valid      = 5'b00000;
        rpipe_hi         = 5'b00000;
        rpipe_kind[0]    = REQ_CPU_SINGLE;
        rpipe_kind[1]    = REQ_CPU_SINGLE;
        rpipe_kind[2]    = REQ_CPU_SINGLE;
        rpipe_kind[3]    = REQ_CPU_SINGLE;
        rpipe_kind[4]    = REQ_CPU_SINGLE;
        rpipe_widx[0]    = 2'd0;
        rpipe_widx[1]    = 2'd0;
        rpipe_widx[2]    = 2'd0;
        rpipe_widx[3]    = 2'd0;
        rpipe_widx[4]    = 2'd0;
        rpipe_cline[0]   = 8'd0;
        rpipe_cline[1]   = 8'd0;
        rpipe_cline[2]   = 8'd0;
        rpipe_cline[3]   = 8'd0;
        rpipe_cline[4]   = 8'd0;
        rpipe_first      = 5'b00000;
        rpipe_last       = 5'b00000;

        rd_low16         = 16'd0;
        icache_first_word= 32'd0;

        rsp_q_wptr       = 3'd0;
        rsp_q_rptr       = 3'd0;
        rsp_q_cnt        = 4'd0;

        ram_dataRead32   = 32'd0;
        ram_done         = 1'b0;
        ram_dmafifo_read = 1'b0;
        cache_wr         = 4'd0;
        cache_data       = 32'd0;
        cache_addr       = 8'd0;
        dma_wr           = 1'b0;
        dma_reqprocessed = 1'b0;
        dma_data         = 32'd0;
    end

    always @(posedge clk_50m) begin
        clk50_tog <= ~clk50_tog;
    end

    always @(posedge clk_100m) begin
        logic        bios_push;
        logic        bios_pop;
        logic        rsp_push;
        rsp_kind_t   rsp_push_kind;
        logic [31:0] rsp_push_data;
        logic        rsp_push_last;
        logic        rsp_pop;
        logic        issue_rd_pipe;
        logic        issue_rd_hi;
        req_kind_t   issue_rd_kind;
        logic  [1:0] issue_rd_widx;
        logic  [7:0] issue_rd_cline;
        logic        issue_rd_first;
        logic        issue_rd_last;
        logic [31:0] full_word32;
        logic  [1:0] cp_bank;
        logic [12:0] cp_row;
        logic  [7:0] cp_col;
        logic  [2:0] cp_words;

        // Pure pad input & output registers (FAST_INPUT_REGISTER / FAST_OUTPUT_REGISTER)
        dq_in <= SDRAM_DQ;
        {SDRAM_nCS, SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} <= pad_cmd;
        SDRAM_BA     <= pad_ba;
        SDRAM_A      <= pad_a;
        SDRAM_DQML   <= pad_dqml;
        SDRAM_DQMH   <= pad_dqmh;
        sdram_dq_out <= pad_dq_out;
        sdram_dq_oe  <= pad_dq_oe;
        SDRAM_CKE    <= 1'b1;

        clk50_tog_d <= clk50_tog;

        // Default single-cycle strobes and NOP command into staging registers
        pad_cmd      <= CMD_NOP;
        pad_a[12:11] <= 2'b00;
        pad_dq_oe    <= 1'b0;
        pad_dqml     <= 1'b0;
        pad_dqmh     <= 1'b0;

        ram_dmafifo_read <= 1'b0;
        dmafifo_pop_d    <= ram_dmafifo_read;

        cache_wr         <= 4'b0000;

        bios_push        = 1'b0;
        bios_pop         = 1'b0;
        rsp_push         = 1'b0;
        rsp_push_kind    = RSP_CPU_RD;
        rsp_push_data    = 32'd0;
        rsp_push_last    = 1'b0;
        rsp_pop          = 1'b0;

        issue_rd_pipe    = 1'b0;
        issue_rd_hi      = 1'b0;
        issue_rd_kind    = REQ_CPU_SINGLE;
        issue_rd_widx    = 2'd0;
        issue_rd_cline   = 8'd0;
        issue_rd_first   = 1'b0;
        issue_rd_last    = 1'b0;

        // Per-bank tRAS and write/read turnaround timers
        for (int b = 0; b < 4; b++) begin
            if (tras_cnt[b] != 3'd0) begin
                tras_cnt[b] <= tras_cnt[b] - 3'd1;
            end
        end
        if (twr_cnt != 2'd0) begin
            twr_cnt <= twr_cnt - 2'd1;
        end
        if (dq_rd_hold != 3'd0) begin
            dq_rd_hold <= dq_rd_hold - 3'd1;
        end

        // Auto-refresh timer (7.8 us = 780 clocks at 100 MHz)
        if (state != ST_INIT_WAIT && state != ST_INIT_PRE && state != ST_INIT_REF && state != ST_INIT_MRS) begin
            if (ref_timer >= (REFRESH_PERIOD - 10'd1)) begin
                ref_timer <= 10'd0;
                if (ref_pending != 3'd7) begin
                    ref_pending <= ref_pending + 3'd1;
                end
            end else begin
                ref_timer <= ref_timer + 10'd1;
            end
        end

        // Capture BIOS ioctl writes (registered once on clk_100m before queue logic)
        bios_wr_in_r   <= bios_wr;
        bios_addr_in_r <= bios_addr;
        bios_data_in_r <= bios_data;

        bios_wr_d <= bios_wr_in_r;
        if (bios_wr_in_r) begin
            bios_addr_d <= bios_addr_in_r;
        end
        if (!init && bios_wr_in_r && (!bios_wr_d || (bios_addr_in_r != bios_addr_d)) && (bios_q_cnt < 5'd16)) begin
            bios_q_addr[bios_q_wptr] <= bios_addr_in_r;
            bios_q_data[bios_q_wptr] <= bios_data_in_r;
            bios_q_wptr              <= bios_q_wptr + 4'd1;
            bios_push                = 1'b1;
        end

        // Capture CPU / DMA request on mid-cycle clk_50m sample strobe
        if (clk50_sample && ram_ena && !cpu_req_active && !cpu_req_pending && !init) begin
            cpu_req_pending <= 1'b1;
            cpu_req_active  <= 1'b1;
            lat_rnw         <= ram_rnw;
            lat_dma         <= ram_dma;
            lat_cache       <= ram_cache;
            lat_bank        <= ram_Adr[23] ? 2'b10 : {1'b0, ram_Adr[21]};
            lat_row         <= ram_Adr[23] ? {3'b000, ram_Adr[18:9]} : {1'b0, ram_Adr[20:9]};
            lat_col         <= {ram_Adr[8:2], 1'b0};
            lat_word_addr   <= ram_Adr[11:2];
            lat_cnt_dma     <= ram_cntDMA;
            lat_be          <= ram_be;
            lat_wdata       <= ram_dataWrite;
        end

        // Consume completed read halfword from stage 4 of CL=2 pipeline
        full_word32 = {dq_in, rd_low16};
        if (rpipe_valid[4]) begin
            if (!rpipe_hi[4]) begin
                rd_low16 <= dq_in;
            end else begin
                case (rpipe_kind[4])
                    REQ_ICACHE: begin
                        cache_wr   <= (4'b0001 << rpipe_widx[4]);
                        cache_addr <= rpipe_cline[4];
                        cache_data <= full_word32;
                        if (rpipe_first[4]) begin
                            icache_first_word <= full_word32;
                        end
                        if (rpipe_last[4]) begin
                            rsp_push      = 1'b1;
                            rsp_push_kind = RSP_CPU_RD;
                            rsp_push_data = rpipe_first[4] ? full_word32 : icache_first_word;
                            rsp_push_last = 1'b1;
                        end
                    end

                    REQ_CPU_SINGLE: begin
                        rsp_push      = 1'b1;
                        rsp_push_kind = RSP_CPU_RD;
                        rsp_push_data = full_word32;
                        rsp_push_last = 1'b1;
                    end

                    REQ_DMA_RD: begin
                        rsp_push      = 1'b1;
                        rsp_push_kind = RSP_DMA_RD;
                        rsp_push_data = full_word32;
                        rsp_push_last = rpipe_last[4];
                    end

                    default: ;
                endcase
            end
        end

        // Present clk_50m responses aligned to clk50_sample (10 ns setup & 10 ns hold to posedge clk_50m)
        if (clk50_sample) begin
            ram_done         <= 1'b0;
            dma_wr           <= 1'b0;
            dma_reqprocessed <= 1'b0;

            if (rsp_q_cnt != 4'd0) begin
                rsp_pop = 1'b1;
                case (rsp_q_kind[rsp_q_rptr])
                    RSP_CPU_RD: begin
                        ram_dataRead32 <= rsp_q_data[rsp_q_rptr];
                        ram_done       <= 1'b1;
                        cpu_req_active <= 1'b0;
                    end

                    RSP_CPU_WR: begin
                        ram_done       <= 1'b1;
                        cpu_req_active <= 1'b0;
                    end

                    RSP_DMA_RD: begin
                        dma_data       <= rsp_q_data[rsp_q_rptr];
                        dma_wr         <= 1'b1;
                        if (rsp_q_last[rsp_q_rptr]) begin
                            dma_reqprocessed <= 1'b1;
                            cpu_req_active   <= 1'b0;
                        end
                    end

                    default: ;
                endcase
            end
        end

        // Helper signals for CPU/DMA direct open-row hit checks in ST_IDLE
        cp_bank  = lat_bank;
        cp_row   = lat_row;
        cp_col   = lat_col;
        if (lat_dma) begin
            cp_words = {1'b0, lat_cnt_dma} + 3'd1;
        end else if (lat_cache) begin
            cp_words = 3'd4 - {1'b0, lat_word_addr[3:2]};
        end else begin
            cp_words = 3'd1;
        end

        // Main SDRAM controller state machine
        if (init) begin
            state            <= ST_INIT_WAIT;
            init_rank        <= 1'b0;
            init_cnt         <= 14'd0;
            wait_cnt         <= 4'd0;
            init_ref_cnt     <= 4'd0;
            bank_open        <= 4'b0000;
            tras_cnt[0]      <= 3'd0;
            tras_cnt[1]      <= 3'd0;
            tras_cnt[2]      <= 3'd0;
            tras_cnt[3]      <= 3'd0;
            twr_cnt          <= 2'd0;
            dq_rd_hold       <= 3'd0;
            ref_timer        <= 10'd0;
            ref_pending      <= 3'd0;
            bios_q_wptr      <= 4'd0;
            bios_q_rptr      <= 4'd0;
            bios_q_cnt       <= 5'd0;
            bios_push        = 1'b0;
            bios_pop         = 1'b0;
            cpu_req_pending  <= 1'b0;
            cpu_req_active   <= 1'b0;
            rpipe_valid      <= 5'b00000;
            rsp_q_wptr       <= 3'd0;
            rsp_q_rptr       <= 3'd0;
            rsp_q_cnt        <= 4'd0;
            rsp_push         = 1'b0;
            rsp_pop          = 1'b0;
            ram_done         <= 1'b0;
            dma_wr           <= 1'b0;
            dma_reqprocessed <= 1'b0;
            pad_cmd          <= CMD_NOP;
            pad_a            <= 13'h1800;
            pad_dq_oe        <= 1'b0;
            pad_dqml         <= 1'b1;
            pad_dqmh         <= 1'b1;
        end else begin
            case (state)
                // -------------------------------------------------------------
                // Power-On JEDEC Initialization (Rank 0, then Rank 1 via ~nCS)
                // -------------------------------------------------------------
                ST_INIT_WAIT: begin
                    pad_a[12:11] <= 2'b11;
                    pad_dqml     <= 1'b1;
                    pad_dqmh     <= 1'b1;
                    if (init_cnt < INIT_PAUSE_CLKS) begin
                        init_cnt <= init_cnt + 14'd1;
                    end else begin
                        pad_cmd   <= {init_rank, CMD_PRE[2:0]};
                        pad_a     <= 13'b11100_0000_0000; // DQM=11, A10=1 PRECHARGE ALL
                        pad_ba    <= 2'b00;
                        bank_open <= 4'b0000;
                        wait_cnt  <= 4'd1; // tRP = 2 clks
                        state     <= ST_INIT_PRE;
                    end
                end

                ST_INIT_PRE: begin
                    pad_a[12:11] <= 2'b11;
                    pad_dqml     <= 1'b1;
                    pad_dqmh     <= 1'b1;
                    if (wait_cnt != 4'd0) begin
                        wait_cnt <= wait_cnt - 4'd1;
                    end else begin
                        pad_cmd      <= {init_rank, CMD_REF[2:0]};
                        init_ref_cnt <= 4'd1;
                        wait_cnt     <= 4'd6; // tRFC = 7 clks
                        state        <= ST_INIT_REF;
                    end
                end

                ST_INIT_REF: begin
                    pad_a[12:11] <= 2'b11;
                    pad_dqml     <= 1'b1;
                    pad_dqmh     <= 1'b1;
                    if (wait_cnt != 4'd0) begin
                        wait_cnt <= wait_cnt - 4'd1;
                    end else if (init_ref_cnt < 4'd8) begin
                        pad_cmd      <= {init_rank, CMD_REF[2:0]};
                        init_ref_cnt <= init_ref_cnt + 4'd1;
                        wait_cnt     <= 4'd6;
                    end else begin
                        pad_cmd  <= {init_rank, CMD_MRS[2:0]};
                        pad_ba   <= 2'b00;
                        pad_a    <= MODE_REG;
                        pad_dqml <= 1'b0;
                        pad_dqmh <= 1'b0;
                        wait_cnt <= 4'd1; // tMRD = 2 clks
                        state    <= ST_INIT_MRS;
                    end
                end

                ST_INIT_MRS: begin
                    pad_a[12:11] <= 2'b11;
                    pad_dqml     <= 1'b1;
                    pad_dqmh     <= 1'b1;
                    if (wait_cnt != 4'd0) begin
                        wait_cnt <= wait_cnt - 4'd1;
                    end else if (!init_rank) begin
                        init_rank <= 1'b1;
                        pad_cmd   <= {1'b1, CMD_PRE[2:0]};
                        pad_a     <= 13'b11100_0000_0000;
                        pad_ba    <= 2'b00;
                        wait_cnt  <= 4'd1;
                        state     <= ST_INIT_PRE;
                    end else begin
                        init_rank <= 1'b0;
                        state     <= ST_IDLE;
                    end
                end

                // -------------------------------------------------------------
                // Operational Open-Page Arbiter
                // -------------------------------------------------------------
                ST_IDLE: begin
                    // Priority 1: BIOS 16-bit halfword download into Bank 2
                    if (bios_q_cnt != 5'd0) begin
                        bios_pop       = 1'b1;
                        bios_q_rptr    <= bios_q_rptr + 4'd1;
                        act_is_bios_wr <= 1'b1;
                        act_rnw        <= 1'b0;
                        act_bank       <= 2'b10;
                        act_row        <= {3'b000, bq_head_addr[17:8]};
                        act_col        <= bq_head_addr[7:0];
                        act_haddr_lsb  <= bq_head_addr[0];
                        act_wdata      <= {16'd0, bq_head_data};
                        act_be         <= 4'b0011;
                        state          <= ST_WRITE_LO;
                    end
                    // Priority 2: Periodic Auto-Refresh when urgent or bus idle
                    else if ((ref_pending != 3'd0) &&
                             ((ref_pending >= 3'd3) || (!cpu_req_pending && (ram_dmafifo_empty || dmafifo_pop_d)))) begin
                        if (bank_open != 4'b0000) begin
                            if ((tras_cnt[0] == 3'd0) && (tras_cnt[1] == 3'd0) &&
                                (tras_cnt[2] == 3'd0) && (tras_cnt[3] == 3'd0) && (twr_cnt == 2'd0)) begin
                                pad_cmd   <= CMD_PRE;
                                pad_a     <= 13'b00100_0000_0000; // A10=1 PRECHARGE ALL
                                pad_ba    <= 2'b00;
                                bank_open <= 4'b0000;
                                wait_cnt  <= 4'd1; // tRP = 2 clks
                                state     <= ST_REF_PRE_WAIT;
                            end
                        end else begin
                            pad_cmd     <= CMD_REF;
                            ref_pending <= ref_pending - 3'd1;
                            wait_cnt    <= 4'd6; // tRFC = 7 clks
                            state       <= ST_REF_WAIT;
                        end
                    end
                    // Priority 3: DMA -> Main RAM 32-bit Write FIFO
                    else if (!ram_dmafifo_empty && !dmafifo_pop_d) begin
                        ram_dmafifo_read <= 1'b1;
                        act_kind         <= REQ_DMA_FIFO;
                        act_rnw          <= 1'b0;
                        act_is_bios_wr   <= 1'b0;
                        act_bank         <= {1'b0, ram_dmafifo_adr[21]};
                        act_row          <= {1'b0, ram_dmafifo_adr[20:9]};
                        act_col          <= {ram_dmafifo_adr[8:2], 1'b0};
                        act_haddr_lsb    <= 1'b0;
                        act_wdata        <= ram_dmafifo_data;
                        act_be           <= 4'b1111;
                        state            <= ST_WRITE_LO;
                    end
                    // Priority 4: CPU single R/W, 4-word I-cache refill, or multi-word DMA read
                    else if (cpu_req_pending && (rsp_q_cnt <= 4'd3)) begin
                        cpu_req_pending <= 1'b0;
                        act_rnw         <= lat_rnw;
                        act_is_bios_wr  <= 1'b0;
                        act_bank        <= cp_bank;
                        act_row         <= cp_row;
                        act_col         <= cp_col;
                        act_haddr_lsb   <= 1'b0;
                        act_wdata       <= lat_wdata;
                        act_be          <= lat_be;
                        act_word_idx    <= lat_word_addr[3:2];
                        act_cache_line  <= lat_word_addr[11:4];

                        if (lat_dma) begin
                            act_kind <= REQ_DMA_RD;
                        end else if (lat_cache) begin
                            act_kind <= REQ_ICACHE;
                        end else begin
                            act_kind <= REQ_CPU_SINGLE;
                        end

                        if (bank_open[cp_bank] && (open_row[cp_bank] == cp_row)) begin
                            if (lat_rnw) begin
                                // Immediate open-row read of first low halfword (A10=0)
                                pad_cmd    <= CMD_READ;
                                pad_ba     <= cp_bank;
                                pad_a      <= {5'b00000, cp_col};
                                pad_dqml   <= 1'b0;
                                pad_dqmh   <= 1'b0;
                                dq_rd_hold <= 3'd5;

                                issue_rd_pipe  = 1'b1;
                                issue_rd_hi    = 1'b0;
                                issue_rd_kind  = lat_dma ? REQ_DMA_RD : (lat_cache ? REQ_ICACHE : REQ_CPU_SINGLE);
                                issue_rd_widx  = lat_word_addr[3:2];
                                issue_rd_cline = lat_word_addr[11:4];
                                issue_rd_first = 1'b1;
                                issue_rd_last  = 1'b0;

                                act_col        <= {cp_col[7:1], 1'b1};
                                act_haddr_lsb  <= 1'b1;
                                act_hwords_rem <= {cp_words, 1'b0} - 4'd1;
                                act_first_sent <= 1'b0;
                                state          <= ST_READ_STREAM;
                            end else if (dq_rd_hold == 3'd0) begin
                                // Immediate open-row CPU write of low halfword (A10=0, A12:11={DQMH,DQML})
                                pad_cmd    <= CMD_WRITE;
                                pad_ba     <= cp_bank;
                                pad_a      <= {~lat_be[1], ~lat_be[0], 3'b000, cp_col};
                                pad_dqml   <= ~lat_be[0];
                                pad_dqmh   <= ~lat_be[1];
                                pad_dq_out <= lat_wdata[15:0];
                                pad_dq_oe  <= 1'b1;
                                twr_cnt    <= 2'd1;
                                state      <= ST_WRITE_HI;
                            end else begin
                                state <= ST_WRITE_LO;
                            end
                        end else begin
                            act_hwords_rem <= {cp_words, 1'b0};
                            act_first_sent <= 1'b0;
                            if (bank_open[cp_bank]) begin
                                state <= ST_PRE_WAIT;
                            end else begin
                                pad_cmd            <= CMD_ACT;
                                pad_ba             <= cp_bank;
                                pad_a              <= cp_row;
                                bank_open[cp_bank] <= 1'b1;
                                open_row[cp_bank]  <= cp_row;
                                tras_cnt[cp_bank]  <= 3'd5;
                                wait_cnt           <= 4'd1;
                                state              <= ST_ACT_WAIT;
                            end
                        end
                    end
                end

                // -------------------------------------------------------------
                // Single-Bank Precharge + Activate on Row Miss
                // -------------------------------------------------------------
                ST_PRE_WAIT: begin
                    if ((tras_cnt[cur_bank] == 3'd0) && (twr_cnt == 2'd0)) begin
                        pad_cmd             <= CMD_PRE;
                        pad_ba              <= cur_bank;
                        pad_a               <= 13'b00000_0000_0000; // A10=0 single-bank precharge
                        bank_open[cur_bank] <= 1'b0;
                        wait_cnt            <= 4'd1; // tRP = 2 clks
                        state               <= ST_ACT_ISSUE;
                    end
                end

                ST_ACT_ISSUE: begin
                    if (wait_cnt != 4'd0) begin
                        wait_cnt <= wait_cnt - 4'd1;
                    end else begin
                        pad_cmd             <= CMD_ACT;
                        pad_ba              <= cur_bank;
                        pad_a               <= cur_row;
                        bank_open[cur_bank] <= 1'b1;
                        open_row[cur_bank]  <= cur_row;
                        tras_cnt[cur_bank]  <= 3'd5;
                        wait_cnt            <= 4'd1; // tRCD = 2 clks
                        state               <= ST_ACT_WAIT;
                    end
                end

                ST_ACT_WAIT: begin
                    if (wait_cnt != 4'd0) begin
                        wait_cnt <= wait_cnt - 4'd1;
                    end else if (act_rnw) begin
                        state <= ST_READ_STREAM;
                    end else begin
                        state <= ST_WRITE_LO;
                    end
                end

                // -------------------------------------------------------------
                // Back-to-Back 100 MHz Open-Row Read Streaming (A10 = 0)
                // -------------------------------------------------------------
                ST_READ_STREAM: begin
                    if (!bank_open[cur_bank] || (open_row[cur_bank] != cur_row)) begin
                        if (bank_open[cur_bank]) begin
                            state <= ST_PRE_WAIT;
                        end else begin
                            pad_cmd             <= CMD_ACT;
                            pad_ba              <= cur_bank;
                            pad_a               <= cur_row;
                            bank_open[cur_bank] <= 1'b1;
                            open_row[cur_bank]  <= cur_row;
                            tras_cnt[cur_bank]  <= 3'd5;
                            wait_cnt            <= 4'd1;
                            state               <= ST_ACT_WAIT;
                        end
                    end else begin
                        pad_cmd    <= CMD_READ;
                        pad_ba     <= cur_bank;
                        pad_a      <= {5'b00000, cur_col};
                        pad_dqml   <= 1'b0;
                        pad_dqmh   <= 1'b0;
                        dq_rd_hold <= 3'd5;

                        issue_rd_pipe  = 1'b1;
                        issue_rd_hi    = act_haddr_lsb;
                        issue_rd_kind  = act_kind;
                        issue_rd_widx  = act_word_idx;
                        issue_rd_cline = act_cache_line;
                        issue_rd_first = !act_first_sent;
                        issue_rd_last  = (act_hwords_rem == 4'd1);

                        if (act_haddr_lsb) begin
                            act_first_sent <= 1'b1;
                            act_word_idx   <= act_word_idx + 2'd1;
                        end

                        if (act_hwords_rem <= 4'd1) begin
                            act_hwords_rem <= 4'd0;
                            state          <= ST_IDLE;
                        end else begin
                            act_hwords_rem <= act_hwords_rem - 4'd1;
                            act_haddr_lsb  <= ~act_haddr_lsb;
                            if (cur_col == 8'hFF) begin
                                act_col <= 8'h00;
                                if ((cur_bank != 2'b10) && (cur_row == 13'h0FFF)) begin
                                    act_row  <= 13'h0000;
                                    act_bank <= {1'b0, ~cur_bank[0]};
                                end else begin
                                    act_row <= cur_row + 13'd1;
                                end
                            end else begin
                                act_col <= cur_col + 8'd1;
                            end
                        end
                    end
                end

                // -------------------------------------------------------------
                // Open-Row Write Streaming (A10 = 0)
                // -------------------------------------------------------------
                ST_WRITE_LO: begin
                    if (!bank_open[cur_bank] || (open_row[cur_bank] != cur_row)) begin
                        if (bank_open[cur_bank]) begin
                            state <= ST_PRE_WAIT;
                        end else begin
                            pad_cmd             <= CMD_ACT;
                            pad_ba              <= cur_bank;
                            pad_a               <= cur_row;
                            bank_open[cur_bank] <= 1'b1;
                            open_row[cur_bank]  <= cur_row;
                            tras_cnt[cur_bank]  <= 3'd5;
                            wait_cnt            <= 4'd1;
                            state               <= ST_ACT_WAIT;
                        end
                    end else if (dq_rd_hold == 3'd0) begin
                        pad_cmd    <= CMD_WRITE;
                        pad_ba     <= cur_bank;
                        pad_a      <= {~act_be[1], ~act_be[0], 3'b000, cur_col};
                        pad_dqml   <= ~act_be[0];
                        pad_dqmh   <= ~act_be[1];
                        pad_dq_out <= act_wdata[15:0];
                        pad_dq_oe  <= 1'b1;
                        twr_cnt    <= 2'd1;
                        if (act_is_bios_wr) begin
                            state <= ST_IDLE;
                        end else begin
                            state <= ST_WRITE_HI;
                        end
                    end
                end

                ST_WRITE_HI: begin
                    pad_cmd    <= CMD_WRITE;
                    pad_ba     <= cur_bank;
                    pad_a      <= {~act_be[3], ~act_be[2], 3'b000, cur_col[7:1], 1'b1};
                    pad_dqml   <= ~act_be[2];
                    pad_dqmh   <= ~act_be[3];
                    pad_dq_out <= act_wdata[31:16];
                    pad_dq_oe  <= 1'b1;
                    twr_cnt    <= 2'd1;
                    if (act_kind == REQ_CPU_SINGLE) begin
                        rsp_push      = 1'b1;
                        rsp_push_kind = RSP_CPU_WR;
                        rsp_push_data = 32'd0;
                        rsp_push_last = 1'b1;
                    end
                    state <= ST_IDLE;
                end

                // -------------------------------------------------------------
                // Auto-Refresh (PRECHARGE ALL -> AUTO REFRESH -> tRFC)
                // -------------------------------------------------------------
                ST_REF_PRE_WAIT: begin
                    if (wait_cnt != 4'd0) begin
                        wait_cnt <= wait_cnt - 4'd1;
                    end else begin
                        pad_cmd <= CMD_REF;
                        if (ref_pending != 3'd0) begin
                            ref_pending <= ref_pending - 3'd1;
                        end
                        wait_cnt <= 4'd6; // tRFC = 7 clks
                        state    <= ST_REF_WAIT;
                    end
                end

                ST_REF_WAIT: begin
                    if (wait_cnt != 4'd0) begin
                        wait_cnt <= wait_cnt - 4'd1;
                    end else begin
                        state <= ST_IDLE;
                    end
                end

                default: state <= ST_IDLE;
            endcase
        end

        // Advance 5-stage CL=2 read pipeline
        if (!init) begin
            rpipe_valid <= {rpipe_valid[3:0], issue_rd_pipe};
            rpipe_hi    <= {rpipe_hi[3:0],    issue_rd_hi};
            rpipe_first <= {rpipe_first[3:0], issue_rd_first};
            rpipe_last  <= {rpipe_last[3:0],  issue_rd_last};

            rpipe_kind[4]  <= rpipe_kind[3];
            rpipe_kind[3]  <= rpipe_kind[2];
            rpipe_kind[2]  <= rpipe_kind[1];
            rpipe_kind[1]  <= rpipe_kind[0];
            rpipe_kind[0]  <= issue_rd_kind;

            rpipe_widx[4]  <= rpipe_widx[3];
            rpipe_widx[3]  <= rpipe_widx[2];
            rpipe_widx[2]  <= rpipe_widx[1];
            rpipe_widx[1]  <= rpipe_widx[0];
            rpipe_widx[0]  <= issue_rd_widx;

            rpipe_cline[4] <= rpipe_cline[3];
            rpipe_cline[3] <= rpipe_cline[2];
            rpipe_cline[2] <= rpipe_cline[1];
            rpipe_cline[1] <= rpipe_cline[0];
            rpipe_cline[0] <= issue_rd_cline;

            // Update BIOS queue occupancy
            case ({bios_push, bios_pop})
                2'b10: bios_q_cnt <= bios_q_cnt + 5'd1;
                2'b01: bios_q_cnt <= bios_q_cnt - 5'd1;
                default: ;
            endcase

            // Update clk_50m response queue
            if (rsp_push) begin
                rsp_q_kind[rsp_q_wptr] <= rsp_push_kind;
                rsp_q_data[rsp_q_wptr] <= rsp_push_data;
                rsp_q_last[rsp_q_wptr] <= rsp_push_last;
                rsp_q_wptr             <= rsp_q_wptr + 3'd1;
            end
            if (rsp_pop) begin
                rsp_q_rptr <= rsp_q_rptr + 3'd1;
            end
            case ({rsp_push, rsp_pop})
                2'b10: rsp_q_cnt <= rsp_q_cnt + 4'd1;
                2'b01: rsp_q_cnt <= rsp_q_cnt - 4'd1;
                default: ;
            endcase
        end
    end

endmodule
