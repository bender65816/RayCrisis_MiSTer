// SPDX-License-Identifier: GPL-2.0-or-later
// CAT702 DIP20 serial security IC (Sony ZN-2 IC652 TT10 / Taito FC PCB U17 TT16).

module gnet_cat702 #(
    parameter logic [24:0] KEY_IOCTL_BASE = 25'h008_0000
) (
    input  logic        clk_50m,
    input  logic        reset,

    input  logic        ioctl_download,
    input  logic [15:0] ioctl_index,
    input  logic        ioctl_wr,
    input  logic [24:0] ioctl_addr,
    input  logic [15:0] ioctl_dout,

    input  logic        cs_n,
    input  logic        sck,
    input  logic        din,
    output logic        dout
);

    localparam logic [7:0] TF2 [0:7] = '{
        8'hFF, 8'hFE, 8'hFC, 8'hF8, 8'hF0, 8'hE0, 8'hC0, 8'h7F
    };

    // 8-byte chip key loaded via WIDE=1 16-bit ioctl stream
    logic [7:0] key_rom [0:7];
    logic [7:0] tf1_tbl [0:7][0:7];

    logic [1:0] sck_sync;
    logic [1:0] din_sync;
    logic       cs_n_d;
    logic       sck_d;
    logic [7:0] state;
    logic [2:0] bit_idx;
    logic       dout_r;

    initial begin
        for (int i = 0; i < 8; i = i + 1)
            key_rom[i] = 8'hFF;
        sck_sync = 2'b11;
        din_sync = 2'b11;
        cs_n_d   = 1'b1;
        sck_d    = 1'b1;
        state    = 8'hFC;
        bit_idx  = 3'd0;
        dout_r   = 1'b1;
    end

    // Derive the 8 per-bit GF(2) S-boxes from key_rom[0..7]
    always_comb begin
        for (int b = 0; b < 8; b = b + 1)
            tf1_tbl[0][b] = key_rom[b];

        for (int s = 1; s < 8; s = s + 1) begin
            for (int b = 0; b < 8; b = b + 1) begin : gen_shift
                logic [7:0] prev_val;
                prev_val = tf1_tbl[s - 1][(b + 7) & 7];
                tf1_tbl[s][b] = {prev_val[6:0], prev_val[7] ^ prev_val[6]};
            end
            tf1_tbl[s][7] = tf1_tbl[s][7] ^ tf1_tbl[s][0];
        end
    end

    function automatic logic [7:0] apply_sbox(
        input logic [7:0] st,
        input logic [7:0] sbox [0:7]
    );
        logic [7:0] res;
        res = 8'h00;
        for (int i = 0; i < 8; i = i + 1) begin
            if (st[i])
                res = res ^ sbox[i];
        end
        return res;
    endfunction

    logic [7:0] state_tf2;
    logic [7:0] state_tf1;
    always_comb begin
        state_tf2 = apply_sbox(state, TF2);
        state_tf1 = apply_sbox(state, tf1_tbl[bit_idx]);
    end

    wire [24:0] key_off = ioctl_addr - KEY_IOCTL_BASE;
    wire        key_hit = ioctl_download && (ioctl_index == 16'd0) && ioctl_wr &&
                          (ioctl_addr >= KEY_IOCTL_BASE) && (ioctl_addr <= (KEY_IOCTL_BASE + 25'd6));

    always @(posedge clk_50m) begin
        if (key_hit) begin
            key_rom[{key_off[2:1], 1'b0}] <= ioctl_dout[7:0];
            key_rom[{key_off[2:1], 1'b1}] <= ioctl_dout[15:8];
        end

        if (reset) begin
            sck_sync <= 2'b11;
            din_sync <= 2'b11;
            cs_n_d   <= 1'b1;
            sck_d    <= 1'b1;
            state    <= 8'hFC;
            bit_idx  <= 3'd0;
            dout_r   <= 1'b1;
        end else begin
            sck_sync <= {sck_sync[0], sck};
            din_sync <= {din_sync[0], din};
            cs_n_d   <= cs_n;
            sck_d    <= sck_sync[1];

            if (cs_n) begin
                dout_r <= 1'b1;
            end else if (cs_n_d && !cs_n) begin
                state   <= 8'hFC;
                bit_idx <= 3'd0;
            end else begin
                // Falling SCK: apply TF2 at byte start and drive current output bit
                if (sck_d && !sck_sync[1]) begin
                    if (bit_idx == 3'd0) begin
                        state  <= state_tf2;
                        dout_r <= state_tf2[0];
                    end else begin
                        dout_r <= state[bit_idx];
                    end
                end
                // Rising SCK: sample DIN and apply TF1[bit_idx] when DIN == 0
                if (!sck_d && sck_sync[1]) begin
                    if (!din_sync[1])
                        state <= state_tf1;
                    bit_idx <= bit_idx + 3'd1;
                end
            end
        end
    end

    assign dout = cs_n ? 1'b1 : dout_r;

    wire _unused_ok = &{1'b0, key_off[24:3], key_off[0]};

endmodule
