// SPDX-License-Identifier: GPL-2.0-or-later
// Taito FC PCB Zoom sound sub-board:
//   Panasonic MN1020012A MCU + 512 KB U27 flash prefetch cache
//   Mitsubishi M66220FP 256 x 8 dual-port mailbox RAM
//   ZOOM ZSG-2 48-channel wavetable synthesizer
//   Texas Instruments TMS57002DPHA effects DSP
//   Fujitsu MB87078 6-bit stereo electronic volume

module zoom_board
    import gnet_pkg::*, zoom_pkg::*;
(
    input  logic               clk_100m,
    input  logic               clk_50m,
    input  logic               ce_25m,
    input  logic               ce_12m5,
    input  logic               ce_6m25,
    input  logic               sys_rst,

    input  zoom_host_in_t      host_in,
    output zoom_host_out_t     host_out,

    output ddram_req_t         u27_ddr_req,
    input  ddram_rsp_t         u27_ddr_rsp,
    output ddram_req_t         wave_ddr_req,
    input  ddram_rsp_t         wave_ddr_rsp,

    output logic signed [15:0] pcm_left,
    output logic signed [15:0] pcm_right,
    output logic               pcm_valid
);

    // -------------------------------------------------------------------------
    // Host Control Registration (clk_50m -> clk_100m, phase-aligned pll_sys)
    // -------------------------------------------------------------------------
    logic       zoom_rst_100;
    logic       zoom_rst_eff;
    logic       irq0_d1;
    logic       irq0_latched;
    logic [5:0] vol_left_100;
    logic [5:0] vol_right_100;

    always_ff @(posedge clk_100m) begin
        if (sys_rst) begin
            zoom_rst_eff  <= 1'b1;
            zoom_rst_100  <= 1'b1;
            irq0_d1       <= 1'b0;
            irq0_latched  <= 1'b0;
            vol_left_100  <= 6'h3F;
            vol_right_100 <= 6'h3F;
        end else begin
            zoom_rst_eff  <= zoom_rst_100;
            zoom_rst_100  <= host_in.zoom_rst;
            vol_left_100  <= host_in.vol_left;
            vol_right_100 <= host_in.vol_right;
            irq0_d1       <= host_in.irq0_pulse;

            if (zoom_rst_100) begin
                irq0_latched <= 1'b0;
            end else if (host_in.irq0_pulse && !irq0_d1) begin
                irq0_latched <= 1'b1;
            end else if (ce_6m25) begin
                irq0_latched <= 1'b0;
            end
        end
    end

    // -------------------------------------------------------------------------
    // Mitsubishi M66220FP 256 x 8 Dual-Port M10K Mailbox RAM
    // Single-writer 100 MHz arbitration (clk_50m and clk_100m are 0-ps aligned on pll_sys)
    // -------------------------------------------------------------------------
    (* ramstyle = "M10K" *) logic [7:0] mbox_ram [0:255];

    logic       host_tog50;
    logic       host_tog50_d;
    logic       host_we_pend;
    logic [7:0] host_pend_addr;
    logic [7:0] host_pend_data;
    logic [7:0] host_rd_addr_r;
    logic [7:0] mbox_host_q;

    logic       mbox_cpu_we;
    logic [7:0] mbox_cpu_addr;
    logic [7:0] mbox_cpu_wdata;
    logic [7:0] mbox_cpu_q;

    always_ff @(posedge clk_50m) begin
        if (sys_rst)
            host_tog50 <= 1'b0;
        else
            host_tog50 <= ~host_tog50;
    end

    wire        host_we_fire = host_in.mbox_we && (host_tog50 != host_tog50_d);
    wire        mbox_wr_en   = mbox_cpu_we || host_we_pend;
    wire  [7:0] mbox_wr_addr = mbox_cpu_we ? mbox_cpu_addr  : host_pend_addr;
    wire  [7:0] mbox_wr_data = mbox_cpu_we ? mbox_cpu_wdata : host_pend_data;

    always_ff @(posedge clk_100m) begin
        if (sys_rst) begin
            host_tog50_d   <= 1'b0;
            host_we_pend   <= 1'b0;
            host_pend_addr <= 8'd0;
            host_pend_data <= 8'd0;
            host_rd_addr_r <= 8'd0;
        end else begin
            host_tog50_d   <= host_tog50;
            host_rd_addr_r <= host_in.mbox_addr;
            if (host_we_fire) begin
                host_we_pend   <= 1'b1;
                host_pend_addr <= host_in.mbox_addr;
                host_pend_data <= host_in.mbox_wdata;
            end else if (!mbox_cpu_we && host_we_pend) begin
                host_we_pend <= 1'b0;
            end
        end
    end

    always_ff @(posedge clk_100m) begin
        if (mbox_wr_en)
            mbox_ram[mbox_wr_addr] <= mbox_wr_data;
        mbox_host_q <= mbox_ram[host_rd_addr_r];
        mbox_cpu_q  <= mbox_ram[mbox_cpu_addr];
    end

    assign host_out.mbox_rdata  = mbox_host_q;
    assign host_out.status_busy = 1'b0;

    // -------------------------------------------------------------------------
    // MN1020012A MCU Instance
    // -------------------------------------------------------------------------
    logic        mn_ext_req;
    logic        mn_ext_we;
    logic [23:0] mn_ext_addr;
    logic [1:0]  mn_ext_be;
    logic [15:0] mn_ext_wdata;
    logic [15:0] mn_ext_rdata;
    logic        mn_ext_wait;
    /* verilator lint_off UNUSEDSIGNAL */
    logic [7:0]  mn_port1_out;
    logic [7:0]  mn_port1_dir;
    /* verilator lint_on UNUSEDSIGNAL */
    logic        tms_empty;
    logic        tms_empty_reg;
    always_ff @(posedge clk_100m) begin
        if (zoom_rst_eff)
            tms_empty_reg <= 1'b1;
        else
            tms_empty_reg <= tms_empty;
    end

    mn1020012a u_mn10200 (
        .clk        (clk_100m),
        .ce_6m25    (ce_6m25),
        .rst        (zoom_rst_eff),

        .irq0_pulse (irq0_latched),
        .tms_empty  (tms_empty_reg),
        .port1_out  (mn_port1_out),
        .port1_dir  (mn_port1_dir),

        .ext_req    (mn_ext_req),
        .ext_we     (mn_ext_we),
        .ext_addr   (mn_ext_addr),
        .ext_be     (mn_ext_be),
        .ext_wdata  (mn_ext_wdata),
        .ext_rdata  (mn_ext_rdata),
        .ext_wait   (mn_ext_wait)
    );

    // -------------------------------------------------------------------------
    // U27 Instruction Prefetch Cache (8 lines x 64-bit, DDR3_U27_WORD_BASE)
    // -------------------------------------------------------------------------
    (* ramstyle = "logic" *) logic [63:0] u27_data [0:7];
    (* ramstyle = "logic" *) logic [12:0] u27_tag  [0:7];
    logic [7:0]  u27_valid;
    logic [18:1] u27_chk_addr;

    typedef enum logic [1:0] {
        U27_IDLE,
        U27_REQ,
        U27_WAIT
    } u27_state_t;

    u27_state_t  u27_state;
    logic [2:0]  u27_fill_idx;
    logic [12:0] u27_fill_tag;
    logic [1:0]  u27_fill_hw;
    logic [28:0] u27_req_addr;

    always_comb begin
        u27_ddr_req          = '0;
        u27_ddr_req.req      = (u27_state == U27_REQ);
        u27_ddr_req.we       = 1'b0;
        u27_ddr_req.addr     = u27_req_addr;
        u27_ddr_req.burstcnt = 8'd1;
        u27_ddr_req.wdata    = 64'd0;
        u27_ddr_req.be       = 8'hFF;
    end

    function automatic logic [15:0] sel_hw64(input logic [63:0] w64, input logic [1:0] hw);
        case (hw)
            2'd0: sel_hw64 = w64[15:0];
            2'd1: sel_hw64 = w64[31:16];
            2'd2: sel_hw64 = w64[47:32];
            2'd3: sel_hw64 = w64[63:48];
        endcase
    endfunction

    // -------------------------------------------------------------------------
    // ZOOM ZSG-2 48-Channel Wavetable Synthesizer (0x800000..0x8007FF)
    // -------------------------------------------------------------------------
    logic               zsg2_req;
    logic               ext_we_r;
    logic [9:0]         ext_zsg_addr_r;
    logic [1:0]         ext_be_r;
    logic [15:0]        ext_wdata_r;
    logic [15:0]        zsg2_rdata;
    logic               zsg2_ack;
    logic               zsg2_sample_sync;
    logic signed [15:0] zsg2_reverb;
    logic signed [15:0] zsg2_chorus;
    logic signed [15:0] zsg2_left;
    logic signed [15:0] zsg2_right;

    zsg2 u_zsg2 (
        .clk          (clk_100m),
        .ce_25m       (ce_25m),
        .ce_12m5      (ce_12m5),
        .rst          (zoom_rst_eff),

        .bus_req      (zsg2_req),
        .bus_we       (ext_we_r),
        .bus_addr     (ext_zsg_addr_r),
        .bus_be       (ext_be_r),
        .bus_wdata    (ext_wdata_r),
        .bus_rdata    (zsg2_rdata),
        .bus_ack      (zsg2_ack),

        .wave_ddr_req (wave_ddr_req),
        .wave_ddr_rsp (wave_ddr_rsp),

        .sample_sync  (zsg2_sample_sync),
        .out_reverb   (zsg2_reverb),
        .out_chorus   (zsg2_chorus),
        .out_left     (zsg2_left),
        .out_right    (zsg2_right)
    );

    // -------------------------------------------------------------------------
    // Texas Instruments TMS57002DPHA DASP (0xC00000, Port1[0]=PLOAD_N, [1]=CLOAD_N)
    // -------------------------------------------------------------------------
    logic               tms_host_wr;
    logic               tms_host_rd;
    logic [7:0]         tms_host_din;
    logic [7:0]         tms_host_dout;
    logic signed [15:0] tms_so_left;
    logic signed [15:0] tms_so_right;
    logic               tms_so_valid;

    tms57002dpha u_tms57002 (
        .clk         (clk_100m),
        .ce_12m5     (ce_12m5),
        .rst         (zoom_rst_eff),

        .pload_n     (mn_port1_out[0]),
        .cload_n     (mn_port1_out[1]),
        .host_wr     (tms_host_wr),
        .host_din    (tms_host_din),
        .host_rd     (tms_host_rd),
        .host_dout   (tms_host_dout),
        .empty       (tms_empty),

        .sample_sync (zsg2_sample_sync),
        .si_reverb   (zsg2_reverb),
        .si_chorus   (zsg2_chorus),
        .si_left     (zsg2_left),
        .si_right    (zsg2_right),

        .so_left     (tms_so_left),
        .so_right    (tms_so_right),
        .so_valid    (tms_so_valid)
    );

    // -------------------------------------------------------------------------
    // Fujitsu MB87078 6-Bit Stereo Electronic Volume Attenuator
    // -------------------------------------------------------------------------
    zsg2_mb87078 u_mb87078 (
        .clk       (clk_100m),
        .rst       (zoom_rst_eff),
        .vol_left  (vol_left_100),
        .vol_right (vol_right_100),

        .in_valid  (tms_so_valid),
        .in_left   (tms_so_left),
        .in_right  (tms_so_right),

        .out_left  (pcm_left),
        .out_right (pcm_right),
        .out_valid (pcm_valid)
    );

    // -------------------------------------------------------------------------
    // MN10200 External Bus Decoder & Transaction Controller
    //   0x080000..0x0FFFFF : U27 Program Flash (512 KB, cached)
    //   0x800000..0x8007FF : ZOOM ZSG-2
    //   0xC00000..0xC000FF : TMS57002DPHA host port
    //   0xE00000..0xE000FF : M66220FP Mailbox RAM
    // -------------------------------------------------------------------------
    logic        ext_req_in_r;
    logic        ext_we_in_r;
    logic [23:0] ext_addr_in_r;
    logic [1:0]  ext_be_in_r;
    logic [15:0] ext_wdata_in_r;

    wire sel_u27  = (ext_addr_in_r[23:19] == 5'b00001);
    wire sel_zsg2 = (ext_addr_in_r[23:11] == 13'h1000);
    wire sel_tms  = (ext_addr_in_r[23:16] == 8'hC0);
    wire sel_mbox = (ext_addr_in_r[23:8]  == 16'hE000);

    typedef enum logic [3:0] {
        BUS_IDLE,
        BUS_U27_CHK,
        BUS_U27_FILL,
        BUS_ZSG2_WAIT,
        BUS_TMS_WAIT,
        BUS_MBOX_RD0,
        BUS_MBOX_RD1,
        BUS_MBOX_RD2,
        BUS_MBOX_RD3,
        BUS_MBOX_WR2,
        BUS_DONE
    } bus_state_t;

    bus_state_t                 bus_state;
    logic [15:0]                mn_rdata_lat;
    logic [3:0]                 mn_sub_cyc;
    (* preserve *) logic        bus_done_mn;
    (* preserve *) logic [15:0] mn_rdata_mn;

    assign mn_ext_rdata = mn_rdata_mn;
    assign mn_ext_wait  = mn_ext_req && !bus_done_mn;
    assign zsg2_req     = (bus_state == BUS_ZSG2_WAIT);
    assign tms_host_wr  = (bus_state == BUS_TMS_WAIT) && ce_12m5 && ext_we_r;
    assign tms_host_rd  = (bus_state == BUS_TMS_WAIT) && ce_12m5 && !ext_we_r;
    assign tms_host_din = (ext_be_r == 2'b10) ? ext_wdata_r[15:8] : ext_wdata_r[7:0];

    always_ff @(posedge clk_100m) begin
        if (zoom_rst_eff) begin
            u27_valid      <= 8'd0;
            u27_chk_addr   <= 18'd0;
            u27_state      <= U27_IDLE;
            bus_state      <= BUS_IDLE;
            mn_rdata_lat   <= 16'd0;
            mn_sub_cyc     <= 4'd0;
            bus_done_mn    <= 1'b0;
            mn_rdata_mn    <= 16'd0;
            ext_req_in_r   <= 1'b0;
            ext_we_in_r    <= 1'b0;
            ext_addr_in_r  <= 24'd0;
            ext_be_in_r    <= 2'd0;
            ext_wdata_in_r <= 16'd0;
            ext_we_r       <= 1'b0;
            ext_zsg_addr_r <= 10'd0;
            ext_be_r       <= 2'd0;
            ext_wdata_r    <= 16'd0;
            mbox_cpu_we    <= 1'b0;
            mbox_cpu_addr  <= 8'd0;
            mbox_cpu_wdata <= 8'd0;
        end else begin
            mbox_cpu_we <= 1'b0;

            if (ce_6m25) begin
                mn_sub_cyc   <= 4'd0;
                bus_done_mn  <= 1'b0;
                ext_req_in_r <= 1'b0;
            end else begin
                ext_req_in_r   <= mn_ext_req;
                ext_we_in_r    <= mn_ext_we;
                ext_addr_in_r  <= mn_ext_addr;
                ext_be_in_r    <= mn_ext_be;
                ext_wdata_in_r <= mn_ext_wdata;
                if (mn_sub_cyc != 4'd15)
                    mn_sub_cyc <= mn_sub_cyc + 4'd1;
                if ((bus_state == BUS_DONE) && (mn_sub_cyc <= 4'd8)) begin
                    bus_done_mn <= 1'b1;
                    mn_rdata_mn <= mn_rdata_lat;
                end
            end

            // U27 DDR3 refill FSM
            case (u27_state)
                U27_IDLE: ;
                U27_REQ: begin
                    if (u27_ddr_rsp.ack) begin
                        if (u27_ddr_rsp.rvalid) begin
                            u27_data[u27_fill_idx]  <= u27_ddr_rsp.rdata;
                            u27_tag[u27_fill_idx]   <= u27_fill_tag;
                            u27_valid[u27_fill_idx] <= 1'b1;
                            u27_state               <= U27_IDLE;
                            if (bus_state == BUS_U27_FILL) begin
                                mn_rdata_lat <= sel_hw64(u27_ddr_rsp.rdata, u27_fill_hw);
                                bus_state    <= BUS_DONE;
                            end
                        end else begin
                            u27_state <= U27_WAIT;
                        end
                    end
                end
                U27_WAIT: begin
                    if (u27_ddr_rsp.rvalid) begin
                        u27_data[u27_fill_idx]  <= u27_ddr_rsp.rdata;
                        u27_tag[u27_fill_idx]   <= u27_fill_tag;
                        u27_valid[u27_fill_idx] <= 1'b1;
                        u27_state               <= U27_IDLE;
                        if (bus_state == BUS_U27_FILL) begin
                            mn_rdata_lat <= sel_hw64(u27_ddr_rsp.rdata, u27_fill_hw);
                            bus_state    <= BUS_DONE;
                        end
                    end
                end
                default: u27_state <= U27_IDLE;
            endcase

            // MN10200 external bus transaction FSM
            case (bus_state)
                BUS_IDLE: begin
                    if (ext_req_in_r && !ce_6m25) begin
                        ext_we_r       <= ext_we_in_r;
                        ext_zsg_addr_r <= ext_addr_in_r[10:1];
                        ext_be_r       <= ext_be_in_r;
                        ext_wdata_r    <= ext_wdata_in_r;
                        if (sel_u27) begin
                            if (ext_we_in_r) begin
                                bus_state <= BUS_DONE;
                            end else begin
                                u27_chk_addr <= ext_addr_in_r[18:1];
                                bus_state    <= BUS_U27_CHK;
                            end
                        end else if (sel_zsg2) begin
                            bus_state <= BUS_ZSG2_WAIT;
                        end else if (sel_tms) begin
                            bus_state <= BUS_TMS_WAIT;
                        end else if (sel_mbox) begin
                            if (ext_we_in_r) begin
                                if (ext_be_in_r == 2'b10) begin
                                    mbox_cpu_we    <= 1'b1;
                                    mbox_cpu_addr  <= {ext_addr_in_r[7:1], 1'b1};
                                    mbox_cpu_wdata <= ext_wdata_in_r[15:8];
                                    bus_state      <= BUS_DONE;
                                end else if (ext_be_in_r == 2'b11) begin
                                    mbox_cpu_we    <= 1'b1;
                                    mbox_cpu_addr  <= {ext_addr_in_r[7:1], 1'b0};
                                    mbox_cpu_wdata <= ext_wdata_in_r[7:0];
                                    bus_state      <= BUS_MBOX_WR2;
                                end else begin
                                    mbox_cpu_we    <= 1'b1;
                                    mbox_cpu_addr  <= ext_addr_in_r[7:0];
                                    mbox_cpu_wdata <= ext_wdata_in_r[7:0];
                                    bus_state      <= BUS_DONE;
                                end
                            end else begin
                                if (ext_be_in_r == 2'b10)
                                    mbox_cpu_addr <= {ext_addr_in_r[7:1], 1'b1};
                                else if (ext_be_in_r == 2'b11)
                                    mbox_cpu_addr <= {ext_addr_in_r[7:1], 1'b0};
                                else
                                    mbox_cpu_addr <= ext_addr_in_r[7:0];
                                bus_state <= BUS_MBOX_RD0;
                            end
                        end else begin
                            mn_rdata_lat <= 16'h0000;
                            bus_state    <= BUS_DONE;
                        end
                    end
                end

                BUS_U27_CHK: begin
                    if (u27_valid[u27_chk_addr[5:3]] && (u27_tag[u27_chk_addr[5:3]] == u27_chk_addr[18:6])) begin
                        mn_rdata_lat <= sel_hw64(u27_data[u27_chk_addr[5:3]], u27_chk_addr[2:1]);
                        bus_state    <= BUS_DONE;
                    end else begin
                        u27_fill_idx <= u27_chk_addr[5:3];
                        u27_fill_tag <= u27_chk_addr[18:6];
                        u27_fill_hw  <= u27_chk_addr[2:1];
                        u27_req_addr <= DDR3_U27_WORD_BASE + {13'd0, u27_chk_addr[18:3]};
                        u27_state    <= U27_REQ;
                        bus_state    <= BUS_U27_FILL;
                    end
                end

                BUS_U27_FILL: begin
                    // Completed by U27 refill FSM above
                end

                BUS_ZSG2_WAIT: begin
                    if (zsg2_ack) begin
                        mn_rdata_lat <= zsg2_rdata;
                        bus_state    <= BUS_DONE;
                    end
                end

                BUS_TMS_WAIT: begin
                    if (ce_12m5) begin
                        mn_rdata_lat <= {tms_host_dout, tms_host_dout};
                        bus_state    <= BUS_DONE;
                    end
                end

                BUS_MBOX_WR2: begin
                    mbox_cpu_we    <= 1'b1;
                    mbox_cpu_addr  <= {ext_zsg_addr_r[6:0], 1'b1};
                    mbox_cpu_wdata <= ext_wdata_r[15:8];
                    bus_state      <= BUS_DONE;
                end

                BUS_MBOX_RD0: begin
                    bus_state <= BUS_MBOX_RD1;
                end

                BUS_MBOX_RD1: begin
                    if (ext_be_r == 2'b11) begin
                        mbox_cpu_addr     <= {ext_zsg_addr_r[6:0], 1'b1};
                        mn_rdata_lat[7:0] <= mbox_cpu_q;
                        bus_state         <= BUS_MBOX_RD2;
                    end else begin
                        mn_rdata_lat <= {mbox_cpu_q, mbox_cpu_q};
                        bus_state    <= BUS_DONE;
                    end
                end

                BUS_MBOX_RD2: begin
                    bus_state <= BUS_MBOX_RD3;
                end

                BUS_MBOX_RD3: begin
                    mn_rdata_lat[15:8] <= mbox_cpu_q;
                    bus_state          <= BUS_DONE;
                end

                BUS_DONE: begin
                    if ((!ext_req_in_r && !ce_6m25) || (ce_6m25 && bus_done_mn))
                        bus_state <= BUS_IDLE;
                end

                default: bus_state <= BUS_IDLE;
            endcase
        end
    end

endmodule
