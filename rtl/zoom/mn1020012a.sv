// SPDX-License-Identifier: GPL-2.0-or-later
// Cycle-accurate Panasonic MN1020012A MCU + 32 KB LH52B256N Work SRAM
// Reference: Panasonic MN10200 Series User's Manual

module mn1020012a (
    input  logic        clk,
    input  logic        ce_6m25,
    input  logic        rst,

    input  logic        irq0_pulse,
    input  logic        tms_empty,
    output logic [7:0]  port1_out,
    output logic [7:0]  port1_dir,

    output logic        ext_req,
    output logic        ext_we,
    output logic [23:0] ext_addr,
    output logic [1:0]  ext_be,
    output logic [15:0] ext_wdata,
    input  logic [15:0] ext_rdata,
    input  logic        ext_wait
);

    // Internal 32 KB LH52B256N Work SRAM (16,384 x 16-bit, 0x400000..0x41FFFF)
    // Split into two 16,384 x 8-bit reset-free M10Ks (32 M10Ks total).
    // Intermediate 100 MHz clk edges complete synchronous reads in 0 wait states
    // before the next 6.25 MHz ce_6m25 edge.
    (* ramstyle = "M10K" *) logic [7:0] sram_lo [0:16383];
    (* ramstyle = "M10K" *) logic [7:0] sram_hi [0:16383];
    logic [15:0] sram_rdata;

    (* preserve *) logic        bus_req;
    (* preserve *) logic        bus_we;
    (* preserve *) logic [23:0] bus_addr;
    (* preserve *) logic [1:0]  bus_be;
    (* preserve *) logic [15:0] bus_wdata;

    wire bus_is_sfr  = (bus_addr[23:10] == 14'h003F);
    wire bus_is_sram = (bus_addr[23:17] == 7'b0100_000);
    wire bus_is_ext  = !bus_is_sfr && !bus_is_sram;

    wire sram_we_lo = !rst && ce_6m25 && bus_req && bus_is_sram && bus_we && bus_be[0];
    wire sram_we_hi = !rst && ce_6m25 && bus_req && bus_is_sram && bus_we && bus_be[1];

    always_ff @(posedge clk) begin
        sram_rdata <= {sram_hi[bus_addr[14:1]], sram_lo[bus_addr[14:1]]};
        if (sram_we_lo) sram_lo[bus_addr[14:1]] <= bus_wdata[7:0];
        if (sram_we_hi) sram_hi[bus_addr[14:1]] <= bus_wdata[15:8];
    end

    assign ext_req   = bus_req && bus_is_ext;
    assign ext_we    = bus_we;
    assign ext_addr  = bus_addr;
    assign ext_be    = bus_be;
    assign ext_wdata = bus_wdata;

    // Internal SFRs, Interrupt Controller, Timers, and GPIO Ports
    (* preserve *) logic        undef_inst_set;
    (* preserve *) logic        nmi_ack;
    (* preserve *) logic        irq_ack;
    logic [15:0] sfr_rdata;
    logic        nmi_pending;
    logic        best_valid;
    logic [2:0]  best_level;

    mn10200_sfr u_sfr (
        .clk            (clk),
        .ce_6m25        (ce_6m25),
        .rst            (rst),
        .irq0_pulse     (irq0_pulse),
        .tms_empty      (tms_empty),
        .undef_inst_set (undef_inst_set),
        .nmi_ack        (nmi_ack),
        .irq_ack        (irq_ack),
        .sfr_waddr      (bus_addr[9:1]),
        .sfr_we         (bus_req && bus_is_sfr && bus_we),
        .sfr_be         (bus_be),
        .sfr_wdata      (bus_wdata),
        .sfr_rdata      (sfr_rdata),
        .nmi_pending    (nmi_pending),
        .best_valid     (best_valid),
        .best_level     (best_level),
        .port1_out      (port1_out),
        .port1_dir      (port1_dir)
    );

    logic [3:0]                 sub_cyc;
    (* preserve *) logic [15:0] sram_sfr_reg;
    always_ff @(posedge clk) begin
        if (rst || ce_6m25)
            sub_cyc <= 4'd0;
        else if (sub_cyc != 4'd15)
            sub_cyc <= sub_cyc + 4'd1;

        if (!ce_6m25 && (sub_cyc == 4'd2))
            sram_sfr_reg <= bus_is_sfr ? sfr_rdata : sram_rdata;
    end

    wire        bus_ready     = !bus_is_ext || !ext_wait;
    wire [15:0] bus_rdata_mux = bus_is_ext ? ext_rdata : sram_sfr_reg;

    // Architectural Registers & Prefetch Queue
    (* preserve *) logic [23:0] d_reg [0:3];
    (* preserve *) logic [23:0] a_reg [0:3];
    (* preserve *) logic [23:0] pc;
    (* preserve *) logic [15:0] mdr;
    (* preserve *) logic [15:0] psw;

    // 6-byte instruction prefetch queue
    (* preserve *) logic [7:0]  ibuf [0:5];
    (* preserve *) logic [2:0]  ibuf_len;
    (* preserve *) logic [23:0] fetch_pc;
    (* preserve *) logic        fetch_inflight;
    (* preserve *) logic        fetch_odd;

    // Combinational instruction length from first byte b0 (1..5 bytes)
    function automatic logic [2:0] get_inst_len(input logic [7:0] b0);
        begin
            case (b0[7:4])
                4'h0, 4'h1, 4'h2, 4'h3: get_inst_len = 3'd1;
                4'h4, 4'h5, 4'h6, 4'h7: get_inst_len = 3'd2;
                4'h8: get_inst_len = (b0[3:2] == b0[1:0]) ? 3'd2 : 3'd1;
                4'h9, 4'hA, 4'hB: get_inst_len = 3'd1;
                4'hC: get_inst_len = 3'd3;
                4'hD: get_inst_len = (b0[3:2] == 2'b11) ? 3'd3 : 3'd2;
                4'hE: begin
                    if (b0[3:0] == 4'hB)
                        get_inst_len = 3'd1; // RTI
                    else if (b0[3:2] == 2'b11)
                        get_inst_len = 3'd3; // CMP imm16, An
                    else
                        get_inst_len = 3'd2; // Bcc / BRA
                end
                4'hF: begin
                    case (b0[3:0])
                        4'h0, 4'h1, 4'h2, 4'h3: get_inst_len = 3'd2;
                        4'h4:                   get_inst_len = 3'd5;
                        4'h5:                   get_inst_len = 3'd3;
                        4'h6:                   get_inst_len = 3'd1; // NOP
                        4'h7:                   get_inst_len = 3'd4;
                        4'h8, 4'h9, 4'hA, 4'hB,
                        4'hC, 4'hD:             get_inst_len = 3'd3;
                        default:                get_inst_len = 3'd1; // RTS / FF
                    endcase
                end
            endcase
        end
    endfunction

    // Safe code-region check so BIU never speculatively prefetches MMIO/SFRs
    function automatic logic is_code_space(input logic [23:0] addr);
        begin
            is_code_space = (addr < 24'h800000) && (addr[23:10] != 14'h003F);
        end
    endfunction

    // ALU Helper Functions (16-bit PSW[3:0] & 24-bit PSW[7:4] flags)
    function automatic logic [31:0] alu_add24(
        input logic [23:0] dst,
        input logic [23:0] src,
        input logic        cin
    );
        logic [16:0] sum_lo;
        logic [8:0]  sum_hi;
        logic [23:0] res24;
        logic        zf, nf, cf, vf, zx, nx, cx, vx;
        begin
            sum_lo = {1'b0, dst[15:0]} + {1'b0, src[15:0]} + {16'd0, cin};
            sum_hi = {1'b0, dst[23:16]} + {1'b0, src[23:16]} + {8'd0, sum_lo[16]};
            res24  = {sum_hi[7:0], sum_lo[15:0]};
            zf     = (res24[15:0] == 16'd0);
            nf     = res24[15];
            cf     = sum_lo[16];
            vf     = ~(dst[15] ^ src[15]) & (dst[15] ^ res24[15]);
            zx     = (res24 == 24'd0);
            nx     = res24[23];
            cx     = sum_hi[8];
            vx     = ~(dst[23] ^ src[23]) & (dst[23] ^ res24[23]);
            alu_add24 = {vx, cx, nx, zx, vf, cf, nf, zf, res24};
        end
    endfunction

    function automatic logic [31:0] alu_sub24(
        input logic [23:0] dst,
        input logic [23:0] src,
        input logic        cin
    );
        logic [16:0] dif_lo;
        logic [8:0]  dif_hi;
        logic [23:0] res24;
        logic        zf, nf, cf, vf, zx, nx, cx, vx;
        begin
            dif_lo = {1'b0, dst[15:0]} - {1'b0, src[15:0]} - {16'd0, cin};
            dif_hi = {1'b0, dst[23:16]} - {1'b0, src[23:16]} - {8'd0, dif_lo[16]};
            res24  = {dif_hi[7:0], dif_lo[15:0]};
            zf     = (res24[15:0] == 16'd0);
            nf     = res24[15];
            cf     = dif_lo[16];
            vf     = (dst[15] ^ src[15]) & (dst[15] ^ res24[15]);
            zx     = (res24 == 24'd0);
            nx     = res24[23];
            cx     = dif_hi[8];
            vx     = (dst[23] ^ src[23]) & (dst[23] ^ res24[23]);
            alu_sub24 = {vx, cx, nx, zx, vf, cf, nf, zf, res24};
        end
    endfunction

    function automatic logic eval_cc16(input logic [3:0] cond, input logic [3:0] f16);
        logic zf, nf, cf, vf;
        begin
            zf = f16[0];
            nf = f16[1];
            cf = f16[2];
            vf = f16[3];
            case (cond)
                4'h0: eval_cc16 = (vf ^ nf);          // BLT
                4'h1: eval_cc16 = ~((vf ^ nf) | zf);  // BGT
                4'h2: eval_cc16 = ~(vf ^ nf);         // BGE
                4'h3: eval_cc16 = (vf ^ nf) | zf;     // BLE
                4'h4: eval_cc16 = cf;                 // BCS
                4'h5: eval_cc16 = ~(cf | zf);         // BHI
                4'h6: eval_cc16 = ~cf;                // BCC
                4'h7: eval_cc16 = cf | zf;            // BLS
                4'h8: eval_cc16 = zf;                 // BEQ
                4'h9: eval_cc16 = ~zf;                // BNE
                4'hA: eval_cc16 = 1'b1;               // BRA
                4'hC: eval_cc16 = ~vf;                // BVC
                4'hD: eval_cc16 = vf;                 // BVS
                4'hE: eval_cc16 = ~nf;                // BNC
                4'hF: eval_cc16 = nf;                 // BNS
                default: eval_cc16 = 1'b0;
            endcase
        end
    endfunction

    function automatic logic eval_cc24(input logic [3:0] cond, input logic [3:0] f24);
        logic zx, nx, cx, vx;
        begin
            zx = f24[0];
            nx = f24[1];
            cx = f24[2];
            vx = f24[3];
            case (cond)
                4'h0: eval_cc24 = (vx ^ nx);          // BLTX
                4'h1: eval_cc24 = ~((vx ^ nx) | zx);  // BGTX
                4'h2: eval_cc24 = ~(vx ^ nx);         // BGEX
                4'h3: eval_cc24 = (vx ^ nx) | zx;     // BLEX
                4'h4: eval_cc24 = cx;                 // BCSX
                4'h5: eval_cc24 = ~(cx | zx);         // BHIX
                4'h6: eval_cc24 = ~cx;                // BCCX
                4'h7: eval_cc24 = cx | zx;            // BLSX
                4'h8: eval_cc24 = zx;                 // BEQX
                4'h9: eval_cc24 = ~zx;                // BNEX
                4'hC: eval_cc24 = ~vx;                // BVCX
                4'hD: eval_cc24 = vx;                 // BVSX
                4'hE: eval_cc24 = ~nx;                // BNCX
                4'hF: eval_cc24 = nx;                 // BNSX
                default: eval_cc24 = 1'b0;
            endcase
        end
    endfunction

    // Cycle-Accurate Machine-Cycle Execution FSM (>16 states -> user encoding)
    (* syn_encoding = "user" *) typedef enum logic [4:0] {
        ST_RUN        = 5'd0,
        ST_BRANCH_PEN = 5'd1,
        ST_WAIT_1     = 5'd2,
        ST_MEM_0      = 5'd3,
        ST_MEM_1      = 5'd4,
        ST_MEM_2      = 5'd5,
        ST_BMOD_CALC  = 5'd6,
        ST_BMOD_WR    = 5'd7,
        ST_MUL_EXEC   = 5'd8,
        ST_MUL_FIN    = 5'd9,
        ST_DIV_EXEC   = 5'd10,
        ST_DIV_FIN    = 5'd11,
        ST_JSR_0      = 5'd12,
        ST_JSR_1      = 5'd13,
        ST_JSR_2      = 5'd14,
        ST_JSR_DONE   = 5'd15,
        ST_RTS_0      = 5'd16,
        ST_RTS_1      = 5'd17,
        ST_RTS_2      = 5'd18,
        ST_RTS_3      = 5'd19,
        ST_RTI_PSW_0  = 5'd20,
        ST_RTI_PSW_1  = 5'd21,
        ST_RTI_PC_0   = 5'd22,
        ST_RTI_PC_1   = 5'd23,
        ST_RTI_PC_2   = 5'd24,
        ST_RTI_DONE   = 5'd25,
        ST_IRQ_START  = 5'd26,
        ST_IRQ_PC_0   = 5'd27,
        ST_IRQ_PC_1   = 5'd28,
        ST_IRQ_PC_2   = 5'd29,
        ST_IRQ_PSW_0  = 5'd30,
        ST_IRQ_PSW_1  = 5'd31
    } cpu_state_t;

    (* preserve *) cpu_state_t state;

    // Operand / Multi-cycle working registers
    typedef enum logic [1:0] {
        MSZ_8  = 2'd0,
        MSZ_16 = 2'd1,
        MSZ_24 = 2'd2
    } mem_sz_t;

    (* preserve *) mem_sz_t     op_msz;
    (* preserve *) logic        op_is_store;
    (* preserve *) logic        op_is_areg;
    (* preserve *) logic        op_sext;
    (* preserve *) logic        op_is_bmod;
    (* preserve *) logic        op_is_bset;
    (* preserve *) logic [1:0]  op_dst;
    (* preserve *) logic [23:0] op_ea;
    (* preserve *) logic [23:0] op_wval;
    (* preserve *) logic [15:0] mem_tmp;
    (* preserve *) logic [3:0]  step_cnt;

    // Sequential 0-DSP-block Multiplier & Restoring Divider working registers
    (* preserve *) logic        mul_signed;
    (* preserve *) logic [31:0] mul_mcand;
    (* preserve *) logic [15:0] mul_mplier;
    (* preserve *) logic [31:0] mul_acc;

    (* preserve *) logic        div_ovf;
    (* preserve *) logic [15:0] div_rem;
    (* preserve *) logic [15:0] div_quot;
    (* preserve *) logic [16:0] div_d;

    (* preserve *) logic [15:0] irq_saved_psw;

    // Combinational IRQ decision evaluated directly at every instruction boundary
    wire irq_take_now = nmi_pending || (psw[11] && best_valid && (best_level < psw[10:8]));

    // Prefetch queue current view after incorporating an arriving fetch word
    logic [7:0] q_byte [0:5];
    logic [2:0] q_len;

    always_comb begin
        for (int i = 0; i < 6; i++) q_byte[i] = ibuf[i];
        q_len = ibuf_len;

        if (fetch_inflight && bus_ready) begin
            if (fetch_odd) begin
                if (ibuf_len < 3'd6)
                    q_byte[ibuf_len] = bus_rdata_mux[15:8];
                q_len = (ibuf_len < 3'd6) ? (ibuf_len + 3'd1) : 3'd6;
            end else begin
                if (ibuf_len < 3'd6)
                    q_byte[ibuf_len] = bus_rdata_mux[7:0];
                if (ibuf_len < 3'd5)
                    q_byte[ibuf_len + 3'd1] = bus_rdata_mux[15:8];
                q_len = (ibuf_len <= 3'd4) ? (ibuf_len + 3'd2) : 3'd6;
            end
        end
    end

    wire [2:0]  cur_need  = get_inst_len(q_byte[0]);
    wire [7:0]  b0        = q_byte[0];
    wire [7:0]  b1        = q_byte[1];
    wire [7:0]  b2        = q_byte[2];
    wire [7:0]  b3        = q_byte[3];
    wire [7:0]  b4        = q_byte[4];
    wire [2:0]  ilen      = cur_need;
    wire [23:0] npc       = pc + {21'd0, ilen};
    wire [2:0]  rem_l     = q_len - ilen;

    wire [1:0]  r_hi      = b0[3:2];
    wire [1:0]  r_lo      = b0[1:0];
    wire [1:0]  r1_di     = b1[5:4];
    wire [1:0]  r1_hi     = b1[3:2];
    wire [1:0]  r1_lo     = b1[1:0];

    wire [23:0] sext8_b1  = {{16{b1[7]}}, b1};
    wire [23:0] sext8_b2  = {{16{b2[7]}}, b2};
    wire [15:0] u16_b12   = {b2, b1};
    wire [15:0] u16_b23   = {b3, b2};
    wire [23:0] sext16_12 = {{8{b2[7]}}, b2, b1};
    wire [23:0] sext16_23 = {{8{b3[7]}}, b3, b2};
    wire [23:0] u24_b234  = {b4, b3, b2};

    wire [23:0] jsr_nsp      = a_reg[3] - 24'd4;
    wire [7:0]  mem0_rb      = op_ea[0] ? bus_rdata_mux[15:8] : bus_rdata_mux[7:0];
    wire [7:0]  bmod_mask    = d_reg[op_dst][7:0];
    wire [7:0]  bmod_wb      = op_is_bset ? (mem_tmp[7:0] | bmod_mask) : (mem_tmp[7:0] & ~bmod_mask);
    wire [31:0] mul_add0     = mul_mplier[0] ? mul_mcand : 32'd0;
    wire [31:0] mul_acc1     = mul_acc + mul_add0;
    wire [31:0] mul_sh1      = {mul_mcand[30:0], 1'b0};

    wire [16:0] div_r1       = {div_rem, div_quot[15]};
    wire        div_q1       = (div_r1 >= div_d);
    wire [15:0] div_sub1     = div_r1[15:0] - div_d[15:0];
    wire [15:0] div_a1       = div_q1 ? div_sub1 : div_r1[15:0];
    wire [16:0] div_r2       = {div_a1, div_quot[14]};
    wire        div_q2       = (div_r2 >= div_d);
    wire [15:0] div_sub2     = div_r2[15:0] - div_d[15:0];
    wire [15:0] div_a2       = div_q2 ? div_sub2 : div_r2[15:0];

    wire [23:0] rts_ret_a    = op_ea[0] ? {bus_rdata_mux[15:8], mem_tmp}
                                        : {bus_rdata_mux[7:0],  mem_tmp};
    wire [23:0] op_ea_plus2  = op_ea + 24'd2;
    wire [23:1] irq_pc_sp_w  = op_ea[23:1] + 23'd1;

    always_ff @(posedge clk) begin : proc_main
        logic        do_mem;
        logic        do_jump;
        logic        do_jsr;
        logic        do_wait1;
        logic        keep_pipe;
        logic [31:0] alu_r;
        logic [15:0] r16;
        mem_sz_t     n_msz;
        logic        n_store;
        logic        n_areg;
        logic        n_sext;
        logic        n_bmod;
        logic        n_bset;
        logic [1:0]  n_dst;
        logic [23:0] n_ea;
        logic [23:0] n_wval;
        logic [23:0] n_tpc;
        if (rst) begin
            for (int r = 0; r < 4; r++) begin
                d_reg[r] <= 24'd0;
                a_reg[r] <= 24'd0;
            end
            pc             <= 24'h080000;
            mdr            <= 16'h0000;
            psw            <= 16'h0000;

            for (int i = 0; i < 6; i++) ibuf[i] <= 8'h00;
            ibuf_len       <= 3'd0;
            fetch_pc       <= 24'h080000;
            fetch_inflight <= 1'b0;
            fetch_odd      <= 1'b0;

            bus_req        <= 1'b0;
            bus_we         <= 1'b0;
            bus_addr       <= 24'd0;
            bus_be         <= 2'b00;
            bus_wdata      <= 16'd0;

            undef_inst_set <= 1'b0;
            nmi_ack        <= 1'b0;
            irq_ack        <= 1'b0;

            state          <= ST_RUN;
            op_msz         <= MSZ_8;
            op_is_store    <= 1'b0;
            op_is_areg     <= 1'b0;
            op_sext        <= 1'b0;
            op_is_bmod     <= 1'b0;
            op_is_bset     <= 1'b0;
            op_dst         <= 2'd0;
            op_ea          <= 24'd0;
            op_wval        <= 24'd0;
            mem_tmp        <= 16'd0;
            step_cnt       <= 4'd0;

            mul_signed     <= 1'b0;
            mul_mcand      <= 32'd0;
            mul_mplier     <= 16'd0;
            mul_acc        <= 32'd0;

            div_ovf        <= 1'b0;
            div_rem        <= 16'd0;
            div_quot       <= 16'd0;
            div_d          <= 17'd0;

            irq_saved_psw  <= 16'd0;
        end else if (ce_6m25) begin
            undef_inst_set <= 1'b0;
            nmi_ack        <= 1'b0;
            irq_ack        <= 1'b0;

            // Stall current machine cycle if an active external bus transfer has ext_wait=1
            if (bus_req && !bus_ready) begin
                // Hold state and bus outputs until slave deasserts ext_wait
            end else begin
                // Default: complete any in-flight bus request
                bus_req        <= 1'b0;
                bus_we         <= 1'b0;
                fetch_inflight <= 1'b0;

                // Commit any completed prefetch into ibuf before state action
                for (int i = 0; i < 6; i++) ibuf[i] <= q_byte[i];
                ibuf_len <= q_len;

                case (state)
                    // Instruction Boundary / Fetch & Single-Cycle Decode/Exec
                    ST_RUN: begin
                        // Direct combinational IRQ check at every instruction boundary
                        if (irq_take_now) begin
                            // Flush prefetch buffer and start 7-cycle IRQ dispatch
                            ibuf_len      <= 3'd0;
                            irq_saved_psw <= psw;
                            a_reg[3]      <= a_reg[3] - 24'd6;
                            op_ea         <= a_reg[3] - 24'd6;
                            op_wval       <= pc;
                            if (nmi_pending) begin
                                nmi_ack   <= 1'b1;
                                psw[11]   <= 1'b0;
                                psw[10:8] <= 3'd0;
                            end else begin
                                irq_ack   <= 1'b1;
                                psw[11]   <= 1'b0;
                                psw[10:8] <= best_level;
                            end
                            state <= ST_IRQ_START;
                        end else if ((q_len == 3'd0) || (q_len < cur_need)) begin
                            // Need more instruction bytes: issue 16-bit instruction word fetch
                            bus_req        <= 1'b1;
                            bus_we         <= 1'b0;
                            bus_addr       <= {fetch_pc[23:1], 1'b0};
                            bus_be         <= 2'b11;
                            fetch_inflight <= 1'b1;
                            fetch_odd      <= fetch_pc[0];
                            fetch_pc       <= fetch_pc + (fetch_pc[0] ? 24'd1 : 24'd2);
                        end else begin
                            // Full instruction (1..5 bytes) is in q_byte[0..4]
                            do_mem    = 1'b0;
                            do_jump   = 1'b0;
                            do_jsr    = 1'b0;
                            do_wait1  = 1'b0;
                            keep_pipe = 1'b1;
                            alu_r     = 32'd0;
                            r16       = 16'd0;

                            n_msz     = op_msz;
                            n_store   = op_is_store;
                            n_areg    = op_is_areg;
                            n_sext    = op_sext;
                            n_bmod    = 1'b0;
                            n_bset    = op_is_bset;
                            n_dst     = op_dst;
                            n_ea      = op_ea;
                            n_wval    = op_wval;
                            n_tpc     = 24'd0;

                            // Shift consumed bytes out of ibuf by default
                            pc <= npc;
                            case (ilen)
                                3'd1: begin
                                    ibuf[0] <= q_byte[1]; ibuf[1] <= q_byte[2]; ibuf[2] <= q_byte[3];
                                    ibuf[3] <= q_byte[4]; ibuf[4] <= q_byte[5]; ibuf[5] <= 8'h00;
                                end
                                3'd2: begin
                                    ibuf[0] <= q_byte[2]; ibuf[1] <= q_byte[3]; ibuf[2] <= q_byte[4];
                                    ibuf[3] <= q_byte[5]; ibuf[4] <= 8'h00;     ibuf[5] <= 8'h00;
                                end
                                3'd3: begin
                                    ibuf[0] <= q_byte[3]; ibuf[1] <= q_byte[4]; ibuf[2] <= q_byte[5];
                                    ibuf[3] <= 8'h00;     ibuf[4] <= 8'h00;     ibuf[5] <= 8'h00;
                                end
                                3'd4: begin
                                    ibuf[0] <= q_byte[4]; ibuf[1] <= q_byte[5]; ibuf[2] <= 8'h00;
                                    ibuf[3] <= 8'h00;     ibuf[4] <= 8'h00;     ibuf[5] <= 8'h00;
                                end
                                default: begin
                                    ibuf[0] <= q_byte[5]; ibuf[1] <= 8'h00;     ibuf[2] <= 8'h00;
                                    ibuf[3] <= 8'h00;     ibuf[4] <= 8'h00;     ibuf[5] <= 8'h00;
                                end
                            endcase
                            ibuf_len <= rem_l;

                            case (b0[7:4])
                                // 0x00..0x0F: MOV Dm, (An)
                                4'h0: begin
                                    do_mem  = 1'b1;
                                    n_msz   = MSZ_16;
                                    n_store = 1'b1;
                                    n_ea    = a_reg[r_hi];
                                    n_wval  = d_reg[r_lo];
                                end
                                // 0x10..0x1F: MOVB Dm, (An)
                                4'h1: begin
                                    do_mem  = 1'b1;
                                    n_msz   = MSZ_8;
                                    n_store = 1'b1;
                                    n_ea    = a_reg[r_hi];
                                    n_wval  = d_reg[r_lo];
                                end
                                // 0x20..0x2F: MOV (An), Dm
                                4'h2: begin
                                    do_mem  = 1'b1;
                                    n_msz   = MSZ_16;
                                    n_store = 1'b0;
                                    n_areg  = 1'b0;
                                    n_sext  = 1'b1;
                                    n_dst   = r_lo;
                                    n_ea    = a_reg[r_hi];
                                end
                                // 0x30..0x3F: MOVBU (An), Dm
                                4'h3: begin
                                    do_mem  = 1'b1;
                                    n_msz   = MSZ_8;
                                    n_store = 1'b0;
                                    n_areg  = 1'b0;
                                    n_sext  = 1'b0;
                                    n_dst   = r_lo;
                                    n_ea    = a_reg[r_hi];
                                end
                                // 0x40..0x4F: MOV Dm, (d8, An)
                                4'h4: begin
                                    do_mem  = 1'b1;
                                    n_msz   = MSZ_16;
                                    n_store = 1'b1;
                                    n_ea    = a_reg[r_hi] + sext8_b1;
                                    n_wval  = d_reg[r_lo];
                                end
                                // 0x50..0x5F: MOV Am, (d8, An) [24-bit]
                                4'h5: begin
                                    do_mem  = 1'b1;
                                    n_msz   = MSZ_24;
                                    n_store = 1'b1;
                                    n_ea    = a_reg[r_hi] + sext8_b1;
                                    n_wval  = a_reg[r_lo];
                                end
                                // 0x60..0x6F: MOV (d8, An), Dm
                                4'h6: begin
                                    do_mem  = 1'b1;
                                    n_msz   = MSZ_16;
                                    n_store = 1'b0;
                                    n_areg  = 1'b0;
                                    n_sext  = 1'b1;
                                    n_dst   = r_lo;
                                    n_ea    = a_reg[r_hi] + sext8_b1;
                                end
                                // 0x70..0x7F: MOV (d8, An), Am [24-bit]
                                4'h7: begin
                                    do_mem  = 1'b1;
                                    n_msz   = MSZ_24;
                                    n_store = 1'b0;
                                    n_areg  = 1'b1;
                                    n_dst   = r_lo;
                                    n_ea    = a_reg[r_hi] + sext8_b1;
                                end
                                // 0x80..0x8F: MOV imm8, Dn (r_hi == r_lo) or MOV Dn, Dm
                                4'h8: begin
                                    if (r_hi == r_lo)
                                        d_reg[r_lo] <= sext8_b1;
                                    else
                                        d_reg[r_lo] <= d_reg[r_hi];
                                end
                                // 0x90..0x9F: ADD Dn, Dm
                                4'h9: begin
                                    alu_r       = alu_add24(d_reg[r_lo], d_reg[r_hi], 1'b0);
                                    d_reg[r_lo] <= alu_r[23:0];
                                    psw[7:0]    <= alu_r[31:24];
                                end
                                // 0xA0..0xAF: SUB Dn, Dm
                                4'hA: begin
                                    alu_r       = alu_sub24(d_reg[r_lo], d_reg[r_hi], 1'b0);
                                    d_reg[r_lo] <= alu_r[23:0];
                                    psw[7:0]    <= alu_r[31:24];
                                end
                                // 0xB0..0xBF: EXTX, EXTXU, EXTXB, EXTXBU
                                4'hB: begin
                                    case (r_hi)
                                        2'd0: d_reg[r_lo] <= {{8{d_reg[r_lo][15]}}, d_reg[r_lo][15:0]};
                                        2'd1: d_reg[r_lo] <= {8'h00, d_reg[r_lo][15:0]};
                                        2'd2: d_reg[r_lo] <= {{16{d_reg[r_lo][7]}}, d_reg[r_lo][7:0]};
                                        2'd3: d_reg[r_lo] <= {16'h0000, d_reg[r_lo][7:0]};
                                    endcase
                                end
                                // 0xC0..0xCF: MOV/MOVB/MOVBU (abs16)
                                4'hC: begin
                                    do_mem = 1'b1;
                                    n_ea   = {8'h00, u16_b12};
                                    case (r_hi)
                                        2'd0: begin n_msz = MSZ_16; n_store = 1'b1; n_wval = d_reg[r_lo]; end
                                        2'd1: begin n_msz = MSZ_8;  n_store = 1'b1; n_wval = d_reg[r_lo]; end
                                        2'd2: begin n_msz = MSZ_16; n_store = 1'b0; n_areg = 1'b0; n_sext = 1'b1; n_dst = r_lo; end
                                        2'd3: begin n_msz = MSZ_8;  n_store = 1'b0; n_areg = 1'b0; n_sext = 1'b0; n_dst = r_lo; end
                                    endcase
                                end
                                // 0xD0..0xDF: ADD imm8,An / ADD imm8,Dn / CMP imm8,Dn / MOV imm16,An
                                4'hD: begin
                                    case (r_hi)
                                        2'd0: begin
                                            alu_r       = alu_add24(a_reg[r_lo], sext8_b1, 1'b0);
                                            a_reg[r_lo] <= alu_r[23:0];
                                            psw[7:0]    <= alu_r[31:24];
                                        end
                                        2'd1: begin
                                            alu_r       = alu_add24(d_reg[r_lo], sext8_b1, 1'b0);
                                            d_reg[r_lo] <= alu_r[23:0];
                                            psw[7:0]    <= alu_r[31:24];
                                        end
                                        2'd2: begin
                                            alu_r    = alu_sub24(d_reg[r_lo], sext8_b1, 1'b0);
                                            psw[7:0] <= alu_r[31:24];
                                        end
                                        2'd3: begin
                                            a_reg[r_lo] <= {8'h00, u16_b12};
                                        end
                                    endcase
                                end
                                // 0xE0..0xEF: Bcc d8, BRA d8, RTI, CMP imm16,An
                                4'hE: begin
                                    if (b0[3:0] <= 4'hA) begin
                                        if (eval_cc16(b0[3:0], psw[3:0])) begin
                                            do_jump = 1'b1;
                                            n_tpc   = npc + sext8_b1;
                                        end
                                    end else if (b0[3:0] == 4'hB) begin
                                        // RTI (6 cycles): pop PSW (16b at A3), pop PC (24b at A3+2), A3 += 6
                                        keep_pipe = 1'b0;
                                        ibuf_len  <= 3'd0;
                                        n_ea      = a_reg[3];
                                        a_reg[3]  <= a_reg[3] + 24'd6;
                                        bus_req   <= 1'b1;
                                        bus_we    <= 1'b0;
                                        bus_addr  <= {a_reg[3][23:1], 1'b0};
                                        bus_be    <= a_reg[3][0] ? 2'b10 : 2'b11;
                                        state     <= ST_RTI_PSW_0;
                                    end else begin
                                        alu_r    = alu_sub24(a_reg[r_lo], {8'h00, u16_b12}, 1'b0);
                                        psw[7:0] <= alu_r[31:24];
                                    end
                                end
                                // 0xF0..0xFF: Prefixes and Control
                                4'hF: begin
                                    case (b0[3:0])
                                        // Prefix 0xF0 (2 bytes)
                                        4'h0: begin
                                            casez (b1)
                                                8'b0000_??00: begin // JMP (An)
                                                    do_jump = 1'b1;
                                                    n_tpc   = a_reg[r1_hi];
                                                end
                                                8'b0000_??01: begin // JSR (An)
                                                    do_jsr = 1'b1;
                                                    n_tpc  = a_reg[r1_hi];
                                                end
                                                8'b0010_????: begin // BSET Dm, (An)
                                                    do_mem  = 1'b1;
                                                    n_msz   = MSZ_8;
                                                    n_store = 1'b0;
                                                    n_bmod  = 1'b1;
                                                    n_bset  = 1'b1;
                                                    n_dst   = r1_lo;
                                                    n_ea    = a_reg[r1_hi];
                                                end
                                                8'b0011_????: begin // BCLR Dm, (An)
                                                    do_mem  = 1'b1;
                                                    n_msz   = MSZ_8;
                                                    n_store = 1'b0;
                                                    n_bmod  = 1'b1;
                                                    n_bset  = 1'b0;
                                                    n_dst   = r1_lo;
                                                    n_ea    = a_reg[r1_hi];
                                                end
                                                8'b01??_????: begin // MOVB (Di, An), Dm
                                                    do_mem  = 1'b1;
                                                    n_msz   = MSZ_8;
                                                    n_store = 1'b0;
                                                    n_areg  = 1'b0;
                                                    n_sext  = 1'b1;
                                                    n_dst   = r1_lo;
                                                    n_ea    = a_reg[r1_hi] + d_reg[r1_di];
                                                end
                                                8'b10??_????: begin // MOVBU (Di, An), Dm
                                                    do_mem  = 1'b1;
                                                    n_msz   = MSZ_8;
                                                    n_store = 1'b0;
                                                    n_areg  = 1'b0;
                                                    n_sext  = 1'b0;
                                                    n_dst   = r1_lo;
                                                    n_ea    = a_reg[r1_hi] + d_reg[r1_di];
                                                end
                                                8'b11??_????: begin // MOVB Dm, (Di, An)
                                                    do_mem  = 1'b1;
                                                    n_msz   = MSZ_8;
                                                    n_store = 1'b1;
                                                    n_ea    = a_reg[r1_hi] + d_reg[r1_di];
                                                    n_wval  = d_reg[r1_lo];
                                                end
                                                default: undef_inst_set <= 1'b1;
                                            endcase
                                        end

                                        // Prefix 0xF1 (2 bytes): (Di, An) 16/24-bit
                                        4'h1: begin
                                            do_mem = 1'b1;
                                            n_ea   = a_reg[r1_hi] + d_reg[r1_di];
                                            case (b1[7:6])
                                                2'd0: begin n_msz = MSZ_24; n_store = 1'b0; n_areg = 1'b1; n_dst = r1_lo; end
                                                2'd1: begin n_msz = MSZ_16; n_store = 1'b0; n_areg = 1'b0; n_sext = 1'b1; n_dst = r1_lo; end
                                                2'd2: begin n_msz = MSZ_24; n_store = 1'b1; n_wval = a_reg[r1_lo]; end
                                                2'd3: begin n_msz = MSZ_16; n_store = 1'b1; n_wval = d_reg[r1_lo]; end
                                            endcase
                                        end

                                        // Prefix 0xF2 (2 bytes): Register-to-register 24-bit
                                        4'h2: begin
                                            do_wait1 = 1'b1;
                                            case (b1[7:4])
                                                4'h0: begin alu_r = alu_add24(a_reg[r1_lo], d_reg[r1_hi], 1'b0); a_reg[r1_lo] <= alu_r[23:0]; psw[7:0] <= alu_r[31:24]; end
                                                4'h1: begin alu_r = alu_sub24(a_reg[r1_lo], d_reg[r1_hi], 1'b0); a_reg[r1_lo] <= alu_r[23:0]; psw[7:0] <= alu_r[31:24]; end
                                                4'h2: begin alu_r = alu_sub24(a_reg[r1_lo], d_reg[r1_hi], 1'b0); psw[7:0] <= alu_r[31:24]; end
                                                4'h3: begin a_reg[r1_lo] <= d_reg[r1_hi]; end
                                                4'h4: begin alu_r = alu_add24(a_reg[r1_lo], a_reg[r1_hi], 1'b0); a_reg[r1_lo] <= alu_r[23:0]; psw[7:0] <= alu_r[31:24]; end
                                                4'h5: begin alu_r = alu_sub24(a_reg[r1_lo], a_reg[r1_hi], 1'b0); a_reg[r1_lo] <= alu_r[23:0]; psw[7:0] <= alu_r[31:24]; end
                                                4'h6: begin alu_r = alu_sub24(a_reg[r1_lo], a_reg[r1_hi], 1'b0); psw[7:0] <= alu_r[31:24]; end
                                                4'h7: begin a_reg[r1_lo] <= a_reg[r1_hi]; end
                                                4'h8: begin alu_r = alu_add24(d_reg[r1_lo], d_reg[r1_hi], psw[2]); d_reg[r1_lo] <= alu_r[23:0]; psw[7:0] <= alu_r[31:24]; end
                                                4'h9: begin alu_r = alu_sub24(d_reg[r1_lo], d_reg[r1_hi], psw[2]); d_reg[r1_lo] <= alu_r[23:0]; psw[7:0] <= alu_r[31:24]; end
                                                4'hC: begin alu_r = alu_add24(d_reg[r1_lo], a_reg[r1_hi], 1'b0); d_reg[r1_lo] <= alu_r[23:0]; psw[7:0] <= alu_r[31:24]; end
                                                4'hD: begin alu_r = alu_sub24(d_reg[r1_lo], a_reg[r1_hi], 1'b0); d_reg[r1_lo] <= alu_r[23:0]; psw[7:0] <= alu_r[31:24]; end
                                                4'hE: begin alu_r = alu_sub24(d_reg[r1_lo], a_reg[r1_hi], 1'b0); psw[7:0] <= alu_r[31:24]; end
                                                4'hF: begin d_reg[r1_lo] <= a_reg[r1_hi]; end
                                                default: begin do_wait1 = 1'b0; undef_inst_set <= 1'b1; end
                                            endcase
                                        end

                                        // Prefix 0xF3 (2 bytes): Logic, Shifts, MUL, MULU, DIVU, CMP, MDR, PSW
                                        4'h3: begin
                                            casez (b1)
                                                8'b0000_????: begin // AND Dn, Dm (16-bit, preserve [23:16] & PSW[7:4])
                                                    r16                = d_reg[r1_lo][15:0] & d_reg[r1_hi][15:0];
                                                    d_reg[r1_lo][15:0] <= r16;
                                                    psw[3:0]           <= {2'b00, r16[15], (r16 == 16'd0)};
                                                    do_wait1           = 1'b1;
                                                end
                                                8'b0001_????: begin // OR Dn, Dm
                                                    r16                = d_reg[r1_lo][15:0] | d_reg[r1_hi][15:0];
                                                    d_reg[r1_lo][15:0] <= r16;
                                                    psw[3:0]           <= {2'b00, r16[15], (r16 == 16'd0)};
                                                    do_wait1           = 1'b1;
                                                end
                                                8'b0010_????: begin // XOR Dn, Dm
                                                    r16                = d_reg[r1_lo][15:0] ^ d_reg[r1_hi][15:0];
                                                    d_reg[r1_lo][15:0] <= r16;
                                                    psw[3:0]           <= {2'b00, r16[15], (r16 == 16'd0)};
                                                    do_wait1           = 1'b1;
                                                end
                                                8'b0011_00??: begin // ROL Dn
                                                    r16                = {d_reg[r1_lo][14:0], psw[2]};
                                                    d_reg[r1_lo][15:0] <= r16;
                                                    psw[3:0]           <= {1'b0, d_reg[r1_lo][15], r16[15], (r16 == 16'd0)};
                                                    do_wait1           = 1'b1;
                                                end
                                                8'b0011_01??: begin // ROR Dn
                                                    r16                = {psw[2], d_reg[r1_lo][15:1]};
                                                    d_reg[r1_lo][15:0] <= r16;
                                                    psw[3:0]           <= {1'b0, d_reg[r1_lo][0], r16[15], (r16 == 16'd0)};
                                                    do_wait1           = 1'b1;
                                                end
                                                8'b0011_10??: begin // ASR Dn
                                                    r16                = {d_reg[r1_lo][15], d_reg[r1_lo][15:1]};
                                                    d_reg[r1_lo][15:0] <= r16;
                                                    psw[3:0]           <= {1'b0, d_reg[r1_lo][0], r16[15], (r16 == 16'd0)};
                                                    do_wait1           = 1'b1;
                                                end
                                                8'b0011_11??: begin // LSR Dn
                                                    r16                = {1'b0, d_reg[r1_lo][15:1]};
                                                    d_reg[r1_lo][15:0] <= r16;
                                                    psw[3:0]           <= {1'b0, d_reg[r1_lo][0], 1'b0, (r16 == 16'd0)};
                                                    do_wait1           = 1'b1;
                                                end
                                                8'b0100_????: begin // MUL Dn, Dm (12 cycles, 0 DSP blocks)
                                                    keep_pipe  = 1'b0;
                                                    mul_signed <= 1'b1;
                                                    mul_mcand  <= {{16{d_reg[r1_lo][15]}}, d_reg[r1_lo][15:0]};
                                                    mul_mplier <= d_reg[r1_hi][15:0];
                                                    mul_acc    <= 32'd0;
                                                    n_dst      = r1_lo;
                                                    step_cnt   <= 4'd0;
                                                    state      <= ST_MUL_EXEC;
                                                end
                                                8'b0101_????: begin // MULU Dn, Dm (12 cycles, 0 DSP blocks)
                                                    keep_pipe  = 1'b0;
                                                    mul_signed <= 1'b0;
                                                    mul_mcand  <= {16'd0, d_reg[r1_lo][15:0]};
                                                    mul_mplier <= d_reg[r1_hi][15:0];
                                                    mul_acc    <= 32'd0;
                                                    n_dst      = r1_lo;
                                                    step_cnt   <= 4'd0;
                                                    state      <= ST_MUL_EXEC;
                                                end
                                                8'b0110_????: begin // DIVU Dn, Dm (13 cycles or early overflow, 0 DSP blocks)
                                                    keep_pipe = 1'b0;
                                                    n_dst     = r1_lo;
                                                    if ((d_reg[r1_hi][15:0] == 16'd0) || (mdr >= d_reg[r1_hi][15:0])) begin
                                                        div_ovf  <= 1'b1;
                                                        step_cnt <= 4'd0;
                                                        state    <= ST_DIV_FIN;
                                                    end else begin
                                                        div_ovf  <= 1'b0;
                                                        div_rem  <= mdr;
                                                        div_quot <= d_reg[r1_lo][15:0];
                                                        div_d    <= {1'b0, d_reg[r1_hi][15:0]};
                                                        step_cnt <= 4'd0;
                                                        state    <= ST_DIV_EXEC;
                                                    end
                                                end
                                                8'b1001_????: begin // CMP Dn, Dm
                                                    alu_r    = alu_sub24(d_reg[r1_lo], d_reg[r1_hi], 1'b0);
                                                    psw[7:0] <= alu_r[31:24];
                                                    do_wait1 = 1'b1;
                                                end
                                                8'b1100_??00: begin // MOV Dn, MDR
                                                    mdr      <= d_reg[r1_hi][15:0];
                                                    do_wait1 = 1'b1;
                                                end
                                                8'b1100_??01: begin // EXT Dn
                                                    mdr      <= {16{d_reg[r1_hi][15]}};
                                                    do_wait1 = 1'b1;
                                                end
                                                8'b1101_??00: begin // MOV Dn, PSW
                                                    psw      <= d_reg[r1_hi][15:0];
                                                    do_wait1 = 1'b1;
                                                end
                                                8'b1110_00??: begin // MOV MDR, Dn
                                                    d_reg[r1_lo] <= {8'h00, mdr};
                                                    do_wait1     = 1'b1;
                                                end
                                                8'b1110_01??: begin // NOT Dn
                                                    r16                = ~d_reg[r1_lo][15:0];
                                                    d_reg[r1_lo][15:0] <= r16;
                                                    psw[3:0]           <= {2'b00, r16[15], (r16 == 16'd0)};
                                                    do_wait1           = 1'b1;
                                                end
                                                8'b1111_00??: begin // MOV PSW, Dn
                                                    d_reg[r1_lo] <= {8'h00, psw};
                                                    do_wait1     = 1'b1;
                                                end
                                                default: undef_inst_set <= 1'b1;
                                            endcase
                                        end

                                        // Prefix 0xF4 (5 bytes): 24-bit displacement / abs24 / imm24 / JMP24 / JSR24
                                        4'h4: begin
                                            casez (b1)
                                                8'b0000_????: begin do_mem = 1'b1; n_msz = MSZ_16; n_store = 1'b1; n_ea = a_reg[r1_hi] + u24_b234; n_wval = d_reg[r1_lo]; end
                                                8'b0001_????: begin do_mem = 1'b1; n_msz = MSZ_24; n_store = 1'b1; n_ea = a_reg[r1_hi] + u24_b234; n_wval = a_reg[r1_lo]; end
                                                8'b0010_????: begin do_mem = 1'b1; n_msz = MSZ_8;  n_store = 1'b1; n_ea = a_reg[r1_hi] + u24_b234; n_wval = d_reg[r1_lo]; end
                                                8'b0011_????: begin do_mem = 1'b1; n_msz = MSZ_24; n_store = 1'b1; n_ea = a_reg[r1_hi] + u24_b234; n_wval = d_reg[r1_lo]; end
                                                8'b0100_00??: begin do_mem = 1'b1; n_msz = MSZ_16; n_store = 1'b1; n_ea = u24_b234; n_wval = d_reg[r1_lo]; end
                                                8'b0100_01??: begin do_mem = 1'b1; n_msz = MSZ_8;  n_store = 1'b1; n_ea = u24_b234; n_wval = d_reg[r1_lo]; end
                                                8'b0101_00??: begin do_mem = 1'b1; n_msz = MSZ_24; n_store = 1'b1; n_ea = u24_b234; n_wval = a_reg[r1_lo]; end
                                                8'b0110_00??: begin alu_r = alu_add24(d_reg[r1_lo], u24_b234, 1'b0); d_reg[r1_lo] <= alu_r[23:0]; psw[7:0] <= alu_r[31:24]; end
                                                8'b0110_01??: begin alu_r = alu_add24(a_reg[r1_lo], u24_b234, 1'b0); a_reg[r1_lo] <= alu_r[23:0]; psw[7:0] <= alu_r[31:24]; end
                                                8'b0110_10??: begin alu_r = alu_sub24(d_reg[r1_lo], u24_b234, 1'b0); d_reg[r1_lo] <= alu_r[23:0]; psw[7:0] <= alu_r[31:24]; end
                                                8'b0110_11??: begin alu_r = alu_sub24(a_reg[r1_lo], u24_b234, 1'b0); a_reg[r1_lo] <= alu_r[23:0]; psw[7:0] <= alu_r[31:24]; end
                                                8'b0111_00??: begin d_reg[r1_lo] <= u24_b234; end
                                                8'b0111_01??: begin a_reg[r1_lo] <= u24_b234; end
                                                8'b0111_10??: begin alu_r = alu_sub24(d_reg[r1_lo], u24_b234, 1'b0); psw[7:0] <= alu_r[31:24]; end
                                                8'b0111_11??: begin alu_r = alu_sub24(a_reg[r1_lo], u24_b234, 1'b0); psw[7:0] <= alu_r[31:24]; end
                                                8'b1000_????: begin do_mem = 1'b1; n_msz = MSZ_16; n_store = 1'b0; n_areg = 1'b0; n_sext = 1'b1; n_dst = r1_lo; n_ea = a_reg[r1_hi] + u24_b234; end
                                                8'b1001_????: begin do_mem = 1'b1; n_msz = MSZ_8;  n_store = 1'b0; n_areg = 1'b0; n_sext = 1'b0; n_dst = r1_lo; n_ea = a_reg[r1_hi] + u24_b234; end
                                                8'b1010_????: begin do_mem = 1'b1; n_msz = MSZ_8;  n_store = 1'b0; n_areg = 1'b0; n_sext = 1'b1; n_dst = r1_lo; n_ea = a_reg[r1_hi] + u24_b234; end
                                                8'b1011_????: begin do_mem = 1'b1; n_msz = MSZ_24; n_store = 1'b0; n_areg = 1'b0; n_dst = r1_lo; n_ea = a_reg[r1_hi] + u24_b234; end
                                                8'b1100_00??: begin do_mem = 1'b1; n_msz = MSZ_16; n_store = 1'b0; n_areg = 1'b0; n_sext = 1'b1; n_dst = r1_lo; n_ea = u24_b234; end
                                                8'b1100_01??: begin do_mem = 1'b1; n_msz = MSZ_8;  n_store = 1'b0; n_areg = 1'b0; n_sext = 1'b1; n_dst = r1_lo; n_ea = u24_b234; end
                                                8'b1100_10??: begin do_mem = 1'b1; n_msz = MSZ_8;  n_store = 1'b0; n_areg = 1'b0; n_sext = 1'b0; n_dst = r1_lo; n_ea = u24_b234; end
                                                8'b1101_00??: begin do_mem = 1'b1; n_msz = MSZ_24; n_store = 1'b0; n_areg = 1'b1; n_dst = r1_lo; n_ea = u24_b234; end
                                                8'hE0:        begin do_jump = 1'b1; n_tpc = npc + u24_b234; end
                                                8'hE1:        begin do_jsr  = 1'b1; n_tpc = npc + u24_b234; end
                                                8'b1111_????: begin do_mem = 1'b1; n_msz = MSZ_24; n_store = 1'b0; n_areg = 1'b1; n_dst = r1_lo; n_ea = a_reg[r1_hi] + u24_b234; end
                                                default: undef_inst_set <= 1'b1;
                                            endcase
                                        end

                                        // Prefix 0xF5 (3 bytes): imm8 logic/btst/addnf, (d8,An) byte/movx, BccX/BVC..BNS
                                        4'h5: begin
                                            casez (b1)
                                                8'b0000_00??: begin // AND imm8, Dn
                                                    r16                = d_reg[r1_lo][15:0] & {8'h00, b2};
                                                    d_reg[r1_lo][15:0] <= r16;
                                                    psw[3:0]           <= {2'b00, r16[15], (r16 == 16'd0)};
                                                end
                                                8'b0000_01??: begin // BTST imm8, Dn
                                                    psw[3:0] <= {3'b000, ((d_reg[r1_lo][7:0] & b2) == 8'd0)};
                                                end
                                                8'b0000_10??: begin // OR imm8, Dn
                                                    r16                = d_reg[r1_lo][15:0] | {8'h00, b2};
                                                    d_reg[r1_lo][15:0] <= r16;
                                                    psw[3:0]           <= {2'b00, r16[15], (r16 == 16'd0)};
                                                end
                                                8'b0000_11??: begin // ADDNF imm8, An (no flags)
                                                    a_reg[r1_lo] <= a_reg[r1_lo] + sext8_b2;
                                                end
                                                8'b0001_????: begin do_mem = 1'b1; n_msz = MSZ_8;  n_store = 1'b1; n_ea = a_reg[r1_hi] + sext8_b2; n_wval = d_reg[r1_lo]; end
                                                8'b0010_????: begin do_mem = 1'b1; n_msz = MSZ_8;  n_store = 1'b0; n_areg = 1'b0; n_sext = 1'b1; n_dst = r1_lo; n_ea = a_reg[r1_hi] + sext8_b2; end
                                                8'b0011_????: begin do_mem = 1'b1; n_msz = MSZ_8;  n_store = 1'b0; n_areg = 1'b0; n_sext = 1'b0; n_dst = r1_lo; n_ea = a_reg[r1_hi] + sext8_b2; end
                                                8'b0101_????: begin do_mem = 1'b1; n_msz = MSZ_24; n_store = 1'b1; n_ea = a_reg[r1_hi] + sext8_b2; n_wval = d_reg[r1_lo]; end
                                                8'b0111_????: begin do_mem = 1'b1; n_msz = MSZ_24; n_store = 1'b0; n_areg = 1'b0; n_dst = r1_lo; n_ea = a_reg[r1_hi] + sext8_b2; end
                                                8'b1110_????: begin
                                                    if ((b1[3:0] == 4'hA) || (b1[3:0] == 4'hB)) begin
                                                        undef_inst_set <= 1'b1;
                                                    end else if (eval_cc24(b1[3:0], psw[7:4])) begin
                                                        do_jump = 1'b1;
                                                        n_tpc   = npc + sext8_b2;
                                                    end
                                                end
                                                8'hFC, 8'hFD, 8'hFE, 8'hFF: begin
                                                    if (eval_cc16(b1[3:0], psw[3:0])) begin
                                                        do_jump = 1'b1;
                                                        n_tpc   = npc + sext8_b2;
                                                    end
                                                end
                                                default: undef_inst_set <= 1'b1;
                                            endcase
                                        end

                                        // 0xF6: NOP
                                        4'h6: ;

                                        // Prefix 0xF7 (4 bytes): imm16 ops, PSW AND/OR, (d16,An) & (abs16),An
                                        4'h7: begin
                                            casez (b1)
                                                8'b0000_00??: begin // AND imm16, Dn
                                                    r16                = d_reg[r1_lo][15:0] & u16_b23;
                                                    d_reg[r1_lo][15:0] <= r16;
                                                    psw[3:0]           <= {2'b00, r16[15], (r16 == 16'd0)};
                                                end
                                                8'b0000_01??: begin // BTST imm16, Dn
                                                    r16      = d_reg[r1_lo][15:0] & u16_b23;
                                                    psw[3:0] <= {2'b00, r16[15], (r16 == 16'd0)};
                                                end
                                                8'b0000_10??: begin // ADD simm16, An
                                                    alu_r        = alu_add24(a_reg[r1_lo], sext16_23, 1'b0);
                                                    a_reg[r1_lo] <= alu_r[23:0];
                                                    psw[7:0]     <= alu_r[31:24];
                                                end
                                                8'b0000_11??: begin // SUB simm16, An
                                                    alu_r        = alu_sub24(a_reg[r1_lo], sext16_23, 1'b0);
                                                    a_reg[r1_lo] <= alu_r[23:0];
                                                    psw[7:0]     <= alu_r[31:24];
                                                end
                                                8'h10: begin // AND imm16, PSW
                                                    psw      <= psw & u16_b23;
                                                    do_wait1 = 1'b1;
                                                end
                                                8'h14: begin // OR imm16, PSW
                                                    psw      <= psw | u16_b23;
                                                    do_wait1 = 1'b1;
                                                end
                                                8'b0001_10??: begin // ADD simm16, Dn
                                                    alu_r        = alu_add24(d_reg[r1_lo], sext16_23, 1'b0);
                                                    d_reg[r1_lo] <= alu_r[23:0];
                                                    psw[7:0]     <= alu_r[31:24];
                                                end
                                                8'b0001_11??: begin // SUB simm16, Dn
                                                    alu_r        = alu_sub24(d_reg[r1_lo], sext16_23, 1'b0);
                                                    d_reg[r1_lo] <= alu_r[23:0];
                                                    psw[7:0]     <= alu_r[31:24];
                                                end
                                                8'b0010_00??: begin do_mem = 1'b1; n_msz = MSZ_24; n_store = 1'b1; n_ea = {8'h00, u16_b23}; n_wval = a_reg[r1_lo]; end
                                                8'b0011_00??: begin do_mem = 1'b1; n_msz = MSZ_24; n_store = 1'b0; n_areg = 1'b1; n_dst = r1_lo; n_ea = {8'h00, u16_b23}; end
                                                8'b0100_00??: begin // OR imm16, Dn
                                                    r16                = d_reg[r1_lo][15:0] | u16_b23;
                                                    d_reg[r1_lo][15:0] <= r16;
                                                    psw[3:0]           <= {2'b00, r16[15], (r16 == 16'd0)};
                                                end
                                                8'b0100_10??: begin // CMP simm16, Dn
                                                    alu_r    = alu_sub24(d_reg[r1_lo], sext16_23, 1'b0);
                                                    psw[7:0] <= alu_r[31:24];
                                                end
                                                8'b0100_11??: begin // XOR imm16, Dn
                                                    r16                = d_reg[r1_lo][15:0] ^ u16_b23;
                                                    d_reg[r1_lo][15:0] <= r16;
                                                    psw[3:0]           <= {2'b00, r16[15], (r16 == 16'd0)};
                                                end
                                                8'b0101_????: begin do_mem = 1'b1; n_msz = MSZ_8;  n_store = 1'b0; n_areg = 1'b0; n_sext = 1'b0; n_dst = r1_lo; n_ea = a_reg[r1_hi] + sext16_23; end
                                                8'b0110_????: begin do_mem = 1'b1; n_msz = MSZ_24; n_store = 1'b1; n_ea = a_reg[r1_hi] + sext16_23; n_wval = d_reg[r1_lo]; end
                                                8'b0111_????: begin do_mem = 1'b1; n_msz = MSZ_24; n_store = 1'b0; n_areg = 1'b0; n_dst = r1_lo; n_ea = a_reg[r1_hi] + sext16_23; end
                                                8'b1000_????: begin do_mem = 1'b1; n_msz = MSZ_16; n_store = 1'b1; n_ea = a_reg[r1_hi] + sext16_23; n_wval = d_reg[r1_lo]; end
                                                8'b1001_????: begin do_mem = 1'b1; n_msz = MSZ_8;  n_store = 1'b1; n_ea = a_reg[r1_hi] + sext16_23; n_wval = d_reg[r1_lo]; end
                                                8'b1010_????: begin do_mem = 1'b1; n_msz = MSZ_24; n_store = 1'b1; n_ea = a_reg[r1_hi] + sext16_23; n_wval = a_reg[r1_lo]; end
                                                8'b1011_????: begin do_mem = 1'b1; n_msz = MSZ_24; n_store = 1'b0; n_areg = 1'b1; n_dst = r1_lo; n_ea = a_reg[r1_hi] + sext16_23; end
                                                8'b1100_????: begin do_mem = 1'b1; n_msz = MSZ_16; n_store = 1'b0; n_areg = 1'b0; n_sext = 1'b1; n_dst = r1_lo; n_ea = a_reg[r1_hi] + sext16_23; end
                                                8'b1101_????: begin do_mem = 1'b1; n_msz = MSZ_8;  n_store = 1'b0; n_areg = 1'b0; n_sext = 1'b1; n_dst = r1_lo; n_ea = a_reg[r1_hi] + sext16_23; end
                                                default: undef_inst_set <= 1'b1;
                                            endcase
                                        end

                                        // 0xF8..0xFB: MOV simm16, Dn
                                        4'h8, 4'h9, 4'hA, 4'hB: begin
                                            d_reg[r_lo] <= sext16_12;
                                        end

                                        // 0xFC: JMP d16
                                        4'hC: begin
                                            do_jump = 1'b1;
                                            n_tpc   = npc + sext16_12;
                                        end

                                        // 0xFD: JSR d16 (4 cycles)
                                        4'hD: begin
                                            do_jsr = 1'b1;
                                            n_tpc  = npc + sext16_12;
                                        end

                                        // 0xFE: RTS (5 cycles)
                                        4'hE: begin
                                            keep_pipe = 1'b0;
                                            ibuf_len  <= 3'd0;
                                            n_ea      = a_reg[3];
                                            a_reg[3]  <= a_reg[3] + 24'd4;
                                            bus_req   <= 1'b1;
                                            bus_we    <= 1'b0;
                                            bus_addr  <= {a_reg[3][23:1], 1'b0};
                                            bus_be    <= a_reg[3][0] ? 2'b10 : 2'b11;
                                            state     <= ST_RTS_0;
                                        end

                                        default: undef_inst_set <= 1'b1;
                                    endcase
                                end
                            endcase

                            // Commit decoded operand attributes via non-blocking assignments
                            op_msz      <= n_msz;
                            op_is_store <= n_store;
                            op_is_areg  <= n_areg;
                            op_sext     <= n_sext;
                            op_is_bmod  <= n_bmod;
                            op_is_bset  <= n_bset;
                            op_dst      <= n_dst;
                            op_ea       <= n_ea;
                            op_wval     <= n_wval;

                            // Launch memory, branch, JSR, or background prefetch
                            if (do_mem) begin
                                keep_pipe = 1'b0;
                                bus_req   <= 1'b1;
                                bus_we    <= n_store;
                                bus_addr  <= {n_ea[23:1], 1'b0};
                                if (n_msz == MSZ_8) begin
                                    bus_be    <= n_ea[0] ? 2'b10 : 2'b01;
                                    bus_wdata <= {n_wval[7:0], n_wval[7:0]};
                                end else if (n_ea[0]) begin
                                    // Odd-address 16-bit or 24-bit split: byte 0 on upper lane 2'b10
                                    bus_be    <= 2'b10;
                                    bus_wdata <= {n_wval[7:0], n_wval[7:0]};
                                end else begin
                                    // Aligned 16-bit or 24-bit phase 0: full 16-bit word 2'b11
                                    bus_be    <= 2'b11;
                                    bus_wdata <= n_wval[15:0];
                                end
                                state <= ST_MEM_0;
                            end else if (do_jump) begin
                                keep_pipe = 1'b0;
                                pc        <= n_tpc;
                                fetch_pc  <= n_tpc;
                                ibuf_len  <= 3'd0;
                                state     <= ST_BRANCH_PEN;
                            end else if (do_jsr) begin
                                keep_pipe = 1'b0;
                                a_reg[3]  <= jsr_nsp;
                                op_ea     <= jsr_nsp;
                                op_wval   <= npc;
                                pc        <= n_tpc;
                                fetch_pc  <= n_tpc;
                                ibuf_len  <= 3'd0;
                                bus_req   <= 1'b1;
                                bus_we    <= 1'b1;
                                bus_addr  <= {jsr_nsp[23:1], 1'b0};
                                if (jsr_nsp[0]) begin
                                    bus_be    <= 2'b10;
                                    bus_wdata <= {npc[7:0], npc[7:0]};
                                end else begin
                                    bus_be    <= 2'b11;
                                    bus_wdata <= npc[15:0];
                                end
                                state <= ST_JSR_0;
                            end else if (do_wait1) begin
                                keep_pipe = 1'b0;
                                state     <= ST_WAIT_1;
                            end

                            // Pipelined instruction prefetch when bus is free
                            if (keep_pipe && (rem_l <= 3'd4) && is_code_space(fetch_pc)) begin
                                bus_req        <= 1'b1;
                                bus_we         <= 1'b0;
                                bus_addr       <= {fetch_pc[23:1], 1'b0};
                                bus_be         <= 2'b11;
                                fetch_inflight <= 1'b1;
                                fetch_odd      <= fetch_pc[0];
                                fetch_pc       <= fetch_pc + (fetch_pc[0] ? 24'd1 : 24'd2);
                            end
                        end
                    end

                    // +1 taken branch / prefix cycle
                    ST_BRANCH_PEN: begin
                        bus_req        <= 1'b1;
                        bus_we         <= 1'b0;
                        bus_addr       <= {fetch_pc[23:1], 1'b0};
                        bus_be         <= 2'b11;
                        fetch_inflight <= 1'b1;
                        fetch_odd      <= fetch_pc[0];
                        fetch_pc       <= fetch_pc + (fetch_pc[0] ? 24'd1 : 24'd2);
                        state          <= ST_RUN;
                    end

                    ST_WAIT_1: begin
                        state <= ST_RUN;
                    end

                    // Aligned & Odd-Address Unaligned Split Data Bus Phases
                    ST_MEM_0: begin
                        if (op_msz == MSZ_8) begin
                            if (op_is_bmod) begin
                                mem_tmp[7:0] <= mem0_rb;
                                state        <= ST_BMOD_CALC;
                            end else begin
                                if (!op_is_store)
                                    d_reg[op_dst] <= op_sext ? {{16{mem0_rb[7]}}, mem0_rb} : {16'd0, mem0_rb};
                                state <= ST_RUN;
                            end
                        end else if (op_msz == MSZ_16) begin
                            if (!op_ea[0]) begin
                                if (!op_is_store)
                                    d_reg[op_dst] <= {{8{bus_rdata_mux[15]}}, bus_rdata_mux};
                                state <= ST_RUN;
                            end else begin
                                // Odd 16-bit split phase 1: byte 1 on lower lane 2'b01 at +2
                                mem_tmp[7:0] <= bus_rdata_mux[15:8];
                                bus_req      <= 1'b1;
                                bus_we       <= op_is_store;
                                bus_addr     <= {op_ea[23:1], 1'b0} + 24'd2;
                                bus_be       <= 2'b01;
                                bus_wdata    <= {op_wval[15:8], op_wval[15:8]};
                                state        <= ST_MEM_1;
                            end
                        end else begin
                            // MSZ_24
                            if (!op_ea[0]) begin
                                // Aligned 24-bit phase 1: byte 2 on lower lane 2'b01 at +2
                                mem_tmp   <= bus_rdata_mux;
                                bus_req   <= 1'b1;
                                bus_we    <= op_is_store;
                                bus_addr  <= {op_ea[23:1], 1'b0} + 24'd2;
                                bus_be    <= 2'b01;
                                bus_wdata <= {op_wval[23:16], op_wval[23:16]};
                                state     <= ST_MEM_1;
                            end else begin
                                // Odd 24-bit split phase 1: byte 1 on lower lane 2'b01 at +2
                                mem_tmp[7:0] <= bus_rdata_mux[15:8];
                                bus_req      <= 1'b1;
                                bus_we       <= op_is_store;
                                bus_addr     <= {op_ea[23:1], 1'b0} + 24'd2;
                                bus_be       <= 2'b01;
                                bus_wdata    <= {op_wval[15:8], op_wval[15:8]};
                                state        <= ST_MEM_1;
                            end
                        end
                    end

                    ST_MEM_1: begin
                        if (op_msz == MSZ_16) begin
                            // Odd 16-bit split complete
                            if (!op_is_store)
                                d_reg[op_dst] <= {{8{bus_rdata_mux[7]}}, bus_rdata_mux[7:0], mem_tmp[7:0]};
                            state <= ST_RUN;
                        end else if (!op_ea[0]) begin
                            // Aligned 24-bit complete
                            if (!op_is_store) begin
                                if (op_is_areg)
                                    a_reg[op_dst] <= {bus_rdata_mux[7:0], mem_tmp};
                                else
                                    d_reg[op_dst] <= {bus_rdata_mux[7:0], mem_tmp};
                            end
                            state <= ST_RUN;
                        end else begin
                            // Odd 24-bit split phase 2: byte 2 on upper lane 2'b10 at +2
                            mem_tmp[15:8] <= bus_rdata_mux[7:0];
                            bus_req       <= 1'b1;
                            bus_we        <= op_is_store;
                            bus_addr      <= {op_ea[23:1], 1'b0} + 24'd2;
                            bus_be        <= 2'b10;
                            bus_wdata     <= {op_wval[23:16], op_wval[23:16]};
                            state         <= ST_MEM_2;
                        end
                    end

                    ST_MEM_2: begin
                        // Odd 24-bit split complete
                        if (!op_is_store) begin
                            if (op_is_areg)
                                a_reg[op_dst] <= {bus_rdata_mux[15:8], mem_tmp};
                            else
                                d_reg[op_dst] <= {bus_rdata_mux[15:8], mem_tmp};
                        end
                        state <= ST_RUN;
                    end

                    // BSET / BCLR atomic modify + writeback (5 cycles total)
                    ST_BMOD_CALC: begin
                        psw[3:0]  <= {3'b000, ((mem_tmp[7:0] & bmod_mask) == 8'd0)};
                        bus_req   <= 1'b1;
                        bus_we    <= 1'b1;
                        bus_addr  <= {op_ea[23:1], 1'b0};
                        bus_be    <= op_ea[0] ? 2'b10 : 2'b01;
                        bus_wdata <= {bmod_wb, bmod_wb};
                        state     <= ST_BMOD_WR;
                    end

                    ST_BMOD_WR: begin
                        state <= ST_RUN;
                    end

                    // Sequential 0-DSP-block MUL / MULU (12 machine cycles)
                    // Preserves PSW[7:4] (VX, CX, NX, ZX) untouched
                    ST_MUL_EXEC: begin
                        if (step_cnt < 4'd7) begin
                            mul_acc    <= mul_acc1 + (mul_mplier[1] ? mul_sh1 : 32'd0);
                            mul_mcand  <= {mul_mcand[29:0], 2'b00};
                            mul_mplier <= {2'b00, mul_mplier[15:2]};
                            step_cnt   <= step_cnt + 4'd1;
                        end else begin
                            if (mul_mplier[1])
                                mul_acc <= mul_signed ? (mul_acc1 - mul_sh1) : (mul_acc1 + mul_sh1);
                            else
                                mul_acc <= mul_acc1;
                            step_cnt <= 4'd0;
                            state    <= ST_MUL_FIN;
                        end
                    end

                    ST_MUL_FIN: begin
                        if (step_cnt == 4'd1) begin
                            d_reg[op_dst] <= mul_acc[23:0];
                            mdr           <= mul_acc[31:16];
                            // Update only PSW[3:0]; preserve PSW[15:4] (including PSW[7:4]) untouched
                            psw[3:0]      <= {2'b00, mul_acc[31], (mul_acc == 32'd0)};
                            state         <= ST_RUN;
                        end else begin
                            step_cnt <= step_cnt + 4'd1;
                        end
                    end

                    // Sequential 0-DSP-block DIVU (13 cycles, or early overflow)
                    // Preserves PSW[7:4] (VX, CX, NX, ZX) untouched
                    ST_DIV_EXEC: begin
                        div_rem  <= div_a2;
                        div_quot <= {div_quot[13:0], div_q1, div_q2};
                        if (step_cnt == 4'd7) begin
                            step_cnt <= 4'd0;
                            state    <= ST_DIV_FIN;
                        end else begin
                            step_cnt <= step_cnt + 4'd1;
                        end
                    end

                    ST_DIV_FIN: begin
                        if (div_ovf) begin
                            if (step_cnt == 4'd1) begin
                                // Overflow / divide-by-zero: set VF=1, CF=0, preserve PSW[15:4] untouched
                                psw[3:0] <= 4'b1000;
                                state    <= ST_RUN;
                            end else begin
                                step_cnt <= step_cnt + 4'd1;
                            end
                        end else begin
                            if (step_cnt == 4'd2) begin
                                d_reg[op_dst] <= {8'h00, div_quot};
                                mdr           <= div_rem;
                                psw[3:0]      <= {2'b00, div_quot[15], (div_quot == 16'd0)};
                                state         <= ST_RUN;
                            end else begin
                                step_cnt <= step_cnt + 4'd1;
                            end
                        end
                    end

                    // JSR (push 3-byte return PC to A3-4, jump to target_pc; 4 cycles)
                    ST_JSR_0: begin
                        bus_req  <= 1'b1;
                        bus_we   <= 1'b1;
                        bus_addr <= {op_ea[23:1], 1'b0} + 24'd2;
                        if (!op_ea[0]) begin
                            bus_be    <= 2'b01;
                            bus_wdata <= {op_wval[23:16], op_wval[23:16]};
                            state     <= ST_JSR_DONE;
                        end else begin
                            bus_be    <= 2'b01;
                            bus_wdata <= {op_wval[15:8], op_wval[15:8]};
                            state     <= ST_JSR_1;
                        end
                    end

                    ST_JSR_1: begin
                        bus_req   <= 1'b1;
                        bus_we    <= 1'b1;
                        bus_addr  <= {op_ea[23:1], 1'b0} + 24'd2;
                        bus_be    <= 2'b10;
                        bus_wdata <= {op_wval[23:16], op_wval[23:16]};
                        state     <= ST_JSR_2;
                    end

                    ST_JSR_2,
                    ST_JSR_DONE: begin
                        state <= ST_RUN;
                    end

                    // RTS (pop 3-byte PC from A3, A3 += 4; 5 cycles)
                    ST_RTS_0: begin
                        bus_req  <= 1'b1;
                        bus_we   <= 1'b0;
                        bus_addr <= {op_ea[23:1], 1'b0} + 24'd2;
                        if (!op_ea[0]) begin
                            mem_tmp <= bus_rdata_mux;
                            bus_be  <= 2'b01;
                            state   <= ST_RTS_2;
                        end else begin
                            mem_tmp[7:0] <= bus_rdata_mux[15:8];
                            bus_be       <= 2'b01;
                            state        <= ST_RTS_1;
                        end
                    end

                    ST_RTS_1: begin
                        mem_tmp[15:8] <= bus_rdata_mux[7:0];
                        bus_req       <= 1'b1;
                        bus_we        <= 1'b0;
                        bus_addr      <= {op_ea[23:1], 1'b0} + 24'd2;
                        bus_be        <= 2'b10;
                        state         <= ST_RTS_2;
                    end

                    ST_RTS_2: begin
                        pc       <= rts_ret_a;
                        fetch_pc <= rts_ret_a;
                        state    <= ST_RTS_3;
                    end

                    ST_RTS_3: begin
                        bus_req        <= 1'b1;
                        bus_we         <= 1'b0;
                        bus_addr       <= {fetch_pc[23:1], 1'b0};
                        bus_be         <= 2'b11;
                        fetch_inflight <= 1'b1;
                        fetch_odd      <= fetch_pc[0];
                        fetch_pc       <= fetch_pc + (fetch_pc[0] ? 24'd1 : 24'd2);
                        state          <= ST_RUN;
                    end

                    // RTI (pop 16-bit PSW from A3, pop 3-byte PC from A3+2, A3 += 6; 6 cycles)
                    ST_RTI_PSW_0: begin
                        if (!op_ea[0]) begin
                            psw      <= bus_rdata_mux;
                            op_ea    <= op_ea + 24'd2;
                            bus_req  <= 1'b1;
                            bus_we   <= 1'b0;
                            bus_addr <= {op_ea[23:1], 1'b0} + 24'd2;
                            bus_be   <= 2'b11;
                            state    <= ST_RTI_PC_0;
                        end else begin
                            mem_tmp[7:0] <= bus_rdata_mux[15:8];
                            bus_req      <= 1'b1;
                            bus_we       <= 1'b0;
                            bus_addr     <= {op_ea[23:1], 1'b0} + 24'd2;
                            bus_be       <= 2'b01;
                            state        <= ST_RTI_PSW_1;
                        end
                    end

                    ST_RTI_PSW_1: begin
                        psw      <= {bus_rdata_mux[7:0], mem_tmp[7:0]};
                        op_ea    <= op_ea_plus2;
                        bus_req  <= 1'b1;
                        bus_we   <= 1'b0;
                        bus_addr <= {op_ea_plus2[23:1], 1'b0};
                        bus_be   <= 2'b10;
                        state    <= ST_RTI_PC_0;
                    end

                    ST_RTI_PC_0: begin
                        bus_req  <= 1'b1;
                        bus_we   <= 1'b0;
                        bus_addr <= {op_ea[23:1], 1'b0} + 24'd2;
                        if (!op_ea[0]) begin
                            mem_tmp <= bus_rdata_mux;
                            bus_be  <= 2'b01;
                            state   <= ST_RTI_PC_2;
                        end else begin
                            mem_tmp[7:0] <= bus_rdata_mux[15:8];
                            bus_be       <= 2'b01;
                            state        <= ST_RTI_PC_1;
                        end
                    end

                    ST_RTI_PC_1: begin
                        mem_tmp[15:8] <= bus_rdata_mux[7:0];
                        bus_req       <= 1'b1;
                        bus_we        <= 1'b0;
                        bus_addr      <= {op_ea[23:1], 1'b0} + 24'd2;
                        bus_be        <= 2'b10;
                        state         <= ST_RTI_PC_2;
                    end

                    ST_RTI_PC_2: begin
                        pc       <= rts_ret_a;
                        fetch_pc <= rts_ret_a;
                        state    <= ST_RTI_DONE;
                    end

                    ST_RTI_DONE: begin
                        bus_req        <= 1'b1;
                        bus_we         <= 1'b0;
                        bus_addr       <= {fetch_pc[23:1], 1'b0};
                        bus_be         <= 2'b11;
                        fetch_inflight <= 1'b1;
                        fetch_odd      <= fetch_pc[0];
                        fetch_pc       <= fetch_pc + (fetch_pc[0] ? 24'd1 : 24'd2);
                        state          <= ST_RUN;
                    end

                    // Hardware IRQ / NMI Entry (7 machine cycles -> vector 0x080008)
                    // Pushes 24-bit PC at (A3_new + 2) and 16-bit PSW at (A3_new)
                    ST_IRQ_START: begin
                        bus_req  <= 1'b1;
                        bus_we   <= 1'b1;
                        bus_addr <= {op_ea_plus2[23:1], 1'b0};
                        if (!op_ea_plus2[0]) begin
                            bus_be    <= 2'b11;
                            bus_wdata <= op_wval[15:0];
                        end else begin
                            bus_be    <= 2'b10;
                            bus_wdata <= {op_wval[7:0], op_wval[7:0]};
                        end
                        state <= ST_IRQ_PC_0;
                    end

                    ST_IRQ_PC_0: begin
                        bus_req  <= 1'b1;
                        bus_we   <= 1'b1;
                        bus_addr <= {op_ea_plus2[23:1], 1'b0} + 24'd2;
                        if (!op_ea_plus2[0]) begin
                            bus_be    <= 2'b01;
                            bus_wdata <= {op_wval[23:16], op_wval[23:16]};
                            state     <= ST_IRQ_PC_2;
                        end else begin
                            bus_be    <= 2'b01;
                            bus_wdata <= {op_wval[15:8], op_wval[15:8]};
                            state     <= ST_IRQ_PC_1;
                        end
                    end

                    ST_IRQ_PC_1: begin
                        bus_req   <= 1'b1;
                        bus_we    <= 1'b1;
                        bus_addr  <= {irq_pc_sp_w, 1'b0} + 24'd2;
                        bus_be    <= 2'b10;
                        bus_wdata <= {op_wval[23:16], op_wval[23:16]};
                        state     <= ST_IRQ_PC_2;
                    end

                    ST_IRQ_PC_2: begin
                        bus_req  <= 1'b1;
                        bus_we   <= 1'b1;
                        bus_addr <= {op_ea[23:1], 1'b0};
                        if (!op_ea[0]) begin
                            bus_be    <= 2'b11;
                            bus_wdata <= irq_saved_psw;
                            state     <= ST_IRQ_PSW_1;
                        end else begin
                            bus_be    <= 2'b10;
                            bus_wdata <= {irq_saved_psw[7:0], irq_saved_psw[7:0]};
                            state     <= ST_IRQ_PSW_0;
                        end
                    end

                    ST_IRQ_PSW_0: begin
                        bus_req   <= 1'b1;
                        bus_we    <= 1'b1;
                        bus_addr  <= {op_ea[23:1], 1'b0} + 24'd2;
                        bus_be    <= 2'b01;
                        bus_wdata <= {irq_saved_psw[15:8], irq_saved_psw[15:8]};
                        state     <= ST_IRQ_PSW_1;
                    end

                    ST_IRQ_PSW_1: begin
                        pc             <= 24'h080008;
                        fetch_pc       <= 24'h08000A;
                        bus_req        <= 1'b1;
                        bus_we         <= 1'b0;
                        bus_addr       <= 24'h080008;
                        bus_be         <= 2'b11;
                        fetch_inflight <= 1'b1;
                        fetch_odd      <= 1'b0;
                        state          <= ST_BRANCH_PEN;
                    end

                    default: state <= ST_RUN;
                endcase
            end
        end
    end

endmodule
