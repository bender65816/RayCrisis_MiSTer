-- SPDX-License-Identifier: GPL-2.0-or-later
-- Behavioral Cyclone V M10K (altsyncram) and MLAB (altdpram) models for GHDL simulation.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package altera_mf_components is

   component altsyncram is
      generic (
         address_reg_b                 : string  := "CLOCK1";
         clock_enable_input_a          : string  := "NORMAL";
         clock_enable_input_b          : string  := "NORMAL";
         clock_enable_output_a         : string  := "BYPASS";
         clock_enable_output_b         : string  := "BYPASS";
         indata_reg_b                  : string  := "CLOCK1";
         init_file                     : string  := " ";
         intended_device_family        : string  := "Cyclone V";
         lpm_type                      : string  := "altsyncram";
         numwords_a                    : natural := 1;
         numwords_b                    : natural := 1;
         operation_mode                : string  := "BIDIR_DUAL_PORT";
         outdata_aclr_a                : string  := "NONE";
         outdata_aclr_b                : string  := "NONE";
         outdata_reg_a                 : string  := "UNREGISTERED";
         outdata_reg_b                 : string  := "UNREGISTERED";
         power_up_uninitialized        : string  := "FALSE";
         read_during_write_mode_port_a : string  := "NEW_DATA_NO_NBE_READ";
         read_during_write_mode_port_b : string  := "NEW_DATA_NO_NBE_READ";
         widthad_a                     : natural := 1;
         widthad_b                     : natural := 1;
         width_a                       : natural := 1;
         width_b                       : natural := 1;
         width_byteena_a               : natural := 1;
         width_byteena_b               : natural := 1;
         wrcontrol_wraddress_reg_b     : string  := "CLOCK1"
      );
      port (
         address_a : in  std_logic_vector(widthad_a - 1 downto 0) := (others => '0');
         address_b : in  std_logic_vector(widthad_b - 1 downto 0) := (others => '0');
         byteena_a : in  std_logic_vector(width_byteena_a - 1 downto 0) := (others => '1');
         byteena_b : in  std_logic_vector(width_byteena_b - 1 downto 0) := (others => '1');
         clock0    : in  std_logic := '1';
         clock1    : in  std_logic := '1';
         clocken0  : in  std_logic := '1';
         clocken1  : in  std_logic := '1';
         data_a    : in  std_logic_vector(width_a - 1 downto 0) := (others => '0');
         data_b    : in  std_logic_vector(width_b - 1 downto 0) := (others => '0');
         wren_a    : in  std_logic := '0';
         wren_b    : in  std_logic := '0';
         q_a       : out std_logic_vector(width_a - 1 downto 0);
         q_b       : out std_logic_vector(width_b - 1 downto 0)
      );
   end component;

   component altdpram is
      generic (
         indata_aclr                        : string  := "OFF";
         indata_reg                         : string  := "INCLOCK";
         intended_device_family             : string  := "Cyclone V";
         lpm_type                           : string  := "altdpram";
         outdata_aclr                       : string  := "OFF";
         outdata_reg                        : string  := "UNREGISTERED";
         ram_block_type                     : string  := "MLAB";
         rdaddress_aclr                     : string  := "OFF";
         rdaddress_reg                      : string  := "UNREGISTERED";
         rdcontrol_aclr                     : string  := "OFF";
         rdcontrol_reg                      : string  := "UNREGISTERED";
         read_during_write_mode_mixed_ports : string  := "CONSTRAINED_DONT_CARE";
         width                              : natural := 8;
         widthad                            : natural := 8;
         width_byteena                      : natural := 1;
         wraddress_aclr                     : string  := "OFF";
         wraddress_reg                      : string  := "INCLOCK";
         wrcontrol_aclr                     : string  := "OFF";
         wrcontrol_reg                      : string  := "INCLOCK"
      );
      port (
         inclock   : in  std_logic := '0';
         wren      : in  std_logic := '0';
         data      : in  std_logic_vector(width - 1 downto 0) := (others => '0');
         wraddress : in  std_logic_vector(widthad - 1 downto 0) := (others => '0');
         rdaddress : in  std_logic_vector(widthad - 1 downto 0) := (others => '0');
         q         : out std_logic_vector(width - 1 downto 0)
      );
   end component;

end package;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity altsyncram is
   generic (
      address_reg_b                 : string  := "CLOCK1";
      clock_enable_input_a          : string  := "NORMAL";
      clock_enable_input_b          : string  := "NORMAL";
      clock_enable_output_a         : string  := "BYPASS";
      clock_enable_output_b         : string  := "BYPASS";
      indata_reg_b                  : string  := "CLOCK1";
      init_file                     : string  := " ";
      intended_device_family        : string  := "Cyclone V";
      lpm_type                      : string  := "altsyncram";
      numwords_a                    : natural := 1;
      numwords_b                    : natural := 1;
      operation_mode                : string  := "BIDIR_DUAL_PORT";
      outdata_aclr_a                : string  := "NONE";
      outdata_aclr_b                : string  := "NONE";
      outdata_reg_a                 : string  := "UNREGISTERED";
      outdata_reg_b                 : string  := "UNREGISTERED";
      power_up_uninitialized        : string  := "FALSE";
      read_during_write_mode_port_a : string  := "NEW_DATA_NO_NBE_READ";
      read_during_write_mode_port_b : string  := "NEW_DATA_NO_NBE_READ";
      widthad_a                     : natural := 1;
      widthad_b                     : natural := 1;
      width_a                       : natural := 1;
      width_b                       : natural := 1;
      width_byteena_a               : natural := 1;
      width_byteena_b               : natural := 1;
      wrcontrol_wraddress_reg_b     : string  := "CLOCK1"
   );
   port (
      address_a : in  std_logic_vector(widthad_a - 1 downto 0) := (others => '0');
      address_b : in  std_logic_vector(widthad_b - 1 downto 0) := (others => '0');
      byteena_a : in  std_logic_vector(width_byteena_a - 1 downto 0) := (others => '1');
      byteena_b : in  std_logic_vector(width_byteena_b - 1 downto 0) := (others => '1');
      clock0    : in  std_logic := '1';
      clock1    : in  std_logic := '1';
      clocken0  : in  std_logic := '1';
      clocken1  : in  std_logic := '1';
      data_a    : in  std_logic_vector(width_a - 1 downto 0) := (others => '0');
      data_b    : in  std_logic_vector(width_b - 1 downto 0) := (others => '0');
      wren_a    : in  std_logic := '0';
      wren_b    : in  std_logic := '0';
      q_a       : out std_logic_vector(width_a - 1 downto 0) := (others => '0');
      q_b       : out std_logic_vector(width_b - 1 downto 0) := (others => '0')
   );
end entity;

architecture sim of altsyncram is
   constant TOTAL_BITS : natural := numwords_a * width_a;
   constant LANE_W_A   : natural := width_a / width_byteena_a;
   constant LANE_W_B   : natural := width_b / width_byteena_b;
   type bit_ram_t is array (0 to TOTAL_BITS - 1) of std_logic;
begin
   process (clock0, clock1)
      variable mem    : bit_ram_t := (others => '0');
      variable base_a : natural;
      variable base_b : natural;
   begin
      if rising_edge(clock0) then
         if clocken0 = '1' and not is_x(address_a) then
            base_a := to_integer(unsigned(address_a)) * width_a;
            if base_a + width_a <= TOTAL_BITS then
               if wren_a = '1' then
                  for k in 0 to width_a - 1 loop
                     if byteena_a(k / LANE_W_A) = '1' then
                        mem(base_a + k) := data_a(k);
                     end if;
                  end loop;
               end if;
               for k in 0 to width_a - 1 loop
                  q_a(k) <= mem(base_a + k);
               end loop;
            end if;
         end if;
      end if;

      if rising_edge(clock1) then
         if clocken1 = '1' and not is_x(address_b) then
            base_b := to_integer(unsigned(address_b)) * width_b;
            if base_b + width_b <= TOTAL_BITS then
               if wren_b = '1' then
                  for k in 0 to width_b - 1 loop
                     if byteena_b(k / LANE_W_B) = '1' then
                        mem(base_b + k) := data_b(k);
                     end if;
                  end loop;
               end if;
               for k in 0 to width_b - 1 loop
                  q_b(k) <= mem(base_b + k);
               end loop;
            end if;
         end if;
      end if;
   end process;
end architecture;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity altdpram is
   generic (
      indata_aclr                        : string  := "OFF";
      indata_reg                         : string  := "INCLOCK";
      intended_device_family             : string  := "Cyclone V";
      lpm_type                           : string  := "altdpram";
      outdata_aclr                       : string  := "OFF";
      outdata_reg                        : string  := "UNREGISTERED";
      ram_block_type                     : string  := "MLAB";
      rdaddress_aclr                     : string  := "OFF";
      rdaddress_reg                      : string  := "UNREGISTERED";
      rdcontrol_aclr                     : string  := "OFF";
      rdcontrol_reg                      : string  := "UNREGISTERED";
      read_during_write_mode_mixed_ports : string  := "CONSTRAINED_DONT_CARE";
      width                              : natural := 8;
      widthad                            : natural := 8;
      width_byteena                      : natural := 1;
      wraddress_aclr                     : string  := "OFF";
      wraddress_reg                      : string  := "INCLOCK";
      wrcontrol_aclr                     : string  := "OFF";
      wrcontrol_reg                      : string  := "INCLOCK"
   );
   port (
      inclock   : in  std_logic := '0';
      wren      : in  std_logic := '0';
      data      : in  std_logic_vector(width - 1 downto 0) := (others => '0');
      wraddress : in  std_logic_vector(widthad - 1 downto 0) := (others => '0');
      rdaddress : in  std_logic_vector(widthad - 1 downto 0) := (others => '0');
      q         : out std_logic_vector(width - 1 downto 0)
   );
end entity;

architecture sim of altdpram is
   type ram_t is array (0 to (2 ** widthad) - 1) of std_logic_vector(width - 1 downto 0);
   signal mem : ram_t := (others => (others => '0'));
begin
   process (inclock)
   begin
      if rising_edge(inclock) then
         if wren = '1' and not is_x(wraddress) then
            mem(to_integer(unsigned(wraddress))) <= data;
         end if;
      end if;
   end process;

   q <= mem(to_integer(unsigned(rdaddress))) when not is_x(rdaddress) else (others => '0');
end architecture;
