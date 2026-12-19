// SPDX-License-Identifier: GPL-2.0-or-later
// Taito FC PCB XC95108 EXP1 bank decoder and 5x Intel/Sharp 16-bit NOR Flash WSMs
// (U30/U56/U55/U29 TE28F160S5-100 + U27 E28F400B5B80 + U26 M27C800 EPROM).

module gnet_flash_wsm
    import gnet_pkg::*;
(
    input  logic        clk_50m,
    input  logic        reset,
    input  logic        cache_inval,

    input  logic        jp1_flasher,
    input  logic  [7:0] fc_ctrl,

    input  logic [22:0] exp1_addr,
    input  logic [15:0] exp1_wdata,
    input  logic        exp1_width16,
    input  logic        exp1_rd,
    input  logic        exp1_wr,
    output logic [15:0] exp1_rdata,
    output logic        exp1_busy,

    // Single-beat / burst DDR3 client interface (clk_50m domain -> CDC in gnet_ddr3_arb)
    output logic        ddr_req,
    output logic        ddr_we,
    output logic [28:0] ddr_addr,
    output logic  [7:0] ddr_burstcnt,
    output logic [63:0] ddr_wdata,
    output logic  [7:0] ddr_be,
    input  logic        ddr_ack,
    input  logic        ddr_rvalid,
    input  logic [63:0] ddr_rdata,

    // Dirty 512-byte sector notification within 10 MB FC Flash (0..20479) for S1 persistence
    output logic        dirty_valid,
    output logic [14:0] dirty_sector
);

`ifdef GNET_FAST_SIM
    localparam int unsigned PROG_CYC_S5    = 16;
    localparam int unsigned PROG_CYC_400B5 = 14;
    localparam int unsigned ERASE_CYC_S5   = 64;
    localparam int unsigned ERASE_CYC_400B5= 56;
`else
    localparam int unsigned PROG_CYC_S5    = 462;      // 9.24 us at 50 MHz (TE28F160S5)
    localparam int unsigned PROG_CYC_400B5 = 425;      // 8.50 us at 50 MHz (E28F400B5B80)
    localparam int unsigned ERASE_CYC_S5   = 17000000; // 0.34 s at 50 MHz (TE28F160S5 64 KB)
    localparam int unsigned ERASE_CYC_400B5= 15000000; // 0.30 s at 50 MHz (E28F400B5B80)
`endif

    // Chip indices: 0=U30, 1=U27, 2=U56, 3=U55, 4=U29, 5=U26 (RO EPROM), 7=Unmapped
    localparam logic [2:0] CHIP_U30  = 3'd0;
    localparam logic [2:0] CHIP_U27  = 3'd1;
    localparam logic [2:0] CHIP_U56  = 3'd2;
    localparam logic [2:0] CHIP_U55  = 3'd3;
    localparam logic [2:0] CHIP_U29  = 3'd4;
    localparam logic [2:0] CHIP_U26  = 3'd5;
    localparam logic [2:0] CHIP_NONE = 3'd7;

    typedef enum logic [3:0] {
        WSM_ARRAY       = 4'd0,
        WSM_ID          = 4'd1,
        WSM_STATUS      = 4'd2,
        WSM_PROG_DATA   = 4'd3,
        WSM_ERASE_CONF  = 4'd4,
        WSM_LOCK_CONF   = 4'd5,
        WSM_PROGRAMMING = 4'd6,
        WSM_ERASING     = 4'd7,
        WSM_ERASE_SUSP  = 4'd8
    } wsm_mode_t;

    wsm_mode_t   chip_mode [0:4];
    logic  [7:0] chip_sr   [0:4];
    logic [24:0] chip_tmr  [0:4];
    logic        fc_ctrl4_d;

    // XC95108 EXP1 bank decode
    logic  [1:0] bank;
    logic  [2:0] dec_chip;
    logic [20:0] dec_off;
    logic [28:0] dec_ddr_base;

    assign bank = {jp1_flasher, fc_ctrl[2]};

    always_comb begin
        dec_chip     = CHIP_NONE;
        dec_off      = 21'd0;
        dec_ddr_base = DDR3_U30_WORD_BASE;

        case (bank)
            2'b00: begin
                if (exp1_addr[22:21] == 2'b00) begin
                    dec_chip     = CHIP_U30;
                    dec_off      = exp1_addr[20:0];
                    dec_ddr_base = DDR3_U30_WORD_BASE;
                end else if (exp1_addr[22:19] == 4'b0110) begin
                    dec_chip     = CHIP_U27;
                    dec_off      = {2'b00, exp1_addr[18:0]};
                    dec_ddr_base = DDR3_U27_WORD_BASE;
                end
            end
            2'b01, 2'b11: begin
                if (exp1_addr[22:21] == 2'b00) begin
                    dec_chip     = CHIP_U56;
                    dec_off      = exp1_addr[20:0];
                    dec_ddr_base = DDR3_WAVE0_BYTE_BASE[31:3];
                end else if (exp1_addr[22:21] == 2'b01) begin
                    dec_chip     = CHIP_U55;
                    dec_off      = exp1_addr[20:0];
                    dec_ddr_base = DDR3_WAVE1_BYTE_BASE[31:3];
                end else if (exp1_addr[22:21] == 2'b10) begin
                    dec_chip     = CHIP_U29;
                    dec_off      = exp1_addr[20:0];
                    dec_ddr_base = DDR3_WAVE2_BYTE_BASE[31:3];
                end
            end
            2'b10: begin
                if (exp1_addr[22:20] == 3'b000) begin
                    dec_chip     = CHIP_U26;
                    dec_off      = {1'b0, exp1_addr[19:0]};
                    dec_ddr_base = DDR3_U26_WORD_BASE;
                end else if (exp1_addr[22:20] == 3'b001) begin
                    dec_chip     = CHIP_U27;
                    dec_off      = {2'b00, exp1_addr[18:0]};
                    dec_ddr_base = DDR3_U27_WORD_BASE;
                end else if (exp1_addr[22:21] == 2'b01) begin
                    dec_chip     = CHIP_U30;
                    dec_off      = exp1_addr[20:0];
                    dec_ddr_base = DDR3_U30_WORD_BASE;
                end
            end
        endcase
    end

    function automatic logic [15:0] steer_rdata(
        input logic [15:0] w16,
        input logic        w_is16,
        input logic        addr0
    );
        if (w_is16)
            return w16;
        else
            return {8'h00, addr0 ? w16[15:8] : w16[7:0]};
    endfunction

    function automatic logic [15:0] chip_id_word(
        input logic  [2:0] cid,
        input logic  [1:0] wsel
    );
        case (wsel)
            2'd0:    return (cid == CHIP_U27) ? 16'h0089 : 16'h00B0;
            2'd1:    return (cid == CHIP_U27) ? 16'h4471 : 16'h00D0;
            default: return 16'h0000;
        endcase
    endfunction

    // Compute erase block base (64-bit word offset within chip) and length (in 64-bit words)
    function automatic logic [17:0] calc_erase_start_word(
        input logic [2:0] cid,
        input logic [7:0] off_hi // byte_off[20:13]
    );
        if (cid == CHIP_U27) begin
            if (off_hi[5:1] == 5'd0)
                return 18'h00000; // 16 KB boot block: 0x00000..0x03FFF
            else if (off_hi[5:0] == 6'd2)
                return 18'h00800; //  8 KB param 0:    0x04000..0x05FFF
            else if (off_hi[5:0] == 6'd3)
                return 18'h00C00; //  8 KB param 1:    0x06000..0x07FFF
            else if (off_hi[5:4] == 2'd0)
                return 18'h01000; // 96 KB main 0:     0x08000..0x1FFFF
            else
                return {2'b00, off_hi[5:4], 14'd0}; // 3 x 128 KB main blocks
        end else begin
            return {off_hi[7:3], 13'd0}; // Uniform 64 KB blocks on TE28F160S5
        end
    endfunction

    function automatic logic [15:0] calc_erase_len_words(
        input logic [2:0] cid,
        input logic [5:0] off_u27 // byte_off[18:13]
    );
        if (cid == CHIP_U27) begin
            if (off_u27[5:1] == 5'd0)
                return 16'd2048;  // 16 KB
            else if (off_u27 == 6'd2 || off_u27 == 6'd3)
                return 16'd1024;  //  8 KB
            else if (off_u27[5:4] == 2'd0)
                return 16'd12288; // 96 KB
            else
                return 16'd16384; // 128 KB
        end else begin
            return 16'd8192; // 64 KB
        end
    endfunction

    // Background DDR3 FSM: services CPU Array Reads, Program RMW, and Block Erase Fill
    typedef enum logic [2:0] {
        DFSM_IDLE       = 3'd0,
        DFSM_RD_REQ     = 3'd1,
        DFSM_RD_WAIT    = 3'd2,
        DFSM_PROG_RD    = 3'd3,
        DFSM_PROG_RWAIT = 3'd4,
        DFSM_PROG_WR    = 3'd5,
        DFSM_ERASE_WR   = 3'd6
    } dfsm_t;

    dfsm_t       dfsm;

    // Pending CPU array read
    logic        rd_pend;
    logic [28:0] rd_word_addr;
    logic  [2:0] rd_byte_lane;
    logic        rd_w16;

    // Pending program RMW
    logic        prog_pend;
    logic  [2:0] prog_chip;
    logic [28:0] prog_word_addr;
    logic  [1:0] prog_lane16;
    logic [15:0] prog_mask_data;
    logic [14:0] prog_sector;

    // Pending erase DDR3 fill (one active erase fill at a time)
    logic        erase_pend;
    logic  [2:0] erase_chip;
    logic [28:0] erase_cur_addr;
    logic [15:0] erase_rem_words;

    // 1-line 64-bit read cache
    logic        cache_valid;
    logic [28:0] cache_addr;
    logic [63:0] cache_data;

    logic [15:0] rdata_r;
    logic        busy_r;

    initial begin
        for (int i = 0; i < 5; i = i + 1) begin
            chip_mode[i] = WSM_ARRAY;
            chip_sr[i]   = 8'h80;
            chip_tmr[i]  = 25'd0;
        end
        fc_ctrl4_d      = 1'b1;
        dfsm            = DFSM_IDLE;
        rd_pend         = 1'b0;
        rd_word_addr    = 29'd0;
        rd_byte_lane    = 3'd0;
        rd_w16          = 1'b1;
        prog_pend       = 1'b0;
        prog_chip       = 3'd0;
        prog_word_addr  = 29'd0;
        prog_lane16     = 2'd0;
        prog_mask_data  = 16'hFFFF;
        prog_sector     = 15'd0;
        erase_pend      = 1'b0;
        erase_chip      = 3'd0;
        erase_cur_addr  = 29'd0;
        erase_rem_words = 16'd0;
        cache_valid     = 1'b0;
        cache_addr      = 29'd0;
        cache_data      = 64'hFFFF_FFFF_FFFF_FFFF;
        rdata_r         = 16'hFFFF;
        busy_r          = 1'b0;
        ddr_req         = 1'b0;
        ddr_we          = 1'b0;
        ddr_addr        = 29'd0;
        ddr_burstcnt    = 8'd1;
        ddr_wdata       = 64'hFFFF_FFFF_FFFF_FFFF;
        ddr_be          = 8'hFF;
        dirty_valid     = 1'b0;
        dirty_sector    = 15'd0;
    end

    wire [28:0] req_word_addr = dec_ddr_base + {11'd0, dec_off[20:3]};
    wire [14:0] req_sector    = req_word_addr[20:6] - DDR3_FLASH_WORD_BASE[20:6];

    // Helper: extract 16-bit lane from 64-bit word
    function automatic logic [15:0] lane16_of(input logic [63:0] q, input logic [1:0] sel);
        case (sel)
            2'd0: return q[15:0];
            2'd1: return q[31:16];
            2'd2: return q[47:32];
            2'd3: return q[63:48];
        endcase
    endfunction

    always @(posedge clk_50m) begin
        dirty_valid <= 1'b0;

        if (reset) begin
            for (int i = 0; i < 5; i = i + 1) begin
                chip_mode[i] <= WSM_ARRAY;
                chip_sr[i]   <= 8'h80;
                chip_tmr[i]  <= 25'd0;
            end
            fc_ctrl4_d      <= 1'b1;
            dfsm            <= DFSM_IDLE;
            rd_pend         <= 1'b0;
            prog_pend       <= 1'b0;
            erase_pend      <= 1'b0;
            cache_valid     <= 1'b0;
            rdata_r         <= 16'hFFFF;
            busy_r          <= 1'b0;
            ddr_req         <= 1'b0;
            ddr_we          <= 1'b0;
        end else begin
            fc_ctrl4_d <= fc_ctrl[4];

            if (cache_inval)
                cache_valid <= 1'b0;

            // Falling edge of fc_ctrl[4] (Zoom reset release) returns U27/U56/U55/U29 to Read Array
            if (fc_ctrl4_d && !fc_ctrl[4]) begin
                for (int i = 1; i < 5; i = i + 1) begin
                    if (chip_mode[i] != WSM_PROGRAMMING && chip_mode[i] != WSM_ERASING)
                        chip_mode[i] <= WSM_ARRAY;
                end
            end

            // Per-chip WSM timers
            for (int i = 0; i < 5; i = i + 1) begin
                if (chip_mode[i] == WSM_PROGRAMMING) begin
                    if (chip_tmr[i] != 25'd0) begin
                        chip_tmr[i] <= chip_tmr[i] - 25'd1;
                    end else if (!(prog_pend && (prog_chip == i[2:0]))) begin
                        chip_sr[i][7] <= 1'b1;
                        chip_mode[i]  <= WSM_STATUS;
                    end
                end else if (chip_mode[i] == WSM_ERASING) begin
                    if (chip_tmr[i] != 25'd0) begin
                        chip_tmr[i] <= chip_tmr[i] - 25'd1;
                    end else if (!(erase_pend && (erase_chip == i[2:0]))) begin
                        chip_sr[i][7] <= 1'b1;
                        chip_mode[i]  <= WSM_STATUS;
                    end
                end
            end

            // CPU EXP1 Read handling
            if (exp1_rd && !busy_r) begin
                if (dec_chip == CHIP_NONE) begin
                    rdata_r <= 16'hFFFF;
                end else if (dec_chip == CHIP_U26) begin
                    if (cache_valid && (cache_addr == req_word_addr)) begin
                        rdata_r <= steer_rdata(lane16_of(cache_data, dec_off[2:1]), exp1_width16, dec_off[0]);
                    end else begin
                        rd_pend      <= 1'b1;
                        rd_word_addr <= req_word_addr;
                        rd_byte_lane <= dec_off[2:0];
                        rd_w16       <= exp1_width16;
                        busy_r       <= 1'b1;
                    end
                end else begin : blk_chip_rd
                    wsm_mode_t eff_mode;
                    eff_mode = (fc_ctrl4_d && !fc_ctrl[4] && (dec_chip >= CHIP_U27) &&
                                (chip_mode[dec_chip] != WSM_PROGRAMMING) &&
                                (chip_mode[dec_chip] != WSM_ERASING)) ? WSM_ARRAY : chip_mode[dec_chip];
                    case (eff_mode)
                        WSM_ARRAY, WSM_ERASE_SUSP: begin
                            if (cache_valid && (cache_addr == req_word_addr)) begin
                                rdata_r <= steer_rdata(lane16_of(cache_data, dec_off[2:1]), exp1_width16, dec_off[0]);
                            end else begin
                                rd_pend      <= 1'b1;
                                rd_word_addr <= req_word_addr;
                                rd_byte_lane <= dec_off[2:0];
                                rd_w16       <= exp1_width16;
                                busy_r       <= 1'b1;
                            end
                        end
                        WSM_ID: begin
                            rdata_r <= steer_rdata(chip_id_word(dec_chip, dec_off[2:1]), exp1_width16, dec_off[0]);
                        end
                        default: begin
                            rdata_r <= steer_rdata({8'h00, chip_sr[dec_chip]}, exp1_width16, dec_off[0]);
                        end
                    endcase
                end
            end

            // CPU EXP1 Write handling (WSM command state machine)
            if (exp1_wr && (dec_chip <= CHIP_U29)) begin : blk_wsm_wr
                logic [7:0] cmd;
                cmd = exp1_wdata[7:0];

                case (chip_mode[dec_chip])
                    WSM_PROG_DATA: begin
                        chip_mode[dec_chip]   <= WSM_PROGRAMMING;
                        chip_sr[dec_chip][7]  <= 1'b0;
                        chip_tmr[dec_chip]    <= (dec_chip == CHIP_U27) ? PROG_CYC_400B5[24:0] : PROG_CYC_S5[24:0];
                        prog_pend             <= 1'b1;
                        prog_chip             <= dec_chip;
                        prog_word_addr        <= req_word_addr;
                        prog_lane16           <= dec_off[2:1];
                        if (exp1_width16)
                            prog_mask_data <= exp1_wdata;
                        else if (dec_off[0])
                            prog_mask_data <= {exp1_wdata[7:0], 8'hFF};
                        else
                            prog_mask_data <= {8'hFF, exp1_wdata[7:0]};
                        prog_sector           <= req_sector;
                        cache_valid           <= 1'b0;
                    end

                    WSM_ERASE_CONF: begin
                        if (cmd == 8'hD0) begin
                            chip_mode[dec_chip]  <= WSM_ERASING;
                            chip_sr[dec_chip][7] <= 1'b0;
                            chip_tmr[dec_chip]   <= (dec_chip == CHIP_U27) ? ERASE_CYC_400B5[24:0] : ERASE_CYC_S5[24:0];
                            erase_pend           <= 1'b1;
                            erase_chip           <= dec_chip;
                            erase_cur_addr       <= dec_ddr_base + {11'd0, calc_erase_start_word(dec_chip, dec_off[20:13])};
                            erase_rem_words      <= calc_erase_len_words(dec_chip, dec_off[18:13]);
                            cache_valid          <= 1'b0;
                        end else begin
                            chip_sr[dec_chip][5:4] <= 2'b11;
                            chip_mode[dec_chip]    <= WSM_STATUS;
                        end
                    end

                    WSM_LOCK_CONF: begin
                        chip_sr[dec_chip][7] <= 1'b1;
                        chip_mode[dec_chip]  <= WSM_STATUS;
                    end

                    WSM_ERASING: begin
                        if (cmd == 8'hB0) begin
                            chip_sr[dec_chip][7:6] <= 2'b11;
                            chip_mode[dec_chip]    <= WSM_ERASE_SUSP;
                        end else if (cmd == 8'h70) begin
                            // Status read already returned while erasing
                        end
                    end

                    WSM_ERASE_SUSP: begin
                        if (cmd == 8'hD0) begin
                            chip_sr[dec_chip][7:6] <= 2'b00;
                            chip_mode[dec_chip]    <= WSM_ERASING;
                        end else if (cmd == 8'hFF || cmd == 8'hF0) begin
                            // Remains suspended; reads return array data
                        end else if (cmd == 8'h70) begin
                            chip_mode[dec_chip] <= WSM_STATUS;
                        end
                    end

                    WSM_PROGRAMMING: begin
                        // Ignore commands while programming except status poll
                    end

                    default: begin
                        case (cmd)
                            8'hFF, 8'hF0: chip_mode[dec_chip] <= WSM_ARRAY;
                            8'h90:        chip_mode[dec_chip] <= WSM_ID;
                            8'h70:        chip_mode[dec_chip] <= WSM_STATUS;
                            8'h50:        chip_sr[dec_chip][5:1] <= 5'd0;
                            8'h40, 8'h10: chip_mode[dec_chip] <= WSM_PROG_DATA;
                            8'h20:        chip_mode[dec_chip] <= WSM_ERASE_CONF;
                            8'h60:        chip_mode[dec_chip] <= WSM_LOCK_CONF;
                            8'hD0: begin
                                if (chip_sr[dec_chip][6]) begin
                                    chip_sr[dec_chip][7:6] <= 2'b00;
                                    chip_mode[dec_chip]    <= WSM_ERASING;
                                end
                            end
                            default: ;
                        endcase
                    end
                endcase
            end

            // Shared DDR3 transaction FSM (CPU reads highest priority, then Program RMW, then Erase fill)
            case (dfsm)
                DFSM_IDLE: begin
                    ddr_req <= 1'b0;
                    ddr_we  <= 1'b0;
                    if (rd_pend) begin
                        ddr_req      <= 1'b1;
                        ddr_we       <= 1'b0;
                        ddr_addr     <= rd_word_addr;
                        ddr_burstcnt <= 8'd1;
                        ddr_be       <= 8'hFF;
                        dfsm         <= DFSM_RD_REQ;
                    end else if (prog_pend) begin
                        ddr_req      <= 1'b1;
                        ddr_we       <= 1'b0;
                        ddr_addr     <= prog_word_addr;
                        ddr_burstcnt <= 8'd1;
                        ddr_be       <= 8'hFF;
                        dfsm         <= DFSM_PROG_RD;
                    end else if (erase_pend && (chip_mode[erase_chip] == WSM_ERASING)) begin
                        if (erase_rem_words == 16'd0) begin
                            erase_pend <= 1'b0;
                        end else begin
                            ddr_req      <= 1'b1;
                            ddr_we       <= 1'b1;
                            ddr_addr     <= erase_cur_addr;
                            ddr_burstcnt <= 8'd1;
                            ddr_wdata    <= 64'hFFFF_FFFF_FFFF_FFFF;
                            ddr_be       <= 8'hFF;
                            dfsm         <= DFSM_ERASE_WR;
                        end
                    end
                end

                DFSM_RD_REQ: begin
                    if (ddr_ack) begin
                        ddr_req <= 1'b0;
                        dfsm    <= DFSM_RD_WAIT;
                    end
                end

                DFSM_RD_WAIT: begin
                    if (ddr_rvalid) begin
                        cache_valid <= 1'b1;
                        cache_addr  <= rd_word_addr;
                        cache_data  <= ddr_rdata;
                        rdata_r     <= steer_rdata(lane16_of(ddr_rdata, rd_byte_lane[2:1]), rd_w16, rd_byte_lane[0]);
                        rd_pend     <= 1'b0;
                        busy_r      <= 1'b0;
                        dfsm        <= DFSM_IDLE;
                    end
                end

                DFSM_PROG_RD: begin
                    if (ddr_ack) begin
                        ddr_req <= 1'b0;
                        dfsm    <= DFSM_PROG_RWAIT;
                    end
                end

                DFSM_PROG_RWAIT: begin
                    if (ddr_rvalid) begin : blk_rmw
                        logic [15:0] old16;
                        logic [15:0] new16;
                        old16        = lane16_of(ddr_rdata, prog_lane16);
                        new16        = old16 & prog_mask_data;
                        ddr_req      <= 1'b1;
                        ddr_we       <= 1'b1;
                        ddr_addr     <= prog_word_addr;
                        ddr_burstcnt <= 8'd1;
                        ddr_be       <= 8'b0000_0011 << {prog_lane16, 1'b0};
                        ddr_wdata    <= {new16, new16, new16, new16};
                        dfsm         <= DFSM_PROG_WR;
                    end
                end

                DFSM_PROG_WR: begin
                    if (ddr_ack) begin
                        ddr_req      <= 1'b0;
                        ddr_we       <= 1'b0;
                        prog_pend    <= 1'b0;
                        dirty_valid  <= 1'b1;
                        dirty_sector <= prog_sector;
                        dfsm         <= DFSM_IDLE;
                    end
                end

                DFSM_ERASE_WR: begin
                    if (ddr_ack) begin
                        ddr_req         <= 1'b0;
                        ddr_we          <= 1'b0;
                        erase_cur_addr  <= erase_cur_addr + 29'd1;
                        erase_rem_words <= erase_rem_words - 16'd1;
                        // Notify 512-byte dirty sector at every 64-word boundary
                        if (erase_cur_addr[5:0] == 6'd63) begin
                            dirty_valid  <= 1'b1;
                            dirty_sector <= erase_cur_addr[20:6] - DDR3_FLASH_WORD_BASE[20:6];
                        end
                        dfsm <= DFSM_IDLE;
                    end
                end

                default: dfsm <= DFSM_IDLE;
            endcase
        end
    end

    assign exp1_rdata = rdata_r;
    assign exp1_busy  = busy_r;

    wire _unused_ok = &{1'b0, fc_ctrl[7:5], fc_ctrl[3], fc_ctrl[1:0]};

endmodule
