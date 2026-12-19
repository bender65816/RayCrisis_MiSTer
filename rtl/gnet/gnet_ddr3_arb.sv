// SPDX-License-Identifier: GPL-2.0-or-later
// 6-master 64-bit HPS DDR3 arbiter (clk_100m) with VRAM pause handshake and clk_50m CDC bridges.
// Priority: 0=VRAM (default direct), 1=ZSG-2 Wave, 2=MN10200 U27, 3=SPU, 4=FC Flash/Card, 5=Media.

module gnet_ddr3_arb
    import gnet_pkg::*;
(
    input  logic        clk_50m,
    input  logic        clk_100m,
    input  logic        reset_50m,
    input  logic        reset_100m,

    // Master 0: CXD8654Q 2 MB VRAM (clk_100m)
    output logic        vram_pause,
    input  logic        vram_paused,
    output logic        vram_BUSY,
    output logic [63:0] vram_DOUT,
    output logic        vram_DOUT_READY,
    input  logic  [7:0] vram_BURSTCNT,
    input  logic [20:0] vram_ADDR,
    input  logic [63:0] vram_DIN,
    input  logic  [7:0] vram_BE,
    input  logic        vram_WE,
    input  logic        vram_RD,

    // Master 1 & 2: Zoom ZSG-2 Wave & MN10200 U27 (clk_100m)
    input  ddram_req_t  zoom_wave_req,
    output ddram_rsp_t  zoom_wave_rsp,
    input  ddram_req_t  zoom_u27_req,
    output ddram_rsp_t  zoom_u27_rsp,

    // Master 3: CXD2925Q 512 KB SPU RAM (clk_100m)
    input  logic        spu_ddr_req,
    output logic        spu_ddr_ack,
    input  logic        spu_ddr_we,
    input  logic        spu_ddr_rd,
    input  logic [19:0] spu_ddr_addr,
    input  logic [63:0] spu_ddr_din,
    input  logic  [7:0] spu_ddr_be,
    output logic [63:0] spu_ddr_dout,
    output logic        spu_ddr_dout_ready,

    // Master 4: FC NOR Flash + RO-055A G-Card (clk_50m, single-beat)
    input  logic        fc_req_50m,
    input  logic        fc_we_50m,
    input  logic [28:0] fc_addr_50m,
    input  logic [63:0] fc_wdata_50m,
    input  logic  [7:0] fc_be_50m,
    output logic        fc_ack_50m,
    output logic        fc_rvalid_50m,
    output logic [63:0] fc_rdata_50m,

    // Master 5: Media Persistence / Cold Reinstall (clk_50m, single-beat)
    input  logic        media_req_50m,
    input  logic        media_we_50m,
    input  logic [28:0] media_addr_50m,
    input  logic [63:0] media_wdata_50m,
    input  logic  [7:0] media_be_50m,
    output logic        media_ack_50m,
    output logic        media_rvalid_50m,
    output logic [63:0] media_rdata_50m,

    // Physical HPS DDR3 interface (clk_100m)
    input  logic        DDRAM_BUSY,
    output logic  [7:0] DDRAM_BURSTCNT,
    output logic [28:0] DDRAM_ADDR,
    input  logic [63:0] DDRAM_DOUT,
    input  logic        DDRAM_DOUT_READY,
    output logic        DDRAM_RD,
    output logic [63:0] DDRAM_DIN,
    output logic  [7:0] DDRAM_BE,
    output logic        DDRAM_WE
);

    // -----------------------------------------------------------------------
    // 4-phase toggle CDC bridge: FC Flash/Card (clk_50m <-> clk_100m)
    // -----------------------------------------------------------------------
    logic        fc_busy_50;
    logic        fc_req_tog_50;
    logic        fc_we_lat;
    logic [28:0] fc_addr_lat;
    logic [63:0] fc_wdata_lat;
    logic  [7:0] fc_be_lat;
    logic  [2:0] fc_ack_sync_50;
    logic        fc_rvalid_d50;

    logic  [2:0] fc_req_sync_100;
    logic        fc_pend_100;
    logic        fc_ack_tog_100;
    logic [63:0] fc_rdata_lat_100;

    // -----------------------------------------------------------------------
    // 4-phase toggle CDC bridge: Media Ctrl (clk_50m <-> clk_100m)
    // -----------------------------------------------------------------------
    logic        md_busy_50;
    logic        md_req_tog_50;
    logic        md_we_lat;
    logic [28:0] md_addr_lat;
    logic [63:0] md_wdata_lat;
    logic  [7:0] md_be_lat;
    logic  [2:0] md_ack_sync_50;
    logic        md_rvalid_d50;

    logic  [2:0] md_req_sync_100;
    logic        md_pend_100;
    logic        md_ack_tog_100;
    logic [63:0] md_rdata_lat_100;

    // -----------------------------------------------------------------------
    // clk_100m Arbiter FSM
    // -----------------------------------------------------------------------
    typedef enum logic [2:0] {
        ARB_VRAM       = 3'd0,
        ARB_PAUSE_VRAM = 3'd1,
        ARB_ISSUE_RD   = 3'd2,
        ARB_WAIT_RD    = 3'd3,
        ARB_ISSUE_WR   = 3'd4,
        ARB_RELEASE    = 3'd5
    } arb_st_t;

    localparam logic [2:0] M_WAVE  = 3'd1;
    localparam logic [2:0] M_U27   = 3'd2;
    localparam logic [2:0] M_SPU   = 3'd3;
    localparam logic [2:0] M_FC    = 3'd4;
    localparam logic [2:0] M_MEDIA = 3'd5;

    arb_st_t     arb_st;
    logic  [2:0] active_m;
    logic  [7:0] beat_rem;
    logic [28:0] lat_addr;
    logic  [7:0] lat_burst;
    logic [63:0] lat_wdata;
    logic  [7:0] lat_be;

    initial begin
        fc_busy_50       = 1'b0;
        fc_req_tog_50    = 1'b0;
        fc_we_lat        = 1'b0;
        fc_addr_lat      = 29'd0;
        fc_wdata_lat     = 64'd0;
        fc_be_lat        = 8'hFF;
        fc_ack_sync_50   = 3'd0;
        fc_rvalid_d50    = 1'b0;
        fc_ack_50m       = 1'b0;
        fc_rvalid_50m    = 1'b0;
        fc_rdata_50m     = 64'd0;
        fc_req_sync_100  = 3'd0;
        fc_pend_100      = 1'b0;
        fc_ack_tog_100   = 1'b0;
        fc_rdata_lat_100 = 64'd0;

        md_busy_50       = 1'b0;
        md_req_tog_50    = 1'b0;
        md_we_lat        = 1'b0;
        md_addr_lat      = 29'd0;
        md_wdata_lat     = 64'd0;
        md_be_lat        = 8'hFF;
        md_ack_sync_50   = 3'd0;
        md_rvalid_d50    = 1'b0;
        media_ack_50m    = 1'b0;
        media_rvalid_50m = 1'b0;
        media_rdata_50m  = 64'd0;
        md_req_sync_100  = 3'd0;
        md_pend_100      = 1'b0;
        md_ack_tog_100   = 1'b0;
        md_rdata_lat_100 = 64'd0;

        arb_st           = ARB_VRAM;
        active_m         = 3'd0;
        beat_rem         = 8'd0;
        lat_addr         = 29'd0;
        lat_burst        = 8'd1;
        lat_wdata        = 64'd0;
        lat_be           = 8'hFF;
    end

    // clk_50m side of both CDC bridges (stagger rvalid 1 cycle after ack for clean single-beat reads)
    always @(posedge clk_50m) begin
        fc_ack_50m       <= 1'b0;
        fc_rvalid_50m    <= fc_rvalid_d50;
        fc_rvalid_d50    <= 1'b0;
        media_ack_50m    <= 1'b0;
        media_rvalid_50m <= md_rvalid_d50;
        md_rvalid_d50    <= 1'b0;

        if (reset_50m) begin
            fc_busy_50     <= 1'b0;
            fc_ack_sync_50 <= {3{fc_ack_tog_100}};
            md_busy_50     <= 1'b0;
            md_ack_sync_50 <= {3{md_ack_tog_100}};
        end else begin
            fc_ack_sync_50 <= {fc_ack_sync_50[1:0], fc_ack_tog_100};
            md_ack_sync_50 <= {md_ack_sync_50[1:0], md_ack_tog_100};

            if (!fc_busy_50) begin
                if (fc_req_50m && !fc_ack_50m && !fc_rvalid_d50) begin
                    fc_busy_50    <= 1'b1;
                    fc_we_lat     <= fc_we_50m;
                    fc_addr_lat   <= fc_addr_50m;
                    fc_wdata_lat  <= fc_wdata_50m;
                    fc_be_lat     <= fc_be_50m;
                    fc_req_tog_50 <= ~fc_req_tog_50;
                end
            end else if (fc_ack_sync_50[2] != fc_ack_sync_50[1]) begin
                fc_busy_50 <= 1'b0;
                fc_ack_50m <= 1'b1;
                if (!fc_we_lat) begin
                    fc_rdata_50m  <= fc_rdata_lat_100;
                    fc_rvalid_d50 <= 1'b1;
                end
            end

            if (!md_busy_50) begin
                if (media_req_50m && !media_ack_50m && !md_rvalid_d50) begin
                    md_busy_50    <= 1'b1;
                    md_we_lat     <= media_we_50m;
                    md_addr_lat   <= media_addr_50m;
                    md_wdata_lat  <= media_wdata_50m;
                    md_be_lat     <= media_be_50m;
                    md_req_tog_50 <= ~md_req_tog_50;
                end
            end else if (md_ack_sync_50[2] != md_ack_sync_50[1]) begin
                md_busy_50    <= 1'b0;
                media_ack_50m <= 1'b1;
                if (!md_we_lat) begin
                    media_rdata_50m <= md_rdata_lat_100;
                    md_rvalid_d50   <= 1'b1;
                end
            end
        end
    end

    wire any_non_vram_req = zoom_wave_req.req || zoom_u27_req.req || spu_ddr_req || fc_pend_100 || md_pend_100;

    // Registered client ack pulses, anti-starvation counters, and Avalon-MM DDR3 skid buffer on clk_100m
    logic wave_ack_r, u27_ack_r, spu_ack_r;
    logic [2:0]  hi_streak;
    logic        md_turn;

    logic        out_rd_r, out_we_r;
    logic [7:0]  out_burst_r;
    logic [28:0] out_addr_r;
    logic [63:0] out_din_r;
    logic [7:0]  out_be_r;

    logic        skid_valid_r, skid_rd_r, skid_we_r;
    logic [7:0]  skid_burst_r;
    logic [28:0] skid_addr_r;
    logic [63:0] skid_din_r;
    logic [7:0]  skid_be_r;

    logic        ddram_rvalid_r;
    logic [63:0] ddram_dout_r;

    wire vram_owns_bus = (arb_st == ARB_VRAM) || (arb_st == ARB_PAUSE_VRAM);
    wire arb_busy      = skid_valid_r;

    wire [7:0]  arb_burst = vram_owns_bus ? vram_BURSTCNT : lat_burst;
    wire [28:0] arb_addr  = vram_owns_bus ? (DDR3_VRAM_WORD_BASE | {11'd0, vram_ADDR[20:3]}) : lat_addr;
    wire        arb_rd    = vram_owns_bus ? vram_RD : (arb_st == ARB_ISSUE_RD);
    wire        arb_we    = vram_owns_bus ? vram_WE : (arb_st == ARB_ISSUE_WR);
    wire [63:0] arb_din   = vram_owns_bus ? vram_DIN : lat_wdata;
    wire [7:0]  arb_be    = vram_owns_bus ? vram_BE : lat_be;

    initial begin
        wave_ack_r     = 1'b0;
        u27_ack_r      = 1'b0;
        spu_ack_r      = 1'b0;
        hi_streak      = 3'd0;
        md_turn        = 1'b0;
        out_rd_r       = 1'b0;
        out_we_r       = 1'b0;
        out_burst_r    = 8'd1;
        out_addr_r     = 29'd0;
        out_din_r      = 64'd0;
        out_be_r       = 8'hFF;
        skid_valid_r   = 1'b0;
        skid_rd_r      = 1'b0;
        skid_we_r      = 1'b0;
        skid_burst_r   = 8'd1;
        skid_addr_r    = 29'd0;
        skid_din_r     = 64'd0;
        skid_be_r      = 8'hFF;
        ddram_rvalid_r = 1'b0;
        ddram_dout_r   = 64'd0;
    end

    always @(posedge clk_100m) begin
        ddram_rvalid_r <= DDRAM_DOUT_READY;
        ddram_dout_r   <= DDRAM_DOUT;

        if (reset_100m) begin
            out_rd_r     <= 1'b0;
            out_we_r     <= 1'b0;
            skid_valid_r <= 1'b0;
        end else if (!(out_rd_r || out_we_r) || !DDRAM_BUSY) begin
            if (skid_valid_r) begin
                out_rd_r     <= skid_rd_r;
                out_we_r     <= skid_we_r;
                out_burst_r  <= skid_burst_r;
                out_addr_r   <= skid_addr_r;
                out_din_r    <= skid_din_r;
                out_be_r     <= skid_be_r;
                skid_valid_r <= 1'b0;
            end else begin
                out_rd_r <= arb_rd;
                out_we_r <= arb_we;
                if (arb_rd || arb_we) begin
                    out_burst_r <= arb_burst;
                    out_addr_r  <= arb_addr;
                    out_din_r   <= arb_din;
                    out_be_r    <= arb_be;
                end
            end
        end else if (!skid_valid_r && (arb_rd || arb_we)) begin
            skid_valid_r <= 1'b1;
            skid_rd_r    <= arb_rd;
            skid_we_r    <= arb_we;
            skid_burst_r <= arb_burst;
            skid_addr_r  <= arb_addr;
            skid_din_r   <= arb_din;
            skid_be_r    <= arb_be;
        end
    end

    always @(posedge clk_100m) begin
        wave_ack_r <= 1'b0;
        u27_ack_r  <= 1'b0;
        spu_ack_r  <= 1'b0;

        if (reset_100m) begin
            fc_req_sync_100 <= {3{fc_req_tog_50}};
            md_req_sync_100 <= {3{md_req_tog_50}};
            fc_pend_100     <= 1'b0;
            md_pend_100     <= 1'b0;
            arb_st          <= ARB_VRAM;
            active_m        <= 3'd0;
            beat_rem        <= 8'd0;
            hi_streak       <= 3'd0;
            md_turn         <= 1'b0;
        end else begin
            fc_req_sync_100 <= {fc_req_sync_100[1:0], fc_req_tog_50};
            md_req_sync_100 <= {md_req_sync_100[1:0], md_req_tog_50};

            if (fc_req_sync_100[2] != fc_req_sync_100[1])
                fc_pend_100 <= 1'b1;
            if (md_req_sync_100[2] != md_req_sync_100[1])
                md_pend_100 <= 1'b1;

            case (arb_st)
                ARB_VRAM: begin
                    if (any_non_vram_req)
                        arb_st <= ARB_PAUSE_VRAM;
                end

                ARB_PAUSE_VRAM: begin
                    if (vram_paused && !arb_busy && !out_rd_r && !out_we_r && !vram_RD && !vram_WE) begin
                        logic force_lo_tier;
                        force_lo_tier = (hi_streak >= 3'd4) && (fc_pend_100 || md_pend_100);
                        if (!force_lo_tier && zoom_wave_req.req) begin
                            active_m  <= M_WAVE;
                            lat_addr  <= {4'b0011, zoom_wave_req.addr[24:0]};
                            lat_burst <= (zoom_wave_req.burstcnt == 8'd0) ? 8'd1 : zoom_wave_req.burstcnt;
                            lat_wdata <= zoom_wave_req.wdata;
                            lat_be    <= zoom_wave_req.be;
                            beat_rem  <= (zoom_wave_req.burstcnt == 8'd0) ? 8'd1 : zoom_wave_req.burstcnt;
                            hi_streak <= (hi_streak == 3'd7) ? 3'd7 : (hi_streak + 3'd1);
                            arb_st    <= zoom_wave_req.we ? ARB_ISSUE_WR : ARB_ISSUE_RD;
                        end else if (!force_lo_tier && zoom_u27_req.req) begin
                            active_m  <= M_U27;
                            lat_addr  <= {4'b0011, zoom_u27_req.addr[24:0]};
                            lat_burst <= (zoom_u27_req.burstcnt == 8'd0) ? 8'd1 : zoom_u27_req.burstcnt;
                            lat_wdata <= zoom_u27_req.wdata;
                            lat_be    <= zoom_u27_req.be;
                            beat_rem  <= (zoom_u27_req.burstcnt == 8'd0) ? 8'd1 : zoom_u27_req.burstcnt;
                            hi_streak <= (hi_streak == 3'd7) ? 3'd7 : (hi_streak + 3'd1);
                            arb_st    <= zoom_u27_req.we ? ARB_ISSUE_WR : ARB_ISSUE_RD;
                        end else if (!force_lo_tier && spu_ddr_req) begin
                            active_m  <= M_SPU;
                            lat_addr  <= DDR3_SPU_WORD_BASE | {13'd0, spu_ddr_addr[18:3]};
                            lat_burst <= 8'd1;
                            lat_wdata <= spu_ddr_din;
                            lat_be    <= spu_ddr_be;
                            beat_rem  <= 8'd1;
                            hi_streak <= (hi_streak == 3'd7) ? 3'd7 : (hi_streak + 3'd1);
                            arb_st    <= (spu_ddr_we && !spu_ddr_rd) ? ARB_ISSUE_WR : ARB_ISSUE_RD;
                        end else if (fc_pend_100 && (!md_pend_100 || !md_turn)) begin
                            active_m  <= M_FC;
                            lat_addr  <= {4'b0011, fc_addr_lat[24:0]};
                            lat_burst <= 8'd1;
                            lat_wdata <= fc_wdata_lat;
                            lat_be    <= fc_be_lat;
                            beat_rem  <= 8'd1;
                            hi_streak <= 3'd0;
                            md_turn   <= 1'b1;
                            arb_st    <= fc_we_lat ? ARB_ISSUE_WR : ARB_ISSUE_RD;
                        end else if (md_pend_100) begin
                            active_m  <= M_MEDIA;
                            lat_addr  <= {4'b0011, md_addr_lat[24:0]};
                            lat_burst <= 8'd1;
                            lat_wdata <= md_wdata_lat;
                            lat_be    <= md_be_lat;
                            beat_rem  <= 8'd1;
                            hi_streak <= 3'd0;
                            md_turn   <= 1'b0;
                            arb_st    <= md_we_lat ? ARB_ISSUE_WR : ARB_ISSUE_RD;
                        end else begin
                            hi_streak <= 3'd0;
                            arb_st    <= ARB_VRAM;
                        end
                    end
                end

                ARB_ISSUE_RD: begin
                    if (!arb_busy) begin
                        if (active_m == M_WAVE) wave_ack_r <= 1'b1;
                        if (active_m == M_U27)  u27_ack_r  <= 1'b1;
                        if (active_m == M_SPU)  spu_ack_r  <= 1'b1;
                        arb_st <= ARB_WAIT_RD;
                    end
                end

                ARB_WAIT_RD: begin
                    if (ddram_rvalid_r) begin
                        if (active_m == M_FC) begin
                            fc_rdata_lat_100 <= ddram_dout_r;
                            fc_pend_100      <= 1'b0;
                            fc_ack_tog_100   <= ~fc_ack_tog_100;
                        end else if (active_m == M_MEDIA) begin
                            md_rdata_lat_100 <= ddram_dout_r;
                            md_pend_100      <= 1'b0;
                            md_ack_tog_100   <= ~md_ack_tog_100;
                        end
                        if (beat_rem <= 8'd1) begin
                            beat_rem <= 8'd0;
                            arb_st   <= ARB_RELEASE;
                        end else begin
                            beat_rem <= beat_rem - 8'd1;
                        end
                    end
                end

                ARB_ISSUE_WR: begin
                    if (!arb_busy) begin
                        if (active_m == M_WAVE) wave_ack_r <= 1'b1;
                        if (active_m == M_U27)  u27_ack_r  <= 1'b1;
                        if (active_m == M_SPU)  spu_ack_r  <= 1'b1;
                        if (beat_rem <= 8'd1) begin
                            beat_rem <= 8'd0;
                            if (active_m == M_FC) begin
                                fc_pend_100    <= 1'b0;
                                fc_ack_tog_100 <= ~fc_ack_tog_100;
                            end else if (active_m == M_MEDIA) begin
                                md_pend_100    <= 1'b0;
                                md_ack_tog_100 <= ~md_ack_tog_100;
                            end
                            arb_st <= ARB_RELEASE;
                        end else begin
                            beat_rem <= beat_rem - 8'd1;
                            if (active_m == M_WAVE) begin
                                lat_wdata <= zoom_wave_req.wdata;
                                lat_be    <= zoom_wave_req.be;
                            end else if (active_m == M_U27) begin
                                lat_wdata <= zoom_u27_req.wdata;
                                lat_be    <= zoom_u27_req.be;
                            end
                        end
                    end
                end

                ARB_RELEASE: begin
                    // Drain skid buffer before returning bus ownership to VRAM
                    if (!arb_busy && !out_rd_r && !out_we_r) begin
                        active_m <= 3'd0;
                        arb_st   <= ARB_VRAM;
                    end
                end

                default: arb_st <= ARB_VRAM;
            endcase
        end
    end

    assign vram_pause      = (arb_st != ARB_VRAM);
    assign vram_BUSY       = vram_owns_bus ? arb_busy : 1'b1;
    assign vram_DOUT       = ddram_dout_r;
    assign vram_DOUT_READY = vram_owns_bus ? ddram_rvalid_r : 1'b0;

    assign DDRAM_BURSTCNT = out_burst_r;
    assign DDRAM_ADDR     = out_addr_r;
    assign DDRAM_RD       = out_rd_r;
    assign DDRAM_WE       = out_we_r;
    assign DDRAM_DIN      = out_din_r;
    assign DDRAM_BE       = out_be_r;

    // Client response demux
    assign zoom_wave_rsp.ack    = wave_ack_r;
    assign zoom_wave_rsp.rvalid = (arb_st == ARB_WAIT_RD) && (active_m == M_WAVE) && ddram_rvalid_r;
    assign zoom_wave_rsp.rdata  = ddram_dout_r;

    assign zoom_u27_rsp.ack     = u27_ack_r;
    assign zoom_u27_rsp.rvalid  = (arb_st == ARB_WAIT_RD) && (active_m == M_U27) && ddram_rvalid_r;
    assign zoom_u27_rsp.rdata   = ddram_dout_r;

    assign spu_ddr_ack          = spu_ack_r;
    assign spu_ddr_dout         = ddram_dout_r;
    assign spu_ddr_dout_ready   = (arb_st == ARB_WAIT_RD) && (active_m == M_SPU) && ddram_rvalid_r;

    wire _unused_ok = &{
        1'b0,
        vram_ADDR[2:0],
        spu_ddr_addr[19],
        spu_ddr_addr[2:0],
        zoom_wave_req.addr[28:25],
        zoom_u27_req.addr[28:25],
        fc_addr_lat[28:25],
        md_addr_lat[28:25]
    };

endmodule
