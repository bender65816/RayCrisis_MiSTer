// SPDX-License-Identifier: GPL-2.0-or-later
// Ricoh RF5C296 PCMCIA ExCA controller (0x1FB003E0 index / 0x1FB003E1 data).

module gnet_rf5c296 (
    input  logic        clk_50m,
    input  logic        reset,

    input  logic        is_data_port, // 0 = 0x3E0 index, 1 = 0x3E1 data
    input  logic        width16,
    input  logic        rd,
    input  logic        wr,
    input  logic [15:0] wdata,
    output logic [15:0] rdata,

    input  logic        card_ready,
    output logic        card_reset
);

    logic [7:0] exca_index;
    logic [7:0] exca_regs [0:63];
    logic [15:0] rdata_r;

    initial begin
        exca_index = 8'h00;
        for (int i = 0; i < 64; i = i + 1)
            exca_regs[i] = 8'h00;
        exca_regs[0]    = 8'h83;
        exca_regs[3]    = 8'h40; // /CARD_RESET = 1 (deasserted)
        exca_regs[6'h3A] = 8'h32;
        rdata_r         = 16'h0000;
    end

    wire [5:0] reg_idx = exca_index[5:0];

    logic [7:0] cur_reg_val;
    always_comb begin
        case (reg_idx)
            6'h00:   cur_reg_val = 8'h83;
            6'h01:   cur_reg_val = {2'b11, card_ready, 5'b01111};
            6'h3A:   cur_reg_val = 8'h32;
            default: cur_reg_val = exca_regs[reg_idx];
        endcase
    end

    always @(posedge clk_50m) begin
        if (reset) begin
            exca_index <= 8'h00;
            for (int i = 0; i < 64; i = i + 1)
                exca_regs[i] <= 8'h00;
            exca_regs[0]     <= 8'h83;
            exca_regs[3]     <= 8'h40;
            exca_regs[6'h3A] <= 8'h32;
            rdata_r          <= 16'h0000;
        end else begin
            if (wr) begin
                if (!is_data_port) begin
                    exca_index <= wdata[7:0];
                    if (width16 && (wdata[5:0] != 6'h00) && (wdata[5:0] != 6'h01) && (wdata[5:0] != 6'h3A))
                        exca_regs[wdata[5:0]] <= wdata[15:8];
                end else begin
                    if ((reg_idx != 6'h00) && (reg_idx != 6'h01) && (reg_idx != 6'h3A))
                        exca_regs[reg_idx] <= wdata[7:0];
                end
            end

            if (rd) begin
                if (width16) begin
                    if (!is_data_port)
                        rdata_r <= {cur_reg_val, exca_index};
                    else
                        rdata_r <= {cur_reg_val, 8'h00};
                end else begin
                    rdata_r <= {8'h00, is_data_port ? cur_reg_val : exca_index};
                end
            end
        end
    end

    assign rdata      = rdata_r;
    assign card_reset = !exca_regs[3][6];

endmodule
