library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

library mem;

-- CXD8661R / ZN-2 Synchronous Serial Interface (SIO0 / SIO1) clocked at 33.868800 MHz (clk_sio)
-- with LSB-first bit shifter, 8-byte RX FIFO, DSR/ACK edge IRQ, and clean CDC to 50 MHz clk1x.
entity sio is
   port
   (
      clk1x                : in  std_logic;
      clk_sio              : in  std_logic;
      ce                   : in  std_logic;
      reset                : in  std_logic;

      sio_sck              : out std_logic := '1';
      sio_txd              : out std_logic := '1';
      sio_dtr              : out std_logic := '0';
      sio_rxd              : in  std_logic;
      sio_dsr              : in  std_logic;
      irqOut               : out std_logic := '0';

      bus_addr             : in  unsigned(3 downto 0);
      bus_dataWrite        : in  std_logic_vector(31 downto 0);
      bus_read             : in  std_logic;
      bus_write            : in  std_logic;
      bus_writeMask        : in  std_logic_vector(3 downto 0);
      bus_dataRead         : out std_logic_vector(31 downto 0) := (others => '0');
      bus_stall            : out std_logic := '0';

      loading_savestate    : in  std_logic;
      SS_reset             : in  std_logic;
      SS_DataWrite         : in  std_logic_vector(31 downto 0);
      SS_Adr               : in  unsigned(2 downto 0);
      SS_wren              : in  std_logic;
      SS_rden              : in  std_logic;
      SS_DataRead          : out std_logic_vector(31 downto 0) := (others => '0')
   );
end entity;

architecture arch of sio is

   signal SIO_MODE        : std_logic_vector( 7 downto 0) := x"00";
   signal SIO_CTRL        : std_logic_vector(15 downto 0) := x"0000";
   signal SIO_BAUD        : std_logic_vector(15 downto 0) := x"0088";

   type trx_fifo is array (0 to 7) of std_logic_vector(7 downto 0);
   signal rx_fifo         : trx_fifo := (others => x"FF");
   signal rx_count        : integer range 0 to 8 := 0;
   signal rx_overrun      : std_logic := '0';

   signal tx_hold         : std_logic_vector(7 downto 0) := x"FF";
   signal tx_hold_valid   : std_logic := '0';
   signal tx_shift        : std_logic_vector(7 downto 0) := x"FF";
   signal rx_shift        : std_logic_vector(7 downto 0) := x"FF";
   signal tx_active       : std_logic := '0';
   signal sck_reg         : std_logic := '1';
   signal txd_reg         : std_logic := '1';
   signal bit_idx         : integer range 0 to 7 := 0;
   signal sck_low_phase   : std_logic := '0';
   signal baud_cnt        : unsigned(21 downto 0) := (others => '0');

   signal dsr_latch       : std_logic := '0';
   signal irq_flag        : std_logic := '0';

   -- Synchronizers in clk_sio (33.8688 MHz)
   signal rst_sio_s1      : std_logic := '1';
   signal rst_sio_s2      : std_logic := '1';
   signal rxd_sio_s1      : std_logic := '1';
   signal rxd_sio_s2      : std_logic := '1';
   signal dsr_sio_s1      : std_logic := '0';
   signal dsr_sio_s2      : std_logic := '0';
   signal dsr_sio_d       : std_logic := '0';

   -- 8-entry dual-clock Gray-pointer async write FIFO (clk1x -> clk_sio, MLAB async read)
   -- [39:36] addr, [35:32] writeMask, [31:0] dataWrite
   signal wr_fifo_we      : std_logic;
   signal wr_fifo_d       : std_logic_vector(39 downto 0);
   signal wr_fifo_q       : std_logic_vector(39 downto 0);
   signal wr_full_c       : std_logic;
   signal wr_bin          : unsigned(3 downto 0) := (others => '0');
   signal wr_gray         : std_logic_vector(3 downto 0) := (others => '0');
   signal wr_gray_sio_s1  : std_logic_vector(3 downto 0) := (others => '0');
   signal wr_gray_sio_s2  : std_logic_vector(3 downto 0) := (others => '0');

   signal rd_bin          : unsigned(3 downto 0) := (others => '0');
   signal rd_gray         : std_logic_vector(3 downto 0) := (others => '0');
   signal rd_gray_1x_s1   : std_logic_vector(3 downto 0) := (others => '0');
   signal rd_gray_1x_s2   : std_logic_vector(3 downto 0) := (others => '0');

   -- Write-ordered toggle-handshake read CDC (clk1x <-> clk_sio)
   signal rd_req_tog_1x   : std_logic := '0';
   signal rd_req_addr_1x  : unsigned(3 downto 0) := (others => '0');
   signal rd_req_sio_s1   : std_logic := '0';
   signal rd_req_sio_s2   : std_logic := '0';
   signal rd_drain_settled: std_logic := '0';

   signal rd_ack_tog_sio  : std_logic := '0';
   signal rd_rsp_data_sio : std_logic_vector(31 downto 0) := (others => '0');
   signal rd_ack_1x_s1    : std_logic := '0';
   signal rd_ack_1x_s2    : std_logic := '0';
   signal rd_ack_seen_1x  : std_logic := '0';
   signal rd_pending_1x   : std_logic := '0';

   -- IRQ event handshake CDC (clk_sio -> clk1x)
   signal irq_req_tog_sio : std_logic := '0';
   signal irq_queued_sio  : std_logic := '0';
   signal irq_ack_sio_s1  : std_logic := '0';
   signal irq_ack_sio_s2  : std_logic := '0';

   signal irq_req_1x_s1   : std_logic := '0';
   signal irq_req_1x_s2   : std_logic := '0';
   signal irq_ack_tog_1x  : std_logic := '0';
   signal irq_pulse_1x    : std_logic := '0';

begin

   SS_DataRead <= (others => '0');

   sio_sck <= sck_reg;
   sio_txd <= txd_reg;
   sio_dtr <= SIO_CTRL(1);
   irqOut  <= irq_pulse_1x;

   wr_full_c  <= '1' when std_logic_vector((wr_bin + 1) xor shift_right(wr_bin + 1, 1)) = ((not rd_gray_1x_s2(3 downto 2)) & rd_gray_1x_s2(1 downto 0)) else '0';
   wr_fifo_we <= '1' when (ce = '1' and bus_write = '1' and reset = '0' and wr_full_c = '0') else '0';
   wr_fifo_d  <= std_logic_vector(bus_addr) & bus_writeMask & bus_dataWrite;

   iwr_fifo_mlab : entity mem.RamMLAB
   generic map
   (
      width     => 40,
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

   -- 50 MHz CPU bus side
   process (clk1x)
      variable wr_bin_next  : unsigned(3 downto 0);
      variable wr_gray_next : std_logic_vector(3 downto 0);
      variable wr_full      : std_logic;
   begin
      if rising_edge(clk1x) then
         rd_gray_1x_s1 <= rd_gray;
         rd_gray_1x_s2 <= rd_gray_1x_s1;

         rd_ack_1x_s1  <= rd_ack_tog_sio;
         rd_ack_1x_s2  <= rd_ack_1x_s1;

         irq_req_1x_s1 <= irq_req_tog_sio;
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
            irq_ack_tog_1x <= '0';
            irq_pulse_1x   <= '0';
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
                  bus_dataRead   <= rd_rsp_data_sio;
                  bus_stall      <= '0';
               end if;

               if (irq_pulse_1x = '1') then
                  irq_pulse_1x <= '0';
               elsif (irq_req_1x_s2 /= irq_ack_tog_1x) then
                  irq_pulse_1x   <= '1';
                  irq_ack_tog_1x <= irq_req_1x_s2;
               end if;
            end if;
         end if;
      end if;
   end process;

   -- 33.868800 MHz synchronous serial engine
   process (clk_sio)
      variable baud_reload   : unsigned(21 downto 0);
      variable half_period   : unsigned(21 downto 0);
      variable rd_bin_next   : unsigned(3 downto 0);
      variable wr_empty      : std_logic;
      variable wr_item       : std_logic_vector(39 downto 0);
      variable w_addr        : unsigned(3 downto 0);
      variable w_mask        : std_logic_vector(3 downto 0);
      variable w_data        : std_logic_vector(31 downto 0);
      variable stat_word     : std_logic_vector(31 downto 0);
      variable fire_irq      : std_logic;
      variable rx_thresh     : integer range 1 to 8;
      variable new_rx_count  : integer range 0 to 8;
   begin
      if rising_edge(clk_sio) then
         rst_sio_s1     <= reset;
         rst_sio_s2     <= rst_sio_s1;

         rxd_sio_s1     <= sio_rxd;
         rxd_sio_s2     <= rxd_sio_s1;

         dsr_sio_s1     <= sio_dsr;
         dsr_sio_s2     <= dsr_sio_s1;
         dsr_sio_d      <= dsr_sio_s2;

         wr_gray_sio_s1 <= wr_gray;
         wr_gray_sio_s2 <= wr_gray_sio_s1;

         rd_req_sio_s1  <= rd_req_tog_1x;
         rd_req_sio_s2  <= rd_req_sio_s1;

         irq_ack_sio_s1 <= irq_ack_tog_1x;
         irq_ack_sio_s2 <= irq_ack_sio_s1;

         if (rst_sio_s2 = '1') then
            SIO_MODE         <= x"00";
            SIO_CTRL         <= x"0000";
            SIO_BAUD         <= x"0088";
            rx_fifo          <= (others => x"FF");
            rx_count         <= 0;
            rx_overrun       <= '0';
            tx_hold          <= x"FF";
            tx_hold_valid    <= '0';
            tx_shift         <= x"FF";
            rx_shift         <= x"FF";
            tx_active        <= '0';
            sck_reg          <= '1';
            txd_reg          <= '1';
            bit_idx          <= 0;
            sck_low_phase    <= '0';
            baud_cnt         <= (others => '0');
            dsr_latch        <= '0';
            irq_flag         <= '0';
            dsr_sio_d        <= '0';

            rd_bin           <= (others => '0');
            rd_gray          <= (others => '0');
            rd_ack_tog_sio   <= '0';
            rd_drain_settled <= '0';
            rd_rsp_data_sio  <= (others => '0');

            irq_req_tog_sio  <= '0';
            irq_queued_sio   <= '0';

         else
            fire_irq := '0';

            case (SIO_MODE(1 downto 0)) is
               when "10"   => baud_reload := shift_left(resize(unsigned(SIO_BAUD), 22), 4);
               when "11"   => baud_reload := shift_left(resize(unsigned(SIO_BAUD), 22), 6);
               when others => baud_reload := resize(unsigned(SIO_BAUD), 22);
            end case;

            half_period := shift_right(baud_reload, 1);
            if (half_period < 8) then
               half_period := to_unsigned(8, 22);
            end if;

            case (SIO_CTRL(9 downto 8)) is
               when "00"   => rx_thresh := 1;
               when "01"   => rx_thresh := 2;
               when "10"   => rx_thresh := 4;
               when others => rx_thresh := 8;
            end case;

            -- DSR / ACK rising-edge detection & IRQ7
            if (dsr_sio_s2 = '1' and dsr_sio_d = '0') then
               dsr_latch <= '1';
               if (SIO_CTRL(12) = '1') then
                  irq_flag <= '1';
                  fire_irq := '1';
               end if;
            end if;

            -- Synchronous 8-bit LSB-first shifter
            if (tx_active = '0') then
               sck_reg <= '1';
               if (baud_cnt > 0) then
                  baud_cnt <= baud_cnt - 1;
               else
                  baud_cnt <= half_period - 1;
               end if;

               if (tx_hold_valid = '1' and SIO_CTRL(0) = '1') then
                  tx_active     <= '1';
                  tx_hold_valid <= '0';
                  sck_reg       <= '0';
                  txd_reg       <= tx_hold(0);
                  tx_shift      <= '1' & tx_hold(7 downto 1);
                  bit_idx       <= 0;
                  sck_low_phase <= '1';
                  baud_cnt      <= half_period - 1;
               end if;
            else
               if (baud_cnt > 0) then
                  baud_cnt <= baud_cnt - 1;
               else
                  baud_cnt <= half_period - 1;
                  if (sck_low_phase = '1') then
                     -- Rising edge of SCK: sample RXD
                     sck_reg       <= '1';
                     sck_low_phase <= '0';
                     rx_shift      <= rxd_sio_s2 & rx_shift(7 downto 1);
                  else
                     -- End of SCK high half-period
                     if (bit_idx < 7) then
                        bit_idx       <= bit_idx + 1;
                        sck_reg       <= '0';
                        sck_low_phase <= '1';
                        txd_reg       <= tx_shift(0);
                        tx_shift      <= '1' & tx_shift(7 downto 1);
                     else
                        -- Completed 8 bits: push received byte to RX FIFO
                        if (rx_count < 8) then
                           rx_fifo(rx_count) <= rx_shift;
                           new_rx_count      := rx_count + 1;
                           rx_count          <= new_rx_count;
                        else
                           new_rx_count := 8;
                           rx_overrun   <= '1';
                        end if;

                        if (SIO_CTRL(11) = '1' and new_rx_count >= rx_thresh) then
                           irq_flag <= '1';
                           fire_irq := '1';
                        end if;

                        if (tx_hold_valid = '1' and SIO_CTRL(0) = '1') then
                           tx_hold_valid <= '0';
                           sck_reg       <= '0';
                           txd_reg       <= tx_hold(0);
                           tx_shift      <= '1' & tx_hold(7 downto 1);
                           bit_idx       <= 0;
                           sck_low_phase <= '1';
                        else
                           tx_active <= '0';
                           sck_reg   <= '1';
                           txd_reg   <= '1';
                           if (SIO_CTRL(10) = '1') then
                              irq_flag <= '1';
                              fire_irq := '1';
                           end if;
                        end if;
                     end if;
                  end if;
               end if;
            end if;

            -- Drain async writes before servicing any pending read
            if (rd_gray = wr_gray_sio_s2) then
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

               w_addr := unsigned(wr_item(39 downto 36));
               w_mask := wr_item(35 downto 32);
               w_data := wr_item(31 downto 0);

               case (w_addr) is
                  when x"0" =>
                     if (w_mask(0) = '1') then
                        tx_hold       <= w_data(7 downto 0);
                        tx_hold_valid <= '1';
                        if (dsr_sio_s2 = '0') then
                           dsr_latch <= '0';
                        end if;
                     end if;

                  when x"8" =>
                     if (w_mask(1 downto 0) /= "00") then
                        SIO_MODE <= w_data(7 downto 0);
                     end if;
                     if (w_mask(3 downto 2) /= "00") then
                        if (w_data(22) = '1') then
                           SIO_MODE      <= x"00";
                           SIO_CTRL      <= x"0000";
                           SIO_BAUD      <= x"0088";
                           rx_fifo       <= (others => x"FF");
                           rx_count      <= 0;
                           rx_overrun    <= '0';
                           tx_hold_valid <= '0';
                           tx_active     <= '0';
                           sck_reg       <= '1';
                           txd_reg       <= '1';
                           dsr_latch     <= '0';
                           irq_flag      <= '0';
                        else
                           SIO_CTRL <= "00" & w_data(29 downto 23) & '0' & w_data(21) & '0' & w_data(19 downto 16);
                           if (w_data(20) = '1') then
                              rx_overrun <= '0';
                              irq_flag   <= '0';
                              if (dsr_sio_s2 = '0') then
                                 dsr_latch <= '0';
                              end if;
                           end if;
                        end if;
                     end if;

                  when x"C" =>
                     if (w_mask(3 downto 2) /= "00") then
                        SIO_BAUD <= w_data(31 downto 16);
                     end if;

                  when others => null;
               end case;

            elsif (rd_req_sio_s2 /= rd_ack_tog_sio) then
               if (rd_drain_settled = '0') then
                  rd_drain_settled <= '1';
               else
                  rd_drain_settled <= '0';

                  stat_word                := (others => '0');
                  stat_word(0)             := not tx_hold_valid;
                  if (rx_count > 0) then
                     stat_word(1)          := '1';
                  end if;
                  if (tx_hold_valid = '0' and tx_active = '0') then
                     stat_word(2)          := '1';
                  end if;
                  stat_word(4)             := rx_overrun;
                  stat_word(7)             := dsr_sio_s2 or dsr_latch;
                  stat_word(9)             := irq_flag;
                  stat_word(31 downto 11)  := std_logic_vector(baud_cnt(20 downto 0));

                  case (rd_req_addr_1x(3 downto 1) & '0') is
                     when x"0" =>
                        rd_rsp_data_sio <= rx_fifo(3) & rx_fifo(2) & rx_fifo(1) & rx_fifo(0);
                        if (rx_count > 0) then
                           for i in 0 to 6 loop
                              rx_fifo(i) <= rx_fifo(i + 1);
                           end loop;
                           rx_fifo(7) <= x"FF";
                           rx_count   <= rx_count - 1;
                        end if;
                     when x"4" =>
                        rd_rsp_data_sio <= stat_word;
                     when x"8" =>
                        rd_rsp_data_sio <= SIO_CTRL & x"00" & SIO_MODE;
                     when x"A" =>
                        rd_rsp_data_sio <= x"0000" & SIO_CTRL;
                     when x"E" =>
                        rd_rsp_data_sio <= x"0000" & SIO_BAUD;
                     when others =>
                        rd_rsp_data_sio <= (others => '1');
                  end case;

                  rd_ack_tog_sio <= rd_req_sio_s2;
               end if;
            else
               rd_drain_settled <= '0';
            end if;

            -- Cross IRQ7/IRQ8 event to clk1x
            if (fire_irq = '1') then
               if (irq_req_tog_sio = irq_ack_sio_s2 and irq_queued_sio = '0') then
                  irq_req_tog_sio <= not irq_req_tog_sio;
               else
                  irq_queued_sio <= '1';
               end if;
            elsif (irq_queued_sio = '1' and irq_req_tog_sio = irq_ack_sio_s2) then
               irq_req_tog_sio <= not irq_req_tog_sio;
               irq_queued_sio  <= '0';
            end if;

         end if;
      end if;
   end process;

end architecture;
