// SPDX-License-Identifier: GPL-2.0-or-later
// Panasonic MN1020012A internal SFRs, interrupt controller, timers, and GPIO ports
// Reference: Panasonic MN10200 Series User's Manual

module mn10200_sfr (
    input  logic        clk,
    input  logic        ce_6m25,
    input  logic        rst,

    input  logic        irq0_pulse,
    input  logic        tms_empty,

    input  logic        undef_inst_set,
    input  logic        nmi_ack,
    input  logic        irq_ack,

    input  logic [9:1]  sfr_waddr,
    input  logic        sfr_we,
    input  logic [1:0]  sfr_be,
    input  logic [15:0] sfr_wdata,
    output logic [15:0] sfr_rdata,

    output logic        nmi_pending,
    output logic        best_valid,
    output logic [2:0]  best_level,

    output logic [7:0]  port1_out,
    output logic [7:0]  port1_dir
);

    // External pin synchronizers (catch 1-clk pulses between ce_6m25 ticks)
    logic                irq0_catch;
    (* preserve *) logic irq0_active_reg;
    (* preserve *) logic irq0_pin_prev;
    (* preserve *) logic irq1_pin_prev;

    wire irq0_pin_now = ~(irq0_pulse | irq0_catch);
    wire irq1_pin_now = tms_empty;

    // CPU / Bus / Misc SFR backing registers
    (* preserve *) logic [15:0] cpum;
    (* preserve *) logic [15:0] memctr;
    (* preserve *) logic [15:0] dma_ctl [0:3];
    (* preserve *) logic [15:0] iagr_reg;

    // Group 0 (NMI / WDT / Undefined instruction) & Maskable Groups 1..10
    (* preserve *) logic [7:0]  g0icr;
    (* preserve *) logic [3:0]  icr_irf [1:10];
    (* preserve *) logic [3:0]  icr_ien [1:10];
    (* preserve *) logic [2:0]  icr_ilv [1:10];

    (* preserve *) logic [7:0]  extmdl;
    (* preserve *) logic [3:0]  extmdh_lo;

    // Prescalers 0..1 & 8-bit cascadable Timers 0..9
    (* preserve *) logic [7:0]  ps_cnt  [0:1];
    (* preserve *) logic [7:0]  ps_base [0:1];
    (* preserve *) logic [7:0]  ps_mode [0:1];

    (* preserve *) logic [7:0]  t_cnt   [0:9];
    (* preserve *) logic [7:0]  t_base  [0:9];
    (* preserve *) logic [7:0]  t_mode  [0:9];

    // 16-bit Timers 10..12 (0xFE30..0xFE5F)
    (* preserve *) logic [15:0] t16_md  [0:2];
    (* preserve *) logic [15:0] t16_cnt [0:2];
    (* preserve *) logic [15:0] t16_ca  [0:2];
    (* preserve *) logic [15:0] t16_cb  [0:2];
    (* preserve *) logic [15:0] t16_b0  [0:2];
    (* preserve *) logic [15:0] t16_b1  [0:2];
    (* preserve *) logic        t16_div2;

    // Serial / AD / Ports
    (* preserve *) logic [15:0] ser0_md;
    (* preserve *) logic [7:0]  ser0_tx;
    (* preserve *) logic [15:0] ser1_md;
    (* preserve *) logic [15:0] ad_md;

    (* preserve *) logic [7:0]  p_out   [0:3];
    (* preserve *) logic [7:0]  p_alt   [0:3];
    (* preserve *) logic [7:0]  p_dir   [0:3];
    (* preserve *) logic [7:0]  p_md    [0:3];

    assign port1_out = p_out[1];
    assign port1_dir = p_dir[1];

    // Combinational Timer & External Interrupt Event Generation (on ce_6m25)
    logic [1:0] ps_uf;
    always_comb begin
        for (int p = 0; p < 2; p++) begin
            ps_uf[p] = ps_mode[p][7] && (ps_cnt[p] == 8'd0);
        end
    end

    logic [9:0] t_dec_en;
    logic [9:0] t_chain_uf;
    logic [9:0] t8_irq_pulse;
    logic [9:0] casc_c;
    logic [9:0] root_t;
    logic [9:0] dec_v;
    logic [9:0] bor_v;
    logic [9:0] cuf_v;
    logic       p_bor;
    logic       n_cuf;

    always_comb begin
        for (int i = 0; i < 10; i++) begin
            casc_c[i] = (i > 0) && t_mode[i][7] && (t_mode[i][1:0] == 2'b01);
            root_t[i] = t_mode[i][7] && (
                        ((t_mode[i][1:0] == 2'b10) && ps_uf[0]) ||
                        ((t_mode[i][1:0] == 2'b11) && ps_uf[1]));
        end

        dec_v[0] = root_t[0];
        p_bor    = dec_v[0] && (t_cnt[0] == 8'd0);
        bor_v[0] = p_bor;
        for (int i = 1; i < 10; i++) begin
            dec_v[i] = casc_c[i] ? p_bor : root_t[i];
            p_bor    = dec_v[i] && (t_cnt[i] == 8'd0);
            bor_v[i] = p_bor;
        end

        n_cuf    = bor_v[9];
        cuf_v[9] = n_cuf;
        for (int i = 8; i >= 0; i--) begin
            if (casc_c[i + 1])
                n_cuf = bor_v[i] && n_cuf;
            else
                n_cuf = bor_v[i];
            cuf_v[i] = n_cuf;
        end

        t_dec_en   = dec_v;
        t_chain_uf = cuf_v;
        for (int i = 0; i < 9; i++)
            t8_irq_pulse[i] = casc_c[i + 1] ? 1'b0 : bor_v[i];
        t8_irq_pulse[9] = bor_v[9];
    end

    // 16-bit timers 10..12 tick & event pulses
    logic [2:0] t16_tick;
    logic [2:0] t16_irq_ca;
    logic [2:0] t16_irq_cb;
    logic [2:0] t16_irq_ov;

    always_comb begin
        for (int k = 0; k < 3; k++) begin
            t16_tick[k]   = 1'b0;
            t16_irq_ca[k] = 1'b0;
            t16_irq_cb[k] = 1'b0;
            t16_irq_ov[k] = 1'b0;

            if (t16_md[k][15] && t16_md[k][14]) begin
                case (t16_md[k][1:0])
                    2'b00: t16_tick[k] = ps_uf[0];
                    2'b01: t16_tick[k] = ps_uf[1];
                    2'b10: t16_tick[k] = 1'b1;
                    2'b11: t16_tick[k] = t16_div2;
                endcase
            end

            if (t16_tick[k]) begin
                if (!t16_md[k][10]) begin
                    // Up-counter
                    if (t16_cnt[k] == t16_ca[k])
                        t16_irq_ca[k] = 1'b1;
                    if (t16_cnt[k] == t16_cb[k])
                        t16_irq_cb[k] = 1'b1;
                    if (!t16_md[k][4] && (t16_cnt[k] == 16'hFFFF))
                        t16_irq_ov[k] = 1'b1;
                end else begin
                    // Down-counter
                    if (t16_cnt[k] == 16'h0000) begin
                        if (t16_md[k][4])
                            t16_irq_ca[k] = 1'b1;
                        else
                            t16_irq_ov[k] = 1'b1;
                    end
                    if (t16_cnt[k] == t16_cb[k])
                        t16_irq_cb[k] = 1'b1;
                end
            end
        end
    end

    // External interrupt trigger decode (EXTIRQ0..EXTIRQ3 -> Group 8 bits 0..3)
    function automatic logic eval_ext_trig(
        input logic [1:0] mode,
        input logic       pin_cur,
        input logic       pin_old
    );
        begin
            case (mode)
                2'b00: eval_ext_trig = ~pin_cur;             // Low level
                2'b01: eval_ext_trig =  pin_cur;             // High level
                2'b10: eval_ext_trig =  pin_old & ~pin_cur;  // Falling edge
                2'b11: eval_ext_trig = ~pin_old &  pin_cur;  // Rising edge
            endcase
        end
    endfunction

    logic [3:0] ext_irq_trig;
    always_comb begin
        ext_irq_trig[0] = eval_ext_trig(extmdl[1:0], irq0_pin_now, irq0_pin_prev);
        ext_irq_trig[1] = eval_ext_trig(extmdl[3:2], irq1_pin_now, irq1_pin_prev);
        ext_irq_trig[2] = eval_ext_trig(extmdl[5:4], 1'b1,         1'b1);
        ext_irq_trig[3] = eval_ext_trig(extmdl[7:6], 1'b1,         1'b1);
    end

    // Combinational Maskable Priority Encoder across Groups 1..10
    // Smallest group number wins ties at equal priority level (0 = highest).
    logic [4:0] best_group;
    always_comb begin
        best_valid = 1'b0;
        best_level = 3'd7;
        best_group = 5'd0;

        for (int g = 1; g <= 10; g++) begin
            if ((icr_irf[g] & icr_ien[g]) != 4'b0000) begin
                if (!best_valid || (icr_ilv[g] < best_level)) begin
                    best_valid = 1'b1;
                    best_level = icr_ilv[g];
                    best_group = g[4:0];
                end
            end
        end
    end

    // Combinational 0-Wait SFR Read Mux (word-aligned address {addr[9:1], 1'b0})
    wire [9:0] waddr    = {sfr_waddr, 1'b0};
    wire [1:0] t16_widx = waddr[5:4] - 2'd3;

    always_comb begin
        sfr_rdata = 16'h0000;
        case (waddr)
            10'h000: sfr_rdata = cpum;
            10'h002: sfr_rdata = memctr;
            10'h00E: sfr_rdata = iagr_reg;
            10'h030: sfr_rdata = dma_ctl[0];
            10'h032: sfr_rdata = dma_ctl[1];
            10'h034: sfr_rdata = dma_ctl[2];
            10'h036: sfr_rdata = dma_ctl[3];

            10'h040: sfr_rdata = {8'h00, g0icr};
            10'h042: sfr_rdata = {1'b0, icr_ilv[1],  icr_ien[1],  icr_irf[1],  icr_irf[1]  & icr_ien[1]};
            10'h044: sfr_rdata = {1'b0, icr_ilv[2],  icr_ien[2],  icr_irf[2],  icr_irf[2]  & icr_ien[2]};
            10'h046: sfr_rdata = {1'b0, icr_ilv[3],  icr_ien[3],  icr_irf[3],  icr_irf[3]  & icr_ien[3]};
            10'h048: sfr_rdata = {1'b0, icr_ilv[4],  icr_ien[4],  icr_irf[4],  icr_irf[4]  & icr_ien[4]};
            10'h04A: sfr_rdata = {1'b0, icr_ilv[5],  icr_ien[5],  icr_irf[5],  icr_irf[5]  & icr_ien[5]};
            10'h04C: sfr_rdata = {1'b0, icr_ilv[6],  icr_ien[6],  icr_irf[6],  icr_irf[6]  & icr_ien[6]};
            10'h04E: sfr_rdata = {1'b0, icr_ilv[7],  icr_ien[7],  icr_irf[7],  icr_irf[7]  & icr_ien[7]};
            10'h050: sfr_rdata = {1'b0, icr_ilv[8],  icr_ien[8],  icr_irf[8],  icr_irf[8]  & icr_ien[8]};
            10'h052: sfr_rdata = {1'b0, icr_ilv[9],  icr_ien[9],  icr_irf[9],  icr_irf[9]  & icr_ien[9]};
            10'h054: sfr_rdata = {1'b0, icr_ilv[10], icr_ien[10], icr_irf[10], icr_irf[10] & icr_ien[10]};

            // EXTMDL (0xFC56) & EXTMDH (0xFC57: [7:4] = live IRQ3..IRQ0 pin levels)
            10'h056: sfr_rdata = {2'b11, tms_empty, ~irq0_active_reg, extmdh_lo, extmdl};

            // Serial & A/D
            10'h180: sfr_rdata = ser0_md;
            10'h182: sfr_rdata = {8'h00, ser0_tx};
            10'h190: sfr_rdata = ser1_md;
            10'h1A0: sfr_rdata = ad_md;
            10'h1A8, 10'h1AA, 10'h1AC, 10'h1AE: sfr_rdata = 16'h8080;

            // Live 8-bit Timer binary counters TM0BC..TM9BC (0xFE00..0xFE09) & PS0/1BC (0xFE0A..0xFE0B)
            10'h200: sfr_rdata = {t_cnt[1],  t_cnt[0]};
            10'h202: sfr_rdata = {t_cnt[3],  t_cnt[2]};
            10'h204: sfr_rdata = {t_cnt[5],  t_cnt[4]};
            10'h206: sfr_rdata = {t_cnt[7],  t_cnt[6]};
            10'h208: sfr_rdata = {t_cnt[9],  t_cnt[8]};
            10'h20A: sfr_rdata = {ps_cnt[1], ps_cnt[0]};

            // 8-bit Timer base registers TM0BR..TM9BR (0xFE10..0xFE19) & PS0/1BR (0xFE1A..0xFE1B)
            10'h210: sfr_rdata = {t_base[1],  t_base[0]};
            10'h212: sfr_rdata = {t_base[3],  t_base[2]};
            10'h214: sfr_rdata = {t_base[5],  t_base[4]};
            10'h216: sfr_rdata = {t_base[7],  t_base[6]};
            10'h218: sfr_rdata = {t_base[9],  t_base[8]};
            10'h21A: sfr_rdata = {ps_base[1], ps_base[0]};

            // 8-bit Timer mode registers TM0MD..TM9MD (0xFE20..0xFE29) & PS0/1MD (0xFE2A..0xFE2B)
            10'h220: sfr_rdata = {t_mode[1],  t_mode[0]};
            10'h222: sfr_rdata = {t_mode[3],  t_mode[2]};
            10'h224: sfr_rdata = {t_mode[5],  t_mode[4]};
            10'h226: sfr_rdata = {t_mode[7],  t_mode[6]};
            10'h228: sfr_rdata = {t_mode[9],  t_mode[8]};
            10'h22A: sfr_rdata = {ps_mode[1], ps_mode[0]};

            // 16-bit Timers 10..12 (0xFE30..0xFE5F)
            10'h230: sfr_rdata = t16_md[0];
            10'h232: sfr_rdata = t16_cnt[0];
            10'h234: sfr_rdata = t16_ca[0];
            10'h236: sfr_rdata = t16_cb[0];
            10'h238: sfr_rdata = t16_b0[0];
            10'h23A: sfr_rdata = t16_b1[0];

            10'h240: sfr_rdata = t16_md[1];
            10'h242: sfr_rdata = t16_cnt[1];
            10'h244: sfr_rdata = t16_ca[1];
            10'h246: sfr_rdata = t16_cb[1];
            10'h248: sfr_rdata = t16_b0[1];
            10'h24A: sfr_rdata = t16_b1[1];

            10'h250: sfr_rdata = t16_md[2];
            10'h252: sfr_rdata = t16_cnt[2];
            10'h254: sfr_rdata = t16_ca[2];
            10'h256: sfr_rdata = t16_cb[2];
            10'h258: sfr_rdata = t16_b0[2];
            10'h25A: sfr_rdata = t16_b1[2];

            // GPIO Port output latches (0xFE60..0xFE64 & 0xFFC0..0xFFC3)
            10'h260: sfr_rdata = {p_out[2], p_out[0]};
            10'h262: sfr_rdata = {8'h00,    p_out[3]};
            10'h264: sfr_rdata = {8'h00,    p_out[1]};

            10'h3C0: sfr_rdata = {p_alt[1], p_alt[0]};
            10'h3C2: sfr_rdata = {p_alt[3], p_alt[2]};

            // GPIO Port pin inputs (0xFFD0..0xFFD4)
            10'h3D0: sfr_rdata = {
                {6'b111111, p_out[1][1:0]},
                (p_out[0] & p_dir[0]) | (~p_dir[0])
            };
            10'h3D2: sfr_rdata = {
                (p_out[3] & p_dir[3]) | (~p_dir[3]),
                (p_out[2] & p_dir[2]) | (~p_dir[2])
            };
            10'h3D4: sfr_rdata = {8'hFF, 4'b1111, 2'b11, tms_empty, ~irq0_active_reg};

            // GPIO Port directions (0xFFE0..0xFFE3)
            10'h3E0: sfr_rdata = {p_dir[1], p_dir[0]};
            10'h3E2: sfr_rdata = {p_dir[3], p_dir[2]};

            // GPIO Port modes (0xFFF0..0xFFF3)
            10'h3F0: sfr_rdata = {p_md[1],  p_md[0]};
            10'h3F2: sfr_rdata = {p_md[3],  p_md[2]};

            default: sfr_rdata = 16'h0000;
        endcase
    end

    // Sequential SFR, Timer, and Interrupt Controller State Updates
    always_ff @(posedge clk) begin
        if (rst) begin
            irq0_catch      <= 1'b0;
            irq0_active_reg <= 1'b0;
            irq0_pin_prev   <= 1'b1;
            irq1_pin_prev   <= 1'b1;

            cpum            <= 16'h0000;
            memctr          <= 16'h0000;
            for (int d = 0; d < 4; d++) dma_ctl[d] <= 16'h0000;
            iagr_reg        <= 16'h0000;

            g0icr           <= 8'h00;
            nmi_pending     <= 1'b0;
            for (int g = 1; g <= 10; g++) begin
                icr_irf[g] <= 4'h0;
                icr_ien[g] <= 4'h0;
                icr_ilv[g] <= 3'd0;
            end

            extmdl          <= 8'h00;
            extmdh_lo       <= 4'h0;

            for (int p = 0; p < 2; p++) begin
                ps_cnt[p]  <= 8'h00;
                ps_base[p] <= 8'h00;
                ps_mode[p] <= 8'h00;
            end

            for (int i = 0; i < 10; i++) begin
                t_cnt[i]  <= 8'h00;
                t_base[i] <= 8'h00;
                t_mode[i] <= 8'h00;
            end

            for (int k = 0; k < 3; k++) begin
                t16_md[k]  <= 16'h0000;
                t16_cnt[k] <= 16'h0000;
                t16_ca[k]  <= 16'h0000;
                t16_cb[k]  <= 16'h0000;
                t16_b0[k]  <= 16'h0000;
                t16_b1[k]  <= 16'h0000;
            end
            t16_div2 <= 1'b0;

            ser0_md  <= 16'h0000;
            ser0_tx  <= 8'h00;
            ser1_md  <= 16'h0000;
            ad_md    <= 16'h0000;

            for (int p = 0; p < 4; p++) begin
                p_out[p] <= 8'hFF;
                p_alt[p] <= 8'h00;
                p_dir[p] <= 8'h00;
                p_md[p]  <= 8'h00;
            end
        end else begin
            // Catch 1-clk irq0_pulse on any intermediate clk tick
            if (irq0_pulse)
                irq0_catch <= 1'b1;

            if (ce_6m25) begin
                t16_div2        <= ~t16_div2;
                irq0_active_reg <= irq0_pulse | irq0_catch;
                irq0_catch      <= 1'b0;
                irq0_pin_prev   <= irq0_pin_now;
                irq1_pin_prev   <= irq1_pin_now;

                // Acknowledge interrupt entry
                if (nmi_ack) begin
                    nmi_pending <= 1'b0;
                    iagr_reg    <= 16'h0000;
                end else if (irq_ack) begin
                    iagr_reg    <= {10'd0, best_group, 1'b0};
                end

                if (undef_inst_set) begin
                    g0icr[2]    <= 1'b1;
                    nmi_pending <= 1'b1;
                end

                // Prescalers 0..1 count
                for (int p = 0; p < 2; p++) begin
                    if (ps_mode[p][7]) begin
                        if (ps_cnt[p] == 8'd0)
                            ps_cnt[p] <= ps_base[p];
                        else
                            ps_cnt[p] <= ps_cnt[p] - 8'd1;
                    end
                end

                // 8-bit Timers 0..9 count & cascade reload
                for (int i = 0; i < 10; i++) begin
                    if (t_dec_en[i]) begin
                        if (t_cnt[i] == 8'd0) begin
                            if (t_chain_uf[i])
                                t_cnt[i] <= t_base[i];
                            else
                                t_cnt[i] <= 8'hFF;
                        end else begin
                            t_cnt[i] <= t_cnt[i] - 8'd1;
                        end
                    end
                end

                // 16-bit Timers 10..12 count
                for (int k = 0; k < 3; k++) begin
                    if (!t16_md[k][14]) begin
                        t16_cnt[k] <= 16'h0000;
                    end else if (t16_tick[k]) begin
                        if (!t16_md[k][10]) begin
                            if (t16_md[k][4] && (t16_cnt[k] == t16_ca[k])) begin
                                t16_cnt[k] <= 16'h0000;
                                if (t16_md[k][8])
                                    t16_md[k][15] <= 1'b0;
                            end else begin
                                t16_cnt[k] <= t16_cnt[k] + 16'd1;
                            end
                        end else begin
                            if (t16_cnt[k] == 16'h0000) begin
                                t16_cnt[k] <= t16_md[k][4] ? t16_ca[k] : 16'hFFFF;
                                if (t16_md[k][8])
                                    t16_md[k][15] <= 1'b0;
                            end else begin
                                t16_cnt[k] <= t16_cnt[k] - 16'd1;
                            end
                        end
                    end
                end

                // Hardware interrupt request flag assertions (Groups 1..8)
                // Timers 0..3 -> Group 1[3:0], Timers 4..7 -> Group 2[3:0], Timers 8..9 -> Group 3[1:0]
                for (int b = 0; b < 4; b++) begin
                    if (t8_irq_pulse[b])     icr_irf[1][b] <= 1'b1;
                    if (t8_irq_pulse[4 + b]) icr_irf[2][b] <= 1'b1;
                    if (ext_irq_trig[b])     icr_irf[8][b] <= 1'b1;
                end
                if (t8_irq_pulse[8]) icr_irf[3][0] <= 1'b1;
                if (t8_irq_pulse[9]) icr_irf[3][1] <= 1'b1;

                // 16-bit Timers 10..12 -> Groups 4..6[2:0]
                for (int k = 0; k < 3; k++) begin
                    if (t16_irq_ca[k]) icr_irf[4 + k][0] <= 1'b1;
                    if (t16_irq_cb[k]) icr_irf[4 + k][1] <= 1'b1;
                    if (t16_irq_ov[k]) icr_irf[4 + k][2] <= 1'b1;
                end

                // CPU SFR Writes (write-AND on ICRL, reload on TMnMD/PSnMD[6])
                if (sfr_we) begin
                    case (waddr)
                        10'h000: begin
                            if (sfr_be[0]) cpum[7:0]  <= sfr_wdata[7:0];
                            if (sfr_be[1]) cpum[15:8] <= sfr_wdata[15:8];
                        end
                        10'h002: begin
                            if (sfr_be[0]) memctr[7:0]  <= sfr_wdata[7:0];
                            if (sfr_be[1]) memctr[15:8] <= sfr_wdata[15:8];
                        end
                        10'h030, 10'h032, 10'h034, 10'h036: begin
                            if (sfr_be[0]) dma_ctl[waddr[2:1]][7:0]  <= sfr_wdata[7:0];
                            if (sfr_be[1]) dma_ctl[waddr[2:1]][15:8] <= sfr_wdata[15:8];
                        end

                        10'h040: begin
                            if (sfr_be[0]) begin
                                g0icr <= (g0icr & sfr_wdata[7:0]) | (undef_inst_set ? 8'h04 : 8'h00);
                                if (((g0icr & sfr_wdata[7:0]) == 8'h00) && !undef_inst_set)
                                    nmi_pending <= 1'b0;
                            end
                        end

                        10'h042: begin
                            if (sfr_be[0]) icr_irf[1] <= (icr_irf[1] & sfr_wdata[7:4]) | t8_irq_pulse[3:0];
                            if (sfr_be[1]) begin icr_ien[1] <= sfr_wdata[11:8]; icr_ilv[1] <= sfr_wdata[14:12]; end
                        end
                        10'h044: begin
                            if (sfr_be[0]) icr_irf[2] <= (icr_irf[2] & sfr_wdata[7:4]) | t8_irq_pulse[7:4];
                            if (sfr_be[1]) begin icr_ien[2] <= sfr_wdata[11:8]; icr_ilv[2] <= sfr_wdata[14:12]; end
                        end
                        10'h046: begin
                            if (sfr_be[0]) icr_irf[3] <= (icr_irf[3] & sfr_wdata[7:4]) | {2'b00, t8_irq_pulse[9], t8_irq_pulse[8]};
                            if (sfr_be[1]) begin icr_ien[3] <= sfr_wdata[11:8]; icr_ilv[3] <= sfr_wdata[14:12]; end
                        end
                        10'h048: begin
                            if (sfr_be[0]) icr_irf[4] <= (icr_irf[4] & sfr_wdata[7:4]) | {1'b0, t16_irq_ov[0], t16_irq_cb[0], t16_irq_ca[0]};
                            if (sfr_be[1]) begin icr_ien[4] <= sfr_wdata[11:8]; icr_ilv[4] <= sfr_wdata[14:12]; end
                        end
                        10'h04A: begin
                            if (sfr_be[0]) icr_irf[5] <= (icr_irf[5] & sfr_wdata[7:4]) | {1'b0, t16_irq_ov[1], t16_irq_cb[1], t16_irq_ca[1]};
                            if (sfr_be[1]) begin icr_ien[5] <= sfr_wdata[11:8]; icr_ilv[5] <= sfr_wdata[14:12]; end
                        end
                        10'h04C: begin
                            if (sfr_be[0]) icr_irf[6] <= (icr_irf[6] & sfr_wdata[7:4]) | {1'b0, t16_irq_ov[2], t16_irq_cb[2], t16_irq_ca[2]};
                            if (sfr_be[1]) begin icr_ien[6] <= sfr_wdata[11:8]; icr_ilv[6] <= sfr_wdata[14:12]; end
                        end
                        10'h04E: begin
                            if (sfr_be[0]) icr_irf[7] <= icr_irf[7] & sfr_wdata[7:4];
                            if (sfr_be[1]) begin icr_ien[7] <= sfr_wdata[11:8]; icr_ilv[7] <= sfr_wdata[14:12]; end
                        end
                        10'h050: begin
                            if (sfr_be[0]) icr_irf[8] <= (icr_irf[8] & sfr_wdata[7:4]) | ext_irq_trig;
                            if (sfr_be[1]) begin icr_ien[8] <= sfr_wdata[11:8]; icr_ilv[8] <= sfr_wdata[14:12]; end
                        end
                        10'h052: begin
                            if (sfr_be[0]) icr_irf[9] <= icr_irf[9] & sfr_wdata[7:4];
                            if (sfr_be[1]) begin icr_ien[9] <= sfr_wdata[11:8]; icr_ilv[9] <= sfr_wdata[14:12]; end
                        end
                        10'h054: begin
                            if (sfr_be[0]) icr_irf[10] <= icr_irf[10] & sfr_wdata[7:4];
                            if (sfr_be[1]) begin icr_ien[10] <= sfr_wdata[11:8]; icr_ilv[10] <= sfr_wdata[14:12]; end
                        end

                        10'h056: begin
                            if (sfr_be[0]) begin
                                extmdl <= sfr_wdata[7:0];
                                // Re-evaluate level-triggered external IRQs on mode change
                                if ((sfr_wdata[1:0] == 2'b00 && !irq0_pin_now) || (sfr_wdata[1:0] == 2'b01 && irq0_pin_now))
                                    icr_irf[8][0] <= 1'b1;
                                if ((sfr_wdata[3:2] == 2'b00 && !irq1_pin_now) || (sfr_wdata[3:2] == 2'b01 && irq1_pin_now))
                                    icr_irf[8][1] <= 1'b1;
                            end
                            if (sfr_be[1]) extmdh_lo <= sfr_wdata[11:8];
                        end

                        10'h180: begin
                            if (sfr_be[0]) ser0_md[7:0]  <= sfr_wdata[7:0];
                            if (sfr_be[1]) ser0_md[15:8] <= sfr_wdata[15:8];
                        end
                        10'h182: begin
                            if (sfr_be[0]) begin
                                ser0_tx       <= sfr_wdata[7:0];
                                icr_irf[9][0] <= 1'b1; // Serial 0 TX buffer ready
                            end
                        end
                        10'h190: begin
                            if (sfr_be[0]) ser1_md[7:0]  <= sfr_wdata[7:0];
                            if (sfr_be[1]) ser1_md[15:8] <= sfr_wdata[15:8];
                        end
                        10'h1A0: begin
                            if (sfr_be[0]) ad_md[7:0]  <= sfr_wdata[7:0];
                            if (sfr_be[1]) ad_md[15:8] <= sfr_wdata[15:8];
                        end

                        // 8-bit Timer Base Registers 0xFE10..0xFE19 & Prescaler Base 0xFE1A..0xFE1B
                        10'h210, 10'h212, 10'h214, 10'h216, 10'h218: begin
                            if (sfr_be[0]) t_base[{waddr[3:1], 1'b0}] <= sfr_wdata[7:0];
                            if (sfr_be[1]) t_base[{waddr[3:1], 1'b1}] <= sfr_wdata[15:8];
                        end
                        10'h21A: begin
                            if (sfr_be[0]) ps_base[0] <= sfr_wdata[7:0];
                            if (sfr_be[1]) ps_base[1] <= sfr_wdata[15:8];
                        end

                        // 8-bit Timer Mode Registers 0xFE20..0xFE29 & Prescaler Mode 0xFE2A..0xFE2B
                        10'h220, 10'h222, 10'h224, 10'h226, 10'h228: begin
                            if (sfr_be[0]) begin
                                t_mode[{waddr[3:1], 1'b0}] <= sfr_wdata[7:0] & 8'hC3;
                                if (sfr_wdata[6])
                                    t_cnt[{waddr[3:1], 1'b0}] <= t_base[{waddr[3:1], 1'b0}];
                            end
                            if (sfr_be[1]) begin
                                t_mode[{waddr[3:1], 1'b1}] <= sfr_wdata[15:8] & 8'hC3;
                                if (sfr_wdata[14])
                                    t_cnt[{waddr[3:1], 1'b1}] <= t_base[{waddr[3:1], 1'b1}];
                            end
                        end
                        10'h22A: begin
                            if (sfr_be[0]) begin
                                ps_mode[0] <= sfr_wdata[7:0] & 8'hC0;
                                if (sfr_wdata[6])
                                    ps_cnt[0] <= ps_base[0];
                            end
                            if (sfr_be[1]) begin
                                ps_mode[1] <= sfr_wdata[15:8] & 8'hC0;
                                if (sfr_wdata[14])
                                    ps_cnt[1] <= ps_base[1];
                            end
                        end

                        // 16-bit Timers 10..12 (0xFE30..0xFE5F)
                        10'h230, 10'h240, 10'h250: begin
                            if (sfr_be[0]) t16_md[t16_widx][7:0]  <= sfr_wdata[7:0];
                            if (sfr_be[1]) begin
                                t16_md[t16_widx][15:8] <= sfr_wdata[15:8];
                                if (!sfr_wdata[14])
                                    t16_cnt[t16_widx] <= 16'h0000;
                            end
                        end
                        10'h234, 10'h244, 10'h254: begin
                            if (sfr_be[0]) t16_ca[t16_widx][7:0]  <= sfr_wdata[7:0];
                            if (sfr_be[1]) t16_ca[t16_widx][15:8] <= sfr_wdata[15:8];
                        end
                        10'h236, 10'h246, 10'h256: begin
                            if (sfr_be[0]) t16_cb[t16_widx][7:0]  <= sfr_wdata[7:0];
                            if (sfr_be[1]) t16_cb[t16_widx][15:8] <= sfr_wdata[15:8];
                        end
                        10'h238, 10'h248, 10'h258: begin
                            if (sfr_be[0]) t16_b0[t16_widx][7:0]  <= sfr_wdata[7:0];
                            if (sfr_be[1]) t16_b0[t16_widx][15:8] <= sfr_wdata[15:8];
                        end
                        10'h23A, 10'h24A, 10'h25A: begin
                            if (sfr_be[0]) t16_b1[t16_widx][7:0]  <= sfr_wdata[7:0];
                            if (sfr_be[1]) t16_b1[t16_widx][15:8] <= sfr_wdata[15:8];
                        end

                        // GPIO Port Output Latches (0xFE60..0xFE64)
                        10'h260: begin
                            if (sfr_be[0]) p_out[0] <= sfr_wdata[7:0];
                            if (sfr_be[1]) p_out[2] <= sfr_wdata[15:8];
                        end
                        10'h262: begin
                            if (sfr_be[0]) p_out[3] <= sfr_wdata[7:0];
                        end
                        10'h264: begin
                            if (sfr_be[0]) p_out[1] <= sfr_wdata[7:0];
                        end

                        10'h3C0: begin
                            if (sfr_be[0]) p_alt[0] <= sfr_wdata[7:0];
                            if (sfr_be[1]) p_alt[1] <= sfr_wdata[15:8];
                        end
                        10'h3C2: begin
                            if (sfr_be[0]) p_alt[2] <= sfr_wdata[7:0];
                            if (sfr_be[1]) p_alt[3] <= sfr_wdata[15:8];
                        end

                        // GPIO Port Directions (0xFFE0..0xFFE3)
                        10'h3E0: begin
                            if (sfr_be[0]) p_dir[0] <= sfr_wdata[7:0];
                            if (sfr_be[1]) p_dir[1] <= sfr_wdata[15:8];
                        end
                        10'h3E2: begin
                            if (sfr_be[0]) p_dir[2] <= sfr_wdata[7:0];
                            if (sfr_be[1]) p_dir[3] <= sfr_wdata[15:8];
                        end

                        // GPIO Port Modes (0xFFF0..0xFFF3)
                        10'h3F0: begin
                            if (sfr_be[0]) p_md[0] <= sfr_wdata[7:0];
                            if (sfr_be[1]) p_md[1] <= sfr_wdata[15:8];
                        end
                        10'h3F2: begin
                            if (sfr_be[0]) p_md[2] <= sfr_wdata[7:0];
                            if (sfr_be[1]) p_md[3] <= sfr_wdata[15:8];
                        end

                        default: ;
                    endcase
                end
            end
        end
    end

endmodule
