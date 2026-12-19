-- SPDX-License-Identifier: GPL-2.0-or-later
-- Full-system GHDL VHDL testbench for Sony ZN-2 psx_mister:
-- Exercises CPU reset vector fetch at 0xBFC00000 (MC_BIOS_DELAY), MC_RAMSIZE = 0x0000433E (4 MB RAM
-- + >4 MB bus completion), jump to 0xBF000000 & cached 0x9F000100 EXP1 Sub-BIOS instruction fetch
-- (with 23-bit addressing & exp1_busy wait states), EXP3 2 MB window dynamic 8-bit & 16-bit R/W
-- (with exp3_busy), ZN-2 0x1FA51C00 / 0x1FA60000[3] spu_sync_ready CDC bridge, 33.8688 MHz SIO0
-- synchronous bit shifter + DSR/IRQ7, 33.8688 MHz Timer 2 (/8 = 4.2336 MHz) tick + IRQ6, and 44.1 kHz SPU tick.

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

entity tb_zn2_core_biu is
end entity;

architecture sim of tb_zn2_core_biu is

   -- Exact hardware crystal periods
   constant T_100M   : time := 10.000 ns;      -- 100.000000 MHz (clk_50m = 20.000 ns)
   constant T_SPU2X  : time := 14.762850 ns;   --  67.737600 MHz (clk_spu1x = 29.525700 ns = 33.8688 MHz)
   constant T_VID    : time := 18.624341 ns;   --  53.693175 MHz

   signal sim_done   : boolean := false;

   signal clk_50m    : std_logic := '0';
   signal clk_100m   : std_logic := '0';
   signal clk_spu1x  : std_logic := '0';
   signal clk_spu2x  : std_logic := '0';
   signal clk_vid    : std_logic := '0';
   signal reset      : std_logic := '1';

   -- RAM / BIOS bus
   signal ram_refresh       : std_logic;
   signal ram_dataWrite     : std_logic_vector(31 downto 0);
   signal ram_dataRead32    : std_logic_vector(31 downto 0) := (others => '0');
   signal ram_Adr           : std_logic_vector(24 downto 0);
   signal ram_cntDMA        : std_logic_vector(1 downto 0);
   signal ram_be            : std_logic_vector(3 downto 0);
   signal ram_rnw           : std_logic;
   signal ram_ena           : std_logic;
   signal ram_dma           : std_logic;
   signal ram_cache         : std_logic;
   signal ram_done          : std_logic := '0';
   signal ram_dmafifo_adr   : std_logic_vector(22 downto 0);
   signal ram_dmafifo_data  : std_logic_vector(31 downto 0);
   signal ram_dmafifo_empty : std_logic;
   signal ram_dmafifo_read  : std_logic := '0';
   signal cache_wr          : std_logic_vector(3 downto 0) := (others => '0');
   signal cache_data        : std_logic_vector(31 downto 0) := (others => '0');
   signal cache_addr        : std_logic_vector(7 downto 0) := (others => '0');
   signal dma_wr            : std_logic := '0';
   signal dma_reqprocessed  : std_logic := '0';
   signal dma_data          : std_logic_vector(31 downto 0) := (others => '0');

   -- VRAM DDR3 stub
   signal vram_paused       : std_logic;
   signal vram_BURSTCNT     : std_logic_vector(7 downto 0);
   signal vram_ADDR         : std_logic_vector(20 downto 0);
   signal vram_DIN          : std_logic_vector(63 downto 0);
   signal vram_BE           : std_logic_vector(7 downto 0);
   signal vram_WE           : std_logic;
   signal vram_RD           : std_logic;

   -- SPU DDR3 stub
   signal spu_ddr_req        : std_logic;
   signal spu_ddr_ack        : std_logic := '0';
   signal spu_ddr_we         : std_logic;
   signal spu_ddr_rd         : std_logic;
   signal spu_ddr_addr       : std_logic_vector(19 downto 0);
   signal spu_ddr_din        : std_logic_vector(63 downto 0);
   signal spu_ddr_be         : std_logic_vector(7 downto 0);
   signal spu_ddr_dout       : std_logic_vector(63 downto 0) := (others => '0');
   signal spu_ddr_dout_ready : std_logic := '0';

   -- EXP1 & EXP3 buses
   signal exp1_addr          : std_logic_vector(22 downto 0);
   signal exp1_wdata         : std_logic_vector(15 downto 0);
   signal exp1_width16       : std_logic;
   signal exp1_rd            : std_logic;
   signal exp1_wr            : std_logic;
   signal exp1_rdata         : std_logic_vector(15 downto 0) := (others => '1');
   signal exp1_busy          : std_logic := '0';

   signal exp3_addr          : std_logic_vector(20 downto 0);
   signal exp3_wdata         : std_logic_vector(15 downto 0);
   signal exp3_width16       : std_logic;
   signal exp3_rd            : std_logic;
   signal exp3_wr            : std_logic;
   signal exp3_rdata         : std_logic_vector(15 downto 0) := (others => '1');
   signal exp3_busy          : std_logic := '0';

   -- SPU hardware sync
   signal spu_sync_trig      : std_logic := '0';
   signal spu_sync_addr      : std_logic_vector(9 downto 0) := (others => '0');
   signal spu_sync_ready     : std_logic;

   -- SIO0
   signal sio0_sck           : std_logic;
   signal sio0_txd           : std_logic;
   signal sio0_dtr           : std_logic;
   signal sio0_rxd           : std_logic := '1';
   signal sio0_dsr           : std_logic := '0';

   -- Video & Audio
   signal hsync, vsync, hblank, vblank, video_ce, video_interlace : std_logic;
   signal video_r, video_g, video_b : std_logic_vector(7 downto 0);
   signal video_hResMode     : std_logic_vector(2 downto 0);
   signal spu_audio_l        : signed(15 downto 0);
   signal spu_audio_r        : signed(15 downto 0);
   signal spu_audio_tick     : std_logic;

   -- Tracking signals
   signal milestone_reg      : std_logic_vector(15 downto 0) := (others => '0');
   signal result_lo_reg      : std_logic_vector(15 downto 0) := (others => '0');
   signal result_hi_reg      : std_logic_vector(15 downto 0) := (others => '0');
   signal sio0_captured_tx   : std_logic_vector(7 downto 0)  := (others => '0');
   signal sio0_tx_done       : std_logic := '0';
   signal spu_tick_cnt       : integer := 0;
   signal spu_ddr_wr_seen    : std_logic := '0';

   -- MIPS R3000 assembler helper functions
   subtype reg5_t is natural range 0 to 31;
   constant R0  : reg5_t := 0;
   constant T0  : reg5_t := 8;
   constant T1  : reg5_t := 9;
   constant T2  : reg5_t := 10;
   constant T3  : reg5_t := 11;
   constant T4  : reg5_t := 12;
   constant S0  : reg5_t := 16;
   constant S1  : reg5_t := 17;
   constant S2  : reg5_t := 18;
   constant RA  : reg5_t := 31;

   function op_nop return std_logic_vector is
   begin
      return x"00000000";
   end function;

   function op_lui(rt : reg5_t; imm : std_logic_vector(15 downto 0)) return std_logic_vector is
   begin
      return "001111" & "00000" & std_logic_vector(to_unsigned(rt, 5)) & imm;
   end function;

   function op_ori(rt, rs : reg5_t; imm : std_logic_vector(15 downto 0)) return std_logic_vector is
   begin
      return "001101" & std_logic_vector(to_unsigned(rs, 5)) & std_logic_vector(to_unsigned(rt, 5)) & imm;
   end function;

   function op_addiu(rt, rs : reg5_t; imm : integer) return std_logic_vector is
   begin
      return "001001" & std_logic_vector(to_unsigned(rs, 5)) & std_logic_vector(to_unsigned(rt, 5)) & std_logic_vector(to_signed(imm, 16));
   end function;

   function op_andi(rt, rs : reg5_t; imm : std_logic_vector(15 downto 0)) return std_logic_vector is
   begin
      return "001100" & std_logic_vector(to_unsigned(rs, 5)) & std_logic_vector(to_unsigned(rt, 5)) & imm;
   end function;

   function op_sw(rt, rs : reg5_t; off : integer) return std_logic_vector is
   begin
      return "101011" & std_logic_vector(to_unsigned(rs, 5)) & std_logic_vector(to_unsigned(rt, 5)) & std_logic_vector(to_signed(off, 16));
   end function;

   function op_sh(rt, rs : reg5_t; off : integer) return std_logic_vector is
   begin
      return "101001" & std_logic_vector(to_unsigned(rs, 5)) & std_logic_vector(to_unsigned(rt, 5)) & std_logic_vector(to_signed(off, 16));
   end function;

   function op_sb(rt, rs : reg5_t; off : integer) return std_logic_vector is
   begin
      return "101000" & std_logic_vector(to_unsigned(rs, 5)) & std_logic_vector(to_unsigned(rt, 5)) & std_logic_vector(to_signed(off, 16));
   end function;

   function op_lw(rt, rs : reg5_t; off : integer) return std_logic_vector is
   begin
      return "100011" & std_logic_vector(to_unsigned(rs, 5)) & std_logic_vector(to_unsigned(rt, 5)) & std_logic_vector(to_signed(off, 16));
   end function;

   function op_lhu(rt, rs : reg5_t; off : integer) return std_logic_vector is
   begin
      return "100101" & std_logic_vector(to_unsigned(rs, 5)) & std_logic_vector(to_unsigned(rt, 5)) & std_logic_vector(to_signed(off, 16));
   end function;

   function op_lbu(rt, rs : reg5_t; off : integer) return std_logic_vector is
   begin
      return "100100" & std_logic_vector(to_unsigned(rs, 5)) & std_logic_vector(to_unsigned(rt, 5)) & std_logic_vector(to_signed(off, 16));
   end function;

   function op_beq(rs, rt : reg5_t; rel : integer) return std_logic_vector is
   begin
      return "000100" & std_logic_vector(to_unsigned(rs, 5)) & std_logic_vector(to_unsigned(rt, 5)) & std_logic_vector(to_signed(rel, 16));
   end function;

   function op_bne(rs, rt : reg5_t; rel : integer) return std_logic_vector is
   begin
      return "000101" & std_logic_vector(to_unsigned(rs, 5)) & std_logic_vector(to_unsigned(rt, 5)) & std_logic_vector(to_signed(rel, 16));
   end function;

   function op_jr(rs : reg5_t) return std_logic_vector is
   begin
      return "000000" & std_logic_vector(to_unsigned(rs, 5)) & "000000000000000" & "001000";
   end function;

   function op_jalr(rd, rs : reg5_t) return std_logic_vector is
   begin
      return "000000" & std_logic_vector(to_unsigned(rs, 5)) & "00000" & std_logic_vector(to_unsigned(rd, 5)) & "00000" & "001001";
   end function;

   function op_mtc0(rt, rd : reg5_t) return std_logic_vector is
   begin
      return "010000" & "00100" & std_logic_vector(to_unsigned(rt, 5)) & std_logic_vector(to_unsigned(rd, 5)) & "00000000000";
   end function;

   function op_mtc2(rt, rd : reg5_t) return std_logic_vector is
   begin
      return "010010" & "00100" & std_logic_vector(to_unsigned(rt, 5)) & std_logic_vector(to_unsigned(rd, 5)) & "00000000000";
   end function;

   function op_ctc2(rt, rd : reg5_t) return std_logic_vector is
   begin
      return "010010" & "00110" & std_logic_vector(to_unsigned(rt, 5)) & std_logic_vector(to_unsigned(rd, 5)) & "00000000000";
   end function;

   function op_mfc2(rt, rd : reg5_t) return std_logic_vector is
   begin
      return "010010" & "00000" & std_logic_vector(to_unsigned(rt, 5)) & std_logic_vector(to_unsigned(rd, 5)) & "00000000000";
   end function;

   type trom_array is array (0 to 255) of std_logic_vector(31 downto 0);

   -- -------------------------------------------------------------------------
   -- BIOS ROM Image at 0xBFC00000:
   -- 1. Program MC_BIOS_DELAY (0x1F801010) = 0x0013246F
   -- 2. Program MC_RAMSIZE    (0x1F801060) = 0x0000433E (4 MB ZN-2 DRAM)
   -- 3. Program MC_EXP1_DELAY (0x1F801008) = 0x00173411 (16-bit autoinc)
   -- 4. Program MC_EXP3_DELAY (0x1F80100C) = 0x00153411 (16-bit autoinc)
   -- 5. Verify 4 MB Main RAM (0xA01FFFF0 vs 0xA03FFFF0 non-aliasing) & >4 MB 0xA0400000 == 0xFFFFFFFF
   -- 6. Jump directly to 0xBF000000 (EXP1 U30 Sub-BIOS)!
   -- -------------------------------------------------------------------------
   function build_bios_rom return trom_array is
      variable r : trom_array := (others => op_nop);
      variable k : natural := 0;
   begin
      -- S0 = 0xBF801000 (I/O base), S1 = 0xBFB70000 (EXP3 status mailbox)
      r(k) := op_lui(S0, x"BF80"); k := k + 1;
      r(k) := op_ori(S0, S0, x"1000"); k := k + 1;
      r(k) := op_lui(S1, x"BFB7"); k := k + 1;

      -- MC_BIOS_DELAY = 0x0013246F -> 0xBF801010
      r(k) := op_lui(T0, x"0013"); k := k + 1;
      r(k) := op_ori(T0, T0, x"246F"); k := k + 1;
      r(k) := op_sw(T0, S0, 16#10#); k := k + 1;

      -- MC_RAMSIZE = 0x0000433E -> 0xBF801060
      r(k) := op_ori(T0, R0, x"433E"); k := k + 1;
      r(k) := op_sw(T0, S0, 16#60#); k := k + 1;

      -- MC_EXP1_DELAY = 0x00173411 (width16=1, autoinc=1), MC_EXP3_DELAY = 0x00153411
      r(k) := op_lui(T0, x"0017"); k := k + 1;
      r(k) := op_ori(T0, T0, x"3411"); k := k + 1;
      r(k) := op_sw(T0, S0, 16#08#); k := k + 1;
      r(k) := op_lui(T0, x"0015"); k := k + 1;
      r(k) := op_ori(T0, T0, x"3411"); k := k + 1;
      r(k) := op_sw(T0, S0, 16#0C#); k := k + 1;

      -- Test 4 MB Main RAM non-aliasing: write 0x11112222 to 0xA01FFFF0 and 0x33334444 to 0xA03FFFF0
      r(k) := op_lui(T0, x"A020"); k := k + 1;
      r(k) := op_lui(T1, x"1111"); k := k + 1;
      r(k) := op_ori(T1, T1, x"2222"); k := k + 1;
      r(k) := op_sw(T1, T0, -16); k := k + 1; -- 0xA01FFFF0

      r(k) := op_lui(T2, x"A040"); k := k + 1;
      r(k) := op_lui(T3, x"3333"); k := k + 1;
      r(k) := op_ori(T3, T3, x"4444"); k := k + 1;
      r(k) := op_sw(T3, T2, -16); k := k + 1; -- 0xA03FFFF0

      -- Read back 0xA01FFFF0 == T1
      r(k) := op_lw(T4, T0, -16); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_beq(T4, T1, 4); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_ori(T0, R0, x"EE01"); k := k + 1;
      r(k) := op_sh(T0, S1, 4); k := k + 1;
      r(k) := op_beq(R0, R0, -1); k := k + 1;
      r(k) := op_nop; k := k + 1;

      -- Read back 0xA03FFFF0 == T3 AND read unmapped 0xA0400000 == 0xFFFFFFFF (-1)
      r(k) := op_lw(T4, T2, -16); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_beq(T4, T3, 4); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_ori(T0, R0, x"EE02"); k := k + 1;
      r(k) := op_sh(T0, S1, 4); k := k + 1;
      r(k) := op_beq(R0, R0, -1); k := k + 1;
      r(k) := op_nop; k := k + 1;

      r(k) := op_lw(T4, T2, 0); k := k + 1; -- 0xA0400000 (above 4 MB)
      r(k) := op_addiu(T1, R0, -1); k := k + 1;
      r(k) := op_beq(T4, T1, 4); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_ori(T0, R0, x"EE03"); k := k + 1;
      r(k) := op_sh(T0, S1, 4); k := k + 1;
      r(k) := op_beq(R0, R0, -1); k := k + 1;
      r(k) := op_nop; k := k + 1;

      -- Milestone 1: BIOS + 4 MB RAM check passed -> jump to EXP1 0xBF000000!
      r(k) := op_ori(T0, R0, x"0001"); k := k + 1;
      r(k) := op_sh(T0, S1, 0); k := k + 1;
      r(k) := op_lui(T0, x"BF00"); k := k + 1;
      r(k) := op_jr(T0); k := k + 1;
      r(k) := op_nop; k := k + 1;
      return r;
   end function;

   -- -------------------------------------------------------------------------
   -- EXP1 U30 Sub-BIOS Image at 0xBF000000 (and cached subroutine at 0x9F000200 = word 128):
   -- 1. Execute from 0xBF000000 + call cached KSEG0 0x9F000200 loop + 23-bit EXP1 0xBF456000 R/W
   -- 2. Dynamic 16-bit & 8-bit EXP3 R/W (0xBFA10000/01 & 0xBFB70000)
   -- 3. ZN-2 SPU sync: write 0x3A5C to 0xBF801D80 -> dummy read 0xBFA51D80 -> poll 0xBFA60000[3] -> read 0xBF801D80
   -- 4. SIO0 33.8688 MHz synchronous shift (TX 0xA5, RX 0x5C, DSR rising edge -> IRQ7)
   -- 5. Timer 2 33.8688 MHz /8 tick -> IRQ6
   -- 6. Write PASS signature 0xCAFEBABE to EXP3 0xBFB70004..06!
   -- -------------------------------------------------------------------------
   function build_exp1_rom return trom_array is
      variable r : trom_array := (others => op_nop);
      variable k : natural := 0;
   begin
      -- Milestone 2: Executing instructions directly from EXP1 (0xBF000000)!
      r(k) := op_ori(T0, R0, x"0002"); k := k + 1;
      r(k) := op_sh(T0, S1, 0); k := k + 1;

      -- Call cached KSEG0 EXP1 subroutine at 0x9F000380 (runs a 3-iteration cached loop adding +10 -> T2 = 30)
      r(k) := op_ori(T2, R0, x"0000"); k := k + 1;
      r(k) := op_ori(T3, R0, x"0003"); k := k + 1;
      r(k) := op_lui(T0, x"9F00"); k := k + 1;
      r(k) := op_ori(T0, T0, x"0380"); k := k + 1;
      r(k) := op_jalr(RA, T0); k := k + 1;
      r(k) := op_nop; k := k + 1;

      r(k) := op_ori(T1, R0, x"001E"); k := k + 1; -- 30
      r(k) := op_beq(T2, T1, 4); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_ori(T0, R0, x"EE04"); k := k + 1;
      r(k) := op_sh(T0, S1, 4); k := k + 1;
      r(k) := op_beq(R0, R0, -1); k := k + 1;
      r(k) := op_nop; k := k + 1;

      -- Test 23-bit EXP1 data R/W at 0xBF456004 (address bit 22 = '1'!)
      r(k) := op_lui(T0, x"BF45"); k := k + 1;
      r(k) := op_ori(T0, T0, x"6000"); k := k + 1;
      r(k) := op_lui(T1, x"ABCD"); k := k + 1;
      r(k) := op_ori(T1, T1, x"EF12"); k := k + 1;
      r(k) := op_sw(T1, T0, 4); k := k + 1;
      r(k) := op_lw(T4, T0, 4); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_beq(T4, T1, 4); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_ori(T0, R0, x"EE05"); k := k + 1;
      r(k) := op_sh(T0, S1, 4); k := k + 1;
      r(k) := op_beq(R0, R0, -1); k := k + 1;
      r(k) := op_nop; k := k + 1;

      -- Test EXP3 16-bit write/read at 0xBFA10004, then switch MC_EXP3_DELAY to 8-bit (0x00152411) and test SB/LBU at +0 and +1
      r(k) := op_lui(S2, x"BFA1"); k := k + 1;
      r(k) := op_ori(T1, R0, x"7654"); k := k + 1;
      r(k) := op_sh(T1, S2, 4); k := k + 1;
      r(k) := op_lhu(T4, S2, 4); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_beq(T4, T1, 4); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_ori(T0, R0, x"EE06"); k := k + 1;
      r(k) := op_sh(T0, S1, 4); k := k + 1;
      r(k) := op_beq(R0, R0, -1); k := k + 1;
      r(k) := op_nop; k := k + 1;

      -- Switch EXP3 to 8-bit width (bit 12 = '0': 0x00152411)
      r(k) := op_lui(T0, x"0015"); k := k + 1;
      r(k) := op_ori(T0, T0, x"2411"); k := k + 1;
      r(k) := op_sw(T0, S0, 16#0C#); k := k + 1;

      r(k) := op_ori(T1, R0, x"0042"); k := k + 1;
      r(k) := op_sb(T1, S2, 0); k := k + 1;
      r(k) := op_ori(T2, R0, x"0099"); k := k + 1;
      r(k) := op_sb(T2, S2, 1); k := k + 1;
      r(k) := op_lbu(T3, S2, 0); k := k + 1;
      r(k) := op_lbu(T4, S2, 1); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_beq(T3, T1, 4); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_ori(T0, R0, x"EE07"); k := k + 1;
      r(k) := op_sb(T0, S1, 4); k := k + 1;
      r(k) := op_beq(R0, R0, -1); k := k + 1;
      r(k) := op_nop; k := k + 1;

      r(k) := op_beq(T4, T2, 4); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_ori(T0, R0, x"EE08"); k := k + 1;
      r(k) := op_sb(T0, S1, 4); k := k + 1;
      r(k) := op_beq(R0, R0, -1); k := k + 1;
      r(k) := op_nop; k := k + 1;

      -- Restore EXP3 to 16-bit width (0x00153411) & record Milestone 3
      r(k) := op_lui(T0, x"0015"); k := k + 1;
      r(k) := op_ori(T0, T0, x"3411"); k := k + 1;
      r(k) := op_sw(T0, S0, 16#0C#); k := k + 1;
      r(k) := op_ori(T0, R0, x"0003"); k := k + 1;
      r(k) := op_sh(T0, S1, 0); k := k + 1;

      -- ZN-2 SPU Sync Test: write 0x3A5C to 0xBF801D80, trigger 0xBFA51D80, poll 0xBFA60000[3], read 0xBF801D80
      r(k) := op_ori(T1, R0, x"3A5C"); k := k + 1;
      r(k) := op_sh(T1, S0, 16#0D80#); k := k + 1;

      r(k) := op_lui(T0, x"BFA5"); k := k + 1;
      r(k) := op_lhu(T2, T0, 16#1D80#); k := k + 1; -- Dummy read -> spu_sync_trig
      r(k) := op_lui(T0, x"BFA6"); k := k + 1;
      -- Poll loop: LBU T2, 0(T0); NOP; ANDI T2, T2, 0x0008; BEQ T2, R0, -4; NOP
      r(k) := op_lbu(T2, T0, 0); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_andi(T2, T2, x"0008"); k := k + 1;
      r(k) := op_beq(T2, R0, -4); k := k + 1;
      r(k) := op_nop; k := k + 1;

      r(k) := op_lhu(T4, S0, 16#0D80#); k := k + 1; -- Prefetched read from 0xBF801D80
      r(k) := op_nop; k := k + 1;
      r(k) := op_beq(T4, T1, 4); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_ori(T0, R0, x"EE09"); k := k + 1;
      r(k) := op_sh(T0, S1, 4); k := k + 1;
      r(k) := op_beq(R0, R0, -1); k := k + 1;
      r(k) := op_nop; k := k + 1;

      -- Milestone 4: SPU sync passed!
      r(k) := op_ori(T0, R0, x"0004"); k := k + 1;
      r(k) := op_sh(T0, S1, 0); k := k + 1;

      -- SIO0 33.8688 MHz synchronous bit-shift test (TX 0xA5, RX 0x5C, DSR -> IRQ7)
      r(k) := op_sw(R0, S0, 16#70#); k := k + 1; -- Clear I_STATUS
      r(k) := op_ori(T0, R0, x"00C0"); k := k + 1; -- Enable IRQ7 (SIO0) & IRQ6 (Timer2)
      r(k) := op_sw(T0, S0, 16#74#); k := k + 1; -- I_MASK

      r(k) := op_ori(T0, R0, x"0008"); k := k + 1; -- Fast baud = 8 spu1x clks/bit
      r(k) := op_sh(T0, S0, 16#4E#); k := k + 1; -- SIO0_BAUD
      r(k) := op_ori(T0, R0, x"000D"); k := k + 1;
      r(k) := op_sh(T0, S0, 16#48#); k := k + 1; -- SIO0_MODE
      r(k) := op_ori(T0, R0, x"1003"); k := k + 1; -- TXEN=1, DTR=1, DSR_IRQ_EN=1
      r(k) := op_sh(T0, S0, 16#4A#); k := k + 1; -- SIO0_CTRL

      r(k) := op_ori(T0, R0, x"00A5"); k := k + 1;
      r(k) := op_sb(T0, S0, 16#40#); k := k + 1; -- SIO0_TX_DATA = 0xA5

      -- Poll SIO0_STAT (0xBF801044) until RX_NONEMPTY(1) & TX_RDY2(2) & DSR(7) = 0x86 are all set
      r(k) := op_ori(T1, R0, x"0086"); k := k + 1;
      r(k) := op_lw(T2, S0, 16#44#); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_andi(T2, T2, x"0086"); k := k + 1;
      r(k) := op_bne(T2, T1, -4); k := k + 1;
      r(k) := op_nop; k := k + 1;

      -- Read received byte from 0xBF801040 == 0x5C
      r(k) := op_lbu(T4, S0, 16#40#); k := k + 1;
      r(k) := op_ori(T1, R0, x"005C"); k := k + 1;
      r(k) := op_beq(T4, T1, 4); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_ori(T0, R0, x"EE0A"); k := k + 1;
      r(k) := op_sh(T0, S1, 4); k := k + 1;
      r(k) := op_beq(R0, R0, -1); k := k + 1;
      r(k) := op_nop; k := k + 1;

      -- Verify IRQ7 latched in I_STATUS (0xBF801070)
      r(k) := op_lw(T2, S0, 16#70#); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_andi(T2, T2, x"0080"); k := k + 1;
      r(k) := op_bne(T2, R0, 4); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_ori(T0, R0, x"EE0B"); k := k + 1;
      r(k) := op_sh(T0, S1, 4); k := k + 1;
      r(k) := op_beq(R0, R0, -1); k := k + 1;
      r(k) := op_nop; k := k + 1;

      -- Milestone 5: SIO0 + DSR + IRQ7 passed!
      r(k) := op_ori(T0, R0, x"0005"); k := k + 1;
      r(k) := op_sh(T0, S1, 0); k := k + 1;

      -- Timer 2 native 33.8688 MHz (/8 = 4.2336 MHz) test -> IRQ6
      r(k) := op_sw(R0, S0, 16#70#); k := k + 1; -- Clear I_STATUS
      r(k) := op_ori(T0, R0, x"0010"); k := k + 1; -- Target = 16 (/8 ticks = 128 spu1x clks)
      r(k) := op_sw(T0, S0, 16#0128#); k := k + 1; -- T2_TARGET
      r(k) := op_ori(T0, R0, x"0258"); k := k + 1; -- /8 clock, repeat IRQ, IRQ on target, reset on target
      r(k) := op_sw(T0, S0, 16#0124#); k := k + 1; -- T2_MODE

      -- Poll I_STATUS until IRQ6 (0x0040) asserts
      r(k) := op_lw(T2, S0, 16#70#); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_andi(T2, T2, x"0040"); k := k + 1;
      r(k) := op_beq(T2, R0, -4); k := k + 1;
      r(k) := op_nop; k := k + 1;

      -- GTE 100 MHz COP2 MVMVA test (RT11=0x1000 [1.0], TR0=100, V0X=50 -> IR1 = 150)
      r(k) := op_lui(T0, x"4000"); k := k + 1; -- Enable COP2 in COP0 SR
      r(k) := op_mtc0(T0, 12); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_ori(T0, R0, x"1000"); k := k + 1;
      r(k) := op_ctc2(T0, 0); k := k + 1;      -- RT11 = 0x1000, RT12 = 0
      r(k) := op_ori(T0, R0, x"0064"); k := k + 1;
      r(k) := op_ctc2(T0, 5); k := k + 1;      -- TR0 = 100
      r(k) := op_ori(T0, R0, x"0032"); k := k + 1;
      r(k) := op_mtc2(T0, 0); k := k + 1;      -- V0X = 50, V0Y = 0
      r(k) := op_mtc2(R0, 1); k := k + 1;      -- V0Z = 0
      r(k) := op_nop; k := k + 1;
      r(k) := x"4A480012"; k := k + 1;         -- COP2 MVMVA (sf=1, mx=RT, v=V0, cv=TR)
      r(k) := op_mfc2(T4, 9); k := k + 1;      -- T4 = IR1
      r(k) := op_ori(T1, R0, x"0096"); k := k + 1; -- 150
      r(k) := op_beq(T4, T1, 4); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_ori(T0, R0, x"EE0C"); k := k + 1;
      r(k) := op_sh(T0, S1, 4); k := k + 1;
      r(k) := op_beq(R0, R0, -1); k := k + 1;
      r(k) := op_nop; k := k + 1;

      -- DMA6 OTC in upper 4 MB Main RAM (0x003FF00C -> 4 words backward to 0x003FF000)
      r(k) := op_lui(T0, x"0800"); k := k + 1; -- Enable DMA6 in DPCR
      r(k) := op_sw(T0, S0, 16#F0#); k := k + 1;
      r(k) := op_lui(T0, x"003F"); k := k + 1;
      r(k) := op_ori(T0, T0, x"F00C"); k := k + 1;
      r(k) := op_sw(T0, S0, 16#E0#); k := k + 1; -- D6_MADR = 0x003FF00C
      r(k) := op_ori(T0, R0, x"0004"); k := k + 1;
      r(k) := op_sw(T0, S0, 16#E4#); k := k + 1; -- D6_BCR  = 4 words
      r(k) := op_lui(T0, x"1100"); k := k + 1;
      r(k) := op_ori(T0, T0, x"0002"); k := k + 1;
      r(k) := op_sw(T0, S0, 16#E8#); k := k + 1; -- D6_CHCR = start + trigger + backward

      r(k) := op_lui(T1, x"A03F"); k := k + 1;
      r(k) := op_ori(T1, T1, x"F000"); k := k + 1;
      r(k) := op_lw(T4, T1, 12); k := k + 1;   -- Read 0xA03FF00C == 0x003FF008
      r(k) := op_lui(T2, x"003F"); k := k + 1;
      r(k) := op_ori(T2, T2, x"F008"); k := k + 1;
      r(k) := op_beq(T4, T2, 4); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_ori(T0, R0, x"EE0D"); k := k + 1;
      r(k) := op_sh(T0, S1, 4); k := k + 1;
      r(k) := op_beq(R0, R0, -1); k := k + 1;
      r(k) := op_nop; k := k + 1;

      r(k) := op_lw(T4, T1, 0); k := k + 1;    -- Read 0xA03FF000 == 0x00FFFFFF (end of OTC)
      r(k) := op_lui(T2, x"00FF"); k := k + 1;
      r(k) := op_ori(T2, T2, x"FFFF"); k := k + 1;
      r(k) := op_beq(T4, T2, 4); k := k + 1;
      r(k) := op_nop; k := k + 1;
      r(k) := op_ori(T0, R0, x"EE0E"); k := k + 1;
      r(k) := op_sh(T0, S1, 4); k := k + 1;
      r(k) := op_beq(R0, R0, -1); k := k + 1;
      r(k) := op_nop; k := k + 1;

      -- Trigger SPU Manual RAM Write at SPU byte 0x1000 (0x0200 * 8) -> exercises clk_spu2x <-> clk_100m spu_ddr_* bridge!
      r(k) := op_ori(T0, R0, x"0200"); k := k + 1;
      r(k) := op_sh(T0, S0, 16#0DA6#); k := k + 1; -- SPU_TRANSFER_ADDR = 0x0200
      r(k) := op_ori(T0, R0, x"BEEF"); k := k + 1;
      r(k) := op_sh(T0, S0, 16#0DA8#); k := k + 1; -- SPU_FIFO = 0xBEEF
      r(k) := op_ori(T0, R0, x"8010"); k := k + 1;
      r(k) := op_sh(T0, S0, 16#0DAA#); k := k + 1; -- SPU_CNT = Enable + Manual Write

      -- Milestone 6 & Final PASS signature 0xCAFEBABE to EXP3 0xBFB70004..06!
      r(k) := op_ori(T0, R0, x"0006"); k := k + 1;
      r(k) := op_sh(T0, S1, 0); k := k + 1;
      r(k) := op_lui(T0, x"CAFE"); k := k + 1;
      r(k) := op_ori(T0, T0, x"BABE"); k := k + 1;
      r(k) := op_sw(T0, S1, 4); k := k + 1;
      r(k) := op_beq(R0, R0, -1); k := k + 1;
      r(k) := op_nop; k := k + 1;

      -- Cached KSEG0 EXP1 subroutine at offset 0x380 (word index 224):
      -- loop: T2 := T2 + 10; T3 := T3 - 1; BNE T3, R0, loop; NOP; JR RA; NOP
      r(224) := op_addiu(T2, T2, 10);
      r(225) := op_addiu(T3, T3, -1);
      r(226) := op_bne(T3, R0, -3);
      r(227) := op_nop;
      r(228) := op_jr(RA);
      r(229) := op_nop;

      return r;
   end function;

   constant BIOS_ROM : trom_array := build_bios_rom;
   constant EXP1_ROM : trom_array := build_exp1_rom;

begin

   -- -------------------------------------------------------------------------
   -- Clock Generators (3 Hardware Crystal Domains)
   -- -------------------------------------------------------------------------
   p_clk_sys : process
   begin
      while not sim_done loop
         clk_100m <= '0';
         wait for T_100M / 2;
         clk_100m <= '1';
         clk_50m  <= not clk_50m;
         wait for T_100M / 2;
      end loop;
      wait;
   end process;

   p_clk_spu : process
   begin
      while not sim_done loop
         clk_spu2x <= '0';
         wait for T_SPU2X / 2;
         clk_spu2x <= '1';
         clk_spu1x <= not clk_spu1x;
         wait for T_SPU2X / 2;
      end loop;
      wait;
   end process;

   p_clk_vid : process
   begin
      while not sim_done loop
         clk_vid <= '0';
         wait for T_VID / 2;
         clk_vid <= '1';
         wait for T_VID / 2;
      end loop;
      wait;
   end process;

   -- -------------------------------------------------------------------------
   -- DUT: Sony ZN-2 Base Complex (psx_mister)
   -- -------------------------------------------------------------------------
   u_dut : entity work.psx_mister
   generic map (
      is_simu => '0'
   )
   port map (
      clk_50m            => clk_50m,
      clk_100m           => clk_100m,
      clk_spu1x          => clk_spu1x,
      clk_spu2x          => clk_spu2x,
      clk_vid            => clk_vid,
      reset              => reset,
      pause              => '0',

      ram_refresh        => ram_refresh,
      ram_dataWrite      => ram_dataWrite,
      ram_dataRead32     => ram_dataRead32,
      ram_Adr            => ram_Adr,
      ram_cntDMA         => ram_cntDMA,
      ram_be             => ram_be,
      ram_rnw            => ram_rnw,
      ram_ena            => ram_ena,
      ram_dma            => ram_dma,
      ram_cache          => ram_cache,
      ram_done           => ram_done,
      ram_dmafifo_adr    => ram_dmafifo_adr,
      ram_dmafifo_data   => ram_dmafifo_data,
      ram_dmafifo_empty  => ram_dmafifo_empty,
      ram_dmafifo_read   => ram_dmafifo_read,
      cache_wr           => cache_wr,
      cache_data         => cache_data,
      cache_addr         => cache_addr,
      dma_wr             => dma_wr,
      dma_reqprocessed   => dma_reqprocessed,
      dma_data           => dma_data,

      vram_pause         => '0',
      vram_paused        => vram_paused,
      vram_BUSY          => '0',
      vram_DOUT          => (others => '0'),
      vram_DOUT_READY    => '1',
      vram_BURSTCNT      => vram_BURSTCNT,
      vram_ADDR          => vram_ADDR,
      vram_DIN           => vram_DIN,
      vram_BE            => vram_BE,
      vram_WE            => vram_WE,
      vram_RD            => vram_RD,

      spu_ddr_req        => spu_ddr_req,
      spu_ddr_ack        => spu_ddr_ack,
      spu_ddr_we         => spu_ddr_we,
      spu_ddr_rd         => spu_ddr_rd,
      spu_ddr_addr       => spu_ddr_addr,
      spu_ddr_din        => spu_ddr_din,
      spu_ddr_be         => spu_ddr_be,
      spu_ddr_dout       => spu_ddr_dout,
      spu_ddr_dout_ready => spu_ddr_dout_ready,

      exp1_addr          => exp1_addr,
      exp1_wdata         => exp1_wdata,
      exp1_width16       => exp1_width16,
      exp1_rd            => exp1_rd,
      exp1_wr            => exp1_wr,
      exp1_rdata         => exp1_rdata,
      exp1_busy          => exp1_busy,

      exp3_addr          => exp3_addr,
      exp3_wdata         => exp3_wdata,
      exp3_width16       => exp3_width16,
      exp3_rd            => exp3_rd,
      exp3_wr            => exp3_wr,
      exp3_rdata         => exp3_rdata,
      exp3_busy          => exp3_busy,

      spu_sync_trig      => spu_sync_trig,
      spu_sync_addr      => spu_sync_addr,
      spu_sync_ready     => spu_sync_ready,

      sio0_sck           => sio0_sck,
      sio0_txd           => sio0_txd,
      sio0_dtr           => sio0_dtr,
      sio0_rxd           => sio0_rxd,
      sio0_dsr           => sio0_dsr,

      hsync              => hsync,
      vsync              => vsync,
      hblank             => hblank,
      vblank             => vblank,
      video_ce           => video_ce,
      video_interlace    => video_interlace,
      video_r            => video_r,
      video_g            => video_g,
      video_b            => video_b,
      video_hResMode     => video_hResMode,

      spu_audio_l        => spu_audio_l,
      spu_audio_r        => spu_audio_r,
      spu_audio_tick     => spu_audio_tick
   );

   -- -------------------------------------------------------------------------
   -- Behavioral 4 MB Main RAM + 512 KB BIOS + DMA Write FIFO Responder
   -- -------------------------------------------------------------------------
   p_ram_bios : process (clk_100m)
      type t_sparse_ram is array (0 to 1023) of std_logic_vector(31 downto 0);
      variable low_ram  : t_sparse_ram := (others => (others => '0'));
      variable mid_ram  : t_sparse_ram := (others => (others => '0')); -- 0x1FF000..0x1FFFFC
      variable high_ram : t_sparse_ram := (others => (others => '0')); -- 0x3FF000..0x3FFFFC

      impure function rd_ram_word(byte_a : unsigned(21 downto 0)) return std_logic_vector is
         variable widx : natural := to_integer(byte_a(11 downto 2));
      begin
         if byte_a(21 downto 12) = "0111111111" then
            return mid_ram(widx);
         elsif byte_a(21 downto 12) = "1111111111" then
            return high_ram(widx);
         else
            return low_ram(widx);
         end if;
      end function;

      procedure wr_ram_word(byte_a : unsigned(21 downto 0); d : std_logic_vector(31 downto 0); be : std_logic_vector(3 downto 0)) is
         variable widx : natural := to_integer(byte_a(11 downto 2));
         variable cur  : std_logic_vector(31 downto 0);
      begin
         cur := rd_ram_word(byte_a);
         for b in 0 to 3 loop
            if be(b) = '1' then
               cur(b * 8 + 7 downto b * 8) := d(b * 8 + 7 downto b * 8);
            end if;
         end loop;
         if byte_a(21 downto 12) = "0111111111" then
            mid_ram(widx) := cur;
         elsif byte_a(21 downto 12) = "1111111111" then
            high_ram(widx) := cur;
         else
            low_ram(widx) := cur;
         end if;
      end procedure;

      variable pend       : std_logic := '0';
      variable pend_cache : std_logic := '0';
      variable pend_bios  : std_logic := '0';
      variable pend_adr   : unsigned(21 downto 0) := (others => '0');
      variable pend_widx  : integer range 0 to 4 := 0;
      variable clk50_prev : std_logic := '0';
      variable pop_d      : std_logic := '0';
   begin
      if rising_edge(clk_100m) then
         cache_wr         <= "0000";
         ram_dmafifo_read <= '0';

         if (ram_dmafifo_empty = '0' and pop_d = '0') then
            wr_ram_word(unsigned(ram_dmafifo_adr(21 downto 0)), ram_dmafifo_data, "1111");
            ram_dmafifo_read <= '1';
            pop_d            := '1';
         else
            pop_d := '0';
         end if;

         -- Sample clk_50m requests on mid-cycle clk_100m edge (when clk_50m = '1' after 0->1 transition)
         if (clk_50m = '1' and clk50_prev = '0') then
            ram_done         <= '0';
            dma_wr           <= '0';
            dma_reqprocessed <= '0';

            if (ram_ena = '1') then
               if (ram_rnw = '0') then
                  wr_ram_word(unsigned(ram_Adr(21 downto 0)), ram_dataWrite, ram_be);
                  ram_done <= '1';
               else
                  pend       := '1';
                  pend_cache := ram_cache;
                  pend_bios  := ram_Adr(23);
                  pend_adr   := unsigned(ram_Adr(21 downto 0));
                  pend_widx  := to_integer(unsigned(ram_Adr(3 downto 2)));
               end if;
            elsif (pend = '1') then
               if (pend_bios = '1') then
                  if (to_integer(pend_adr(18 downto 2)) <= 255) then
                     ram_dataRead32 <= BIOS_ROM(to_integer(pend_adr(9 downto 2)));
                  else
                     ram_dataRead32 <= (others => '0');
                  end if;
                  ram_done <= '1';
                  pend     := '0';
               elsif (pend_cache = '1') then
                  cache_addr           <= std_logic_vector(pend_adr(11 downto 4));
                  cache_data           <= rd_ram_word(pend_adr(21 downto 4) & to_unsigned(pend_widx, 2) & "00");
                  cache_wr(pend_widx)  <= '1';
                  if (pend_widx = to_integer(pend_adr(3 downto 2))) then
                     ram_dataRead32 <= rd_ram_word(pend_adr);
                  end if;
                  if (pend_widx = 3) then
                     ram_done <= '1';
                     pend     := '0';
                  else
                     pend_widx := pend_widx + 1;
                  end if;
               else
                  ram_dataRead32 <= rd_ram_word(pend_adr);
                  ram_done       <= '1';
                  pend           := '0';
               end if;
            end if;
         end if;
         clk50_prev := clk_50m;
      end if;
   end process;

   -- -------------------------------------------------------------------------
   -- Behavioral SPU DDR3 Single-Beat Slave (clk_100m)
   -- -------------------------------------------------------------------------
   p_spu_ddr : process (clk_100m)
      variable rd_d : std_logic := '0';
   begin
      if rising_edge(clk_100m) then
         spu_ddr_ack        <= '0';
         spu_ddr_dout_ready <= rd_d;
         spu_ddr_dout       <= (others => '0');
         rd_d               := '0';

         if (spu_ddr_req = '1' and spu_ddr_ack = '0') then
            spu_ddr_ack <= '1';
            if (spu_ddr_we = '1' and spu_ddr_din(15 downto 0) = x"BEEF") then
               spu_ddr_wr_seen <= '1';
            end if;
            if (spu_ddr_rd = '1') then
               rd_d := '1';
            end if;
         end if;
      end if;
   end process;

   -- -------------------------------------------------------------------------
   -- Behavioral EXP1 Slave (8 MB window, Sub-BIOS ROM + high 23-bit RAM + exp1_busy wait)
   -- -------------------------------------------------------------------------
   p_exp1 : process (clk_50m)
      type t_hi_mem is array (0 to 31) of std_logic_vector(7 downto 0);
      variable hi_mem    : t_hi_mem := (others => x"00");
      variable busy_cnt  : integer range 0 to 3 := 0;
      variable lat_addr  : unsigned(22 downto 0) := (others => '0');
      variable lat_w16   : std_logic := '1';
      variable rom_word  : std_logic_vector(31 downto 0);
      variable b0, b1    : std_logic_vector(7 downto 0);
   begin
      if rising_edge(clk_50m) then
         if (exp1_wr = '1') then
            if (unsigned(exp1_addr(22 downto 5)) = to_unsigned(16#456000# / 32, 18)) then
               if (exp1_width16 = '1') then
                  hi_mem(to_integer(unsigned(exp1_addr(4 downto 1)) & '0')) := exp1_wdata(7 downto 0);
                  hi_mem(to_integer(unsigned(exp1_addr(4 downto 1)) & '1')) := exp1_wdata(15 downto 8);
               else
                  hi_mem(to_integer(unsigned(exp1_addr(4 downto 0)))) := exp1_wdata(7 downto 0);
               end if;
            end if;
         end if;

         if (exp1_rd = '1') then
            lat_addr  := unsigned(exp1_addr);
            lat_w16   := exp1_width16;
            exp1_busy <= '1';
            busy_cnt  := 1; -- 2-cycle busy stall
         elsif (busy_cnt > 0) then
            busy_cnt := busy_cnt - 1;
            if (busy_cnt = 0) then
               exp1_busy <= '0';
               if (lat_addr(22 downto 10) = 0) then
                  rom_word := EXP1_ROM(to_integer(lat_addr(9 downto 2)));
                  case (lat_addr(1 downto 0)) is
                     when "00"   => b0 := rom_word( 7 downto  0); b1 := rom_word(15 downto  8);
                     when "01"   => b0 := rom_word(15 downto  8); b1 := rom_word(15 downto  8);
                     when "10"   => b0 := rom_word(23 downto 16); b1 := rom_word(31 downto 24);
                     when others => b0 := rom_word(31 downto 24); b1 := rom_word(31 downto 24);
                  end case;
               elsif (lat_addr(22 downto 5) = to_unsigned(16#456000# / 32, 18)) then
                  if (lat_w16 = '1') then
                     b0 := hi_mem(to_integer(lat_addr(4 downto 1) & '0'));
                     b1 := hi_mem(to_integer(lat_addr(4 downto 1) & '1'));
                  else
                     b0 := hi_mem(to_integer(lat_addr(4 downto 0)));
                     b1 := b0;
                  end if;
               else
                  b0 := x"FF";
                  b1 := x"FF";
               end if;
               exp1_rdata <= b1 & b0;
            end if;
         end if;
      end if;
   end process;

   -- -------------------------------------------------------------------------
   -- Behavioral EXP3 Slave (2 MB window 0x1FA00000..0x1FBFFFFF + ZN-2 SPU Sync Decoder)
   -- -------------------------------------------------------------------------
   p_exp3 : process (clk_50m)
      type t_io_mem is array (0 to 15) of std_logic_vector(7 downto 0);
      variable io_mem   : t_io_mem := (others => x"00");
      variable busy_cnt : integer range 0 to 3 := 0;
      variable lat_addr : unsigned(20 downto 0) := (others => '0');
      variable lat_w16  : std_logic := '1';
      variable b0, b1   : std_logic_vector(7 downto 0);
   begin
      if rising_edge(clk_50m) then
         spu_sync_trig <= '0';

         if (exp3_wr = '1') then
            if (unsigned(exp3_addr(20 downto 4)) = to_unsigned(16#010000# / 16, 17)) then
               if (exp3_width16 = '1') then
                  io_mem(to_integer(unsigned(exp3_addr(3 downto 1)) & '0')) := exp3_wdata(7 downto 0);
                  io_mem(to_integer(unsigned(exp3_addr(3 downto 1)) & '1')) := exp3_wdata(15 downto 8);
               else
                  io_mem(to_integer(unsigned(exp3_addr(3 downto 0)))) := exp3_wdata(7 downto 0);
               end if;
            elsif (unsigned(exp3_addr(20 downto 4)) = to_unsigned(16#170000# / 16, 17)) then
               case (exp3_addr(3 downto 1) & '0') is
                  when x"0" => milestone_reg <= exp3_wdata;
                  when x"4" => result_lo_reg <= exp3_wdata;
                  when x"6" => result_hi_reg <= exp3_wdata;
                  when others => null;
               end case;
            end if;
         end if;

         if (exp3_rd = '1') then
            lat_addr := unsigned(exp3_addr);
            lat_w16  := exp3_width16;
            if (lat_addr >= 16#051C00# and lat_addr < 16#052000#) then
               -- ZN-2 0x1FA51C00..1FFF SPU read-prefetch trigger
               spu_sync_trig <= '1';
               spu_sync_addr <= std_logic_vector(lat_addr(9 downto 0));
               exp3_rdata    <= x"0000";
               exp3_busy     <= '0';
            elsif (lat_addr(20 downto 2) = to_unsigned(16#060000# / 4, 19)) then
               -- ZN-2 0x1FA60000[3] SPU sync ready flag
               exp3_rdata <= x"000" & spu_sync_ready & "000";
               exp3_busy  <= '0';
            else
               exp3_busy <= '1';
               busy_cnt  := 1;
            end if;
         elsif (busy_cnt > 0) then
            busy_cnt := busy_cnt - 1;
            if (busy_cnt = 0) then
               exp3_busy <= '0';
               if (lat_addr(20 downto 4) = to_unsigned(16#010000# / 16, 17)) then
                  if (lat_w16 = '1') then
                     b0 := io_mem(to_integer(lat_addr(3 downto 1) & '0'));
                     b1 := io_mem(to_integer(lat_addr(3 downto 1) & '1'));
                  else
                     b0 := io_mem(to_integer(lat_addr(3 downto 0)));
                     b1 := b0;
                  end if;
               else
                  b0 := x"FF";
                  b1 := x"FF";
               end if;
               exp3_rdata <= b1 & b0;
            end if;
         end if;
      end if;
   end process;

   -- -------------------------------------------------------------------------
   -- Behavioral Synchronous Serial SIO0 Responder (CAT702 Device Model)
   -- Shifts 0x5C LSB-first onto sio0_rxd on falling SCK, samples sio0_txd on rising SCK,
   -- then pulses sio0_dsr rising edge!
   -- -------------------------------------------------------------------------
   p_sio0_dev : process
      constant RESP_BYTE : std_logic_vector(7 downto 0) := x"5C";
      variable rx_bits   : std_logic_vector(7 downto 0) := x"00";
   begin
      sio0_rxd <= '1';
      sio0_dsr <= '0';
      wait until sio0_dtr = '1';

      for b in 0 to 7 loop
         wait until falling_edge(sio0_sck);
         sio0_rxd <= RESP_BYTE(b);
         wait until rising_edge(sio0_sck);
         rx_bits(b) := sio0_txd;
      end loop;

      sio0_captured_tx <= rx_bits;
      sio0_tx_done     <= '1';

      wait for 4 * T_SPU2X;
      sio0_dsr <= '1';
      wait for 16 * T_SPU2X;
      sio0_dsr <= '0';
      wait;
   end process;

   -- Count 44.1 kHz SPU sample ticks on clk_spu1x
   p_spu_tick_mon : process (clk_spu1x)
   begin
      if rising_edge(clk_spu1x) then
         if (spu_audio_tick = '1') then
            spu_tick_cnt <= spu_tick_cnt + 1;
         end if;
      end if;
   end process;

   -- -------------------------------------------------------------------------
   -- Test Coordinator & Self-Checking Assertions
   -- -------------------------------------------------------------------------
   p_main : process
      alias async_vid_rst  is << signal .tb_zn2_core_biu.u_dut.ipsx_top.igpu.igpu_videoout.igpu_videoout_async.reset : std_logic >>;
      alias async_vid_srst is << signal .tb_zn2_core_biu.u_dut.ipsx_top.igpu.igpu_videoout.igpu_videoout_async.softReset : std_logic >>;
      variable elapsed_cycles : integer := 0;
   begin
      reset <= '1';
      async_vid_rst  <= force '1';
      async_vid_srst <= force '0';
      for i in 1 to 8 loop
         wait until rising_edge(clk_50m);
      end loop;
      async_vid_rst <= release;
      for i in 1 to 8 loop
         wait until rising_edge(clk_50m);
      end loop;
      reset <= '0';

      while elapsed_cycles < 25000 loop
         wait until rising_edge(clk_50m);
         elapsed_cycles := elapsed_cycles + 1;

         if (result_lo_reg(15 downto 8) = x"EE") then
            report "[FAIL] MIPS self-test aborted with error code 0x" & to_hstring(result_lo_reg) &
                   " at milestone " & integer'image(to_integer(unsigned(milestone_reg)))
               severity failure;
         end if;

         if (result_hi_reg = x"CAFE" and result_lo_reg = x"BABE") then
            exit;
         end if;
      end loop;

      assert (result_hi_reg = x"CAFE" and result_lo_reg = x"BABE")
         report "[FAIL] Timeout waiting for 0xCAFEBABE completion (last milestone=" &
                integer'image(to_integer(unsigned(milestone_reg))) & ")"
         severity failure;

      assert (milestone_reg = x"0006")
         report "[FAIL] Expected final milestone 6, got " & integer'image(to_integer(unsigned(milestone_reg)))
         severity failure;

      assert (sio0_tx_done = '1' and sio0_captured_tx = x"A5")
         report "[FAIL] SIO0 TX shift mismatch: got 0x" & to_hstring(sio0_captured_tx) & ", expected 0xA5"
         severity failure;

      -- Ensure SPU DDR3 64-bit write crossed clk_spu2x -> clk_100m and at least two 44.1 kHz SPU sample ticks occurred
      while (spu_tick_cnt < 2 or spu_ddr_wr_seen = '0') loop
         wait until rising_edge(clk_50m);
         elapsed_cycles := elapsed_cycles + 1;
         assert (elapsed_cycles < 30000)
            report "[FAIL] Timeout waiting for spu_audio_tick / spu_ddr_wr_seen"
            severity failure;
      end loop;

      report "[PASS] 1. CPU reset vector fetch at 0xBFC00000 (MC_BIOS_DELAY = 0x0013246F)" severity note;
      report "[PASS] 2. MC_RAMSIZE = 0x0000433E 4 MB Main RAM non-aliasing & >4 MB 0xFFFFFFFF completion" severity note;
      report "[PASS] 3. Jump to 0xBF000000 EXP1 instruction fetch + cached 0x9F000380 loop + 23-bit EXP1 R/W" severity note;
      report "[PASS] 4. EXP3 2 MB window dynamic 16-bit & 8-bit reads/writes with exp3_busy wait states" severity note;
      report "[PASS] 5. ZN-2 0x1FA51C00 / 0x1FA60000[3] spu_sync_ready CDC read & clk_spu2x->clk_100m spu_ddr write" severity note;
      report "[PASS] 6. 33.8688 MHz SIO0 synchronous LSB-first bit shift (TX=0xA5, RX=0x5C) + DSR rising-edge IRQ7" severity note;
      report "[PASS] 7. 33.8688 MHz Timer 2 (/8 = 4.2336 MHz) target tick + IRQ6 & 44.1 kHz spu_audio_tick" severity note;
      report "[PASS] 8. 100 MHz GTE COP2 MVMVA (16x16+shift MAC123) & DMA6 OTC in upper 4 MB RAM (0x3FF000)" severity note;
      report "ALL ZN-2 CORE BIU / CDC / SPU / SIO0 / TIMER2 / GTE / DMA TESTS PASSED (" &
             integer'image(elapsed_cycles) & " clk_50m cycles)" severity note;

      sim_done <= true;
      wait;
   end process;

end architecture;
