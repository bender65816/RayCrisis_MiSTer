-- SPDX-License-Identifier: GPL-2.0-or-later
-- Behavioral Cyclone V altsyncram and altdpram simulation models for GHDL verification.

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

package altera_mf_components is

   component altsyncram is
      generic (
         address_reg_b                      : string  := "CLOCK1";
         clock_enable_input_a               : string  := "NORMAL";
         clock_enable_input_b               : string  := "NORMAL";
         clock_enable_output_a              : string  := "BYPASS";
         clock_enable_output_b              : string  := "BYPASS";
         indata_reg_b                       : string  := "CLOCK1";
         init_file                          : string  := " ";
         intended_device_family             : string  := "Cyclone V";
         lpm_type                           : string  := "altsyncram";
         numwords_a                         : natural := 0;
         numwords_b                         : natural := 0;
         operation_mode                     : string  := "BIDIR_DUAL_PORT";
         outdata_aclr_a                     : string  := "NONE";
         outdata_aclr_b                     : string  := "NONE";
         outdata_reg_a                      : string  := "UNREGISTERED";
         outdata_reg_b                      : string  := "UNREGISTERED";
         power_up_uninitialized             : string  := "FALSE";
         read_during_write_mode_port_a      : string  := "NEW_DATA_NO_NBE_READ";
         read_during_write_mode_port_b      : string  := "NEW_DATA_NO_NBE_READ";
         widthad_a                          : natural := 1;
         widthad_b                          : natural := 1;
         width_a                            : natural := 1;
         width_b                            : natural := 1;
         width_byteena_a                    : natural := 1;
         width_byteena_b                    : natural := 1;
         wrcontrol_wraddress_reg_b          : string  := "CLOCK1"
      );
      port (
         address_a : in  std_logic_vector(widthad_a - 1 downto 0);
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
         width                              : natural := 1;
         widthad                            : natural := 1;
         width_byteena                      : natural := 1;
         wraddress_aclr                     : string  := "OFF";
         wraddress_reg                      : string  := "INCLOCK";
         wrcontrol_aclr                     : string  := "OFF";
         wrcontrol_reg                      : string  := "INCLOCK"
      );
      port (
         inclock   : in  std_logic := '1';
         wren      : in  std_logic := '0';
         data      : in  std_logic_vector(width - 1 downto 0) := (others => '0');
         wraddress : in  std_logic_vector(widthad - 1 downto 0) := (others => '0');
         rdaddress : in  std_logic_vector(widthad - 1 downto 0) := (others => '0');
         q         : out std_logic_vector(width - 1 downto 0)
      );
   end component;

end package;

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

entity altsyncram is
   generic (
      address_reg_b                      : string  := "CLOCK1";
      clock_enable_input_a               : string  := "NORMAL";
      clock_enable_input_b               : string  := "NORMAL";
      clock_enable_output_a              : string  := "BYPASS";
      clock_enable_output_b              : string  := "BYPASS";
      indata_reg_b                       : string  := "CLOCK1";
      init_file                          : string  := " ";
      intended_device_family             : string  := "Cyclone V";
      lpm_type                           : string  := "altsyncram";
      numwords_a                         : natural := 0;
      numwords_b                         : natural := 0;
      operation_mode                     : string  := "BIDIR_DUAL_PORT";
      outdata_aclr_a                     : string  := "NONE";
      outdata_aclr_b                     : string  := "NONE";
      outdata_reg_a                      : string  := "UNREGISTERED";
      outdata_reg_b                      : string  := "UNREGISTERED";
      power_up_uninitialized             : string  := "FALSE";
      read_during_write_mode_port_a      : string  := "NEW_DATA_NO_NBE_READ";
      read_during_write_mode_port_b      : string  := "NEW_DATA_NO_NBE_READ";
      widthad_a                          : natural := 1;
      widthad_b                          : natural := 1;
      width_a                            : natural := 1;
      width_b                            : natural := 1;
      width_byteena_a                    : natural := 1;
      width_byteena_b                    : natural := 1;
      wrcontrol_wraddress_reg_b          : string  := "CLOCK1"
   );
   port (
      address_a : in  std_logic_vector(widthad_a - 1 downto 0);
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
   function min_nat(a, b : natural) return natural is
   begin
      if a < b then return a; else return b; end if;
   end function;

   constant UNIT_W   : natural := min_nat(width_a, width_b);
   constant RATIO_A  : natural := width_a / UNIT_W;
   constant RATIO_B  : natural := width_b / UNIT_W;
   constant TOTAL_U  : natural := (2 ** widthad_a) * RATIO_A;

   type t_mem is array (0 to TOTAL_U - 1) of std_logic_vector(UNIT_W - 1 downto 0);
begin

   process (clock0, clock1)
      variable mem    : t_mem := (others => (others => '0'));
      variable idx_a  : natural;
      variable idx_b  : natural;
      variable lane_w : natural;
      variable word_a : std_logic_vector(width_a - 1 downto 0);
      variable word_b : std_logic_vector(width_b - 1 downto 0);
   begin
      if rising_edge(clock0) then
         if clocken0 = '1' then
            idx_a := to_integer(unsigned(address_a)) * RATIO_A;
            for r in 0 to RATIO_A - 1 loop
               word_a((r + 1) * UNIT_W - 1 downto r * UNIT_W) := mem(idx_a + r);
            end loop;

            if wren_a = '1' then
               lane_w := width_a / width_byteena_a;
               for b in 0 to width_byteena_a - 1 loop
                  if byteena_a(b) = '1' then
                     word_a((b + 1) * lane_w - 1 downto b * lane_w) := data_a((b + 1) * lane_w - 1 downto b * lane_w);
                  end if;
               end loop;
               for r in 0 to RATIO_A - 1 loop
                  mem(idx_a + r) := word_a((r + 1) * UNIT_W - 1 downto r * UNIT_W);
               end loop;
            end if;

            q_a <= word_a;
         end if;
      end if;

      if rising_edge(clock1) then
         if clocken1 = '1' then
            idx_b := to_integer(unsigned(address_b)) * RATIO_B;
            for r in 0 to RATIO_B - 1 loop
               word_b((r + 1) * UNIT_W - 1 downto r * UNIT_W) := mem(idx_b + r);
            end loop;

            if wren_b = '1' then
               lane_w := width_b / width_byteena_b;
               for b in 0 to width_byteena_b - 1 loop
                  if byteena_b(b) = '1' then
                     word_b((b + 1) * lane_w - 1 downto b * lane_w) := data_b((b + 1) * lane_w - 1 downto b * lane_w);
                  end if;
               end loop;
               for r in 0 to RATIO_B - 1 loop
                  mem(idx_b + r) := word_b((r + 1) * UNIT_W - 1 downto r * UNIT_W);
               end loop;
            end if;

            q_b <= word_b;
         end if;
      end if;
   end process;

end architecture;

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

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
      width                              : natural := 1;
      widthad                            : natural := 1;
      width_byteena                      : natural := 1;
      wraddress_aclr                     : string  := "OFF";
      wraddress_reg                      : string  := "INCLOCK";
      wrcontrol_aclr                     : string  := "OFF";
      wrcontrol_reg                      : string  := "INCLOCK"
   );
   port (
      inclock   : in  std_logic := '1';
      wren      : in  std_logic := '0';
      data      : in  std_logic_vector(width - 1 downto 0) := (others => '0');
      wraddress : in  std_logic_vector(widthad - 1 downto 0) := (others => '0');
      rdaddress : in  std_logic_vector(widthad - 1 downto 0) := (others => '0');
      q         : out std_logic_vector(width - 1 downto 0)
   );
end entity;

architecture sim of altdpram is
   type t_mem is array (0 to (2 ** widthad) - 1) of std_logic_vector(width - 1 downto 0);
   signal mem : t_mem := (others => (others => '0'));
begin

   process (inclock)
   begin
      if rising_edge(inclock) then
         if wren = '1' then
            mem(to_integer(unsigned(wraddress))) <= data;
         end if;
      end if;
   end process;

   q <= mem(to_integer(unsigned(rdaddress)));

end architecture;
