// SPDX-License-Identifier: GPL-2.0-or-later
// Sony ZN-2 (COH-3002T) Arcade I/O + Taito FC PCB + Ricoh RF5C296 + RO-055A G-Card + DDR3 Arbiter.

module gnet_system
    import gnet_pkg::*, zoom_pkg::*;
(
    input  logic            clk_50m,
    input  logic            clk_100m,
    input  logic            host_reset,
    input  logic            cold_reinstall_req,
    output logic            media_busy,
    output logic            wdog_reset,
    output logic            card_activity,

    input  cabinet_inputs_t cab_in,

    input  logic            ioctl_download,
    input  logic [15:0]     ioctl_index,
    input  logic            ioctl_wr,
    input  logic [26:0]     ioctl_addr,
    input  logic [15:0]     ioctl_dout,
    input  logic            ioctl_upload,
    output logic            ioctl_upload_req,
    output logic  [7:0]     ioctl_upload_index,
    output logic [15:0]     ioctl_din,
    input  logic            ioctl_rd,
    output logic            ioctl_wait,

    input  logic  [1:0]     img_mounted,
    input  logic            img_readonly,
    input  logic [63:0]     img_size,
    output logic [31:0]     sd_lba[2],
    output logic  [5:0]     sd_blk_cnt[2],
    output logic  [1:0]     sd_rd,
    output logic  [1:0]     sd_wr,
    input  logic  [1:0]     sd_ack,
    input  logic [12:0]     sd_buff_addr,
    input  logic [15:0]     sd_buff_dout,
    output logic [15:0]     sd_buff_din[2],
    input  logic            sd_buff_wr,

    input  logic [22:0]     exp1_addr,
    input  logic [15:0]     exp1_wdata,
    input  logic            exp1_width16,
    input  logic            exp1_rd,
    input  logic            exp1_wr,
    output logic [15:0]     exp1_rdata,
    output logic            exp1_busy,

    input  logic [20:0]     exp3_addr,
    input  logic [15:0]     exp3_wdata,
    input  logic            exp3_width16,
    input  logic            exp3_rd,
    input  logic            exp3_wr,
    output logic [15:0]     exp3_rdata,
    output logic            exp3_busy,

    output logic            spu_sync_trig,
    output logic  [9:0]     spu_sync_addr,
    input  logic            spu_sync_ready,

    input  logic            sio0_sck,
    input  logic            sio0_txd,
    input  logic            sio0_dtr,
    output logic            sio0_rxd,
    output logic            sio0_dsr,

    output zoom_host_in_t   zoom_hin,
    input  zoom_host_out_t  zoom_hout,

    output logic            vram_pause,
    input  logic            vram_paused,
    output logic            vram_BUSY,
    output logic [63:0]     vram_DOUT,
    output logic            vram_DOUT_READY,
    input  logic  [7:0]     vram_BURSTCNT,
    input  logic [20:0]     vram_ADDR,
    input  logic [63:0]     vram_DIN,
    input  logic  [7:0]     vram_BE,
    input  logic            vram_WE,
    input  logic            vram_RD,

    input  logic            spu_ddr_req,
    output logic            spu_ddr_ack,
    input  logic            spu_ddr_we,
    input  logic            spu_ddr_rd,
    input  logic [19:0]     spu_ddr_addr,
    input  logic [63:0]     spu_ddr_din,
    input  logic  [7:0]     spu_ddr_be,
    output logic [63:0]     spu_ddr_dout,
    output logic            spu_ddr_dout_ready,

    input  ddram_req_t      zoom_u27_req,
    output ddram_rsp_t      zoom_u27_rsp,
    input  ddram_req_t      zoom_wave_req,
    output ddram_rsp_t      zoom_wave_rsp,

    input  logic            DDRAM_BUSY,
    output logic  [7:0]     DDRAM_BURSTCNT,
    output logic [28:0]     DDRAM_ADDR,
    input  logic [63:0]     DDRAM_DOUT,
    input  logic            DDRAM_DOUT_READY,
    output logic            DDRAM_RD,
    output logic [63:0]     DDRAM_DIN,
    output logic  [7:0]     DDRAM_BE,
    output logic            DDRAM_WE
);

    assign ioctl_upload_index = 8'd1;
    assign ioctl_wait         = 1'b0;
    assign exp3_busy          = 1'b0;

    // Synchronize host_reset into clk_100m domain for DDR3 arbiter
    logic [1:0] rst_100_sync;
    initial rst_100_sync = 2'b11;
    always @(posedge clk_100m) begin
        rst_100_sync <= {rst_100_sync[0], host_reset};
    end
    wire reset_100m = rst_100_sync[1];
    wire sys_reset  = host_reset || wdog_reset;

    // -----------------------------------------------------------------------
    // ZN-2 Motherboard EXP3 I/O + AT28C16 EEPROM (0x1FA00000..0x1FAF07FF)
    // -----------------------------------------------------------------------
    wire        zn2_sel = !exp3_addr[20];
    logic [15:0] zn2_rdata;
    logic  [7:0] znsecsel;

    gnet_zn2_io u_zn2_io (
        .clk_50m          (clk_50m),
        .reset            (sys_reset),
        .cab_in           (cab_in),
        .addr             (exp3_addr[19:0]),
        .wdata            (exp3_wdata),
        .width16          (exp3_width16),
        .rd               (exp3_rd && zn2_sel),
        .wr               (exp3_wr && zn2_sel),
        .rdata            (zn2_rdata),
        .znsecsel         (znsecsel),
        .spu_sync_trig    (spu_sync_trig),
        .spu_sync_addr    (spu_sync_addr),
        .spu_sync_ready   (spu_sync_ready),
        .ioctl_download   (ioctl_download),
        .ioctl_index      (ioctl_index),
        .ioctl_wr         (ioctl_wr),
        .ioctl_addr       (ioctl_addr[24:0]),
        .ioctl_dout       (ioctl_dout),
        .ioctl_upload     (ioctl_upload),
        .ioctl_upload_req (ioctl_upload_req),
        .ioctl_din        (ioctl_din)
    );

    // -----------------------------------------------------------------------
    // SIO0 Devices: Dual CAT702 (TT10 & TT16) + NEC uPD78081G503 MCU
    // -----------------------------------------------------------------------
    logic tt10_dout;
    logic tt16_dout;
    logic mcu_rxd;
    logic mcu_dsr;

    gnet_cat702 #(
        .KEY_IOCTL_BASE (IOCTL_TT10_START)
    ) u_cat702_tt10 (
        .clk_50m        (clk_50m),
        .reset          (sys_reset),
        .ioctl_download (ioctl_download),
        .ioctl_index    (ioctl_index),
        .ioctl_wr       (ioctl_wr),
        .ioctl_addr     (ioctl_addr[24:0]),
        .ioctl_dout     (ioctl_dout),
        .cs_n           (znsecsel[2]),
        .sck            (sio0_sck),
        .din            (sio0_txd),
        .dout           (tt10_dout)
    );

    gnet_cat702 #(
        .KEY_IOCTL_BASE (IOCTL_TT16_START)
    ) u_cat702_tt16 (
        .clk_50m        (clk_50m),
        .reset          (sys_reset),
        .ioctl_download (ioctl_download),
        .ioctl_index    (ioctl_index),
        .ioctl_wr       (ioctl_wr),
        .ioctl_addr     (ioctl_addr[24:0]),
        .ioctl_dout     (ioctl_dout),
        .cs_n           (znsecsel[3]),
        .sck            (sio0_sck),
        .din            (sio0_txd),
        .dout           (tt16_dout)
    );

    gnet_upd78081 u_upd78081 (
        .clk_50m  (clk_50m),
        .reset    (sys_reset),
        .znsecsel (znsecsel),
        .dsw_s551 (cab_in.dsw_s551),
        .sio0_sck (sio0_sck),
        .sio0_dtr (sio0_dtr),
        .sio0_rxd (mcu_rxd),
        .sio0_dsr (mcu_dsr)
    );

    assign sio0_rxd = tt10_dout & tt16_dout & mcu_rxd;
    assign sio0_dsr = mcu_dsr;

    // -----------------------------------------------------------------------
    // Taito FC PCB EXP3 Registers (0x1FB40000..0x1FBE01FF)
    // -----------------------------------------------------------------------
    wire        fc_regs_sel = exp3_addr[20] && (exp3_addr[19:16] >= 4'h4);
    logic [15:0] fc_regs_rdata;
    logic  [7:0] fc_ctrl;
    logic        reinstall_wdog_pulse;
    logic        flash_cache_inval;

    gnet_fc_regs u_fc_regs (
        .clk_50m              (clk_50m),
        .host_reset           (host_reset),
        .ioctl_download       (ioctl_download),
        .media_busy           (media_busy),
        .reinstall_wdog_pulse (reinstall_wdog_pulse),
        .addr                 (exp3_addr[19:0]),
        .wdata                (exp3_wdata),
        .rd                   (exp3_rd && fc_regs_sel),
        .wr                   (exp3_wr && fc_regs_sel),
        .rdata                (fc_regs_rdata),
        .fc_ctrl              (fc_ctrl),
        .wdog_reset           (wdog_reset),
        .zoom_hin             (zoom_hin),
        .zoom_hout            (zoom_hout)
    );

    // -----------------------------------------------------------------------
    // Ricoh RF5C296 ExCA (0x1FB003E0..0x1FB003E1) & RO-055A Type-1 G-Card
    // -----------------------------------------------------------------------
    wire        exca_sel = exp3_addr[20] && (exp3_addr[19:1] == 19'h0_01F0);
    wire        ata_sel  = exp3_addr[20] && (exp3_addr[19:4] == 16'h0000);
    wire        attr_sel = (!cab_in.jp1_flasher && !fc_ctrl[2]) && (exp1_addr[22:20] == 3'b010);

    logic [15:0] exca_rdata;
    logic        card_ready;
    logic        card_reset;

    gnet_rf5c296 u_rf5c296 (
        .clk_50m      (clk_50m),
        .reset        (sys_reset),
        .is_data_port (exp3_addr[0]),
        .width16      (exp3_width16),
        .rd           (exp3_rd && exca_sel),
        .wr           (exp3_wr && exca_sel),
        .wdata        (exp3_wdata),
        .rdata        (exca_rdata),
        .card_ready   (card_ready),
        .card_reset   (card_reset)
    );

    logic [15:0] attr_rdata;
    logic [15:0] ata_rdata;
    logic        card_ddr_req;
    logic        card_ddr_we;
    logic [28:0] card_ddr_addr;
    logic  [7:0] card_ddr_burstcnt;
    logic [63:0] card_ddr_wdata;
    logic  [7:0] card_ddr_be;
    logic        card_ddr_ack;
    logic        card_ddr_rvalid;
    logic [63:0] card_ddr_rdata;
    logic        card_dirty_valid;
    logic [31:0] card_dirty_lba;

    gnet_ro055a_card u_ro055a_card (
        .clk_50m        (clk_50m),
        .reset          (sys_reset),
        .card_reset     (card_reset),
        .ioctl_download (ioctl_download),
        .ioctl_index    (ioctl_index),
        .ioctl_wr       (ioctl_wr),
        .ioctl_addr     (ioctl_addr[24:0]),
        .ioctl_dout     (ioctl_dout),
        .attr_reg_idx   (exp1_addr[10:1]),
        .attr_wdata     (exp1_wdata),
        .attr_rd        (exp1_rd && attr_sel),
        .attr_wr        (exp1_wr && attr_sel),
        .attr_rdata     (attr_rdata),
        .ata_reg        (exp3_addr[3:0]),
        .ata_wdata      (exp3_wdata),
        .ata_width16    (exp3_width16),
        .ata_rd         (exp3_rd && ata_sel),
        .ata_wr         (exp3_wr && ata_sel),
        .ata_rdata      (ata_rdata),
        .card_ready     (card_ready),
        .card_activity  (card_activity),
        .ddr_req        (card_ddr_req),
        .ddr_we         (card_ddr_we),
        .ddr_addr       (card_ddr_addr),
        .ddr_burstcnt   (card_ddr_burstcnt),
        .ddr_wdata      (card_ddr_wdata),
        .ddr_be         (card_ddr_be),
        .ddr_ack        (card_ddr_ack),
        .ddr_rvalid     (card_ddr_rvalid),
        .ddr_rdata      (card_ddr_rdata),
        .dirty_valid    (card_dirty_valid),
        .dirty_lba      (card_dirty_lba)
    );

    // -----------------------------------------------------------------------
    // 5x FC PCB NOR Flashes (U30/U27/U56/U55/U29) + U26 EPROM on EXP1
    // -----------------------------------------------------------------------
    logic [15:0] flash_rdata;
    logic        flash_busy;
    logic        flash_ddr_req;
    logic        flash_ddr_we;
    logic [28:0] flash_ddr_addr;
    logic  [7:0] flash_ddr_burstcnt;
    logic [63:0] flash_ddr_wdata;
    logic  [7:0] flash_ddr_be;
    logic        flash_ddr_ack;
    logic        flash_ddr_rvalid;
    logic [63:0] flash_ddr_rdata;
    logic        flash_dirty_valid;
    logic [14:0] flash_dirty_sector;

    gnet_flash_wsm u_flash_wsm (
        .clk_50m      (clk_50m),
        .reset        (sys_reset),
        .cache_inval  (flash_cache_inval || ioctl_download),
        .jp1_flasher  (cab_in.jp1_flasher),
        .fc_ctrl      (fc_ctrl),
        .exp1_addr    (exp1_addr),
        .exp1_wdata   (exp1_wdata),
        .exp1_width16 (exp1_width16),
        .exp1_rd      (exp1_rd && !attr_sel),
        .exp1_wr      (exp1_wr && !attr_sel),
        .exp1_rdata   (flash_rdata),
        .exp1_busy    (flash_busy),
        .ddr_req      (flash_ddr_req),
        .ddr_we       (flash_ddr_we),
        .ddr_addr     (flash_ddr_addr),
        .ddr_burstcnt (flash_ddr_burstcnt),
        .ddr_wdata    (flash_ddr_wdata),
        .ddr_be       (flash_ddr_be),
        .ddr_ack      (flash_ddr_ack),
        .ddr_rvalid   (flash_ddr_rvalid),
        .ddr_rdata    (flash_ddr_rdata),
        .dirty_valid  (flash_dirty_valid),
        .dirty_sector (flash_dirty_sector)
    );

    // EXP1 & EXP3 read data muxes
    logic       exp1_rd_was_attr;
    logic [1:0] exp3_rd_sel;

    initial begin
        exp1_rd_was_attr = 1'b0;
        exp3_rd_sel      = 2'd0;
    end

    always @(posedge clk_50m) begin
        if (sys_reset) begin
            exp1_rd_was_attr <= 1'b0;
            exp3_rd_sel      <= 2'd0;
        end else begin
            if (exp1_rd && !flash_busy)
                exp1_rd_was_attr <= attr_sel;

            if (exp3_rd) begin
                if (zn2_sel)
                    exp3_rd_sel <= 2'd0;
                else if (exca_sel)
                    exp3_rd_sel <= 2'd1;
                else if (ata_sel)
                    exp3_rd_sel <= 2'd2;
                else
                    exp3_rd_sel <= 2'd3;
            end
        end
    end

    assign exp1_rdata = exp1_rd_was_attr ? attr_rdata : flash_rdata;
    assign exp1_busy  = flash_busy;

    always_comb begin
        case (exp3_rd_sel)
            2'd0: exp3_rdata = zn2_rdata;
            2'd1: exp3_rdata = exca_rdata;
            2'd2: exp3_rdata = ata_rdata;
            2'd3: exp3_rdata = fc_regs_rdata;
        endcase
    end

    // -----------------------------------------------------------------------
    // clk_50m 2:1 Single-Beat DDR3 Mux (Flash prio 0, RO-055A G-Card prio 1)
    // -----------------------------------------------------------------------
    logic        fc_mux_busy;
    logic        fc_mux_owner;    // 0 = Flash, 1 = Card
    logic        fc_mux_is_rd;
    logic        fc_req_50m;
    logic        fc_we_50m;
    logic [28:0] fc_addr_50m;
    logic [63:0] fc_wdata_50m;
    logic  [7:0] fc_be_50m;
    logic        fc_ack_50m;
    logic        fc_rvalid_50m;
    logic [63:0] fc_rdata_50m;

    initial begin
        fc_mux_busy  = 1'b0;
        fc_mux_owner = 1'b0;
        fc_mux_is_rd = 1'b0;
        fc_req_50m   = 1'b0;
        fc_we_50m    = 1'b0;
        fc_addr_50m  = 29'd0;
        fc_wdata_50m = 64'd0;
        fc_be_50m    = 8'hFF;
    end

    always @(posedge clk_50m) begin
        if (sys_reset) begin
            fc_mux_busy  <= 1'b0;
            fc_mux_owner <= 1'b0;
            fc_mux_is_rd <= 1'b0;
            fc_req_50m   <= 1'b0;
        end else begin
            if (!fc_mux_busy) begin
                if (flash_ddr_req) begin
                    fc_mux_busy  <= 1'b1;
                    fc_mux_owner <= 1'b0;
                    fc_mux_is_rd <= !flash_ddr_we;
                    fc_req_50m   <= 1'b1;
                    fc_we_50m    <= flash_ddr_we;
                    fc_addr_50m  <= flash_ddr_addr;
                    fc_wdata_50m <= flash_ddr_wdata;
                    fc_be_50m    <= flash_ddr_be;
                end else if (card_ddr_req) begin
                    fc_mux_busy  <= 1'b1;
                    fc_mux_owner <= 1'b1;
                    fc_mux_is_rd <= !card_ddr_we;
                    fc_req_50m   <= 1'b1;
                    fc_we_50m    <= card_ddr_we;
                    fc_addr_50m  <= card_ddr_addr;
                    fc_wdata_50m <= card_ddr_wdata;
                    fc_be_50m    <= card_ddr_be;
                end
            end else begin
                if (fc_ack_50m) begin
                    fc_req_50m <= 1'b0;
                    if (!fc_mux_is_rd)
                        fc_mux_busy <= 1'b0;
                end
                if (fc_rvalid_50m) begin
                    fc_mux_busy <= 1'b0;
                end
            end
        end
    end

    assign flash_ddr_ack    = fc_mux_busy && !fc_mux_owner && fc_ack_50m;
    assign flash_ddr_rvalid = fc_mux_busy && !fc_mux_owner && fc_rvalid_50m;
    assign flash_ddr_rdata  = fc_rdata_50m;

    assign card_ddr_ack     = fc_mux_busy &&  fc_mux_owner && fc_ack_50m;
    assign card_ddr_rvalid  = fc_mux_busy &&  fc_mux_owner && fc_rvalid_50m;
    assign card_ddr_rdata   = fc_rdata_50m;

    // -----------------------------------------------------------------------
    // Media Persistence (S0/S1) & Cold Reinstall Controller
    // -----------------------------------------------------------------------
    logic        media_ddr_req;
    logic        media_ddr_we;
    logic [28:0] media_ddr_addr;
    logic  [7:0] media_ddr_burstcnt;
    logic [63:0] media_ddr_wdata;
    logic  [7:0] media_ddr_be;
    logic        media_ddr_ack;
    logic        media_ddr_rvalid;
    logic [63:0] media_ddr_rdata;

    gnet_media_ctrl u_media_ctrl (
        .clk_50m              (clk_50m),
        .host_reset           (host_reset),
        .cold_reinstall_req   (cold_reinstall_req),
        .media_busy           (media_busy),
        .reinstall_wdog_pulse (reinstall_wdog_pulse),
        .flash_cache_inval    (flash_cache_inval),
        .img_mounted          (img_mounted),
        .img_readonly         (img_readonly),
        .img_size             (img_size),
        .sd_lba               (sd_lba),
        .sd_blk_cnt           (sd_blk_cnt),
        .sd_rd                (sd_rd),
        .sd_wr                (sd_wr),
        .sd_ack               (sd_ack),
        .sd_buff_addr         (sd_buff_addr),
        .sd_buff_dout         (sd_buff_dout),
        .sd_buff_din          (sd_buff_din),
        .sd_buff_wr           (sd_buff_wr),
        .card_dirty_valid     (card_dirty_valid),
        .card_dirty_lba       (card_dirty_lba),
        .flash_dirty_valid    (flash_dirty_valid),
        .flash_dirty_sector   (flash_dirty_sector),
        .ddr_req              (media_ddr_req),
        .ddr_we               (media_ddr_we),
        .ddr_addr             (media_ddr_addr),
        .ddr_burstcnt         (media_ddr_burstcnt),
        .ddr_wdata            (media_ddr_wdata),
        .ddr_be               (media_ddr_be),
        .ddr_ack              (media_ddr_ack),
        .ddr_rvalid           (media_ddr_rvalid),
        .ddr_rdata            (media_ddr_rdata)
    );

    // -----------------------------------------------------------------------
    // 6-Master 64-Bit HPS DDR3 Arbiter (clk_100m + clk_50m CDC)
    // -----------------------------------------------------------------------
    gnet_ddr3_arb u_ddr3_arb (
        .clk_50m            (clk_50m),
        .clk_100m           (clk_100m),
        .reset_50m          (host_reset),
        .reset_100m         (reset_100m),
        .vram_pause         (vram_pause),
        .vram_paused        (vram_paused),
        .vram_BUSY          (vram_BUSY),
        .vram_DOUT          (vram_DOUT),
        .vram_DOUT_READY    (vram_DOUT_READY),
        .vram_BURSTCNT      (vram_BURSTCNT),
        .vram_ADDR          (vram_ADDR),
        .vram_DIN           (vram_DIN),
        .vram_BE            (vram_BE),
        .vram_WE            (vram_WE),
        .vram_RD            (vram_RD),
        .zoom_wave_req      (zoom_wave_req),
        .zoom_wave_rsp      (zoom_wave_rsp),
        .zoom_u27_req       (zoom_u27_req),
        .zoom_u27_rsp       (zoom_u27_rsp),
        .spu_ddr_req        (spu_ddr_req),
        .spu_ddr_ack        (spu_ddr_ack),
        .spu_ddr_we         (spu_ddr_we),
        .spu_ddr_rd         (spu_ddr_rd),
        .spu_ddr_addr       (spu_ddr_addr),
        .spu_ddr_din        (spu_ddr_din),
        .spu_ddr_be         (spu_ddr_be),
        .spu_ddr_dout       (spu_ddr_dout),
        .spu_ddr_dout_ready (spu_ddr_dout_ready),
        .fc_req_50m         (fc_req_50m),
        .fc_we_50m          (fc_we_50m),
        .fc_addr_50m        (fc_addr_50m),
        .fc_wdata_50m       (fc_wdata_50m),
        .fc_be_50m          (fc_be_50m),
        .fc_ack_50m         (fc_ack_50m),
        .fc_rvalid_50m      (fc_rvalid_50m),
        .fc_rdata_50m       (fc_rdata_50m),
        .media_req_50m      (media_ddr_req),
        .media_we_50m       (media_ddr_we),
        .media_addr_50m     (media_ddr_addr),
        .media_wdata_50m    (media_ddr_wdata),
        .media_be_50m       (media_ddr_be),
        .media_ack_50m      (media_ddr_ack),
        .media_rvalid_50m   (media_ddr_rvalid),
        .media_rdata_50m    (media_ddr_rdata),
        .DDRAM_BUSY         (DDRAM_BUSY),
        .DDRAM_BURSTCNT     (DDRAM_BURSTCNT),
        .DDRAM_ADDR         (DDRAM_ADDR),
        .DDRAM_DOUT         (DDRAM_DOUT),
        .DDRAM_DOUT_READY   (DDRAM_DOUT_READY),
        .DDRAM_RD           (DDRAM_RD),
        .DDRAM_DIN          (DDRAM_DIN),
        .DDRAM_BE           (DDRAM_BE),
        .DDRAM_WE           (DDRAM_WE)
    );

    wire _unused_ok = &{
        1'b0,
        ioctl_rd,
        ioctl_addr[26:25],
        flash_ddr_burstcnt,
        card_ddr_burstcnt,
        media_ddr_burstcnt
    };

endmodule
