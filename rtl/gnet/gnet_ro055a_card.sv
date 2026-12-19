// SPDX-License-Identifier: GPL-2.0-or-later
// Taito RO-055A Type-1 PCMCIA G-Card (TE6350B IDE/PCMCIA controller + TC58V32FT NAND array).

module gnet_ro055a_card
    import gnet_pkg::*;
(
    input  logic        clk_50m,
    input  logic        reset,
    input  logic        card_reset,

    // ioctl_index == 0 metadata stream (25'h08_0010..08_040F: 512 B IDNT + 256 B CIS + 5 B key)
    input  logic        ioctl_download,
    input  logic [15:0] ioctl_index,
    input  logic        ioctl_wr,
    input  logic [24:0] ioctl_addr,
    input  logic [15:0] ioctl_dout,

    // PCMCIA Attribute Memory port (EXP1 Bank 0 0x1F200000..0x1F2FFFFF)
    input  logic  [9:0] attr_reg_idx, // exp1_addr[10:1]
    input  logic [15:0] attr_wdata,
    input  logic        attr_rd,
    input  logic        attr_wr,
    output logic [15:0] attr_rdata,

    // ATA Taskfile port (EXP3 0x1FB00000..0x1FB0000F)
    input  logic  [3:0] ata_reg,
    input  logic [15:0] ata_wdata,
    input  logic        ata_width16,
    input  logic        ata_rd,
    input  logic        ata_wr,
    output logic [15:0] ata_rdata,

    output logic        card_ready,
    output logic        card_activity,

    // Single-beat 64-bit DDR3 client interface (clk_50m -> CDC in gnet_ddr3_arb)
    output logic        ddr_req,
    output logic        ddr_we,
    output logic [28:0] ddr_addr,
    output logic  [7:0] ddr_burstcnt,
    output logic [63:0] ddr_wdata,
    output logic  [7:0] ddr_be,
    input  logic        ddr_ack,
    input  logic        ddr_rvalid,
    input  logic [63:0] ddr_rdata,

    // Dirty 512-byte sector writeback notification for S0 persistence
    output logic        dirty_valid,
    output logic [31:0] dirty_lba
);

`ifdef GNET_FAST_SIM
    localparam int unsigned NAND_RD_FIRST_CYC = 32;
    localparam int unsigned NAND_RD_NEXT_CYC  = 24;
    localparam int unsigned NAND_WR_CYC       = 64;
`else
    localparam int unsigned NAND_RD_FIRST_CYC = 1100;  //  22 us at 50 MHz (TC58V32FT page read)
    localparam int unsigned NAND_RD_NEXT_CYC  = 900;   //  18 us at 50 MHz (TC58V32FT sequential)
    localparam int unsigned NAND_WR_CYC       = 12500; // 250 us at 50 MHz (TC58V32FT page program)
`endif

    // Reset-free M10K storage: IDENTIFY DEVICE (256x16), CIS (2x128x8), Sector buffer (2x256x8)
    (* ramstyle = "M10K" *) logic [15:0] idnt_ram [0:255];
    (* ramstyle = "M10K" *) logic  [7:0] cis_lo   [0:127];
    (* ramstyle = "M10K" *) logic  [7:0] cis_hi   [0:127];
    (* ramstyle = "M10K" *) logic  [7:0] sec_lo   [0:255];
    (* ramstyle = "M10K" *) logic  [7:0] sec_hi   [0:255];

    logic [15:0] idnt_q;
    logic  [7:0] cis_q_lo;
    logic  [7:0] cis_q_hi;
    logic  [7:0] sec_q_lo;
    logic  [7:0] sec_q_hi;

    // Card metadata & Type-1 security lock
    logic  [7:0] card_key [0:4];
    logic  [8:0] lock_mask;
    logic  [7:0] idnt_heads;
    logic  [7:0] idnt_spt;
    logic [31:0] idnt_max_lba;

    // Attribute memory control registers
    logic  [7:0] attr_mode;
    logic  [7:0] attr_cor;
    logic  [7:0] attr_ccsr;
    logic        attr_rd_was_cis;
    logic        attr_rd_cis_odd;
    logic [15:0] attr_reg_rdata;

    // ATA Taskfile registers
    logic  [7:0] ata_error;
    logic  [7:0] ata_features;
    logic  [7:0] ata_sec_cnt;
    logic  [7:0] ata_sec_num;
    logic  [7:0] ata_cyl_lo;
    logic  [7:0] ata_cyl_hi;
    logic  [7:0] ata_devhead;
    logic  [7:0] ata_devctrl;
    logic  [7:0] mult_count;

    logic        st_bsy;
    logic        st_drdy;
    logic        st_dsc;
    logic        st_drq;
    logic        st_err;

    logic  [7:0] cur_heads;
    logic  [7:0] cur_spt;

    // Sector transfer engine state
    typedef enum logic [3:0] {
        CF_IDLE       = 4'd0,
        CF_CALC_LBA1  = 4'd1,
        CF_CALC_LBA2  = 4'd2,
        CF_RD_FETCH   = 4'd3,
        CF_RD_WAIT    = 4'd4,
        CF_RD_UNPACK  = 4'd5,
        CF_RD_TMR     = 4'd6,
        CF_PREFETCH   = 4'd7,
        CF_WR_PACK    = 4'd8,
        CF_WR_DDR     = 4'd9,
        CF_WR_TMR     = 4'd10
    } cf_state_t;

    cf_state_t   cf_st;
    logic  [7:0] pending_cmd;
    logic [31:0] cur_lba;
    logic  [8:0] sec_rem;
    logic        xfer_is_idnt;
    logic        xfer_is_write;
    logic        first_sector;
    logic [13:0] nand_tmr;

    // CHS multiply pipeline registers
    logic [23:0] chs_cyl_heads;
    logic [23:0] chs_track_idx;
    logic  [7:0] chs_sec0;

    // 512-byte PIO & DDR3 pack/unpack pointers
    logic  [9:0] pio_byte_idx;
    logic  [5:0] ddr_word_idx; // 0..63 (64 x 8 B = 512 B)
    logic  [1:0] sub_word_idx; // 0..3 (4 x 16-bit words per 64-bit DDR3 word)
    logic [63:0] pack_buf;

    logic [15:0] ata_rdata_r;

    initial begin
        for (int i = 0; i < 256; i = i + 1) begin
            idnt_ram[i] = 16'h0000;
            sec_lo[i]   = 8'h00;
            sec_hi[i]   = 8'h00;
        end
        for (int i = 0; i < 128; i = i + 1) begin
            cis_lo[i] = 8'hFF;
            cis_hi[i] = 8'hFF;
        end
        idnt_q          = 16'h0000;
        cis_q_lo        = 8'h00;
        cis_q_hi        = 8'h00;
        sec_q_lo        = 8'h00;
        sec_q_hi        = 8'h00;
        for (int i = 0; i < 5; i = i + 1)
            card_key[i] = 8'h00;
        lock_mask       = 9'h1FF;
        idnt_heads      = 8'd8;
        idnt_spt        = 8'd16;
        idnt_max_lba    = 32'd80000;
        attr_mode       = 8'h00;
        attr_cor        = 8'h00;
        attr_ccsr       = 8'h00;
        attr_rd_was_cis = 1'b0;
        attr_rd_cis_odd = 1'b0;
        attr_reg_rdata  = 16'h0000;
        ata_error       = 8'h01;
        ata_features    = 8'h00;
        ata_sec_cnt     = 8'h01;
        ata_sec_num     = 8'h01;
        ata_cyl_lo      = 8'h00;
        ata_cyl_hi      = 8'h00;
        ata_devhead     = 8'hA0;
        ata_devctrl     = 8'h00;
        mult_count      = 8'd1;
        st_bsy          = 1'b0;
        st_drdy         = 1'b1;
        st_dsc          = 1'b1;
        st_drq          = 1'b0;
        st_err          = 1'b0;
        cur_heads       = 8'd8;
        cur_spt         = 8'd16;
        cf_st           = CF_IDLE;
        pending_cmd     = 8'h00;
        cur_lba         = 32'd0;
        sec_rem         = 9'd0;
        xfer_is_idnt    = 1'b0;
        xfer_is_write   = 1'b0;
        first_sector    = 1'b1;
        nand_tmr        = 14'd0;
        chs_cyl_heads   = 24'd0;
        chs_track_idx   = 24'd0;
        chs_sec0        = 8'd0;
        pio_byte_idx    = 10'd0;
        ddr_word_idx    = 6'd0;
        sub_word_idx    = 2'd0;
        pack_buf        = 64'd0;
        ata_rdata_r     = 16'h0000;
        ddr_req         = 1'b0;
        ddr_we          = 1'b0;
        ddr_addr        = 29'd0;
        ddr_burstcnt    = 8'd1;
        ddr_wdata       = 64'd0;
        ddr_be          = 8'hFF;
        dirty_valid     = 1'b0;
        dirty_lba       = 32'd0;
    end

    // ioctl_index == 0 metadata stream decode (25'h08_0010..25'h08_040F)
    wire        meta_hit  = ioctl_download && (ioctl_index == 16'd0) && ioctl_wr &&
                            (ioctl_addr >= IOCTL_META_START) && (ioctl_addr <= IOCTL_META_END);
    wire [24:0] meta_off  = ioctl_addr - IOCTL_META_START;
    wire        idnt_we   = meta_hit && !meta_off[9];
    wire        cis_we    = meta_hit && (meta_off[9:8] == 2'b10);
    wire        key_we    = meta_hit && (meta_off[9:8] == 2'b11);

    // Sector buffer write/read control (lookahead read address supports back-to-back PIO reads)
    wire       pio_data_wr    = ata_wr && (ata_reg == 4'h0) && st_drq && xfer_is_write && !st_bsy;
    wire       pio_data_rd    = ata_rd && (ata_reg == 4'h0) && st_drq && !xfer_is_write && !st_bsy;
    wire [9:0] pio_rd_look    = pio_data_rd ? (pio_byte_idx + (ata_width16 ? 10'd2 : 10'd1)) : pio_byte_idx;
    wire       unpack_we      = (cf_st == CF_RD_UNPACK);
    wire       sec_we_lo      = unpack_we || (pio_data_wr && (ata_width16 || !pio_byte_idx[0]));
    wire       sec_we_hi      = unpack_we || (pio_data_wr && (ata_width16 ||  pio_byte_idx[0]));
    wire [7:0] sec_rw_addr    = (cf_st == CF_RD_UNPACK) ? {ddr_word_idx, sub_word_idx} :
                                (cf_st == CF_WR_PACK)   ? {ddr_word_idx, sub_word_idx} :
                                pio_rd_look[8:1];

    // M10K address muxes
    wire [7:0] idnt_addr = idnt_we ? meta_off[8:1] : pio_rd_look[8:1];
    wire [6:0] cis_addr  = cis_we  ? meta_off[7:1] : attr_reg_idx[7:1];

    logic [15:0] unpack_w16;
    always_comb begin
        case (sub_word_idx)
            2'd0: unpack_w16 = pack_buf[15:0];
            2'd1: unpack_w16 = pack_buf[31:16];
            2'd2: unpack_w16 = pack_buf[47:32];
            2'd3: unpack_w16 = pack_buf[63:48];
        endcase
    end

    wire [7:0] sec_wdata_lo = unpack_we ? unpack_w16[7:0]  : ata_wdata[7:0];
    wire [7:0] sec_wdata_hi = unpack_we ? unpack_w16[15:8] : (ata_width16 ? ata_wdata[15:8] : ata_wdata[7:0]);

    // Reset-free M10K inference blocks
    always @(posedge clk_50m) begin
        if (idnt_we)
            idnt_ram[idnt_addr] <= ioctl_dout;
        idnt_q <= idnt_ram[idnt_addr];
    end

    always @(posedge clk_50m) begin
        if (cis_we) begin
            cis_lo[cis_addr] <= ioctl_dout[7:0];
            cis_hi[cis_addr] <= ioctl_dout[15:8];
        end
        cis_q_lo <= cis_lo[cis_addr];
        cis_q_hi <= cis_hi[cis_addr];
    end

    always @(posedge clk_50m) begin
        if (sec_we_lo)
            sec_lo[sec_rw_addr] <= sec_wdata_lo;
        sec_q_lo <= sec_lo[sec_rw_addr];
    end

    always @(posedge clk_50m) begin
        if (sec_we_hi)
            sec_hi[sec_rw_addr] <= sec_wdata_hi;
        sec_q_hi <= sec_hi[sec_rw_addr];
    end

    // Metadata geometry and Type-1 5-byte key capture (persists across reset)
    always @(posedge clk_50m) begin
        if (idnt_we) begin
            case (meta_off[8:1])
                8'd3:  idnt_heads         <= (ioctl_dout[7:0] == 8'd0) ? 8'd8  : ioctl_dout[7:0];
                8'd6:  idnt_spt           <= (ioctl_dout[7:0] == 8'd0) ? 8'd16 : ioctl_dout[7:0];
                8'd60: idnt_max_lba[15:0] <= ioctl_dout;
                8'd61: idnt_max_lba[31:16]<= ioctl_dout;
                default: ;
            endcase
        end
        if (key_we) begin
            case (meta_off[7:1])
                7'd0: begin
                    card_key[0] <= ioctl_dout[7:0];
                    card_key[1] <= ioctl_dout[15:8];
                end
                7'd1: begin
                    card_key[2] <= ioctl_dout[7:0];
                    card_key[3] <= ioctl_dout[15:8];
                end
                7'd2: begin
                    card_key[4] <= ioctl_dout[7:0];
                end
                default: ;
            endcase
        end
    end

    wire [7:0]  ata_status_byte = {st_bsy, st_drdy, 1'b0, st_dsc, st_drq, 1'b0, 1'b0, st_err};
    wire        card_locked     = (lock_mask != 9'h000);
    wire [15:0] pio_cur_w16     = xfer_is_idnt ? idnt_q : {sec_q_hi, sec_q_lo};
    // Clamp accessible G-Card span to 64 MB (131,072 sectors) inside 0x3400_0000..0x37FF_FFFF
    wire [31:0] eff_max_lba     = (idnt_max_lba > 32'd131072) ? 32'd131072 : idnt_max_lba;

    // Pack stage counter: 1 extra cycle for M10K read latency during CF_WR_PACK
    logic [2:0] pack_phase;
    initial pack_phase = 3'd0;

    always @(posedge clk_50m) begin
        dirty_valid <= 1'b0;

        if (reset || card_reset) begin
            lock_mask       <= 9'h1FF;
            attr_mode       <= 8'h00;
            attr_cor        <= 8'h00;
            attr_ccsr       <= 8'h00;
            attr_rd_was_cis <= 1'b0;
            attr_reg_rdata  <= 16'h0000;
            ata_error       <= 8'h01;
            ata_features    <= 8'h00;
            ata_sec_cnt     <= 8'h01;
            ata_sec_num     <= 8'h01;
            ata_cyl_lo      <= 8'h00;
            ata_cyl_hi      <= 8'h00;
            ata_devhead     <= 8'hA0;
            ata_devctrl     <= 8'h00;
            mult_count      <= 8'd1;
            st_bsy          <= 1'b0;
            st_drdy         <= 1'b1;
            st_dsc          <= 1'b1;
            st_drq          <= 1'b0;
            st_err          <= 1'b0;
            cur_heads       <= idnt_heads;
            cur_spt         <= idnt_spt;
            cf_st           <= CF_IDLE;
            pending_cmd     <= 8'h00;
            cur_lba         <= 32'd0;
            sec_rem         <= 9'd0;
            xfer_is_idnt    <= 1'b0;
            xfer_is_write   <= 1'b0;
            first_sector    <= 1'b1;
            nand_tmr        <= 14'd0;
            pio_byte_idx    <= 10'd0;
            ddr_word_idx    <= 6'd0;
            sub_word_idx    <= 2'd0;
            pack_phase      <= 3'd0;
            ddr_req         <= 1'b0;
            ddr_we          <= 1'b0;
        end else begin
            // NAND timing counter ticks down in parallel with DDR3 transfers
            if (nand_tmr != 14'd0)
                nand_tmr <= nand_tmr - 14'd1;

            // PCMCIA Attribute Memory writes
            if (attr_wr) begin
                if (attr_reg_idx == 10'h007) begin
                    attr_mode <= attr_wdata[7:0];
                end else if (attr_reg_idx == 10'h100) begin
                    attr_cor <= attr_wdata[7:0];
                    if (attr_wdata[7]) begin
                        // COR SRESET resets ATA taskfile without relocking Type-1 key
                        ata_error   <= 8'h01;
                        ata_sec_cnt <= 8'h01;
                        ata_sec_num <= 8'h01;
                        ata_cyl_lo  <= 8'h00;
                        ata_cyl_hi  <= 8'h00;
                        ata_devhead <= 8'hA0;
                        st_bsy      <= 1'b0;
                        st_drdy     <= 1'b1;
                        st_dsc      <= 1'b1;
                        st_drq      <= 1'b0;
                        st_err      <= 1'b0;
                        cf_st       <= CF_IDLE;
                        ddr_req     <= 1'b0;
                    end
                end else if (attr_reg_idx == 10'h101) begin
                    attr_ccsr <= attr_wdata[7:0];
                end else if ((attr_reg_idx >= 10'h280) && (attr_reg_idx <= 10'h288)) begin : blk_unlock
                    logic [3:0] pos;
                    logic [7:0] expected_k;
                    pos        = attr_reg_idx[3:0];
                    expected_k = (pos < 4'd5) ? card_key[pos[2:0]] : 8'h00;
                    if (attr_wdata[7:0] == expected_k)
                        lock_mask[pos] <= 1'b0;
                    else
                        lock_mask[pos] <= 1'b1;
                end
            end

            // PCMCIA Attribute Memory reads
            if (attr_rd) begin
                attr_rd_was_cis <= (attr_reg_idx[9:8] == 2'b00);
                attr_rd_cis_odd <= attr_reg_idx[0];
                case (attr_reg_idx)
                    10'h100: attr_reg_rdata <= {8'h00, attr_cor};
                    10'h101: attr_reg_rdata <= {8'h00, attr_ccsr};
                    10'h102: attr_reg_rdata <= 16'h002E;
                    10'h201: attr_reg_rdata <= card_locked ? 16'h0001 : 16'h0000;
                    default: attr_reg_rdata <= 16'h0000;
                endcase
            end

            // ATA Taskfile writes
            if (ata_wr) begin
                case (ata_reg)
                    4'h0: begin
                        if (st_drq && xfer_is_write && !st_bsy) begin : blk_pio_wr
                            logic [9:0] next_idx;
                            next_idx = pio_byte_idx + (ata_width16 ? 10'd2 : 10'd1);
                            if (next_idx >= 10'd512) begin
                                pio_byte_idx <= 10'd0;
                                st_drq       <= 1'b0;
                                st_bsy       <= 1'b1;
                                nand_tmr     <= NAND_WR_CYC[13:0];
                                ddr_word_idx <= 6'd0;
                                sub_word_idx <= 2'd0;
                                pack_phase   <= 3'd0;
                                cf_st        <= CF_WR_PACK;
                            end else begin
                                pio_byte_idx <= next_idx;
                            end
                        end
                    end
                    4'h1: ata_features <= ata_wdata[7:0];
                    4'h2: ata_sec_cnt  <= ata_wdata[7:0];
                    4'h3: ata_sec_num  <= ata_wdata[7:0];
                    4'h4: ata_cyl_lo   <= ata_wdata[7:0];
                    4'h5: ata_cyl_hi   <= ata_wdata[7:0];
                    4'h6: ata_devhead  <= ata_wdata[7:0];
                    4'hE: begin
                        ata_devctrl <= ata_wdata[7:0];
                        if (ata_wdata[2]) begin
                            // ATA SRST
                            ata_error   <= 8'h01;
                            ata_sec_cnt <= 8'h01;
                            ata_sec_num <= 8'h01;
                            ata_cyl_lo  <= 8'h00;
                            ata_cyl_hi  <= 8'h00;
                            ata_devhead <= 8'hA0;
                            st_bsy      <= 1'b0;
                            st_drdy     <= 1'b1;
                            st_dsc      <= 1'b1;
                            st_drq      <= 1'b0;
                            st_err      <= 1'b0;
                            cf_st       <= CF_IDLE;
                            ddr_req     <= 1'b0;
                        end
                    end
                    4'h7: begin : blk_ata_cmd
                        logic [7:0] cmd;
                        cmd = ata_wdata[7:0];
                        if (!st_bsy) begin
                            case (cmd)
                                8'h20, 8'h21, 8'hC4,
                                8'h30, 8'h31, 8'hC5,
                                8'h40, 8'h41: begin
                                    if (card_locked) begin
                                        st_bsy    <= 1'b0;
                                        st_drdy   <= 1'b0;
                                        st_dsc    <= 1'b0;
                                        st_drq    <= 1'b0;
                                        st_err    <= 1'b1;
                                        ata_error <= 8'h04;
                                    end else begin
                                        pending_cmd  <= cmd;
                                        st_bsy       <= 1'b1;
                                        st_drq       <= 1'b0;
                                        st_err       <= 1'b0;
                                        ata_error    <= 8'h00;
                                        sec_rem      <= (ata_sec_cnt == 8'd0) ? 9'd256 : {1'b0, ata_sec_cnt};
                                        first_sector <= 1'b1;
                                        xfer_is_idnt <= 1'b0;
                                        xfer_is_write<= (cmd == 8'h30 || cmd == 8'h31 || cmd == 8'hC5);
                                        if (ata_devhead[6]) begin
                                            cur_lba <= {4'd0, ata_devhead[3:0], ata_cyl_hi, ata_cyl_lo, ata_sec_num};
                                            cf_st   <= CF_CALC_LBA2;
                                        end else begin
                                            chs_cyl_heads <= ({8'd0, ata_cyl_hi, ata_cyl_lo}) * ({16'd0, cur_heads});
                                            chs_sec0      <= (ata_sec_num == 8'd0) ? 8'd0 : (ata_sec_num - 8'd1);
                                            cf_st         <= CF_CALC_LBA1;
                                        end
                                    end
                                end

                                8'hEC: begin
                                    if (card_locked) begin
                                        st_bsy    <= 1'b0;
                                        st_drdy   <= 1'b0;
                                        st_dsc    <= 1'b0;
                                        st_drq    <= 1'b0;
                                        st_err    <= 1'b1;
                                        ata_error <= 8'h04;
                                    end else begin
                                        st_bsy        <= 1'b1;
                                        st_drdy       <= 1'b1;
                                        st_dsc        <= 1'b1;
                                        st_drq        <= 1'b0;
                                        st_err        <= 1'b0;
                                        ata_error     <= 8'h00;
                                        xfer_is_idnt  <= 1'b1;
                                        xfer_is_write <= 1'b0;
                                        sec_rem       <= 9'd1;
                                        pio_byte_idx  <= 10'd0;
                                        cf_st         <= CF_PREFETCH;
                                    end
                                end

                                8'h90: begin
                                    ata_error <= 8'h01;
                                    st_bsy    <= 1'b0;
                                    st_drdy   <= 1'b1;
                                    st_dsc    <= 1'b1;
                                    st_drq    <= 1'b0;
                                    st_err    <= 1'b0;
                                end

                                8'h91: begin
                                    cur_heads <= {4'd0, ata_devhead[3:0]} + 8'd1;
                                    cur_spt   <= (ata_sec_cnt == 8'd0) ? 8'd16 : ata_sec_cnt;
                                    ata_error <= 8'h00;
                                    st_bsy    <= 1'b0;
                                    st_drdy   <= 1'b1;
                                    st_dsc    <= 1'b1;
                                    st_drq    <= 1'b0;
                                    st_err    <= 1'b0;
                                end

                                8'hC6: begin
                                    mult_count <= (ata_sec_cnt == 8'd0) ? 8'd1 : ata_sec_cnt;
                                    ata_error  <= 8'h00;
                                    st_bsy     <= 1'b0;
                                    st_drdy    <= 1'b1;
                                    st_dsc     <= 1'b1;
                                    st_drq     <= 1'b0;
                                    st_err     <= 1'b0;
                                end

                                8'hE0, 8'hE1, 8'hE2, 8'hE3,
                                8'hE5, 8'hE6, 8'hE7, 8'hEF: begin
                                    if (cmd == 8'hE5)
                                        ata_sec_cnt <= 8'hFF;
                                    ata_error <= 8'h00;
                                    st_bsy    <= 1'b0;
                                    st_drdy   <= 1'b1;
                                    st_dsc    <= 1'b1;
                                    st_drq    <= 1'b0;
                                    st_err    <= 1'b0;
                                end

                                default: begin
                                    ata_error <= 8'h04;
                                    st_bsy    <= 1'b0;
                                    st_drdy   <= 1'b1;
                                    st_dsc    <= 1'b1;
                                    st_drq    <= 1'b0;
                                    st_err    <= 1'b1;
                                end
                            endcase
                        end
                    end
                    default: ;
                endcase
            end

            // ATA Taskfile reads
            if (ata_rd) begin : blk_ata_rd
                logic [7:0] rbyte;
                rbyte = 8'h00;
                case (ata_reg)
                    4'h0: begin
                        if (ata_width16) begin
                            ata_rdata_r <= pio_cur_w16;
                        end else begin
                            ata_rdata_r <= {8'h00, pio_byte_idx[0] ? pio_cur_w16[15:8] : pio_cur_w16[7:0]};
                        end
                        if (pio_data_rd) begin : blk_pio_rd
                            logic [9:0] next_idx;
                            next_idx = pio_byte_idx + (ata_width16 ? 10'd2 : 10'd1);
                            if (next_idx >= 10'd512) begin
                                pio_byte_idx <= 10'd0;
                                st_drq       <= 1'b0;
                                if (xfer_is_idnt || (sec_rem <= 9'd1)) begin
                                    sec_rem      <= 9'd0;
                                    xfer_is_idnt <= 1'b0;
                                    ata_sec_cnt  <= 8'd0;
                                    st_drdy      <= 1'b1;
                                    st_dsc       <= 1'b1;
                                end else if ((cur_lba + 32'd1) >= eff_max_lba) begin
                                    sec_rem      <= 9'd0;
                                    st_drdy      <= 1'b1;
                                    st_dsc       <= 1'b1;
                                    st_err       <= 1'b1;
                                    ata_error    <= 8'h10; // IDNF
                                end else begin
                                    sec_rem      <= sec_rem - 9'd1;
                                    ata_sec_cnt  <= sec_rem[7:0] - 8'd1;
                                    cur_lba      <= cur_lba + 32'd1;
                                    first_sector <= 1'b0;
                                    st_bsy       <= 1'b1;
                                    nand_tmr     <= NAND_RD_NEXT_CYC[13:0];
                                    ddr_word_idx <= 6'd0;
                                    cf_st        <= CF_RD_FETCH;
                                end
                            end else begin
                                pio_byte_idx <= next_idx;
                            end
                        end
                    end
                    4'h1: rbyte = ata_error;
                    4'h2: rbyte = ata_sec_cnt;
                    4'h3: rbyte = ata_sec_num;
                    4'h4: rbyte = ata_cyl_lo;
                    4'h5: rbyte = ata_cyl_hi;
                    4'h6: rbyte = ata_devhead;
                    4'h7: rbyte = ata_status_byte;
                    4'hE: rbyte = ata_status_byte;
                    4'hF: rbyte = 8'h00;
                    default: rbyte = 8'hFF;
                endcase

                if (ata_reg != 4'h0) begin
                    if (ata_width16 && ata_reg[0])
                        ata_rdata_r <= {rbyte, 8'h00};
                    else
                        ata_rdata_r <= {8'h00, rbyte};
                end
            end

            // Background Sector / NAND / DDR3 Engine
            case (cf_st)
                CF_IDLE: ;

                CF_CALC_LBA1: begin
                    chs_track_idx <= chs_cyl_heads + {20'd0, ata_devhead[3:0]};
                    cf_st         <= CF_CALC_LBA2;
                end

                CF_CALC_LBA2: begin : blk_lba_chk
                    logic [31:0] resolved_lba;
                    if (ata_devhead[6])
                        resolved_lba = cur_lba;
                    else
                        resolved_lba = ({8'd0, chs_track_idx} * {24'd0, cur_spt}) + {24'd0, chs_sec0};

                    cur_lba <= resolved_lba;
                    if (resolved_lba >= eff_max_lba) begin
                        st_bsy    <= 1'b0;
                        st_drdy   <= 1'b1;
                        st_dsc    <= 1'b1;
                        st_drq    <= 1'b0;
                        st_err    <= 1'b1;
                        ata_error <= 8'h10; // IDNF
                        cf_st     <= CF_IDLE;
                    end else if (pending_cmd == 8'h40 || pending_cmd == 8'h41) begin
                        st_bsy    <= 1'b0;
                        st_drdy   <= 1'b1;
                        st_dsc    <= 1'b1;
                        st_drq    <= 1'b0;
                        st_err    <= 1'b0;
                        cf_st     <= CF_IDLE;
                    end else if (xfer_is_write) begin
                        pio_byte_idx <= 10'd0;
                        st_bsy       <= 1'b0;
                        st_drdy      <= 1'b1;
                        st_dsc       <= 1'b1;
                        st_drq       <= 1'b1;
                        cf_st        <= CF_IDLE;
                    end else begin
                        nand_tmr     <= first_sector ? NAND_RD_FIRST_CYC[13:0] : NAND_RD_NEXT_CYC[13:0];
                        ddr_word_idx <= 6'd0;
                        cf_st        <= CF_RD_FETCH;
                    end
                end

                CF_RD_FETCH: begin
                    ddr_req      <= 1'b1;
                    ddr_we       <= 1'b0;
                    ddr_addr     <= DDR3_CARD_WORD_BASE + {cur_lba[22:0], ddr_word_idx};
                    ddr_burstcnt <= 8'd1;
                    ddr_be       <= 8'hFF;
                    cf_st        <= CF_RD_WAIT;
                end

                CF_RD_WAIT: begin
                    if (ddr_ack)
                        ddr_req <= 1'b0;
                    if (ddr_rvalid) begin
                        ddr_req      <= 1'b0;
                        pack_buf     <= ddr_rdata;
                        sub_word_idx <= 2'd0;
                        cf_st        <= CF_RD_UNPACK;
                    end
                end

                CF_RD_UNPACK: begin
                    if (sub_word_idx == 2'd3) begin
                        if (ddr_word_idx == 6'd63) begin
                            pio_byte_idx <= 10'd0;
                            cf_st        <= CF_RD_TMR;
                        end else begin
                            ddr_word_idx <= ddr_word_idx + 6'd1;
                            cf_st        <= CF_RD_FETCH;
                        end
                    end else begin
                        sub_word_idx <= sub_word_idx + 2'd1;
                    end
                end

                CF_RD_TMR: begin
                    if (nand_tmr == 14'd0) begin
                        pio_byte_idx <= 10'd0;
                        cf_st        <= CF_PREFETCH;
                    end
                end

                CF_PREFETCH: begin
                    // 1-cycle M10K read prefetch at pio_byte_idx == 0 before asserting DRQ
                    st_bsy  <= 1'b0;
                    st_drdy <= 1'b1;
                    st_dsc  <= 1'b1;
                    st_drq  <= 1'b1;
                    cf_st   <= CF_IDLE;
                end

                CF_WR_PACK: begin
                    // pack_phase 0: present sub_word_idx=0; 1..4: capture words 0..3 into pack_buf
                    case (pack_phase)
                        3'd0: begin
                            sub_word_idx <= 2'd1;
                            pack_phase   <= 3'd1;
                        end
                        3'd1: begin
                            pack_buf[15:0] <= {sec_q_hi, sec_q_lo};
                            sub_word_idx   <= 2'd2;
                            pack_phase     <= 3'd2;
                        end
                        3'd2: begin
                            pack_buf[31:16] <= {sec_q_hi, sec_q_lo};
                            sub_word_idx    <= 2'd3;
                            pack_phase      <= 3'd3;
                        end
                        3'd3: begin
                            pack_buf[47:32] <= {sec_q_hi, sec_q_lo};
                            pack_phase      <= 3'd4;
                        end
                        3'd4: begin
                            ddr_req      <= 1'b1;
                            ddr_we       <= 1'b1;
                            ddr_addr     <= DDR3_CARD_WORD_BASE + {cur_lba[22:0], ddr_word_idx};
                            ddr_burstcnt <= 8'd1;
                            ddr_wdata    <= {sec_q_hi, sec_q_lo, pack_buf[47:0]};
                            ddr_be       <= 8'hFF;
                            pack_phase   <= 3'd0;
                            cf_st        <= CF_WR_DDR;
                        end
                        default: pack_phase <= 3'd0;
                    endcase
                end

                CF_WR_DDR: begin
                    if (ddr_ack) begin
                        ddr_req <= 1'b0;
                        ddr_we  <= 1'b0;
                        if (ddr_word_idx == 6'd63) begin
                            dirty_valid <= 1'b1;
                            dirty_lba   <= cur_lba;
                            cf_st       <= CF_WR_TMR;
                        end else begin
                            ddr_word_idx <= ddr_word_idx + 6'd1;
                            sub_word_idx <= 2'd0;
                            pack_phase   <= 3'd0;
                            cf_st        <= CF_WR_PACK;
                        end
                    end
                end

                CF_WR_TMR: begin
                    if (nand_tmr == 14'd0) begin
                        if (sec_rem <= 9'd1) begin
                            sec_rem     <= 9'd0;
                            ata_sec_cnt <= 8'd0;
                            st_bsy      <= 1'b0;
                            st_drdy     <= 1'b1;
                            st_dsc      <= 1'b1;
                            st_drq      <= 1'b0;
                            cf_st       <= CF_IDLE;
                        end else if ((cur_lba + 32'd1) >= eff_max_lba) begin
                            sec_rem     <= 9'd0;
                            st_bsy      <= 1'b0;
                            st_drdy     <= 1'b1;
                            st_dsc      <= 1'b1;
                            st_drq      <= 1'b0;
                            st_err      <= 1'b1;
                            ata_error   <= 8'h10; // IDNF
                            cf_st       <= CF_IDLE;
                        end else begin
                            sec_rem      <= sec_rem - 9'd1;
                            ata_sec_cnt  <= sec_rem[7:0] - 8'd1;
                            cur_lba      <= cur_lba + 32'd1;
                            pio_byte_idx <= 10'd0;
                            st_bsy       <= 1'b0;
                            st_drdy      <= 1'b1;
                            st_dsc       <= 1'b1;
                            st_drq       <= 1'b1;
                            cf_st        <= CF_IDLE;
                        end
                    end
                end

                default: cf_st <= CF_IDLE;
            endcase
        end
    end

    assign attr_rdata    = attr_rd_was_cis ? {8'h00, attr_rd_cis_odd ? cis_q_hi : cis_q_lo} : attr_reg_rdata;
    assign ata_rdata     = ata_rdata_r;
    assign card_ready    = !card_reset && !st_bsy;
    assign card_activity = st_bsy || st_drq;

    wire _unused_ok = &{
        1'b0,
        attr_wdata[15:8],
        attr_mode,
        ata_features,
        ata_devctrl,
        mult_count,
        meta_off[24:10],
        meta_off[0],
        pio_rd_look[9],
        pio_rd_look[0]
    };

endmodule
