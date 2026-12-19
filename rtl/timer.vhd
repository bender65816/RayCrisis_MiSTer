library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

library mem;

-- CXD8661R / ZN-2 Root Counters clocked natively on 33.868800 MHz (clk_tmr)
-- with 2-FF synced dotclock edge-toggle from clk_vid and clean CDC to 50 MHz clk1x.
entity timer is
   port
   (
      clk1x                : in  std_logic;
      clk_tmr              : in  std_logic;
      clk_vid              : in  std_logic;
      ce                   : in  std_logic;
      reset                : in  std_logic;

      error                : out std_logic;

      dotclock             : in  std_logic;
      hblank               : in  std_logic;
      vblank               : in  std_logic;

      irqRequest0          : out std_logic := '0';
      irqRequest1          : out std_logic := '0';
      irqRequest2          : out std_logic := '0';

      bus_addr             : in  unsigned(5 downto 0);
      bus_dataWrite        : in  std_logic_vector(31 downto 0);
      bus_read             : in  std_logic;
      bus_write            : in  std_logic;
      bus_dataRead         : out std_logic_vector(31 downto 0) := (others => '0');
      bus_stall            : out std_logic := '0';

-- synthesis translate_off
      export_t_current0    : out unsigned(15 downto 0);
      export_t_current1    : out unsigned(15 downto 0);
      export_t_current2    : out unsigned(15 downto 0);
-- synthesis translate_on

      loading_savestate    : in  std_logic;
      SS_reset             : in  std_logic;
      SS_DataWrite         : in  std_logic_vector(31 downto 0);
      SS_Adr               : in  unsigned(3 downto 0);
      SS_wren              : in  std_logic;
      SS_rden              : in  std_logic;
      SS_DataRead          : out std_logic_vector(31 downto 0) := (others => '0')
   );
end entity;

architecture arch of timer is

   type timerRecord is record
      T_CURRENT   : unsigned(15 downto 0);
      T_MODE      : unsigned(15 downto 0);
      T_TARGET    : unsigned(15 downto 0);
      irqDone     : std_logic;
      blockNext   : std_logic;
   end record;

   type ttimerArray is array (0 to 2) of timerRecord;
   signal timerArray : ttimerArray := (others => ((others => '0'), x"0400", (others => '0'), '0', '0'));

   signal timer2_subcount : unsigned(2 downto 0) := (others => '0');

   -- clk_vid dotclock rising-edge toggle
   signal dotclock_vid_d  : std_logic := '0';
   signal dot_tog_vid     : std_logic := '0';

   -- 33.8688 MHz synchronizers
   signal rst_tmr_s1      : std_logic := '1';
   signal rst_tmr_s2      : std_logic := '1';
   signal ce_tmr_s1       : std_logic := '0';
   signal ce_tmr_s2       : std_logic := '0';

   signal dot_tmr_s1      : std_logic := '0';
   signal dot_tmr_s2      : std_logic := '0';
   signal dot_tmr_s3      : std_logic := '0';

   signal hblank_tmr_s1   : std_logic := '0';
   signal hblank_tmr_s2   : std_logic := '0';
   signal hblank_tmr_d    : std_logic := '0';

   signal vblank_tmr_s1   : std_logic := '0';
   signal vblank_tmr_s2   : std_logic := '0';
   signal vblank_tmr_d    : std_logic := '0';

   -- 8-entry dual-clock Gray-pointer async write FIFO (clk1x -> clk_tmr, MLAB async read)
   signal wr_fifo_we      : std_logic;
   signal wr_fifo_d       : std_logic_vector(21 downto 0);
   signal wr_fifo_q       : std_logic_vector(21 downto 0);
   signal wr_full_c       : std_logic;
   signal wr_bin          : unsigned(3 downto 0) := (others => '0');
   signal wr_gray         : std_logic_vector(3 downto 0) := (others => '0');
   signal wr_gray_tmr_s1  : std_logic_vector(3 downto 0) := (others => '0');
   signal wr_gray_tmr_s2  : std_logic_vector(3 downto 0) := (others => '0');

   signal rd_bin          : unsigned(3 downto 0) := (others => '0');
   signal rd_gray         : std_logic_vector(3 downto 0) := (others => '0');
   signal rd_gray_1x_s1   : std_logic_vector(3 downto 0) := (others => '0');
   signal rd_gray_1x_s2   : std_logic_vector(3 downto 0) := (others => '0');

   -- Write-ordered toggle-handshake read CDC (clk1x <-> clk_tmr)
   signal rd_req_tog_1x   : std_logic := '0';
   signal rd_req_addr_1x  : unsigned(5 downto 0) := (others => '0');
   signal rd_req_tmr_s1   : std_logic := '0';
   signal rd_req_tmr_s2   : std_logic := '0';
   signal rd_drain_settled: std_logic := '0';

   signal rd_ack_tog_tmr  : std_logic := '0';
   signal rd_rsp_data_tmr : std_logic_vector(31 downto 0) := (others => '0');
   signal rd_ack_1x_s1    : std_logic := '0';
   signal rd_ack_1x_s2    : std_logic := '0';
   signal rd_ack_seen_1x  : std_logic := '0';
   signal rd_pending_1x   : std_logic := '0';

   -- IRQ event handshake CDC (clk_tmr -> clk1x)
   signal irq_line_d      : std_logic_vector(2 downto 0) := (others => '0');
   signal irq_req_tog_tmr : std_logic_vector(2 downto 0) := (others => '0');
   signal irq_queued_tmr  : std_logic_vector(2 downto 0) := (others => '0');
   signal irq_ack_tmr_s1  : std_logic_vector(2 downto 0) := (others => '0');
   signal irq_ack_tmr_s2  : std_logic_vector(2 downto 0) := (others => '0');

   signal irq_req_1x_s1   : std_logic_vector(2 downto 0) := (others => '0');
   signal irq_req_1x_s2   : std_logic_vector(2 downto 0) := (others => '0');
   signal irq_ack_tog_1x  : std_logic_vector(2 downto 0) := (others => '0');
   signal irq_pulse_1x    : std_logic_vector(2 downto 0) := (others => '0');

begin

   error       <= '0';
   SS_DataRead <= (others => '0');

   irqRequest0 <= irq_pulse_1x(0);
   irqRequest1 <= irq_pulse_1x(1);
   irqRequest2 <= irq_pulse_1x(2);

   wr_full_c  <= '1' when std_logic_vector((wr_bin + 1) xor shift_right(wr_bin + 1, 1)) = ((not rd_gray_1x_s2(3 downto 2)) & rd_gray_1x_s2(1 downto 0)) else '0';
   wr_fifo_we <= '1' when (ce = '1' and bus_write = '1' and reset = '0' and wr_full_c = '0') else '0';
   wr_fifo_d  <= std_logic_vector(bus_addr) & bus_dataWrite(15 downto 0);

   iwr_fifo_mlab : entity mem.RamMLAB
   generic map
   (
      width     => 22,
      widthad   => 3
   )
   port map
   (
      inclock   => clk1x,
      wren      => wr_fifo_we,
      data      => wr_fifo_d,
      wraddress => std_logic_vector(wr_bin(2 downto 0)),
      rdaddress => std_logic_vector(rd_bin(2 downto 0)),
      q         => wr_fifo_q
   );

-- synthesis translate_off
   export_t_current0 <= timerArray(0).T_CURRENT;
   export_t_current1 <= timerArray(1).T_CURRENT;
   export_t_current2 <= timerArray(2).T_CURRENT;
-- synthesis translate_on

   -- Capture dotclock rising edges in clk_vid domain as a toggle
   process (clk_vid)
   begin
      if rising_edge(clk_vid) then
         dotclock_vid_d <= dotclock;
         if (dotclock = '1' and dotclock_vid_d = '0') then
            dot_tog_vid <= not dot_tog_vid;
         end if;
      end if;
   end process;

   -- 50 MHz CPU bus side: non-blocking write FIFO push, stalled read handshake, IRQ pulse output
   process (clk1x)
      variable wr_bin_next  : unsigned(3 downto 0);
      variable wr_gray_next : std_logic_vector(3 downto 0);
      variable wr_full      : std_logic;
   begin
      if rising_edge(clk1x) then
         rd_gray_1x_s1 <= rd_gray;
         rd_gray_1x_s2 <= rd_gray_1x_s1;

         rd_ack_1x_s1  <= rd_ack_tog_tmr;
         rd_ack_1x_s2  <= rd_ack_1x_s1;

         irq_req_1x_s1 <= irq_req_tog_tmr;
         irq_req_1x_s2 <= irq_req_1x_s1;

         wr_bin_next  := wr_bin + 1;
         wr_gray_next := std_logic_vector(wr_bin_next xor shift_right(wr_bin_next, 1));
         wr_full      := wr_full_c;

         if (reset = '1') then
            wr_bin         <= (others => '0');
            wr_gray        <= (others => '0');
            rd_req_tog_1x  <= '0';
            rd_ack_seen_1x <= '0';
            rd_pending_1x  <= '0';
            bus_stall      <= '0';
            bus_dataRead   <= (others => '0');
            irq_ack_tog_1x <= (others => '0');
            irq_pulse_1x   <= (others => '0');
         else
            if (ce = '1') then
               bus_dataRead <= (others => '0');

               if (bus_write = '1' and wr_full = '0') then
                  wr_bin  <= wr_bin_next;
                  wr_gray <= wr_gray_next;
               end if;

               if (bus_read = '1' and rd_pending_1x = '0') then
                  rd_req_addr_1x <= bus_addr;
                  rd_req_tog_1x  <= not rd_req_tog_1x;
                  rd_pending_1x  <= '1';
                  bus_stall      <= '1';
               elsif (rd_pending_1x = '1' and rd_ack_1x_s2 /= rd_ack_seen_1x) then
                  rd_ack_seen_1x <= rd_ack_1x_s2;
                  rd_pending_1x  <= '0';
                  bus_dataRead   <= rd_rsp_data_tmr;
                  bus_stall      <= '0';
               end if;

               for i in 0 to 2 loop
                  if (irq_pulse_1x(i) = '1') then
                     irq_pulse_1x(i) <= '0';
                  elsif (irq_req_1x_s2(i) /= irq_ack_tog_1x(i)) then
                     irq_pulse_1x(i)   <= '1';
                     irq_ack_tog_1x(i) <= irq_req_1x_s2(i);
                  end if;
               end loop;
            end if;
         end if;
      end if;
   end process;

   -- 33.868800 MHz native root counter domain
   process (clk_tmr)
      variable rd_bin_next : unsigned(3 downto 0);
      variable wr_empty    : std_logic;
      variable wr_item     : std_logic_vector(21 downto 0);
      variable wr_chan     : integer range 0 to 3;
      variable rd_chan     : integer range 0 to 3;
      variable newTick     : std_logic_vector(2 downto 0);
      variable newIRQ      : std_logic;
      variable irq_line    : std_logic_vector(2 downto 0);
   begin
      if rising_edge(clk_tmr) then
         rst_tmr_s1    <= reset;
         rst_tmr_s2    <= rst_tmr_s1;
         ce_tmr_s1     <= ce;
         ce_tmr_s2     <= ce_tmr_s1;

         dot_tmr_s1    <= dot_tog_vid;
         dot_tmr_s2    <= dot_tmr_s1;
         dot_tmr_s3    <= dot_tmr_s2;

         hblank_tmr_s1 <= hblank;
         hblank_tmr_s2 <= hblank_tmr_s1;

         vblank_tmr_s1 <= vblank;
         vblank_tmr_s2 <= vblank_tmr_s1;

         wr_gray_tmr_s1 <= wr_gray;
         wr_gray_tmr_s2 <= wr_gray_tmr_s1;

         rd_req_tmr_s1  <= rd_req_tog_1x;
         rd_req_tmr_s2  <= rd_req_tmr_s1;

         irq_ack_tmr_s1 <= irq_ack_tog_1x;
         irq_ack_tmr_s2 <= irq_ack_tmr_s1;

         if (rst_tmr_s2 = '1') then
            for i in 0 to 2 loop
               timerArray(i).T_CURRENT <= (others => '0');
               timerArray(i).T_MODE    <= x"0400";
               timerArray(i).T_TARGET  <= (others => '0');
               timerArray(i).irqDone   <= '0';
               timerArray(i).blockNext <= '0';
            end loop;

            timer2_subcount  <= (others => '0');
            hblank_tmr_d     <= hblank_tmr_s2;
            vblank_tmr_d     <= vblank_tmr_s2;

            rd_bin           <= (others => '0');
            rd_gray          <= (others => '0');
            rd_ack_tog_tmr   <= '0';
            rd_drain_settled <= '0';
            rd_rsp_data_tmr  <= (others => '0');

            irq_line_d       <= (others => '0');
            irq_req_tog_tmr  <= (others => '0');
            irq_queued_tmr   <= (others => '0');

         else
            if (ce_tmr_s2 = '1') then
               timer2_subcount <= timer2_subcount + 1;
               hblank_tmr_d    <= hblank_tmr_s2;
               vblank_tmr_d    <= vblank_tmr_s2;

               for i in 0 to 2 loop
                  if (timerArray(i).T_MODE(7) = '0') then
                     timerArray(i).T_MODE(10) <= '1';
                  end if;
               end loop;

               -- Clock source selection
               newTick := "000";
               if (timerArray(0).T_MODE(8) = '1') then
                  newTick(0) := dot_tmr_s2 xor dot_tmr_s3;
               else
                  newTick(0) := '1';
               end if;

               if (timerArray(1).T_MODE(8) = '1') then
                  if (hblank_tmr_d = '0' and hblank_tmr_s2 = '1') then
                     newTick(1) := '1';
                  end if;
               else
                  newTick(1) := '1';
               end if;

               if (timerArray(2).T_MODE(9) = '1') then
                  if (timer2_subcount = "111") then
                     newTick(2) := '1';
                  end if;
               else
                  newTick(2) := '1';
               end if;

               -- Sync mode gating
               if (timerArray(0).T_MODE(0) = '1') then
                  case (timerArray(0).T_MODE(2 downto 1)) is
                     when "00" => if (hblank_tmr_s2 = '1') then newTick(0) := '0'; end if;
                     when "10" => if (hblank_tmr_s2 = '0') then newTick(0) := '0'; end if;
                     when "11" => newTick(0) := '0';
                     when others => null;
                  end case;
               end if;

               if (timerArray(1).T_MODE(0) = '1') then
                  case (timerArray(1).T_MODE(2 downto 1)) is
                     when "00" => if (vblank_tmr_s2 = '1') then newTick(1) := '0'; end if;
                     when "10" => if (vblank_tmr_s2 = '0') then newTick(1) := '0'; end if;
                     when "11" => newTick(1) := '0';
                     when others => null;
                  end case;
               end if;

               if (timerArray(2).T_MODE(0) = '1') then
                  case (timerArray(2).T_MODE(2 downto 1)) is
                     when "00" => newTick(2) := '0';
                     when "11" => newTick(2) := '0';
                     when others => null;
                  end case;
               end if;

               -- Counter increment, target compare, overflow, and IRQ generation
               for i in 0 to 2 loop
                  timerArray(i).blockNext <= '0';

                  if (newTick(i) = '1' and timerArray(i).blockNext = '0') then
                     timerArray(i).T_CURRENT <= timerArray(i).T_CURRENT + 1;
                     newIRQ := '0';

                     if (timerArray(i).T_CURRENT = timerArray(i).T_TARGET) then
                        timerArray(i).T_MODE(11) <= '1';
                        if (timerArray(i).T_MODE(4) = '1') then
                           newIRQ := '1';
                        end if;
                        if (timerArray(i).T_MODE(3) = '1') then
                           timerArray(i).T_CURRENT <= (others => '0');
                           timerArray(i).blockNext <= '1';
                        end if;
                     end if;

                     if (timerArray(i).T_CURRENT = x"FFFF") then
                        timerArray(i).T_MODE(12) <= '1';
                        if (timerArray(i).T_MODE(5) = '1') then
                           newIRQ := '1';
                        end if;
                     end if;

                     if (timerArray(i).irqDone = '1' and timerArray(i).T_MODE(6) = '0') then
                        newIRQ := '0';
                     end if;

                     if (newIRQ = '1') then
                        timerArray(i).irqDone <= '1';
                        if (timerArray(i).T_MODE(7) = '1') then
                           timerArray(i).T_MODE(10) <= not timerArray(i).T_MODE(10);
                        else
                           timerArray(i).T_MODE(10) <= '0';
                        end if;
                     end if;
                  end if;
               end loop;

               -- HBlank / VBlank sync resets
               if (timerArray(0).T_MODE(0) = '1') then
                  if (timerArray(0).T_MODE(2 downto 1) = "01" or timerArray(0).T_MODE(2 downto 1) = "10") then
                     if (hblank_tmr_d = '1' and hblank_tmr_s2 = '0') then
                        timerArray(0).T_CURRENT <= (others => '0');
                     end if;
                  end if;
                  if (timerArray(0).T_MODE(2 downto 1) = "11") then
                     if (hblank_tmr_d = '1' and hblank_tmr_s2 = '0') then
                        timerArray(0).T_MODE(0) <= '0';
                     end if;
                  end if;
               end if;

               if (timerArray(1).T_MODE(0) = '1') then
                  if (timerArray(1).T_MODE(2 downto 1) = "01" or timerArray(1).T_MODE(2 downto 1) = "10") then
                     if (vblank_tmr_d = '0' and vblank_tmr_s2 = '1') then
                        timerArray(1).T_CURRENT <= (others => '0');
                     end if;
                  end if;
                  if (timerArray(1).T_MODE(2 downto 1) = "11") then
                     if (vblank_tmr_d = '0' and vblank_tmr_s2 = '1') then
                        timerArray(1).T_MODE(0) <= '0';
                     end if;
                  end if;
               end if;
            end if;

            -- Drain async writes before servicing any pending read
            if (rd_gray = wr_gray_tmr_s2) then
               wr_empty := '1';
            else
               wr_empty := '0';
            end if;

            if (wr_empty = '0') then
               rd_drain_settled <= '0';
               wr_item     := wr_fifo_q;
               rd_bin_next := rd_bin + 1;
               rd_bin      <= rd_bin_next;
               rd_gray     <= std_logic_vector(rd_bin_next xor shift_right(rd_bin_next, 1));

               wr_chan := to_integer(unsigned(wr_item(21 downto 20)));
               if (wr_chan < 3) then
                  case (wr_item(19 downto 16)) is
                     when x"0" =>
                        timerArray(wr_chan).T_CURRENT <= unsigned(wr_item(15 downto 0));
                        timerArray(wr_chan).blockNext <= '1';
                     when x"4" =>
                        timerArray(wr_chan).T_MODE( 9 downto  0) <= unsigned(wr_item( 9 downto  0));
                        timerArray(wr_chan).T_MODE(          10) <= '1';
                        timerArray(wr_chan).T_MODE(15 downto 13) <= unsigned(wr_item(15 downto 13));
                        timerArray(wr_chan).irqDone              <= '0';
                        timerArray(wr_chan).T_CURRENT            <= (others => '0');
                        timerArray(wr_chan).blockNext            <= '1';
                     when x"8" =>
                        timerArray(wr_chan).T_TARGET <= unsigned(wr_item(15 downto 0));
                     when others => null;
                  end case;
               end if;

            elsif (rd_req_tmr_s2 /= rd_ack_tog_tmr) then
               if (rd_drain_settled = '0') then
                  rd_drain_settled <= '1';
               else
                  rd_drain_settled <= '0';
                  rd_chan := to_integer(rd_req_addr_1x(5 downto 4));
                  rd_rsp_data_tmr <= (others => '1');
                  if (rd_chan < 3) then
                     case (rd_req_addr_1x(3 downto 0)) is
                        when x"0" =>
                           rd_rsp_data_tmr <= x"0000" & std_logic_vector(timerArray(rd_chan).T_CURRENT);
                        when x"4" =>
                           rd_rsp_data_tmr <= x"0000" & std_logic_vector(timerArray(rd_chan).T_MODE);
                           timerArray(rd_chan).T_MODE(12 downto 11) <= "00";
                        when x"8" =>
                           rd_rsp_data_tmr <= x"0000" & std_logic_vector(timerArray(rd_chan).T_TARGET);
                        when others => null;
                     end case;
                  end if;
                  rd_ack_tog_tmr <= rd_req_tmr_s2;
               end if;
            else
               rd_drain_settled <= '0';
            end if;

            -- Detect active-low T_MODE(10) assertion (rising edge of not T_MODE(10)) and cross to clk1x
            for i in 0 to 2 loop
               irq_line(i) := not timerArray(i).T_MODE(10);
               irq_line_d(i) <= irq_line(i);

               if (irq_line(i) = '1' and irq_line_d(i) = '0') then
                  if (irq_req_tog_tmr(i) = irq_ack_tmr_s2(i) and irq_queued_tmr(i) = '0') then
                     irq_req_tog_tmr(i) <= not irq_req_tog_tmr(i);
                  else
                     irq_queued_tmr(i) <= '1';
                  end if;
               elsif (irq_queued_tmr(i) = '1' and irq_req_tog_tmr(i) = irq_ack_tmr_s2(i)) then
                  irq_req_tog_tmr(i) <= not irq_req_tog_tmr(i);
                  irq_queued_tmr(i)  <= '0';
               end if;
            end loop;

         end if;
      end if;
   end process;

end architecture;
