// SPDX-License-Identifier: GPL-2.0-or-later
// Taito G-NET media persistence (S0 G-Card overlay, S1 FC Flash persistence) and Cold Reinstall engine.

module gnet_media_ctrl
    import gnet_pkg::*;
(
    input  logic        clk_50m,
    input  logic        host_reset,
    input  logic        cold_reinstall_req,

    output logic        media_busy,
    output logic        reinstall_wdog_pulse,
    output logic        flash_cache_inval,

    // MiSTer HPS virtual block devices (S0 = G-Card .img, S1 = FC Flash .flashbin)
    input  logic  [1:0] img_mounted,
    input  logic        img_readonly,
    input  logic [63:0] img_size,
    output logic [31:0] sd_lba[2],
    output logic  [5:0] sd_blk_cnt[2],
    output logic  [1:0] sd_rd,
    output logic  [1:0] sd_wr,
    input  logic  [1:0] sd_ack,
    input  logic [12:0] sd_buff_addr,
    input  logic [15:0] sd_buff_dout,
    output logic [15:0] sd_buff_din[2],
    input  logic        sd_buff_wr,

    // Dirty sector notifications from G-Card (S0) and FC Flash (S1)
    input  logic        card_dirty_valid,
    input  logic [31:0] card_dirty_lba,
    input  logic        flash_dirty_valid,
    input  logic [14:0] flash_dirty_sector,

    // Single-beat 64-bit DDR3 client interface (clk_50m -> CDC in gnet_ddr3_arb)
    output logic        ddr_req,
    output logic        ddr_we,
    output logic [28:0] ddr_addr,
    output logic  [7:0] ddr_burstcnt,
    output logic [63:0] ddr_wdata,
    output logic  [7:0] ddr_be,
    input  logic        ddr_ack,
    input  logic        ddr_rvalid,
    input  logic [63:0] ddr_rdata
);

`ifdef GNET_FAST_SIM
    localparam logic [20:0] REINST_U30_WORDS   = 21'd64;
    localparam logic [20:0] REINST_ERASE_WORDS = 21'd64;
    localparam logic [31:0] S0_LOAD_SECTORS    = 32'd4;
    localparam logic [31:0] S1_LOAD_SECTORS    = 32'd4;
`else
    localparam logic [20:0] REINST_U30_WORDS   = 21'd262144;  // 2 MB U30 factory seed
    localparam logic [20:0] REINST_ERASE_WORDS = 21'd1048576; // 8 MB U27+U56+U55+U29 erase
    localparam logic [31:0] S0_LOAD_SECTORS    = 32'd80000;   // 40.96 MB RO-055A G-Card
    localparam logic [31:0] S1_LOAD_SECTORS    = 32'd20480;   // 10 MB FC NOR Flashes
`endif

    localparam logic [63:0] S0_MIN_BYTES = 64'd40960000;
    localparam logic [63:0] S1_MIN_BYTES = 64'd10485760;

    // 512-byte sector staging M10K (256 x 16-bit words)
    (* ramstyle = "M10K" *) logic [15:0] sec_buf [0:255];
    logic [15:0] sec_buf_q;

    // 64-entry dirty-sector circular FIFOs (M10K/MLAB) for S0 and S1 background flush
    (* ramstyle = "MLAB, no_rw_check" *) logic [31:0] s0_fifo [0:63];
    (* ramstyle = "MLAB, no_rw_check" *) logic [14:0] s1_fifo [0:63];
    logic [5:0] s0_wr_ptr, s0_rd_ptr;
    logic [5:0] s1_wr_ptr, s1_rd_ptr;

    logic       s0_mounted, s0_ro;
    logic       s1_mounted, s1_ro;
    logic [1:0] img_mounted_d;
    logic       reinst_req_d;
    logic       reinst_pend;
    logic       s0_load_pend;
    logic       s1_load_pend;

    typedef enum logic [3:0] {
        MC_IDLE          = 4'd0,
        MC_REINST_RD     = 4'd1,
        MC_REINST_RWAIT  = 4'd2,
        MC_REINST_WR     = 4'd3,
        MC_REINST_ERASE  = 4'd4,
        MC_LOAD_SD_REQ   = 4'd5,
        MC_LOAD_SD_WAIT  = 4'd6,
        MC_LOAD_DDR_PACK = 4'd7,
        MC_LOAD_DDR_WR   = 4'd8,
        MC_FLUSH_DDR_RD  = 4'd9,
        MC_FLUSH_DDR_WAIT= 4'd10,
        MC_FLUSH_UNPACK  = 4'd11,
        MC_FLUSH_SD_REQ  = 4'd12,
        MC_FLUSH_SD_WAIT = 4'd13
    } mc_state_t;

    mc_state_t   mc_st;
    logic        active_ch;        // 0 = S0 (G-Card), 1 = S1 (FC Flash)
    logic [20:0] reinst_idx;
    logic [31:0] cur_lba;
    logic [31:0] target_sectors;
    logic  [5:0] word_idx;         // 0..63 (64 x 64-bit words per 512 B sector)
    logic  [1:0] sub_idx;          // 0..3
    logic  [2:0] pack_phase;
    logic [63:0] pack_buf;

    initial begin
        for (int i = 0; i < 256; i = i + 1)
            sec_buf[i] = 16'h0000;
        sec_buf_q            = 16'h0000;
        s0_wr_ptr            = 6'd0;
        s0_rd_ptr            = 6'd0;
        s1_wr_ptr            = 6'd0;
        s1_rd_ptr            = 6'd0;
        s0_mounted           = 1'b0;
        s0_ro                = 1'b1;
        s1_mounted           = 1'b0;
        s1_ro                = 1'b1;
        img_mounted_d        = 2'b00;
        reinst_req_d         = 1'b0;
        reinst_pend          = 1'b0;
        s0_load_pend         = 1'b0;
        s1_load_pend         = 1'b0;
        mc_st                = MC_IDLE;
        active_ch            = 1'b0;
        reinst_idx           = 21'd0;
        cur_lba              = 32'd0;
        target_sectors       = 32'd0;
        word_idx             = 6'd0;
        sub_idx              = 2'd0;
        pack_phase           = 3'd0;
        pack_buf             = 64'd0;
        reinstall_wdog_pulse = 1'b0;
        flash_cache_inval    = 1'b0;
        sd_lba[0]            = 32'd0;
        sd_lba[1]            = 32'd0;
        sd_blk_cnt[0]        = 6'd0;
        sd_blk_cnt[1]        = 6'd0;
        sd_rd                = 2'b00;
        sd_wr                = 2'b00;
        ddr_req              = 1'b0;
        ddr_we               = 1'b0;
        ddr_addr             = 29'd0;
        ddr_burstcnt         = 8'd1;
        ddr_wdata            = 64'd0;
        ddr_be               = 8'hFF;
    end

    // Sector staging M10K port mux
    wire       buf_sd_we   = sd_buff_wr && (mc_st == MC_LOAD_SD_REQ || mc_st == MC_LOAD_SD_WAIT);
    wire       buf_unp_we  = (mc_st == MC_FLUSH_UNPACK);
    wire [7:0] buf_addr    = (mc_st == MC_LOAD_SD_REQ || mc_st == MC_LOAD_SD_WAIT ||
                              mc_st == MC_FLUSH_SD_REQ || mc_st == MC_FLUSH_SD_WAIT) ? sd_buff_addr[7:0] :
                             {word_idx, sub_idx};

    logic [15:0] unp_w16;
    always_comb begin
        case (sub_idx)
            2'd0: unp_w16 = pack_buf[15:0];
            2'd1: unp_w16 = pack_buf[31:16];
            2'd2: unp_w16 = pack_buf[47:32];
            2'd3: unp_w16 = pack_buf[63:48];
        endcase
    end

    wire [15:0] buf_wdata = buf_sd_we ? sd_buff_dout : unp_w16;

    always @(posedge clk_50m) begin
        if (buf_sd_we || buf_unp_we)
            sec_buf[buf_addr] <= buf_wdata;
        sec_buf_q <= sec_buf[buf_addr];
    end

    assign sd_buff_din[0] = sec_buf_q;
    assign sd_buff_din[1] = sec_buf_q;

    wire s0_fifo_empty = (s0_wr_ptr == s0_rd_ptr);
    wire s0_fifo_full  = ((s0_wr_ptr + 6'd1) == s0_rd_ptr);
    wire s1_fifo_empty = (s1_wr_ptr == s1_rd_ptr);
    wire s1_fifo_full  = ((s1_wr_ptr + 6'd1) == s1_rd_ptr);

    wire [28:0] sector_ddr_base = active_ch ? DDR3_FLASH_WORD_BASE : DDR3_CARD_WORD_BASE;
    wire [28:0] sector_word_addr = sector_ddr_base + {cur_lba[22:0], word_idx};

    always @(posedge clk_50m) begin
        reinstall_wdog_pulse <= 1'b0;
        flash_cache_inval    <= 1'b0;

        if (host_reset) begin
            img_mounted_d  <= img_mounted;
            reinst_req_d   <= cold_reinstall_req;
            reinst_pend    <= 1'b0;
            s0_load_pend   <= 1'b0;
            s1_load_pend   <= 1'b0;
            s0_wr_ptr      <= 6'd0;
            s0_rd_ptr      <= 6'd0;
            s1_wr_ptr      <= 6'd0;
            s1_rd_ptr      <= 6'd0;
            mc_st          <= MC_IDLE;
            sd_rd          <= 2'b00;
            sd_wr          <= 2'b00;
            ddr_req        <= 1'b0;
            ddr_we         <= 1'b0;
        end else begin
            img_mounted_d <= img_mounted;
            reinst_req_d  <= cold_reinstall_req;

            // Detect Cold Reinstall trigger
            if (!reinst_req_d && cold_reinstall_req)
                reinst_pend <= 1'b1;

            // Detect S0 (G-Card overlay) mount / unmount
            if (!img_mounted_d[0] && img_mounted[0]) begin
                if (img_size >= S0_MIN_BYTES) begin
                    s0_mounted   <= 1'b1;
                    s0_ro        <= img_readonly;
                    s0_load_pend <= 1'b1;
                end else begin
                    s0_mounted   <= 1'b0;
                    s0_ro        <= 1'b1;
                    s0_load_pend <= 1'b0;
                end
            end

            // Detect S1 (FC Flash persistence) mount / unmount
            if (!img_mounted_d[1] && img_mounted[1]) begin
                if (img_size >= S1_MIN_BYTES) begin
                    s1_mounted   <= 1'b1;
                    s1_ro        <= img_readonly;
                    s1_load_pend <= 1'b1;
                end else begin
                    s1_mounted   <= 1'b0;
                    s1_ro        <= 1'b1;
                    s1_load_pend <= 1'b0;
                end
            end

            // Queue dirty sectors for background SD writeback
            if (card_dirty_valid && s0_mounted && !s0_ro && !s0_fifo_full) begin
                s0_fifo[s0_wr_ptr] <= card_dirty_lba;
                s0_wr_ptr          <= s0_wr_ptr + 6'd1;
            end
            if (flash_dirty_valid && s1_mounted && !s1_ro && !s1_fifo_full) begin
                s1_fifo[s1_wr_ptr] <= flash_dirty_sector;
                s1_wr_ptr          <= s1_wr_ptr + 6'd1;
            end

            case (mc_st)
                MC_IDLE: begin
                    sd_rd   <= 2'b00;
                    sd_wr   <= 2'b00;
                    ddr_req <= 1'b0;
                    ddr_we  <= 1'b0;

                    if (reinst_pend) begin
                        reinst_pend       <= 1'b0;
                        reinst_idx        <= 21'd0;
                        flash_cache_inval <= 1'b1;
                        mc_st             <= MC_REINST_RD;
                    end else if (s0_load_pend) begin
                        s0_load_pend   <= 1'b0;
                        active_ch      <= 1'b0;
                        cur_lba        <= 32'd0;
                        target_sectors <= S0_LOAD_SECTORS;
                        mc_st          <= MC_LOAD_SD_REQ;
                    end else if (s1_load_pend) begin
                        s1_load_pend      <= 1'b0;
                        active_ch         <= 1'b1;
                        cur_lba           <= 32'd0;
                        target_sectors    <= S1_LOAD_SECTORS;
                        flash_cache_inval <= 1'b1;
                        mc_st             <= MC_LOAD_SD_REQ;
                    end else if (s0_mounted && !s0_ro && !s0_fifo_empty) begin
                        active_ch <= 1'b0;
                        cur_lba   <= s0_fifo[s0_rd_ptr];
                        s0_rd_ptr <= s0_rd_ptr + 6'd1;
                        word_idx  <= 6'd0;
                        mc_st     <= MC_FLUSH_DDR_RD;
                    end else if (s1_mounted && !s1_ro && !s1_fifo_empty) begin
                        active_ch <= 1'b1;
                        cur_lba   <= {17'd0, s1_fifo[s1_rd_ptr]};
                        s1_rd_ptr <= s1_rd_ptr + 6'd1;
                        word_idx  <= 6'd0;
                        mc_st     <= MC_FLUSH_DDR_RD;
                    end
                end

                // Cold Reinstall Phase 1: Copy 2 MB factory flash.u30 seed -> U30
                MC_REINST_RD: begin
                    ddr_req      <= 1'b1;
                    ddr_we       <= 1'b0;
                    ddr_addr     <= DDR3_U30_SEED_WORD_BASE + {8'd0, reinst_idx};
                    ddr_burstcnt <= 8'd1;
                    ddr_be       <= 8'hFF;
                    mc_st        <= MC_REINST_RWAIT;
                end

                MC_REINST_RWAIT: begin
                    if (ddr_ack)
                        ddr_req <= 1'b0;
                    if (ddr_rvalid) begin
                        ddr_req      <= 1'b1;
                        ddr_we       <= 1'b1;
                        ddr_addr     <= DDR3_U30_WORD_BASE + {8'd0, reinst_idx};
                        ddr_burstcnt <= 8'd1;
                        ddr_wdata    <= ddr_rdata;
                        ddr_be       <= 8'hFF;
                        mc_st        <= MC_REINST_WR;
                    end
                end

                MC_REINST_WR: begin
                    if (ddr_ack) begin
                        ddr_req <= 1'b0;
                        ddr_we  <= 1'b0;
                        if ((reinst_idx + 21'd1) >= REINST_U30_WORDS) begin
                            reinst_idx <= 21'd0;
                            ddr_req    <= 1'b1;
                            ddr_we     <= 1'b1;
                            ddr_addr   <= DDR3_U27_WORD_BASE;
                            ddr_wdata  <= 64'hFFFF_FFFF_FFFF_FFFF;
                            ddr_be     <= 8'hFF;
                            mc_st      <= MC_REINST_ERASE;
                        end else begin
                            reinst_idx <= reinst_idx + 21'd1;
                            mc_st      <= MC_REINST_RD;
                        end
                    end
                end

                // Cold Reinstall Phase 2: Erase 8 MB U27/U56/U55/U29 to 0xFF
                MC_REINST_ERASE: begin
                    if (ddr_ack) begin
                        if ((reinst_idx + 21'd1) >= REINST_ERASE_WORDS) begin
                            ddr_req              <= 1'b0;
                            ddr_we               <= 1'b0;
                            flash_cache_inval    <= 1'b1;
                            reinstall_wdog_pulse <= 1'b1;
                            mc_st                <= MC_IDLE;
                        end else begin
                            reinst_idx <= reinst_idx + 21'd1;
                            ddr_req    <= 1'b1;
                            ddr_we     <= 1'b1;
                            ddr_addr   <= DDR3_U27_WORD_BASE + {8'd0, reinst_idx + 21'd1};
                            ddr_wdata  <= 64'hFFFF_FFFF_FFFF_FFFF;
                            ddr_be     <= 8'hFF;
                        end
                    end
                end

                // Mount-time SD -> DDR3 sector load
                MC_LOAD_SD_REQ: begin
                    sd_lba[active_ch]     <= cur_lba;
                    sd_blk_cnt[active_ch] <= 6'd0;
                    sd_rd[active_ch]      <= 1'b1;
                    if (sd_ack[active_ch]) begin
                        sd_rd[active_ch] <= 1'b0;
                        mc_st            <= MC_LOAD_SD_WAIT;
                    end
                end

                MC_LOAD_SD_WAIT: begin
                    if (!sd_ack[active_ch]) begin
                        word_idx   <= 6'd0;
                        sub_idx    <= 2'd0;
                        pack_phase <= 3'd0;
                        mc_st      <= MC_LOAD_DDR_PACK;
                    end
                end

                MC_LOAD_DDR_PACK: begin
                    case (pack_phase)
                        3'd0: begin
                            sub_idx    <= 2'd1;
                            pack_phase <= 3'd1;
                        end
                        3'd1: begin
                            pack_buf[15:0] <= sec_buf_q;
                            sub_idx        <= 2'd2;
                            pack_phase     <= 3'd2;
                        end
                        3'd2: begin
                            pack_buf[31:16] <= sec_buf_q;
                            sub_idx         <= 2'd3;
                            pack_phase      <= 3'd3;
                        end
                        3'd3: begin
                            pack_buf[47:32] <= sec_buf_q;
                            pack_phase      <= 3'd4;
                        end
                        3'd4: begin
                            ddr_req      <= 1'b1;
                            ddr_we       <= 1'b1;
                            ddr_addr     <= sector_word_addr;
                            ddr_burstcnt <= 8'd1;
                            ddr_wdata    <= {sec_buf_q, pack_buf[47:0]};
                            ddr_be       <= 8'hFF;
                            pack_phase   <= 3'd0;
                            mc_st        <= MC_LOAD_DDR_WR;
                        end
                        default: pack_phase <= 3'd0;
                    endcase
                end

                MC_LOAD_DDR_WR: begin
                    if (ddr_ack) begin
                        ddr_req <= 1'b0;
                        ddr_we  <= 1'b0;
                        if (word_idx == 6'd63) begin
                            if ((cur_lba + 32'd1) >= target_sectors) begin
                                flash_cache_inval <= active_ch;
                                mc_st             <= MC_IDLE;
                            end else begin
                                cur_lba <= cur_lba + 32'd1;
                                mc_st   <= MC_LOAD_SD_REQ;
                            end
                        end else begin
                            word_idx   <= word_idx + 6'd1;
                            sub_idx    <= 2'd0;
                            pack_phase <= 3'd0;
                            mc_st      <= MC_LOAD_DDR_PACK;
                        end
                    end
                end

                // Background DDR3 -> SD dirty-sector flush
                MC_FLUSH_DDR_RD: begin
                    ddr_req      <= 1'b1;
                    ddr_we       <= 1'b0;
                    ddr_addr     <= sector_word_addr;
                    ddr_burstcnt <= 8'd1;
                    ddr_be       <= 8'hFF;
                    mc_st        <= MC_FLUSH_DDR_WAIT;
                end

                MC_FLUSH_DDR_WAIT: begin
                    if (ddr_ack)
                        ddr_req <= 1'b0;
                    if (ddr_rvalid) begin
                        ddr_req  <= 1'b0;
                        pack_buf <= ddr_rdata;
                        sub_idx  <= 2'd0;
                        mc_st    <= MC_FLUSH_UNPACK;
                    end
                end

                MC_FLUSH_UNPACK: begin
                    if (sub_idx == 2'd3) begin
                        if (word_idx == 6'd63) begin
                            mc_st <= MC_FLUSH_SD_REQ;
                        end else begin
                            word_idx <= word_idx + 6'd1;
                            mc_st    <= MC_FLUSH_DDR_RD;
                        end
                    end else begin
                        sub_idx <= sub_idx + 2'd1;
                    end
                end

                MC_FLUSH_SD_REQ: begin
                    sd_lba[active_ch]     <= cur_lba;
                    sd_blk_cnt[active_ch] <= 6'd0;
                    sd_wr[active_ch]      <= 1'b1;
                    if (sd_ack[active_ch]) begin
                        sd_wr[active_ch] <= 1'b0;
                        mc_st            <= MC_FLUSH_SD_WAIT;
                    end
                end

                MC_FLUSH_SD_WAIT: begin
                    if (!sd_ack[active_ch])
                        mc_st <= MC_IDLE;
                end

                default: mc_st <= MC_IDLE;
            endcase
        end
    end

    // Hold core in reset during Cold Reinstall or initial mount-time image load
    wire is_reinst_or_load = reinst_pend || s0_load_pend || s1_load_pend ||
                             (mc_st == MC_REINST_RD) || (mc_st == MC_REINST_RWAIT) ||
                             (mc_st == MC_REINST_WR) || (mc_st == MC_REINST_ERASE) ||
                             (mc_st == MC_LOAD_SD_REQ) || (mc_st == MC_LOAD_SD_WAIT) ||
                             (mc_st == MC_LOAD_DDR_PACK) || (mc_st == MC_LOAD_DDR_WR);

    assign media_busy = is_reinst_or_load;

    wire _unused_ok = &{1'b0, sd_buff_addr[12:8]};

endmodule
