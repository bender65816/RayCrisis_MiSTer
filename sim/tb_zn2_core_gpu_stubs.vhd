-- SPDX-License-Identifier: GPL-2.0-or-later
-- Simulation-only stubs for console OSD/lightgun overlay entities (all disabled on ZN-2)
-- referenced by untouched Track 1B gpu_videoout.vhd so GHDL elaborates psx_mister with 0 edits to rtl/gpu*.vhd.

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

entity gpu_overlay is
   generic (
      COLS         : natural;
      BACKGROUNDON : std_logic;
      RGB_BACK     : std_logic_vector(23 downto 0);
      RGB_FRONT    : std_logic_vector(23 downto 0);
      OFFSETX      : integer;
      OFFSETY      : integer
   );
   port (
      clk              : in  std_logic;
      ce               : in  std_logic;
      ena              : in  std_logic;
      i_pixel_out_x    : in  integer;
      i_pixel_out_y    : in  integer;
      o_pixel_out_data : out std_logic_vector(23 downto 0) := (others => '0');
      o_pixel_out_ena  : out std_logic := '0';
      textstring       : in  unsigned(0 to COLS * 8 - 1)
   );
end entity;

architecture stub of gpu_overlay is
begin
   o_pixel_out_data <= (others => '0');
   o_pixel_out_ena  <= '0';
end architecture;

library IEEE;
use IEEE.std_logic_1164.all;

entity gpu_crosshair is
   port (
      clk         : in  std_logic;
      ce          : in  std_logic;
      vsync       : in  std_logic;
      hblank      : in  std_logic;
      xpos_cross  : in  integer;
      ypos_cross  : in  integer;
      xpos_screen : in  integer;
      ypos_screen : in  integer;
      out_ena     : out std_logic
   );
end entity;

architecture stub of gpu_crosshair is
begin
   out_ena <= '0';
end architecture;

library IEEE;
use IEEE.std_logic_1164.all;

entity justifier_sensor is
   port (
      clk         : in  std_logic;
      clkvid      : in  std_logic;
      ce          : in  std_logic;
      vsync       : in  std_logic;
      hblank      : in  std_logic;
      offscreen   : in  std_logic;
      xpos_gun    : in  integer;
      ypos_gun    : in  integer;
      xpos_screen : in  integer;
      ypos_screen : in  integer;
      out_irq10   : out std_logic
   );
end entity;

architecture stub of justifier_sensor is
begin
   out_irq10 <= '0';
end architecture;
