-- SPDX-License-Identifier: GPL-2.0-or-later
-- Self-checking simulation testbench for Sony CXD8654Q Type-2 2 MB Arcade GPU.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_zn2_gpu is
end entity;

architecture sim of tb_zn2_gpu is

   -- Clock periods: clk1x = 50.000 MHz, clk2x = 100.000 MHz, clkvid = 53.693175 MHz
   constant T_CLK2X  : time := 10.0 ns;
   constant T_CLK1X  : time := 20.0 ns;
   constant T_CLKVID : time := 18.624341 ns;

   signal sim_done              : boolean := false;

   signal clk1x                 : std_logic := '0';
   signal clk2x                 : std_logic := '0';
   signal clk2xIndex            : std_logic := '0';
   signal clkvid                : std_logic := '0';
   signal clk1xToggle           : std_logic := '0';
   signal clk1xToggle2x         : std_logic := '0';

   signal reset                 : std_logic := '1';
   signal SS_reset              : std_logic := '1';

   signal allowunpause          : std_logic;
   signal Gun1IRQ10             : std_logic;
   signal Gun2IRQ10             : std_logic;

   signal errorLINE             : std_logic;
   signal errorRECT             : std_logic;
   signal errorPOLY             : std_logic;
   signal errorGPU              : std_logic;
   signal errorMASK             : std_logic;
   signal errorFIFO             : std_logic;

   signal bus_addr              : unsigned(3 downto 0) := (others => '0');
   signal bus_dataWrite         : std_logic_vector(31 downto 0) := (others => '0');
   signal bus_read              : std_logic := '0';
   signal bus_write             : std_logic := '0';
   signal bus_dataRead          : std_logic_vector(31 downto 0);
   signal bus_stall             : std_logic;

   signal gpu_dmaRequest        : std_logic;
   signal gpu_dmaDrawActive     : std_logic;
   signal DMA_GPU_read          : std_logic_vector(31 downto 0);

   signal irq_VBLANK            : std_logic;
   signal irq_GPU               : std_logic;

   signal vram_paused           : std_logic;
   signal vram_BUSY             : std_logic := '0';
   signal vram_DOUT             : std_logic_vector(63 downto 0) := (others => '0');
   signal vram_DOUT_READY       : std_logic := '0';
   signal vram_BURSTCNT         : std_logic_vector(7 downto 0);
   signal vram_ADDR             : std_logic_vector(27 downto 0);
   signal vram_DIN              : std_logic_vector(63 downto 0);
   signal vram_BE               : std_logic_vector(7 downto 0);
   signal vram_WE               : std_logic;
   signal vram_RD               : std_logic;

   signal hblank_tmr            : std_logic;
   signal vblank_tmr            : std_logic;
   signal dotclock              : std_logic;

   signal video_hsync           : std_logic;
   signal video_vsync           : std_logic;
   signal video_hblank          : std_logic;
   signal video_vblank          : std_logic;
   signal video_DisplayWidth    : unsigned(10 downto 0);
   signal video_DisplayHeight   : unsigned(9 downto 0);
   signal video_DisplayOffsetX  : unsigned(9 downto 0);
   signal video_DisplayOffsetY  : unsigned(8 downto 0);
   signal video_ce              : std_logic;
   signal video_interlace       : std_logic;
   signal video_r               : std_logic_vector(7 downto 0);
   signal video_g               : std_logic_vector(7 downto 0);
   signal video_b               : std_logic_vector(7 downto 0);
   signal video_isPal           : std_logic;
   signal video_fbmode          : std_logic;
   signal video_fb24            : std_logic;
   signal video_hResMode        : std_logic_vector(2 downto 0);
   signal video_frameindex      : std_logic_vector(3 downto 0);

   signal export_gtm            : unsigned(11 downto 0);
   signal export_line           : unsigned(11 downto 0);
   signal export_gpus           : unsigned(31 downto 0);
   signal export_gobj           : unsigned(15 downto 0);

   signal SS_DataRead_GPU       : std_logic_vector(31 downto 0);
   signal SS_DataRead_Timing    : std_logic_vector(31 downto 0);
   signal SS_Idle               : std_logic;

   -- Behavioral 2 MB 64-bit VRAM (262,144 x 64-bit words = 2,097,152 bytes)
   constant VRAM_WORDS          : natural := 262144;

   type t_vram_store is protected
      procedure write_word64(widx : natural; din : std_logic_vector(63 downto 0); be : std_logic_vector(7 downto 0));
      impure function read_word64(widx : natural) return std_logic_vector;
      impure function read_pixel16(px : natural; py : natural) return std_logic_vector;
   end protected;

   type t_vram_store is protected body
      type mem_bv64_t is array (0 to VRAM_WORDS - 1) of bit_vector(63 downto 0);
      variable mem : mem_bv64_t := (others => (others => '0'));

      procedure write_word64(widx : natural; din : std_logic_vector(63 downto 0); be : std_logic_vector(7 downto 0)) is
         variable cur : bit_vector(63 downto 0);
         variable d_b : bit_vector(63 downto 0);
      begin
         cur := mem(widx mod VRAM_WORDS);
         d_b := to_bitvector(din);
         for b in 0 to 7 loop
            if be(b) = '1' then
               cur(b * 8 + 7 downto b * 8) := d_b(b * 8 + 7 downto b * 8);
            end if;
         end loop;
         mem(widx mod VRAM_WORDS) := cur;
      end procedure;

      impure function read_word64(widx : natural) return std_logic_vector is
      begin
         return to_stdlogicvector(mem(widx mod VRAM_WORDS));
      end function;

      impure function read_pixel16(px : natural; py : natural) return std_logic_vector is
         variable widx : natural;
         variable lane : natural;
         variable word : std_logic_vector(63 downto 0);
      begin
         widx := (py mod 1024) * 256 + ((px mod 1024) / 4);
         lane := (px mod 1024) mod 4;
         word := to_stdlogicvector(mem(widx));
         return word(lane * 16 + 15 downto lane * 16);
      end function;
   end protected body;

   shared variable vram_store   : t_vram_store;
   signal vram_upper_scan_seen  : std_logic := '0';

   -- Continuous video_ce runt-pulse detector
   signal ce_gap_count          : integer := 100;
   signal ce_runt_detected      : std_logic := '0';

   impure function get_vram_pixel(px : natural; py : natural) return std_logic_vector is
   begin
      return vram_store.read_pixel16(px, py);
   end function;

   pure function clut_entry_color(idx : natural) return std_logic_vector is
      variable r5 : unsigned(4 downto 0);
      variable g5 : unsigned(4 downto 0);
      variable b5 : unsigned(4 downto 0);
   begin
      r5 := to_unsigned((idx * 3 + 1) mod 32, 5);
      g5 := to_unsigned((idx * 5 + 2) mod 32, 5);
      b5 := to_unsigned((idx * 7 + 4) mod 32, 5);
      return '0' & std_logic_vector(b5) & std_logic_vector(g5) & std_logic_vector(r5);
   end function;

begin

   -- 100.000 MHz clk2x and synchronous 50.000 MHz clk1x (coincident rising edges, matching pll_sys 0 ps phase)
   p_clk2x : process
   begin
      while not sim_done loop
         clk2x <= '1';
         wait for T_CLK2X / 2;
         clk2x <= '0';
         wait for T_CLK2X / 2;
      end loop;
      wait;
   end process;

   p_clk1x : process
   begin
      while not sim_done loop
         clk1x <= '1';
         wait for T_CLK1X / 2;
         clk1x <= '0';
         wait for T_CLK1X / 2;
      end loop;
      wait;
   end process;

   -- 53.693175 MHz asynchronous CXD8654Q VCLKN video clock
   p_clkvid : process
   begin
      while not sim_done loop
         clkvid <= '0';
         wait for T_CLKVID / 2;
         clkvid <= '1';
         wait for T_CLKVID / 2;
      end loop;
      wait;
   end process;

   process (clk1x)
   begin
      if rising_edge(clk1x) then
         clk1xToggle <= not clk1xToggle;
      end if;
   end process;

   process (clk2x)
   begin
      if rising_edge(clk2x) then
         clk1xToggle2x <= clk1xToggle;
         clk2xIndex    <= '0';
         if clk1xToggle2x = clk1xToggle then
            clk2xIndex <= '1';
         end if;
      end if;
   end process;

   -- DUT: Sony CXD8654Q Type-2 GPU
   dut : entity work.gpu
      port map (
         clk1x                 => clk1x,
         clk2x                 => clk2x,
         clk2xIndex            => clk2xIndex,
         clkvid                => clkvid,
         ce                    => '1',
         reset                 => reset,

         allowunpause          => allowunpause,
         savestate_busy        => '0',
         system_paused         => '0',

         ditherOff             => '0',
         interlaced480pHack    => '0',
         REPRODUCIBLEGPUTIMING => '0',
         videoout_on           => '1',
         isPal                 => '0',
         pal60                 => '0',
         fpscountOn            => '0',
         noTexture             => '0',
         textureFilter         => "00",
         textureFilterStrength => "00",
         textureFilter2DOff    => '0',
         dither24              => '0',
         render24              => '0',
         drawSlow              => '0',
         debugmodeOn           => '0',
         syncVideoOut          => '0',
         syncInterlace         => '0',
         rotate180             => '0',
         fixedVBlank           => '0',
         vCrop                 => "00",
         hCrop                 => '0',

         oldGPU                => '0',

         Gun1CrosshairOn       => '0',
         Gun1X                 => (others => '0'),
         Gun1Y_scanlines       => (others => '0'),
         Gun1offscreen         => '1',
         Gun1IRQ10             => Gun1IRQ10,

         Gun2CrosshairOn       => '0',
         Gun2X                 => (others => '0'),
         Gun2Y_scanlines       => (others => '0'),
         Gun2offscreen         => '1',
         Gun2IRQ10             => Gun2IRQ10,

         cdSlow                => '0',

         errorOn               => '0',
         errorEna              => '0',
         errorCode             => (others => '0'),

         LBAOn                 => '0',
         LBAdisplay            => (others => '0'),

         errorLINE             => errorLINE,
         errorRECT             => errorRECT,
         errorPOLY             => errorPOLY,
         errorGPU              => errorGPU,
         errorMASK             => errorMASK,
         errorFIFO             => errorFIFO,

         bus_addr              => bus_addr,
         bus_dataWrite         => bus_dataWrite,
         bus_read              => bus_read,
         bus_write             => bus_write,
         bus_dataRead          => bus_dataRead,
         bus_stall             => bus_stall,

         dmaOn                 => '0',
         gpu_dmaRequest        => gpu_dmaRequest,
         gpu_dmaDrawActive     => gpu_dmaDrawActive,
         DMA_GPU_waiting       => '0',
         DMA_GPU_writeEna      => '0',
         DMA_GPU_readEna       => '0',
         DMA_GPU_write         => (others => '0'),
         DMA_GPU_read          => DMA_GPU_read,

         irq_VBLANK            => irq_VBLANK,
         irq_GPU               => irq_GPU,

         vram_pause            => '0',
         vram_paused           => vram_paused,
         vram_BUSY             => vram_BUSY,
         vram_DOUT             => vram_DOUT,
         vram_DOUT_READY       => vram_DOUT_READY,
         vram_BURSTCNT         => vram_BURSTCNT,
         vram_ADDR             => vram_ADDR,
         vram_DIN              => vram_DIN,
         vram_BE               => vram_BE,
         vram_WE               => vram_WE,
         vram_RD               => vram_RD,

         hblank_tmr            => hblank_tmr,
         vblank_tmr            => vblank_tmr,
         dotclock              => dotclock,

         video_hsync           => video_hsync,
         video_vsync           => video_vsync,
         video_hblank          => video_hblank,
         video_vblank          => video_vblank,
         video_DisplayWidth    => video_DisplayWidth,
         video_DisplayHeight   => video_DisplayHeight,
         video_DisplayOffsetX  => video_DisplayOffsetX,
         video_DisplayOffsetY  => video_DisplayOffsetY,
         video_ce              => video_ce,
         video_interlace       => video_interlace,
         video_r               => video_r,
         video_g               => video_g,
         video_b               => video_b,
         video_isPal           => video_isPal,
         video_fbmode          => video_fbmode,
         video_fb24            => video_fb24,
         video_hResMode        => video_hResMode,
         video_frameindex      => video_frameindex,

         export_gtm            => export_gtm,
         export_line           => export_line,
         export_gpus           => export_gpus,
         export_gobj           => export_gobj,

         loading_savestate     => '0',
         SS_reset              => SS_reset,
         SS_DataWrite          => (others => '0'),
         SS_Adr                => (others => '0'),
         SS_wren_GPU           => '0',
         SS_wren_Timing        => '0',
         SS_rden_GPU           => '0',
         SS_rden_Timing        => '0',
         SS_DataRead_GPU       => SS_DataRead_GPU,
         SS_DataRead_Timing    => SS_DataRead_Timing,
         SS_Idle               => SS_Idle
      );

   -- Behavioral 2 MB 64-bit VRAM slave (checks upper bits vram_ADDR[27:21] = 0 and byte alignment [2:0] = 0)
   p_vram : process (clk2x)
      variable rd_active : boolean := false;
      variable rd_addr   : natural := 0;
      variable rd_rem    : natural := 0;
      variable wr_idx    : natural := 0;
   begin
      if rising_edge(clk2x) then
         vram_DOUT_READY <= '0';

         if reset = '1' then
            rd_active := false;
            rd_rem    := 0;
            vram_BUSY <= '0';
         else
            if rd_active then
               vram_DOUT       <= vram_store.read_word64(rd_addr);
               vram_DOUT_READY <= '1';
               rd_addr         := (rd_addr + 1) mod VRAM_WORDS;
               if rd_rem <= 1 then
                  rd_active := false;
                  rd_rem    := 0;
                  vram_BUSY <= '0';
               else
                  rd_rem    := rd_rem - 1;
                  vram_BUSY <= '1';
               end if;
            else
               if vram_WE = '1' then
                  assert vram_ADDR(27 downto 21) = "0000000"
                     report "VRAM write address bits [27:21] non-zero: " & to_hstring(vram_ADDR)
                     severity failure;
                  assert vram_ADDR(2 downto 0) = "000"
                     report "VRAM write address bits [2:0] unaligned: " & to_hstring(vram_ADDR)
                     severity failure;
                  wr_idx := to_integer(unsigned(vram_ADDR(20 downto 3)));
                  vram_store.write_word64(wr_idx, vram_DIN, vram_BE);
               elsif vram_RD = '1' then
                  assert vram_ADDR(27 downto 21) = "0000000"
                     report "VRAM read address bits [27:21] non-zero: " & to_hstring(vram_ADDR)
                     severity failure;
                  assert vram_ADDR(2 downto 0) = "000"
                     report "VRAM read address bits [2:0] unaligned: " & to_hstring(vram_ADDR)
                     severity failure;
                  if unsigned(vram_ADDR(20 downto 11)) >= 512 then
                     vram_upper_scan_seen <= '1';
                  end if;
                  rd_addr := to_integer(unsigned(vram_ADDR(20 downto 3)));
                  rd_rem  := to_integer(unsigned(vram_BURSTCNT));
                  if rd_rem = 0 then
                     rd_rem := 1;
                  end if;
                  rd_active := true;
                  vram_BUSY <= '1';
               end if;
            end if;
         end if;
      end if;
   end process;

   -- Continuous runt-pulse monitor on video_ce (min valid period is /4 = 4 clkvid clocks)
   p_ce_monitor : process (clkvid)
   begin
      if rising_edge(clkvid) then
         if reset = '1' then
            ce_gap_count     <= 100;
            ce_runt_detected <= '0';
         else
            if video_ce = '1' then
               if ce_gap_count < 4 then
                  ce_runt_detected <= '1';
               end if;
               ce_gap_count <= 1;
            else
               ce_gap_count <= ce_gap_count + 1;
            end if;
         end if;
      end if;
   end process;

   -- Main self-checking verification sequence
   p_main : process
      procedure wait_clk1x(n : natural) is
      begin
         for i in 1 to n loop
            wait until rising_edge(clk1x);
         end loop;
      end procedure;

      procedure bus_wr(addr : natural; data : std_logic_vector(31 downto 0)) is
      begin
         wait until rising_edge(clk1x);
         bus_addr      <= to_unsigned(addr, 4);
         bus_dataWrite <= data;
         bus_write     <= '1';
         wait until rising_edge(clk1x);
         bus_write     <= '0';
         bus_dataWrite <= (others => '0');
      end procedure;

      procedure gp0_wr(data : std_logic_vector(31 downto 0)) is
      begin
         bus_wr(0, data);
      end procedure;

      procedure gp1_wr(data : std_logic_vector(31 downto 0)) is
      begin
         bus_wr(4, data);
      end procedure;

      procedure bus_rd(addr : natural; variable rdata : out std_logic_vector(31 downto 0)) is
      begin
         wait until rising_edge(clk1x);
         bus_addr <= to_unsigned(addr, 4);
         bus_read <= '1';
         wait until rising_edge(clk1x);
         bus_read <= '0';
         wait for 1 ns;
         while bus_stall = '1' loop
            wait until rising_edge(clk1x);
            wait for 1 ns;
         end loop;
         rdata := bus_dataRead;
      end procedure;

      procedure gpustat_rd(variable rdata : out std_logic_vector(31 downto 0)) is
      begin
         bus_rd(4, rdata);
      end procedure;

      procedure gpuread_rd(variable rdata : out std_logic_vector(31 downto 0)) is
      begin
         bus_rd(0, rdata);
      end procedure;

      procedure wait_gpu_idle is
         variable st      : std_logic_vector(31 downto 0);
         variable retries : natural := 0;
      begin
         wait_clk1x(4);
         loop
            gpustat_rd(st);
            exit when st(26) = '1' and SS_Idle = '1';
            retries := retries + 1;
            assert retries < 200000
               report "Timeout waiting for GPU idle, GPUSTAT=" & to_hstring(st)
               severity failure;
            wait_clk1x(2);
         end loop;
         wait_clk1x(4);
      end procedure;

      procedure check_eq32(got : std_logic_vector(31 downto 0); exp : std_logic_vector(31 downto 0); msg : string) is
      begin
         assert got = exp
            report "FAIL [" & msg & "]: got 0x" & to_hstring(got) & ", expected 0x" & to_hstring(exp)
            severity failure;
      end procedure;

      procedure check_eq16(got : std_logic_vector(15 downto 0); exp : std_logic_vector(15 downto 0); msg : string) is
      begin
         assert got = exp
            report "FAIL [" & msg & "]: got 0x" & to_hstring(got) & ", expected 0x" & to_hstring(exp)
            severity failure;
      end procedure;

      procedure verify_video_mode(
         mode_cmd     : std_logic_vector(31 downto 0);
         exp_div      : integer;
         exp_width    : natural;
         exp_hresmode : std_logic_vector(2 downto 0);
         mode_label   : string
      ) is
         variable timeout_vid : natural;
         variable prev_ce_cyc : integer;
         variable cyc         : integer;
         variable ce_samples  : natural;
      begin
         gp1_wr(mode_cmd);
         wait_clk1x(16);

         -- Wait for next HSync start, then measure active-line video_ce intervals
         timeout_vid := 0;
         while video_hsync = '1' loop
            wait until rising_edge(clkvid);
         end loop;
         while video_hsync = '0' loop
            wait until rising_edge(clkvid);
            timeout_vid := timeout_vid + 1;
            assert timeout_vid < 20000 report "Timeout waiting for HSync in " & mode_label severity failure;
         end loop;

         -- Wait for active scanline (hblank = 0)
         timeout_vid := 0;
         while video_hblank = '1' loop
            wait until rising_edge(clkvid);
            timeout_vid := timeout_vid + 1;
            assert timeout_vid < 1000000 report "Timeout waiting for active HBlank=0 in " & mode_label severity failure;
         end loop;

         assert to_integer(video_DisplayWidth) = exp_width
            report "FAIL [" & mode_label & " DisplayWidth]: got " & integer'image(to_integer(video_DisplayWidth)) &
                   ", expected " & integer'image(exp_width)
            severity failure;
         assert video_hResMode = exp_hresmode
            report "FAIL [" & mode_label & " hResMode]: got " & to_string(video_hResMode) &
                   ", expected " & to_string(exp_hresmode)
            severity failure;

         cyc         := 0;
         prev_ce_cyc := -1;
         ce_samples  := 0;
         while video_hblank = '0' and ce_samples < 40 loop
            wait until rising_edge(clkvid);
            cyc := cyc + 1;
            if video_ce = '1' and video_hblank = '0' then
               if prev_ce_cyc >= 0 then
                  assert (cyc - prev_ce_cyc) = exp_div
                     report "FAIL [" & mode_label & " video_ce period]: got " &
                            integer'image(cyc - prev_ce_cyc) & ", expected " & integer'image(exp_div)
                     severity failure;
                  ce_samples := ce_samples + 1;
               end if;
               prev_ce_cyc := cyc;
            end if;
         end loop;

         assert ce_samples >= 20
            report "FAIL [" & mode_label & "]: insufficient active video_ce samples (" &
                   integer'image(ce_samples) & ")"
            severity failure;
      end procedure;

      variable reg32       : std_logic_vector(31 downto 0);
      variable st32        : std_logic_vector(31 downto 0);
      variable word_lo     : std_logic_vector(15 downto 0);
      variable word_hi     : std_logic_vector(15 downto 0);
      variable tex_row0    : std_logic_vector(31 downto 0);
      variable tex_row1    : std_logic_vector(31 downto 0);
      variable tex_row2    : std_logic_vector(31 downto 0);
      variable tex_row3    : std_logic_vector(31 downto 0);
      variable hs_prev     : std_logic;
      variable line_cycles : integer;
      variable last_period : integer;
      variable line_idx    : natural;
      variable timeout_cnt : natural;
      variable nonblack_px : natural;
      variable dot_prev    : std_logic;
      variable hb_prev     : std_logic;
      variable dot_ticks   : natural;
      variable odd_seen0   : std_logic;
      variable odd_seen1   : std_logic;

   begin
      -- ----------------------------------------------------------------------
      -- Cold Reset & Savestate Default Timing Initialization
      -- ----------------------------------------------------------------------
      reset    <= '1';
      SS_reset <= '1';
      wait_clk1x(6);
      SS_reset <= '0';
      wait_clk1x(6);
      reset    <= '0';
      wait_clk1x(16);

      -- ----------------------------------------------------------------------
      -- TEST 1: GP1(00h) Reset, GP1(09h), GP0(E2/E3/E4/E5) 2 MB Coordinates,
      --         and Type-2 4-bit GP1(10h) GPUREAD Info Readback
      -- ----------------------------------------------------------------------
      report "TEST 1: GP1(00h), GP1(09h), GP0(E2..E5), and Type-2 4-bit GP1(10h) readback";

      gp1_wr(x"00000000"); -- GP1(00h) soft reset
      wait_clk1x(12);
      gpustat_rd(st32);
      assert st32(23) = '1' report "Expected DisplayDisable=1 after GP1(00h)" severity failure;
      assert st32(15) = '0' report "Expected GPUSTAT[15]=0 after GP1(00h)" severity failure;

      gp1_wr(x"09000001"); -- GP1(09h) ZN-2 startup latch
      wait_clk1x(4);
      assert (errorGPU or errorFIFO or errorLINE or errorRECT or errorPOLY) = '0'
         report "Unexpected GPU error flag after GP1(09h)" severity failure;

      -- Program 20-bit E2/E3/E4 (with Y > 511) and 22-bit signed E5
      gp0_wr(x"E20ABCDE"); -- Texture window = 0xABCDE
      gp0_wr(x"E3089864"); -- Top-left: X=100 (0x064), Y=550 (0x226) -> 0x89864
      gp0_wr(x"E40EDB84"); -- Bottom-right: X=900 (0x384), Y=950 (0x3B6) -> 0xEDB84
      gp0_wr(x"E512C600"); -- Draw offset: X=-512 (0x600), Y=+600 (0x258) -> 0x12C600
      wait_gpu_idle;

      gp1_wr(x"10000002");
      gpuread_rd(reg32);
      check_eq32(reg32, x"000ABCDE", "GP1(10h)[2] Texture Window");

      gp1_wr(x"10000003");
      gpuread_rd(reg32);
      check_eq32(reg32, x"00089864", "GP1(10h)[3] Draw Area Top-Left 20-bit (100, 550)");

      gp1_wr(x"10000004");
      gpuread_rd(reg32);
      check_eq32(reg32, x"000EDB84", "GP1(10h)[4] Draw Area Bottom-Right 20-bit (900, 950)");

      gp1_wr(x"10000005");
      gpuread_rd(reg32);
      check_eq32(reg32, x"0012C600", "GP1(10h)[5] Draw Offset 22-bit (-512, +600)");

      gp1_wr(x"10000007");
      gpuread_rd(reg32);
      check_eq32(reg32, x"00000002", "GP1(10h)[7] Type-2 GPU Version 0x00000002");

      gp1_wr(x"10000008");
      gpuread_rd(reg32);
      check_eq32(reg32, x"00000000", "GP1(10h)[8] Zero Readback");

      -- Set GPUREAD latch to non-zero index 3, then test index 0xF (must leave GPUREAD unchanged!)
      gp1_wr(x"10000003");
      gpuread_rd(reg32);
      check_eq32(reg32, x"00089864", "GP1(10h)[3] Preload before 0xF check");

      gp1_wr(x"1000000F");
      gpuread_rd(reg32);
      check_eq32(reg32, x"00089864", "GP1(10h)[0xF] Unchanged 4-bit decode (no alias to 0x7)");

      gp1_wr(x"10000000");
      gpuread_rd(reg32);
      check_eq32(reg32, x"00089864", "GP1(10h)[0x0] Unchanged");

      -- Verify GP1(00h) resets drawingArea Top-Left/Bottom-Right and Offset back to 0
      gp1_wr(x"00000000");
      wait_clk1x(12);
      gp1_wr(x"10000003");
      gpuread_rd(reg32);
      check_eq32(reg32, x"00000000", "GP1(00h) resets Draw Area Top-Left");
      gp1_wr(x"10000004");
      gpuread_rd(reg32);
      check_eq32(reg32, x"00000000", "GP1(00h) resets Draw Area Bottom-Right");
      gp1_wr(x"10000005");
      gpuread_rd(reg32);
      check_eq32(reg32, x"00000000", "GP1(00h) resets Draw Offset");

      -- Enable full 1024x1024 2 MB drawing canvas
      gp0_wr(x"E2000000");
      gp0_wr(x"E3000000");
      gp0_wr(x"E40FFFFF"); -- (X2=1023, Y2=1023)
      gp0_wr(x"E5000000");
      gp0_wr(x"E6000000");
      wait_gpu_idle;

      -- ----------------------------------------------------------------------
      -- TEST 2: Upper-VRAM (Y=600..800) GP0(02h) Fill, GP0(A0h) CPU->VRAM
      --         Texture & CLUT Upload at Y=768, Modulo-1024 Wrap, & GP0(C0h) Readback
      -- ----------------------------------------------------------------------
      report "TEST 2: Upper-VRAM GP0(02h) fill, GP0(A0h) upload at Y=768, and GP0(C0h) readback";

      -- Fill X=32..63, Y=600..799 (W=32, H=200) with BGR24 0x50A0F8 -> BGR555 0x2A9F
      gp0_wr(x"0250A0F8");
      gp0_wr(x"02580020"); -- Y=600 (0x0258), X=32 (0x0020)
      gp0_wr(x"00C80020"); -- H=200 (0x00C8), W=32 (0x0020)
      wait_gpu_idle;

      check_eq16(get_vram_pixel(32, 600), x"2A9F", "GP0(02h) Fill top-left (32, 600)");
      check_eq16(get_vram_pixel(63, 799), x"2A9F", "GP0(02h) Fill bottom-right (63, 799)");
      check_eq16(get_vram_pixel(32, 800), x"0000", "GP0(02h) Fill boundary Y=800 untouched");
      check_eq16(get_vram_pixel(32, 88),  x"0000", "GP0(02h) No 1 MB wrap alias at Y=600-512=88");

      -- Seed lower VRAM (X=128, Y=256) with poison pattern to detect any 1 MB texture/CLUT aliasing
      gp0_wr(x"02FF00FF");
      gp0_wr(x"01000080"); -- Y=256, X=128
      gp0_wr(x"00100100"); -- H=16, W=256
      wait_gpu_idle;

      -- Upload 16-color CLUT via GP0(A0h) at (X=256, Y=768), W=16, H=1 (8 x 32-bit words)
      gp0_wr(x"A0000000");
      gp0_wr(x"03000100"); -- Y=768 (0x0300), X=256 (0x0100)
      gp0_wr(x"00010010"); -- H=1, W=16
      for i in 0 to 7 loop
         word_lo := clut_entry_color(i * 2);
         word_hi := clut_entry_color(i * 2 + 1);
         gp0_wr(word_hi & word_lo);
      end loop;
      wait_gpu_idle;

      -- Upload 4x4 4bpp texture via GP0(A0h) at Texture Page (tx=2 -> X=128, ty=768 -> Y=768)
      -- W=2 halfwords (8 texels stride, first halfword holds U=0..3), H=4 rows (Y=768..771)
      tex_row0 := x"00003210"; -- V=0: U0=0, U1=1, U2=2, U3=3
      tex_row1 := x"00007654"; -- V=1: U0=4, U1=5, U2=6, U3=7
      tex_row2 := x"0000BA98"; -- V=2: U0=8, U1=9, U2=10, U3=11
      tex_row3 := x"0000FEDC"; -- V=3: U0=12, U1=13, U2=14, U3=15

      gp0_wr(x"A0000000");
      gp0_wr(x"03000080"); -- Y=768 (0x0300), X=128 (0x0080)
      gp0_wr(x"00040002"); -- H=4, W=2
      gp0_wr(tex_row0);
      gp0_wr(tex_row1);
      gp0_wr(tex_row2);
      gp0_wr(tex_row3);
      wait_gpu_idle;

      -- Verify GP0(C0h) VRAM->CPU readback of CLUT at (X=256, Y=768)
      gp0_wr(x"C0000000");
      gp0_wr(x"03000100");
      gp0_wr(x"00010010");
      wait_clk1x(6);
      loop
         gpustat_rd(st32);
         exit when st32(27) = '1';
      end loop;
      for i in 0 to 7 loop
         word_lo := clut_entry_color(i * 2);
         word_hi := clut_entry_color(i * 2 + 1);
         gpuread_rd(reg32);
         check_eq32(reg32, word_hi & word_lo, "GP0(C0h) CLUT readback word " & integer'image(i));
      end loop;
      wait_gpu_idle;

      -- Verify GP0(C0h) VRAM->CPU readback of texture at (X=128, Y=768)
      gp0_wr(x"C0000000");
      gp0_wr(x"03000080");
      gp0_wr(x"00040002");
      wait_clk1x(6);
      loop
         gpustat_rd(st32);
         exit when st32(27) = '1';
      end loop;
      gpuread_rd(reg32); check_eq32(reg32, tex_row0, "GP0(C0h) Texture row Y=768");
      gpuread_rd(reg32); check_eq32(reg32, tex_row1, "GP0(C0h) Texture row Y=769");
      gpuread_rd(reg32); check_eq32(reg32, tex_row2, "GP0(C0h) Texture row Y=770");
      gpuread_rd(reg32); check_eq32(reg32, tex_row3, "GP0(C0h) Texture row Y=771");
      wait_gpu_idle;

      -- Verify Y wrap modulo 1024 on GP0(A0h) across Y=1023 -> Y=0
      gp0_wr(x"A0000000");
      gp0_wr(x"03FF0200"); -- Y=1023 (0x03FF), X=512 (0x0200)
      gp0_wr(x"00020002"); -- H=2, W=2
      gp0_wr(x"56781234"); -- written to Y=1023
      gp0_wr(x"DEF09ABC"); -- wraps mod 1024 to Y=0
      wait_gpu_idle;
      check_eq16(get_vram_pixel(512, 1023), x"1234", "GP0(A0h) Y=1023 pixel 0");
      check_eq16(get_vram_pixel(512, 0),    x"9ABC", "GP0(A0h) Y=1024 wraps mod 1024 to Y=0");
      check_eq16(get_vram_pixel(512, 512),  x"0000", "GP0(A0h) Y=1024 did not wrap mod 512 to Y=512");

      -- Verify GP0(40h) monochrome line spanning dy=650 (>512) into upper VRAM (X=700, Y=200..850)
      gp0_wr(x"4000FF00"); -- Pure green BGR24 0x00FF00 -> BGR555 0x03E0
      gp0_wr(x"00C802BC"); -- V0: Y=200 (0x00C8), X=700 (0x02BC)
      gp0_wr(x"035202BC"); -- V1: Y=850 (0x0352), X=700 (0x02BC)
      wait_gpu_idle;
      check_eq16(get_vram_pixel(700, 200), x"03E0", "GP0(40h) Tall line start (700, 200)");
      check_eq16(get_vram_pixel(700, 850), x"03E0", "GP0(40h) Tall line end in upper VRAM (700, 850)");

      -- ----------------------------------------------------------------------
      -- TEST 3: Textured Polygon Sampling from Y=768 (tpage bit 11=1, bit 4=1)
      --         into Y=512 Framebuffer & Live GPUSTAT[15] + GPUSTAT[8:0] Sync
      -- ----------------------------------------------------------------------
      report "TEST 3: Textured polygon Y=768 -> Y=512 and live GPUSTAT[15]/[8:0] sync";

      -- Clear E1 draw mode to 0 first and confirm GPUSTAT[15]=0, GPUSTAT[8:0]=0
      gp0_wr(x"E1000000");
      gp0_wr(x"01000000"); -- GP0(01h) invalidate texture/CLUT cache
      wait_gpu_idle;
      gpustat_rd(st32);
      assert st32(15) = '0' and st32(8 downto 0) = "000000000"
         report "Expected cleared texpage bits before polygon, got " & to_hstring(st32)
         severity failure;

      -- Clear target framebuffer region (X=0..63, Y=512..543) to black
      gp0_wr(x"02000000");
      gp0_wr(x"02000000"); -- Y=512, X=0
      gp0_wr(x"00200040"); -- H=32, W=64
      wait_gpu_idle;

      -- GP0(2Dh) opaque raw-textured 4-point polygon at X=16..20, Y=512..516
      -- CLUT at (256, 768) -> clut = (768 << 6) | 16 = 0xC010 (bit 15 = 1!)
      -- TPAGE: bit 11=1 (+512), colors=00 (4bpp), semi=10, bit 4=1 (+256), tx=2 (X=128) -> 0x0852
      gp0_wr(x"2D808080");
      gp0_wr(x"02000010"); -- V0: (X=16, Y=512)
      gp0_wr(x"C0100000"); -- CLUT=0xC010, V=0, U=0
      gp0_wr(x"02000014"); -- V1: (X=20, Y=512)
      gp0_wr(x"08520004"); -- TPAGE=0x0852, V=0, U=4
      gp0_wr(x"02040010"); -- V2: (X=16, Y=516)
      gp0_wr(x"00000400"); -- V=4, U=0
      gp0_wr(x"02040014"); -- V3: (X=20, Y=516)
      gp0_wr(x"00000404"); -- V=4, U=4
      wait_gpu_idle;

      -- Verify GPUSTAT[15] and GPUSTAT[8:0] updated live from polygon tpage without GP0(E1h)!
      gpustat_rd(st32);
      assert st32(15) = '1'
         report "FAIL [Live Polygon GPUSTAT[15]]: expected 1, got 0 (GPUSTAT=0x" & to_hstring(st32) & ")"
         severity failure;
      assert st32(8 downto 0) = "001010010"
         report "FAIL [Live Polygon GPUSTAT[8:0]]: expected 001010010 (0x052), got " & to_string(st32(8 downto 0))
         severity failure;

      -- Verify all 16 rendered pixels at (16+u, 512+v) match CLUT[v*4 + u] from Y=768
      for vy in 0 to 3 loop
         for ux in 0 to 3 loop
            check_eq16(
               get_vram_pixel(16 + ux, 512 + vy),
               clut_entry_color(vy * 4 + ux),
               "Polygon pixel (" & integer'image(16 + ux) & "," & integer'image(512 + vy) & ")"
            );
         end loop;
      end loop;

      -- Verify GP0(80h) VRAM->VRAM copy from (16, 512) to (200, 1022) W=4, H=4 wrapping mod 1024 to Y=0,1
      gp0_wr(x"80000000");
      gp0_wr(x"02000010"); -- Src: Y=512 (0x0200), X=16 (0x0010)
      gp0_wr(x"03FE00C8"); -- Dst: Y=1022 (0x03FE), X=200 (0x00C8)
      gp0_wr(x"00040004"); -- H=4, W=4
      wait_gpu_idle;
      for vy in 0 to 3 loop
         for ux in 0 to 3 loop
            check_eq16(
               get_vram_pixel(200 + ux, (1022 + vy) mod 1024),
               clut_entry_color(vy * 4 + ux),
               "GP0(80h) mod-1024 wrap pixel (" & integer'image(200 + ux) & "," & integer'image((1022 + vy) mod 1024) & ")"
            );
         end loop;
      end loop;

      -- ----------------------------------------------------------------------
      -- TEST 4: Textured Rectangle Rendering with GP0(E1h) ix=1, iy=1 (Bits 12 & 13)
      --         and Left/Top Clipping Delta Subtraction
      -- ----------------------------------------------------------------------
      report "TEST 4: Textured rectangle X/Y mirror flip (GP0(E1h) bits 12 & 13)";

      -- Set GP0(E1h) with tpage=0x0852, rect_flip_x=1 (bit 12), rect_flip_y=1 (bit 13) -> 0x3852
      gp0_wr(x"E1003852");
      wait_gpu_idle;

      -- GP0(65h) variable-sized raw-textured rectangle at (X=32, Y=520), W=4, H=4, starting at (U0=3, V0=3)
      gp0_wr(x"65808080");
      gp0_wr(x"02080020"); -- Y=520, X=32
      gp0_wr(x"C0100303"); -- CLUT=0xC010, V0=3, U0=3
      gp0_wr(x"00040004"); -- H=4, W=4
      wait_gpu_idle;

      for dy in 0 to 3 loop
         for dx in 0 to 3 loop
            check_eq16(
               get_vram_pixel(32 + dx, 520 + dy),
               clut_entry_color((3 - dy) * 4 + (3 - dx)),
               "Flipped rect pixel (" & integer'image(32 + dx) & "," & integer'image(520 + dy) & ")"
            );
         end loop;
      end loop;

      -- Left/Top clipped flipped rectangle: clip Top-Left=(41, 521), draw at (40, 520) -> clip_dx=1, clip_dy=1
      gp0_wr(x"E3082429"); -- Top=521 (0x209 << 10 = 0x82400), Left=41 (0x029) -> 0x82429
      gp0_wr(x"65808080");
      gp0_wr(x"02080028"); -- Y=520, X=40
      gp0_wr(x"C0100303"); -- CLUT=0xC010, V0=3, U0=3
      gp0_wr(x"00040004"); -- H=4, W=4
      wait_gpu_idle;

      check_eq16(get_vram_pixel(40, 520), x"0000", "Clipped flipped rect outside (40,520) untouched");
      for dy in 1 to 3 loop
         for dx in 1 to 3 loop
            check_eq16(
               get_vram_pixel(40 + dx, 520 + dy),
               clut_entry_color((3 - dy) * 4 + (3 - dx)),
               "Clipped flipped rect pixel (" & integer'image(40 + dx) & "," & integer'image(520 + dy) & ")"
            );
         end loop;
      end loop;

      -- Restore full draw area
      gp0_wr(x"E3000000");
      wait_gpu_idle;

      -- ----------------------------------------------------------------------
      -- TEST 5: 53.693175 MHz Scanout Alternating 3412 / 3413 Clocks/Line,
      --         Upper-VRAM (Y=512) GP1(05h) Scanout, & Dynamic GP1(08h) Modes
      -- ----------------------------------------------------------------------
      report "TEST 5: 53.693175 MHz 3412/3413 alternating scanlines & dynamic 256/320/640/512 video_ce";

      -- Enable display and point GP1(05h) Display Start at (X=16, Y=512) where our textured quad lives!
      -- Y=512 -> (512 << 10) | 16 = 0x80010
      gp1_wr(x"05080010");
      gp1_wr(x"03000000"); -- Display on (DisplayDisable = 0)
      gp1_wr(x"08000000"); -- 256x240p NTSC
      wait_clk1x(20);

      -- Measure 8 consecutive HSync rising-edge periods in clkvid cycles; verify strict 3412 / 3413 alternation
      hs_prev     := video_hsync;
      line_cycles := 0;
      last_period := 0;
      line_idx    := 0;
      timeout_cnt := 0;

      while line_idx < 9 loop
         wait until rising_edge(clkvid);
         timeout_cnt := timeout_cnt + 1;
         assert timeout_cnt < 50000 report "Timeout waiting for HSync edges" severity failure;
         line_cycles := line_cycles + 1;

         if video_hsync = '1' and hs_prev = '0' then
            if line_idx > 0 then
               assert (line_cycles = 3412 or line_cycles = 3413)
                  report "FAIL [HSync period]: got " & integer'image(line_cycles) &
                         " clkvid clocks (expected 3412 or 3413)"
                  severity failure;
               if line_idx > 1 then
                  assert (line_cycles + last_period) = 6825
                     report "FAIL [HSync alternation]: consecutive periods " &
                            integer'image(last_period) & " and " & integer'image(line_cycles) &
                            " did not alternate 3412/3413"
                     severity failure;
               end if;
               last_period := line_cycles;
            end if;
            line_cycles := 0;
            line_idx    := line_idx + 1;
         end if;
         hs_prev := video_hsync;
      end loop;

      -- Verify RayCrisis dynamic GP1(08h) horizontal mode switch sequence:
      -- 0x00 (256, /10) -> 0x01 (320, /8) -> 0x03 (640, /4) -> 0x02 (512, /5)
      verify_video_mode(x"08000000", 10, 256, "100", "256px (/10)");
      verify_video_mode(x"08000001", 8,  320, "011", "320px (/8)");
      verify_video_mode(x"08000003", 4,  640, "000", "640px (/4)");
      verify_video_mode(x"08000002", 5,  512, "001", "512px (/5)");

      -- Confirm zero runt video_ce pulses occurred across all dynamic switches
      assert ce_runt_detected = '0'
         report "FAIL: Runt video_ce pulse (< 4 clkvid clocks) detected during dynamic GP1(08h) switching"
         severity failure;

      -- Confirm upper-VRAM (Y >= 512) scanout fetch occurred and active RGB pixels are non-black
      nonblack_px := 0;
      timeout_cnt := 0;
      while nonblack_px < 4 and timeout_cnt < 1200000 loop
         wait until rising_edge(clkvid);
         timeout_cnt := timeout_cnt + 1;
         if video_ce = '1' and video_hblank = '0' and video_vblank = '0' then
            if (video_r /= x"00") or (video_g /= x"00") or (video_b /= x"00") then
               nonblack_px := nonblack_px + 1;
            end if;
         end if;
      end loop;

      assert vram_upper_scan_seen = '1'
         report "FAIL: Scanout never fetched from upper 2 MB VRAM (Y >= 512)"
         severity failure;
      assert nonblack_px >= 4
         report "FAIL: Expected non-black RGB scanout pixels from Y=512 framebuffer"
         severity failure;

      -- Verify 50.000 MHz clk1x lossless dotclock edge capture in fastest 640px (/4) mode across active HBlank=0
      gp1_wr(x"08000003"); -- 640px (/4 = 13.423 MHz dotclock)
      wait_clk1x(20);
      timeout_cnt := 0;
      while hblank_tmr = '0' loop
         wait until rising_edge(clk1x);
         timeout_cnt := timeout_cnt + 1;
         assert timeout_cnt < 100000 report "Timeout waiting for hblank_tmr=1" severity failure;
      end loop;
      timeout_cnt := 0;
      while hblank_tmr = '1' loop
         wait until rising_edge(clk1x);
         timeout_cnt := timeout_cnt + 1;
         assert timeout_cnt < 100000 report "Timeout waiting for hblank_tmr=0" severity failure;
      end loop;

      -- Count dotclock rising edges on 50 MHz clk1x while hblank_tmr = '0' (active 2560 clkvid / 4 = 640 ticks)
      dot_prev  := dotclock;
      dot_ticks := 0;
      while hblank_tmr = '0' loop
         wait until rising_edge(clk1x);
         if dotclock = '1' and dot_prev = '0' then
            dot_ticks := dot_ticks + 1;
         end if;
         dot_prev := dotclock;
      end loop;
      assert (dot_ticks >= 639 and dot_ticks <= 641)
         report "FAIL [50 MHz clk1x dotclock ticks in 640px active line]: got " &
                integer'image(dot_ticks) & ", expected ~640"
         severity failure;

      -- Verify GPUSTAT[31] (240p odd/even active scanline bit) toggles across active lines
      odd_seen0   := '0';
      odd_seen1   := '0';
      hb_prev     := hblank_tmr;
      timeout_cnt := 0;
      while (odd_seen0 = '0' or odd_seen1 = '0') and timeout_cnt < 1200000 loop
         wait until rising_edge(clk1x);
         timeout_cnt := timeout_cnt + 1;
         if hblank_tmr = '0' and hb_prev = '1' and vblank_tmr = '0' then
            gpustat_rd(st32);
            if st32(31) = '0' then
               odd_seen0 := '1';
            else
               odd_seen1 := '1';
            end if;
         end if;
         hb_prev := hblank_tmr;
      end loop;
      assert (odd_seen0 = '1' and odd_seen1 = '1')
         report "FAIL: GPUSTAT[31] did not toggle across active 240p scanlines"
         severity failure;

      assert (errorLINE or errorRECT or errorPOLY or errorGPU or errorMASK or errorFIFO) = '0'
         report "FAIL: Unexpected GPU error status asserted during testbench"
         severity failure;

      report "ALL CXD8654Q ZN-2 GPU TESTS PASSED!";
      sim_done <= true;
      wait;
   end process;

end architecture;
