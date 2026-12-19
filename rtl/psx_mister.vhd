library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

-- Top-level Sony ZN-2 (COH-3002T) base hardware wrapper matching RayCrisis.sv u_zn2_core.
entity psx_mister is
   generic
   (
      is_simu            : std_logic := '0'
   );
   port
   (
      clk_50m            : in  std_logic;
      clk_100m           : in  std_logic;
      clk_spu1x          : in  std_logic;
      clk_spu2x          : in  std_logic;
      clk_vid            : in  std_logic;
      reset              : in  std_logic;
      pause              : in  std_logic;

      ram_refresh        : out std_logic;
      ram_dataWrite      : out std_logic_vector(31 downto 0);
      ram_dataRead32     : in  std_logic_vector(31 downto 0);
      ram_Adr            : out std_logic_vector(24 downto 0);
      ram_cntDMA         : out std_logic_vector(1 downto 0);
      ram_be             : out std_logic_vector(3 downto 0);
      ram_rnw            : out std_logic;
      ram_ena            : out std_logic;
      ram_dma            : out std_logic;
      ram_cache          : out std_logic;
      ram_done           : in  std_logic;
      ram_dmafifo_adr    : out std_logic_vector(22 downto 0);
      ram_dmafifo_data   : out std_logic_vector(31 downto 0);
      ram_dmafifo_empty  : out std_logic;
      ram_dmafifo_read   : in  std_logic;
      cache_wr           : in  std_logic_vector(3 downto 0);
      cache_data         : in  std_logic_vector(31 downto 0);
      cache_addr         : in  std_logic_vector(7 downto 0);
      dma_wr             : in  std_logic;
      dma_reqprocessed   : in  std_logic;
      dma_data           : in  std_logic_vector(31 downto 0);

      vram_pause         : in  std_logic;
      vram_paused        : out std_logic;
      vram_BUSY          : in  std_logic;
      vram_DOUT          : in  std_logic_vector(63 downto 0);
      vram_DOUT_READY    : in  std_logic;
      vram_BURSTCNT      : out std_logic_vector(7 downto 0);
      vram_ADDR          : out std_logic_vector(20 downto 0);
      vram_DIN           : out std_logic_vector(63 downto 0);
      vram_BE            : out std_logic_vector(7 downto 0);
      vram_WE            : out std_logic;
      vram_RD            : out std_logic;

      spu_ddr_req        : out std_logic;
      spu_ddr_ack        : in  std_logic;
      spu_ddr_we         : out std_logic;
      spu_ddr_rd         : out std_logic;
      spu_ddr_addr       : out std_logic_vector(19 downto 0);
      spu_ddr_din        : out std_logic_vector(63 downto 0);
      spu_ddr_be         : out std_logic_vector(7 downto 0);
      spu_ddr_dout       : in  std_logic_vector(63 downto 0);
      spu_ddr_dout_ready : in  std_logic;

      exp1_addr          : out std_logic_vector(22 downto 0);
      exp1_wdata         : out std_logic_vector(15 downto 0);
      exp1_width16       : out std_logic;
      exp1_rd            : out std_logic;
      exp1_wr            : out std_logic;
      exp1_rdata         : in  std_logic_vector(15 downto 0);
      exp1_busy          : in  std_logic;

      exp3_addr          : out std_logic_vector(20 downto 0);
      exp3_wdata         : out std_logic_vector(15 downto 0);
      exp3_width16       : out std_logic;
      exp3_rd            : out std_logic;
      exp3_wr            : out std_logic;
      exp3_rdata         : in  std_logic_vector(15 downto 0);
      exp3_busy          : in  std_logic;

      spu_sync_trig      : in  std_logic;
      spu_sync_addr      : in  std_logic_vector(9 downto 0);
      spu_sync_ready     : out std_logic;

      sio0_sck           : out std_logic;
      sio0_txd           : out std_logic;
      sio0_dtr           : out std_logic;
      sio0_rxd           : in  std_logic;
      sio0_dsr           : in  std_logic;

      hsync              : out std_logic;
      vsync              : out std_logic;
      hblank             : out std_logic;
      vblank             : out std_logic;
      video_ce           : out std_logic;
      video_interlace    : out std_logic;
      video_r            : out std_logic_vector(7 downto 0);
      video_g            : out std_logic_vector(7 downto 0);
      video_b            : out std_logic_vector(7 downto 0);
      video_hResMode     : out std_logic_vector(2 downto 0);

      spu_audio_l        : out signed(15 downto 0);
      spu_audio_r        : out signed(15 downto 0);
      spu_audio_tick     : out std_logic
   );
end entity;

architecture arch of psx_mister is
begin

   ipsx_top : entity work.psx_top
   generic map
   (
      is_simu            => is_simu
   )
   port map
   (
      clk_50m            => clk_50m,
      clk_100m           => clk_100m,
      clk_spu1x          => clk_spu1x,
      clk_spu2x          => clk_spu2x,
      clk_vid            => clk_vid,
      reset              => reset,
      pause              => pause,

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

      vram_pause         => vram_pause,
      vram_paused        => vram_paused,
      vram_BUSY          => vram_BUSY,
      vram_DOUT          => vram_DOUT,
      vram_DOUT_READY    => vram_DOUT_READY,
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

end architecture;
