library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

library MEM;
use work.pexport.all;

-- Sony ZN-2 (COH-3002T) Base Complex:
-- CXD8661R 50.000 MHz CPU/GTE/DMA/MDEC/BIU (100.000 MHz 2x internal),
-- CXD8654Q GPU (clk_50m / clk_100m / clk_vid),
-- CXD2925Q SPU + Root Counters + SIO0 in native 33.868800 MHz / 67.737600 MHz domain.
entity psx_top is
   generic
   (
      is_simu               : std_logic := '0'
   );
   port
   (
      clk_50m               : in  std_logic;
      clk_100m              : in  std_logic;
      clk_spu1x             : in  std_logic;
      clk_spu2x             : in  std_logic;
      clk_vid               : in  std_logic;
      reset                 : in  std_logic;
      pause                 : in  std_logic;

      -- 100 MHz Open-Page SDR SDRAM interface (4 MB Main RAM + 512 KB BIOS)
      ram_refresh           : out std_logic;
      ram_dataWrite         : out std_logic_vector(31 downto 0);
      ram_dataRead32        : in  std_logic_vector(31 downto 0);
      ram_Adr               : out std_logic_vector(24 downto 0);
      ram_cntDMA            : out std_logic_vector(1 downto 0);
      ram_be                : out std_logic_vector(3 downto 0) := (others => '0');
      ram_rnw               : out std_logic;
      ram_ena               : out std_logic;
      ram_dma               : out std_logic;
      ram_cache             : out std_logic;
      ram_done              : in  std_logic;
      ram_dmafifo_adr       : out std_logic_vector(22 downto 0);
      ram_dmafifo_data      : out std_logic_vector(31 downto 0);
      ram_dmafifo_empty     : out std_logic;
      ram_dmafifo_read      : in  std_logic;
      cache_wr              : in  std_logic_vector(3 downto 0);
      cache_data            : in  std_logic_vector(31 downto 0);
      cache_addr            : in  std_logic_vector(7 downto 0);
      dma_wr                : in  std_logic;
      dma_reqprocessed      : in  std_logic;
      dma_data              : in  std_logic_vector(31 downto 0);

      -- 2 MB VRAM DDR3 interface (100 MHz)
      vram_pause            : in  std_logic;
      vram_paused           : out std_logic;
      vram_BUSY             : in  std_logic;
      vram_DOUT             : in  std_logic_vector(63 downto 0);
      vram_DOUT_READY       : in  std_logic;
      vram_BURSTCNT         : out std_logic_vector(7 downto 0);
      vram_ADDR             : out std_logic_vector(20 downto 0);
      vram_DIN              : out std_logic_vector(63 downto 0);
      vram_BE               : out std_logic_vector(7 downto 0);
      vram_WE               : out std_logic;
      vram_RD               : out std_logic;

      -- 512 KB SPU RAM DDR3 interface (100 MHz single-beat client)
      spu_ddr_req           : out std_logic := '0';
      spu_ddr_ack           : in  std_logic;
      spu_ddr_we            : out std_logic := '0';
      spu_ddr_rd            : out std_logic := '0';
      spu_ddr_addr          : out std_logic_vector(19 downto 0) := (others => '0');
      spu_ddr_din           : out std_logic_vector(63 downto 0) := (others => '0');
      spu_ddr_be            : out std_logic_vector(7 downto 0) := (others => '0');
      spu_ddr_dout          : in  std_logic_vector(63 downto 0);
      spu_ddr_dout_ready    : in  std_logic;

      -- EXP1 external bus (0x1F000000..0x1F7FFFFF, 8 MB)
      exp1_addr             : out std_logic_vector(22 downto 0);
      exp1_wdata            : out std_logic_vector(15 downto 0);
      exp1_width16          : out std_logic;
      exp1_rd               : out std_logic;
      exp1_wr               : out std_logic;
      exp1_rdata            : in  std_logic_vector(15 downto 0);
      exp1_busy             : in  std_logic;

      -- EXP3 external bus (0x1FA00000..0x1FBFFFFF, 2 MB)
      exp3_addr             : out std_logic_vector(20 downto 0);
      exp3_wdata            : out std_logic_vector(15 downto 0);
      exp3_width16          : out std_logic;
      exp3_rd               : out std_logic;
      exp3_wr               : out std_logic;
      exp3_rdata            : in  std_logic_vector(15 downto 0);
      exp3_busy             : in  std_logic;

      -- ZN-2 hardware SPU read-sync bridge (0x1FA51C00 trigger / 0x1FA60000[3] ready)
      spu_sync_trig         : in  std_logic;
      spu_sync_addr         : in  std_logic_vector(9 downto 0);
      spu_sync_ready        : out std_logic := '1';

      -- Synchronous SIO0 serial pins (CAT702 security dongles)
      sio0_sck              : out std_logic;
      sio0_txd              : out std_logic;
      sio0_dtr              : out std_logic;
      sio0_rxd              : in  std_logic;
      sio0_dsr              : in  std_logic;

      -- Video output (clk_vid)
      hsync                 : out std_logic;
      vsync                 : out std_logic;
      hblank                : out std_logic;
      vblank                : out std_logic;
      video_ce              : out std_logic;
      video_interlace       : out std_logic;
      video_r               : out std_logic_vector(7 downto 0);
      video_g               : out std_logic_vector(7 downto 0);
      video_b               : out std_logic_vector(7 downto 0);
      video_hResMode        : out std_logic_vector(2 downto 0);

      -- SPU 44.1 kHz stereo audio output (clk_spu1x)
      spu_audio_l           : out signed(15 downto 0);
      spu_audio_r           : out signed(15 downto 0);
      spu_audio_tick        : out std_logic
   );
end entity;

architecture arch of psx_top is

   -- Synchronous 64-cycle power-on / soft reset sequencer (clk_50m)
   signal rst_hold_cnt           : unsigned(6 downto 0) := (others => '0');
   signal reset_intern           : std_logic := '1';

   -- 50 MHz / 100 MHz 1:2 phase strobe
   signal ce                     : std_logic := '0';
   signal clk1xToggle            : std_logic := '0';
   signal clk1xToggle2x          : std_logic := '0';
   signal clk2xIndex             : std_logic := '0';
   signal clk3xIndex             : std_logic := '0';

   -- 33.8688 MHz / 67.7376 MHz 1:2 phase strobe
   signal spu1xToggle            : std_logic := '0';
   signal spu1xToggle2x          : std_logic := '0';
   signal spu_clk2xIndex         : std_logic := '0';

   signal pausing                : std_logic := '0';
   signal allowunpause           : std_logic;

   -- Savestate tie-offs (console savestates removed; SS_reset pulses at start of reset_intern to load power-on ss_in defaults)
   signal loading_savestate      : std_logic := '0';
   signal SS_reset               : std_logic := '1';
   signal ss_rst_spu1x_s1        : std_logic := '1';
   signal ss_rst_spu1x_s2        : std_logic := '1';
   signal SS_DataWrite           : std_logic_vector(31 downto 0) := (others => '0');
   signal SS_Adr                 : unsigned(18 downto 0) := (others => '0');
   signal SS_wren                : std_logic_vector(16 downto 0) := (others => '0');
   signal SS_rden                : std_logic_vector(16 downto 0) := (others => '0');

   signal SS_Idle                : std_logic;
   signal SS_Idle_gpu            : std_logic;
   signal SS_Idle_mdec           : std_logic;
   signal SS_Idle_spu            : std_logic;
   signal SS_idle_irq            : std_logic;
   signal SS_idle_cpu            : std_logic;
   signal SS_idle_gte            : std_logic;
   signal SS_idle_dma            : std_logic;

   -- BIU / Memory Controller buses
   signal ramsize_cfg            : std_logic_vector(31 downto 0);
   signal bios_memctrl           : unsigned(13 downto 0);
   signal ex1_memctrl            : unsigned(13 downto 0);
   signal ex2_memctrl            : unsigned(13 downto 0);
   signal ex3_memctrl            : unsigned(13 downto 0);
   signal cd_memctrl             : unsigned(13 downto 0);
   signal spu_memctrl            : unsigned(13 downto 0);

   signal com0_delay             : unsigned(3 downto 0);
   signal com1_delay             : unsigned(3 downto 0);
   signal com2_delay             : unsigned(3 downto 0);
   signal com3_delay             : unsigned(3 downto 0);

   signal dma_spu_timing_on      : std_logic;
   signal dma_spu_timing_value   : unsigned(3 downto 0);

   signal bus_memc_addr          : unsigned(5 downto 0);
   signal bus_memc_dataWrite     : std_logic_vector(31 downto 0);
   signal bus_memc_read          : std_logic;
   signal bus_memc_write         : std_logic;
   signal bus_memc_dataRead      : std_logic_vector(31 downto 0);

   signal bus_pad_addr           : unsigned(3 downto 0);
   signal bus_pad_dataWrite      : std_logic_vector(31 downto 0);
   signal bus_pad_read           : std_logic;
   signal bus_pad_write          : std_logic;
   signal bus_pad_writeMask      : std_logic_vector(3 downto 0);
   signal bus_pad_dataRead       : std_logic_vector(31 downto 0);
   signal bus_pad_stall          : std_logic;

   signal bus_sio_addr           : unsigned(3 downto 0);
   signal bus_sio_dataWrite      : std_logic_vector(31 downto 0);
   signal bus_sio_read           : std_logic;
   signal bus_sio_write          : std_logic;
   signal bus_sio_writeMask      : std_logic_vector(3 downto 0);
   signal bus_sio_dataRead       : std_logic_vector(31 downto 0);
   signal bus_sio_stall          : std_logic;

   signal bus_memc2_addr         : unsigned(3 downto 0);
   signal bus_memc2_dataWrite    : std_logic_vector(31 downto 0);
   signal bus_memc2_read         : std_logic;
   signal bus_memc2_write        : std_logic;
   signal bus_memc2_dataRead     : std_logic_vector(31 downto 0);

   signal bus_irq_addr           : unsigned(3 downto 0);
   signal bus_irq_dataWrite      : std_logic_vector(31 downto 0);
   signal bus_irq_read           : std_logic;
   signal bus_irq_write          : std_logic;
   signal bus_irq_dataRead       : std_logic_vector(31 downto 0);

   signal bus_dma_addr           : unsigned(6 downto 0);
   signal bus_dma_dataWrite      : std_logic_vector(31 downto 0);
   signal bus_dma_read           : std_logic;
   signal bus_dma_write          : std_logic;
   signal bus_dma_dataRead       : std_logic_vector(31 downto 0);

   signal bus_tmr_addr           : unsigned(5 downto 0);
   signal bus_tmr_dataWrite      : std_logic_vector(31 downto 0);
   signal bus_tmr_read           : std_logic;
   signal bus_tmr_write          : std_logic;
   signal bus_tmr_dataRead       : std_logic_vector(31 downto 0);
   signal bus_tmr_stall          : std_logic;

   signal bus_cd_addr            : unsigned(3 downto 0);
   signal bus_cd_dataWrite       : std_logic_vector(7 downto 0);
   signal bus_cd_read            : std_logic;
   signal bus_cd_write           : std_logic;

   signal bus_gpu_addr           : unsigned(3 downto 0);
   signal bus_gpu_dataWrite      : std_logic_vector(31 downto 0);
   signal bus_gpu_read           : std_logic;
   signal bus_gpu_write          : std_logic;
   signal bus_gpu_dataRead       : std_logic_vector(31 downto 0);
   signal bus_gpu_stall          : std_logic;

   signal bus_mdec_addr          : unsigned(3 downto 0);
   signal bus_mdec_dataWrite     : std_logic_vector(31 downto 0);
   signal bus_mdec_read          : std_logic;
   signal bus_mdec_write         : std_logic;
   signal bus_mdec_dataRead      : std_logic_vector(31 downto 0);

   signal bus_spu_addr           : unsigned(9 downto 0);
   signal bus_spu_dataWrite      : std_logic_vector(15 downto 0);
   signal bus_spu_read           : std_logic;
   signal bus_spu_write          : std_logic;
   signal bus_spu_dataRead       : std_logic_vector(15 downto 0) := (others => '0');
   signal bus_spu_busy           : std_logic := '0';

   signal bus_exp2_addr          : unsigned(12 downto 0);
   signal bus_exp2_dataWrite     : std_logic_vector(7 downto 0);
   signal bus_exp2_read          : std_logic;
   signal bus_exp2_write         : std_logic;
   signal bus_exp2_dataRead      : std_logic_vector(7 downto 0);

   -- Memory mux <-> CPU / RAM
   signal memMuxIdle             : std_logic;
   signal memMuxBusFree          : std_logic;

   signal mem_request            : std_logic;
   signal mem_rnw                : std_logic;
   signal mem_isData             : std_logic;
   signal mem_isCache            : std_logic;
   signal mem_oldtagvalids       : std_logic_vector(3 downto 0);
   signal mem_addressInstr       : unsigned(31 downto 0);
   signal mem_addressData        : unsigned(31 downto 0);
   signal mem_reqsize            : unsigned(1 downto 0);
   signal mem_writeMask          : std_logic_vector(3 downto 0);
   signal mem_dataWrite          : std_logic_vector(31 downto 0);
   signal mem_dataRead           : std_logic_vector(31 downto 0);
   signal mem_done               : std_logic;
   signal mem_fifofull           : std_logic;
   signal mem_tagvalids          : std_logic_vector(3 downto 0);

   signal ram_next_cpu           : std_logic := '0';
   signal ram_cpu_dataWrite      : std_logic_vector(31 downto 0);
   signal ram_cpu_Adr            : std_logic_vector(24 downto 0);
   signal ram_cpu_be             : std_logic_vector(3 downto 0);
   signal ram_cpu_rnw            : std_logic;
   signal ram_cpu_ena            : std_logic;
   signal ram_cpu_cache          : std_logic;
   signal ram_cpu_done           : std_logic;

   -- GPU signals
   signal vblank_tmr             : std_logic;
   signal hblank_tmr             : std_logic;
   signal dotclock               : std_logic;
   signal gpu_vram_addr          : std_logic_vector(27 downto 0);

   -- Interrupts
   signal irqRequest             : std_logic;
   signal irq_VBLANK             : std_logic;
   signal irq_GPU                : std_logic;
   signal irq_DMA                : std_logic;
   signal irq_TIMER0             : std_logic;
   signal irq_TIMER1             : std_logic;
   signal irq_TIMER2             : std_logic;
   signal irq_PAD                : std_logic;
   signal irq_SIO                : std_logic;
   signal irq_SPU                : std_logic := '0';

   -- DMA
   signal cpuPaused              : std_logic := '0';
   signal dmaOn                  : std_logic;
   signal dmaRequest             : std_logic;
   signal dmaPrioRequest         : std_logic;
   signal dmaListGap             : std_logic;
   signal dmaListGapUsed         : std_logic := '0';
   signal dmaListGapExtra        : unsigned(2 downto 0) := (others => '0');
   signal dmaStallCPU            : std_logic;
   signal canDMA                 : std_logic;

   signal ram_dma_Adr            : std_logic_vector(22 downto 0);
   signal ram_dma_ena            : std_logic;

   signal dma_cache_Adr          : std_logic_vector(20 downto 0);
   signal dma_cache_data         : std_logic_vector(31 downto 0);
   signal dma_cache_write        : std_logic;

   signal gpu_dmaRequest         : std_logic;
   signal gpu_dmaDrawActive      : std_logic;
   signal DMA_GPU_waiting        : std_logic;
   signal DMA_GPU_writeEna       : std_logic;
   signal DMA_GPU_readEna        : std_logic;
   signal DMA_GPU_write          : std_logic_vector(31 downto 0);
   signal DMA_GPU_read           : std_logic_vector(31 downto 0);

   signal mdec_dmaWriteRequest   : std_logic;
   signal mdec_dmaReadRequest    : std_logic;
   signal DMA_MDEC_writeEna      : std_logic := '0';
   signal DMA_MDEC_readEna       : std_logic := '0';
   signal DMA_MDEC_write         : std_logic_vector(31 downto 0);
   signal DMA_MDEC_read          : std_logic_vector(31 downto 0);

   signal DMA_CD_readEna         : std_logic;

   signal spu_dmaRequest_spu     : std_logic;
   signal spu_dmaRequest_50m     : std_logic := '0';
   signal DMA_SPU_writeEna       : std_logic := '0';
   signal DMA_SPU_readEna        : std_logic := '0';
   signal DMA_SPU_write          : std_logic_vector(15 downto 0);
   signal DMA_SPU_read           : std_logic_vector(15 downto 0) := (others => '0');

   -- CPU & GTE
   signal stallNext              : std_logic;
   signal gte_busy               : std_logic;
   signal gte_readEna            : std_logic;
   signal gte_readAddr           : unsigned(5 downto 0);
   signal gte_readData           : unsigned(31 downto 0);
   signal gte_writeAddr          : unsigned(5 downto 0);
   signal gte_writeData          : unsigned(31 downto 0);
   signal gte_writeEna           : std_logic;
   signal gte_cmdData            : unsigned(31 downto 0);
   signal gte_cmdEna             : std_logic;
   signal debug_firstGTE         : std_logic;

   -- Unused error flags
   signal errorCPU               : std_logic;
   signal errorCPU2              : std_logic;
   signal errorLINE              : std_logic;
   signal errorRECT              : std_logic;
   signal errorPOLY              : std_logic;
   signal errorGPU               : std_logic;
   signal errorMASK              : std_logic;
   signal errorCHOP              : std_logic;
   signal errorGPUFIFO           : std_logic;
   signal errorSPUTIME           : std_logic;
   signal errorDMACPU            : std_logic;
   signal errorDMAFIFO           : std_logic;
   signal errorTimer             : std_logic;
   signal errorBuswidth          : std_logic;

   -- -------------------------------------------------------------------------
   -- SPU 33.8688 MHz <-> 50 MHz CDC Bridge Signals
   -- -------------------------------------------------------------------------
   signal rst_spu1x_s1           : std_logic := '1';
   signal rst_spu1x_s2           : std_logic := '1';
   signal ce_spu1x_s1            : std_logic := '0';
   signal ce_spu1x_s2            : std_logic := '0';
   signal cpuPaused_spu1x_s1     : std_logic := '0';
   signal cpuPaused_spu1x_s2     : std_logic := '0';

   signal spu_sound_left_slv     : std_logic_vector(15 downto 0);
   signal spu_sound_right_slv    : std_logic_vector(15 downto 0);
   signal spu_tick_spu           : std_logic;
   signal spu_irqOut_spu         : std_logic;

   signal spu_bus_addr_spu       : unsigned(9 downto 0) := (others => '0');
   signal spu_bus_wdata_spu      : std_logic_vector(15 downto 0) := (others => '0');
   signal spu_bus_read_spu       : std_logic := '0';
   signal spu_bus_write_spu      : std_logic := '0';
   signal spu_bus_rdata_spu      : std_logic_vector(15 downto 0);
   signal spu_dma_write_spu      : std_logic := '0';
   signal spu_dma_wdata_spu      : std_logic_vector(15 downto 0) := (others => '0');
   signal spu_dma_read_spu       : std_logic := '0';
   signal spu_dma_rdata_spu      : std_logic_vector(15 downto 0);

   -- 64-entry dual-clock Gray-pointer async write/DMA4 FIFO (clk_50m -> clk_spu1x, MLAB async read)
   signal spu_wr_we              : std_logic;
   signal spu_wr_d               : std_logic_vector(26 downto 0);
   signal spu_wr_q               : std_logic_vector(26 downto 0);
   signal spu_wr_bin             : unsigned(6 downto 0) := (others => '0');
   signal spu_wr_gray            : std_logic_vector(6 downto 0) := (others => '0');
   signal spu_wr_gray_spu_s1     : std_logic_vector(6 downto 0) := (others => '0');
   signal spu_wr_gray_spu_s2     : std_logic_vector(6 downto 0) := (others => '0');

   signal spu_rd_bin             : unsigned(6 downto 0) := (others => '0');
   signal spu_rd_gray            : std_logic_vector(6 downto 0) := (others => '0');
   signal spu_rd_gray_50_s1      : std_logic_vector(6 downto 0) := (others => '0');
   signal spu_rd_gray_50_s2      : std_logic_vector(6 downto 0) := (others => '0');

   signal dma_skid_valid         : std_logic := '0';
   signal dma_skid_data          : std_logic_vector(15 downto 0) := (others => '0');

   signal spu_dmaReq_50_s1       : std_logic := '0';
   signal spu_dmaReq_50_s2       : std_logic := '0';
   signal spu_idle_50_s1         : std_logic := '1';
   signal spu_idle_50_s2         : std_logic := '1';

   -- SPU read + 0x1FA51C00 prefetch handshake
   type tspu_rd_state is (SPU_RD_IDLE, SPU_RD_SETTLE, SPU_RD_ISSUE, SPU_RD_CAPTURE);
   signal spu_rd_state           : tspu_rd_state := SPU_RD_IDLE;

   signal spu_prefetch_latch     : std_logic_vector(15 downto 0) := (others => '0');
   signal spu_prefetch_addr      : unsigned(9 downto 0) := (others => '0');
   signal spu_prefetch_valid     : std_logic := '0';

   signal spu_rd_req_tog_50m     : std_logic := '0';
   signal spu_rd_addr_50m        : unsigned(9 downto 0) := (others => '0');
   signal spu_rd_busy_50m        : std_logic := '0';
   signal spu_rd_is_prefetch     : std_logic := '0';
   signal spu_deliver_to_bus     : std_logic := '0';
   signal spu_direct_queued      : std_logic := '0';
   signal spu_direct_addr_q      : unsigned(9 downto 0) := (others => '0');
   signal spu_prefetch_queued    : std_logic := '0';

   signal spu_rd_req_spu_s1      : std_logic := '0';
   signal spu_rd_req_spu_s2      : std_logic := '0';
   signal spu_rd_ack_tog_spu     : std_logic := '0';
   signal spu_rd_rsp_data_spu    : std_logic_vector(15 downto 0) := (others => '0');
   signal spu_rd_ack_50_s1       : std_logic := '0';
   signal spu_rd_ack_50_s2       : std_logic := '0';
   signal spu_rd_ack_seen_50     : std_logic := '0';

   -- SPU IRQ9 handshake (clk_spu1x -> clk_50m)
   signal spu_irq_req_tog        : std_logic := '0';
   signal spu_irq_queued         : std_logic := '0';
   signal spu_irq_ack_spu_s1     : std_logic := '0';
   signal spu_irq_ack_spu_s2     : std_logic := '0';
   signal spu_irq_req_50_s1      : std_logic := '0';
   signal spu_irq_req_50_s2      : std_logic := '0';
   signal spu_irq_ack_tog_50     : std_logic := '0';

   -- -------------------------------------------------------------------------
   -- SPU DDR3 Port CDC Bridge (clk_spu2x <-> clk_100m)
   -- -------------------------------------------------------------------------
   signal rst_spu2x_s1           : std_logic := '1';
   signal rst_spu2x_s2           : std_logic := '1';

   signal memSPU_request         : std_logic;
   signal memSPU_ack             : std_logic := '0';
   signal memSPU_BURSTCNT        : std_logic_vector(7 downto 0);
   signal memSPU_ADDR            : std_logic_vector(19 downto 0);
   signal memSPU_DIN             : std_logic_vector(63 downto 0);
   signal memSPU_BE              : std_logic_vector(7 downto 0);
   signal memSPU_WE              : std_logic;
   signal memSPU_RD              : std_logic;
   signal memSPU_DOUT            : std_logic_vector(63 downto 0) := (others => '0');
   signal memSPU_DOUT_READY      : std_logic := '0';

   type ts2x_state is (S2X_IDLE, S2X_WAIT_WR_DONE, S2X_WAIT_RD_DONE, S2X_STREAM_RD, S2X_WAIT_REQ_LOW);
   signal s2x_state              : ts2x_state := S2X_IDLE;

   signal s2x_cmd_we             : std_logic := '0';
   signal s2x_cmd_rd             : std_logic := '0';
   signal s2x_cmd_cnt            : unsigned(3 downto 0) := (others => '0');
   signal s2x_cmd_addr           : unsigned(19 downto 0) := (others => '0');
   signal s2x_cmd_din            : std_logic_vector(63 downto 0) := (others => '0');
   signal s2x_cmd_be             : std_logic_vector(7 downto 0) := (others => '0');
   signal s2x_rd_idx             : integer range 0 to 7 := 0;

   signal ddr_req_tog_s2x        : std_logic := '0';
   signal ddr_ack_s2x_s1         : std_logic := '0';
   signal ddr_ack_s2x_s2         : std_logic := '0';

   type td100_state is (D100_IDLE, D100_WR_ACK, D100_RD_ACK, D100_RD_DATA);
   signal d100_state             : td100_state := D100_IDLE;

   signal d100_rd_we             : std_logic;
   signal d100_rd_q              : std_logic_vector(63 downto 0);
   signal d100_addr              : unsigned(19 downto 0) := (others => '0');
   signal d100_rem               : unsigned(3 downto 0) := (others => '0');
   signal d100_idx               : integer range 0 to 7 := 0;

   signal ddr_req_100_s1         : std_logic := '0';
   signal ddr_req_100_s2         : std_logic := '0';
   signal ddr_ack_tog_100        : std_logic := '0';

-- synthesis translate_off
   signal cpu_done               : std_logic;
   signal cpu_export             : cpu_export_type;
   signal export_8               : std_logic_vector(7 downto 0);
   signal export_16              : std_logic_vector(15 downto 0);
   signal export_32              : std_logic_vector(31 downto 0);
   signal export_irq             : unsigned(15 downto 0);
   signal export_gtm             : unsigned(11 downto 0);
   signal export_line            : unsigned(11 downto 0);
   signal export_gpus            : unsigned(31 downto 0);
   signal export_gobj            : unsigned(15 downto 0);
   signal export_t_current0      : unsigned(15 downto 0);
   signal export_t_current1      : unsigned(15 downto 0);
   signal export_t_current2      : unsigned(15 downto 0);
-- synthesis translate_on

   function gray_to_bin7(g : std_logic_vector(6 downto 0)) return unsigned is
      variable b : unsigned(6 downto 0);
   begin
      b(6) := g(6);
      for i in 5 downto 0 loop
         b(i) := b(i + 1) xor g(i);
      end loop;
      return b;
   end function;

begin

   -- Synchronous 64-cycle power-on / reset sequencer on clk_50m
   process (clk_50m)
   begin
      if rising_edge(clk_50m) then
         SS_wren      <= (others => '0');
         SS_Adr       <= (others => '0');
         SS_DataWrite <= (others => '0');

         if (reset = '1') then
            rst_hold_cnt <= (others => '0');
            reset_intern <= '1';
            SS_reset     <= '1';
         elsif (rst_hold_cnt < 64) then
            rst_hold_cnt <= rst_hold_cnt + 1;
            reset_intern <= '1';
            if (rst_hold_cnt < 4) then
               SS_reset <= '1';
            else
               SS_reset <= '0';
               if (rst_hold_cnt = 8) then
                  -- Initialize GPU video timing scanline 0 inVsync = '1', nextHCount = 3413
                  SS_Adr       <= to_unsigned(4, 19);
                  SS_DataWrite <= x"00020D55";
                  SS_wren(2)   <= '1';
               end if;
            end if;
         else
            reset_intern <= '0';
            SS_reset     <= '0';
         end if;
      end if;
   end process;

   -- 50 MHz / 100 MHz synchronous 1:2 phase strobe
   process (clk_50m)
   begin
      if rising_edge(clk_50m) then
         clk1xToggle <= not clk1xToggle;
      end if;
   end process;

   process (clk_100m)
   begin
      if rising_edge(clk_100m) then
         clk1xToggle2x <= clk1xToggle;
         clk2xIndex    <= '0';
         if (clk1xToggle2x = clk1xToggle) then
            clk2xIndex <= '1';
         end if;
      end if;
   end process;

   clk3xIndex <= clk2xIndex;

   -- 33.8688 MHz / 67.7376 MHz synchronous 1:2 phase strobe
   process (clk_spu1x)
   begin
      if rising_edge(clk_spu1x) then
         spu1xToggle <= not spu1xToggle;
      end if;
   end process;

   process (clk_spu2x)
   begin
      if rising_edge(clk_spu2x) then
         spu1xToggle2x  <= spu1xToggle;
         spu_clk2xIndex <= '0';
         if (spu1xToggle2x = spu1xToggle) then
            spu_clk2xIndex <= '1';
         end if;
      end if;
   end process;

   SS_Idle <= SS_Idle_gpu and SS_Idle_mdec and spu_idle_50_s2 and SS_idle_irq and SS_idle_cpu and SS_idle_gte and SS_idle_dma;

   -- DMA arbitration and pause sequencing
   canDMA <= (memMuxIdle or (dmaPrioRequest and memMuxBusFree)) when (dmaListGapExtra = 0) else '0';

   process (clk_50m)
   begin
      if rising_edge(clk_50m) then
         if (dmaListGap = '0') then
            dmaListGapUsed <= '0';
         elsif (memMuxBusFree = '0') then
            dmaListGapUsed <= '1';
         end if;

         if (dmaListGap = '1' and dmaListGapUsed = '0' and ram_cpu_ena = '1' and cpuPaused = '0') then
            if (ram_cpu_rnw = '0') then
               dmaListGapExtra <= "100";
            elsif (ram_cpu_Adr(24 downto 23) = "01") then
               dmaListGapExtra <= "001";
            end if;
         elsif (dmaListGapExtra > 0 and memMuxBusFree = '1') then
            dmaListGapExtra <= dmaListGapExtra - 1;
         end if;
      end if;
   end process;

   process (clk_50m)
   begin
      if rising_edge(clk_50m) then
         if (reset = '1' or pausing = '1') then
            ce <= '0';
            if (reset_intern = '1') then
               cpuPaused <= '0';
            end if;

            if (pause = '1') then
               pausing <= '1';
            end if;

            if (pause = '0' and allowunpause = '1') then
               pausing <= '0';
            end if;
         else
            ce <= '1';
            if (reset_intern = '1') then
               cpuPaused <= '0';
            else
               if (pause = '1' and cpuPaused = '0' and dmaRequest = '0' and canDMA = '1' and stallNext = '0' and SS_Idle = '1') then
                  pausing <= '1';
                  ce      <= '0';
               elsif ((cpuPaused = '1' and dmaOn = '1') or (dmaRequest = '1' and canDMA = '1')) then
                  cpuPaused <= '1';
               elsif (dmaOn = '0') then
                  cpuPaused <= '0';
               end if;
            end if;
         end if;

         if (reset = '1') then
            pausing <= '0';
         end if;
      end if;
   end process;

   -- -------------------------------------------------------------------------
   -- Memory Controller (0x1F801000..1020, 0x1F801060 MC_RAMSIZE)
   -- -------------------------------------------------------------------------
   imemctrl : entity work.memctrl
   port map
   (
      clk1x                => clk_50m,
      ce                   => ce,
      reset                => reset_intern,

      bus_addr             => bus_memc_addr,
      bus_dataWrite        => bus_memc_dataWrite,
      bus_read             => bus_memc_read,
      bus_write            => bus_memc_write,
      bus_dataRead         => bus_memc_dataRead,

      bus2_addr            => bus_memc2_addr,
      bus2_dataWrite       => bus_memc2_dataWrite,
      bus2_read            => bus_memc2_read,
      bus2_write           => bus_memc2_write,
      bus2_dataRead        => bus_memc2_dataRead,

      errorBuswidth        => errorBuswidth,

      spu_memctrl          => spu_memctrl,
      cd_memctrl           => cd_memctrl,
      bios_memctrl         => bios_memctrl,
      ex1_memctrl          => ex1_memctrl,
      ex2_memctrl          => ex2_memctrl,
      ex3_memctrl          => ex3_memctrl,

      com0_delay           => com0_delay,
      com1_delay           => com1_delay,
      com2_delay           => com2_delay,
      com3_delay           => com3_delay,

      dma_spu_timing_on    => dma_spu_timing_on,
      dma_spu_timing_value => dma_spu_timing_value,
      ramsize_cfg          => ramsize_cfg,

      loading_savestate    => loading_savestate,
      SS_reset             => SS_reset,
      SS_DataWrite         => SS_DataWrite,
      SS_Adr               => SS_Adr(4 downto 0),
      SS_wren              => SS_wren(7),
      SS_rden              => SS_rden(7),
      SS_DataRead          => open
   );

   -- -------------------------------------------------------------------------
   -- Synchronous Serial SIO0 (0x1F801040..104F -> CAT702 / IRQ7) & SIO1 (0x1F801050..105F -> IRQ8)
   -- -------------------------------------------------------------------------
   isio0 : entity work.sio
   port map
   (
      clk1x                => clk_50m,
      clk_sio              => clk_spu1x,
      ce                   => ce,
      reset                => reset_intern,

      sio_sck              => sio0_sck,
      sio_txd              => sio0_txd,
      sio_dtr              => sio0_dtr,
      sio_rxd              => sio0_rxd,
      sio_dsr              => sio0_dsr,
      irqOut               => irq_PAD,

      bus_addr             => bus_pad_addr,
      bus_dataWrite        => bus_pad_dataWrite,
      bus_read             => bus_pad_read,
      bus_write            => bus_pad_write,
      bus_writeMask        => bus_pad_writeMask,
      bus_dataRead         => bus_pad_dataRead,
      bus_stall            => bus_pad_stall,

      loading_savestate    => loading_savestate,
      SS_reset             => SS_reset,
      SS_DataWrite         => SS_DataWrite,
      SS_Adr               => SS_Adr(2 downto 0),
      SS_wren              => SS_wren(5),
      SS_rden              => SS_rden(5),
      SS_DataRead          => open
   );

   isio1 : entity work.sio
   port map
   (
      clk1x                => clk_50m,
      clk_sio              => clk_spu1x,
      ce                   => ce,
      reset                => reset_intern,

      sio_sck              => open,
      sio_txd              => open,
      sio_dtr              => open,
      sio_rxd              => '1',
      sio_dsr              => '0',
      irqOut               => irq_SIO,

      bus_addr             => bus_sio_addr,
      bus_dataWrite        => bus_sio_dataWrite,
      bus_read             => bus_sio_read,
      bus_write            => bus_sio_write,
      bus_writeMask        => bus_sio_writeMask,
      bus_dataRead         => bus_sio_dataRead,
      bus_stall            => bus_sio_stall,

      loading_savestate    => loading_savestate,
      SS_reset             => SS_reset,
      SS_DataWrite         => SS_DataWrite,
      SS_Adr               => SS_Adr(2 downto 0),
      SS_wren              => SS_wren(11),
      SS_rden              => SS_rden(11),
      SS_DataRead          => open
   );

   -- -------------------------------------------------------------------------
   -- Interrupt Controller (0x1F801070..1074)
   -- -------------------------------------------------------------------------
   iirq : entity work.irq
   port map
   (
      clk1x                => clk_50m,
      ce                   => ce,
      reset                => reset_intern,

      irq_VBLANK           => irq_VBLANK,
      irq_GPU              => irq_GPU,
      irq_CDROM            => '0',
      irq_DMA              => irq_DMA,
      irq_TIMER0           => irq_TIMER0,
      irq_TIMER1           => irq_TIMER1,
      irq_TIMER2           => irq_TIMER2,
      irq_PAD              => irq_PAD,
      irq_SIO              => irq_SIO,
      irq_SPU              => irq_SPU,
      irq_LIGHTPEN         => '0',

      bus_addr             => bus_irq_addr,
      bus_dataWrite        => bus_irq_dataWrite,
      bus_read             => bus_irq_read,
      bus_write            => bus_irq_write,
      bus_dataRead         => bus_irq_dataRead,

      irqRequest           => irqRequest,

-- synthesis translate_off
      export_irq           => export_irq,
-- synthesis translate_on

      SS_reset             => SS_reset,
      SS_DataWrite         => SS_DataWrite,
      SS_Adr               => SS_Adr(0 downto 0),
      SS_wren              => SS_wren(10),
      SS_rden              => SS_rden(10),
      SS_DataRead          => open,
      SS_idle              => SS_idle_irq
   );

   -- -------------------------------------------------------------------------
   -- 7-Channel DMA Controller (4 MB ZN-2 Main RAM masking)
   -- -------------------------------------------------------------------------
   idma : entity work.dma
   port map
   (
      clk1x                => clk_50m,
      clk3x                => clk_100m,
      clk3xIndex           => clk3xIndex,
      ce                   => ce,
      reset                => reset_intern,

      errorCHOP            => errorCHOP,
      errorDMACPU          => errorDMACPU,
      errorDMAFIFO         => errorDMAFIFO,

      TURBO                => '0',
      TURBO_CACHE          => '0',
      ram8mb               => '0',
      ignoreCDTiming       => '0',

      canDMA               => canDMA,
      cpuPaused            => cpuPaused,
      dmaRequest           => dmaRequest,
      dmaPrioRequest       => dmaPrioRequest,
      dmaListGap           => dmaListGap,
      dmaStallCPU          => dmaStallCPU,
      dmaOn                => dmaOn,
      irqOut               => irq_DMA,

      ram_Adr              => ram_dma_Adr,
      ram_cnt              => ram_cntDMA,
      ram_ena              => ram_dma_ena,

      dma_wr               => dma_wr,
      dma_reqprocessed     => dma_reqprocessed,
      dma_data             => dma_data,

      ram_dmafifo_adr      => ram_dmafifo_adr,
      ram_dmafifo_data     => ram_dmafifo_data,
      ram_dmafifo_empty    => ram_dmafifo_empty,
      ram_dmafifo_read     => ram_dmafifo_read,

      dma_cache_Adr        => dma_cache_Adr,
      dma_cache_data       => dma_cache_data,
      dma_cache_write      => dma_cache_write,

      gpu_dmaRequest       => gpu_dmaRequest,
      gpu_dmaDrawActive    => gpu_dmaDrawActive,
      DMA_GPU_waiting      => DMA_GPU_waiting,
      DMA_GPU_writeEna     => DMA_GPU_writeEna,
      DMA_GPU_readEna      => DMA_GPU_readEna,
      DMA_GPU_write        => DMA_GPU_write,
      DMA_GPU_read         => DMA_GPU_read,

      mdec_dmaWriteRequest => mdec_dmaWriteRequest,
      mdec_dmaReadRequest  => mdec_dmaReadRequest,
      DMA_MDEC_writeEna    => DMA_MDEC_writeEna,
      DMA_MDEC_readEna     => DMA_MDEC_readEna,
      DMA_MDEC_write       => DMA_MDEC_write,
      DMA_MDEC_read        => DMA_MDEC_read,

      cd_memctrl           => cd_memctrl,
      com0_delay           => com0_delay,
      DMA_CD_readEna       => DMA_CD_readEna,
      DMA_CD_read          => x"00",

      spu_timing_on        => dma_spu_timing_on,
      spu_timing_value     => dma_spu_timing_value,
      spu_dmaRequest       => spu_dmaRequest_50m,
      DMA_SPU_writeEna     => DMA_SPU_writeEna,
      DMA_SPU_readEna      => DMA_SPU_readEna,
      DMA_SPU_write        => DMA_SPU_write,
      DMA_SPU_read         => DMA_SPU_read,

      bus_addr             => bus_dma_addr,
      bus_dataWrite        => bus_dma_dataWrite,
      bus_read             => bus_dma_read,
      bus_write            => bus_dma_write,
      bus_dataRead         => bus_dma_dataRead,

      loading_savestate    => loading_savestate,
      SS_reset             => SS_reset,
      SS_DataWrite         => SS_DataWrite,
      SS_Adr               => SS_Adr(5 downto 0),
      SS_wren              => SS_wren(3),
      SS_rden              => SS_rden(3),
      SS_DataRead          => open,
      SS_idle              => SS_idle_dma
   );

   -- 4 MB Main RAM (0x000000..0x3FFFFF) + 512 KB BIOS (ram_Adr[24:23] = "01") muxing
   ram_refresh   <= reset_intern;
   ram_dataWrite <= ram_cpu_dataWrite;
   ram_be        <= ram_cpu_be;
   ram_rnw       <= '1'         when (cpuPaused = '1') else ram_cpu_rnw;
   ram_ena       <= ram_dma_ena when (cpuPaused = '1') else ram_cpu_ena;
   ram_dma       <= '1'         when (cpuPaused = '1') else '0';
   ram_cache     <= '0'         when (cpuPaused = '1') else ram_cpu_cache;

   ram_Adr       <= "000" & ram_dma_Adr(21 downto 0) when (cpuPaused = '1') else
                    "000" & ram_cpu_Adr(21 downto 0) when (ram_cpu_Adr(24 downto 23) = "00") else
                    ram_cpu_Adr;

   process (clk_50m)
   begin
      if rising_edge(clk_50m) then
         if (ram_ena = '1') then
            if (cpuPaused = '0') then
               ram_next_cpu <= '1';
            else
               ram_next_cpu <= '0';
            end if;
         end if;
      end if;
   end process;

   ram_cpu_done <= ram_done and ram_next_cpu;

   -- -------------------------------------------------------------------------
   -- 33.868800 MHz Root Counters (Timers 0, 1, 2)
   -- -------------------------------------------------------------------------
   itimer : entity work.timer
   port map
   (
      clk1x                => clk_50m,
      clk_tmr              => clk_spu1x,
      clk_vid              => clk_vid,
      ce                   => ce,
      reset                => reset_intern,

      error                => errorTimer,

      dotclock             => dotclock,
      hblank               => hblank_tmr,
      vblank               => vblank_tmr,

      irqRequest0          => irq_TIMER0,
      irqRequest1          => irq_TIMER1,
      irqRequest2          => irq_TIMER2,

      bus_addr             => bus_tmr_addr,
      bus_dataWrite        => bus_tmr_dataWrite,
      bus_read             => bus_tmr_read,
      bus_write            => bus_tmr_write,
      bus_dataRead         => bus_tmr_dataRead,
      bus_stall            => bus_tmr_stall,

-- synthesis translate_off
      export_t_current0    => export_t_current0,
      export_t_current1    => export_t_current1,
      export_t_current2    => export_t_current2,
-- synthesis translate_on

      loading_savestate    => loading_savestate,
      SS_reset             => SS_reset,
      SS_DataWrite         => SS_DataWrite,
      SS_Adr               => SS_Adr(3 downto 0),
      SS_wren              => SS_wren(8),
      SS_rden              => SS_rden(8),
      SS_DataRead          => open
   );

   -- -------------------------------------------------------------------------
   -- CXD8654Q GPU (outer entity port signature preserved verbatim for Track 1B)
   -- -------------------------------------------------------------------------
   vram_ADDR <= gpu_vram_addr(20 downto 0);

   igpu : entity work.gpu
   port map
   (
      clk1x                => clk_50m,
      clk2x                => clk_100m,
      clk2xIndex           => clk2xIndex,
      clkvid               => clk_vid,
      ce                   => ce,
      reset                => reset_intern,

      allowunpause         => allowunpause,
      savestate_busy       => '0',
      system_paused        => pausing,

      ditherOff            => '0',
      interlaced480pHack   => '0',
      REPRODUCIBLEGPUTIMING=> '0',
      videoout_on          => '1',
      isPal                => '0',
      pal60                => '0',
      fpscountOn           => '0',
      noTexture            => '0',
      textureFilter        => "00",
      textureFilterStrength=> "00",
      textureFilter2DOff   => '0',
      dither24             => '0',
      render24             => '0',
      drawSlow             => '0',
      debugmodeOn          => '0',
      syncVideoOut         => '0',
      syncInterlace        => '0',
      rotate180            => '0',
      fixedVBlank          => '0',
      vCrop                => "00",
      hCrop                => '0',

      oldGPU               => '0',

      Gun1CrosshairOn      => '0',
      Gun1X                => x"00",
      Gun1Y_scanlines      => (others => '0'),
      Gun1offscreen        => '1',
      Gun1IRQ10            => open,

      Gun2CrosshairOn      => '0',
      Gun2X                => x"00",
      Gun2Y_scanlines      => (others => '0'),
      Gun2offscreen        => '1',
      Gun2IRQ10            => open,

      cdSlow               => '0',

      errorOn              => '0',
      errorEna             => '0',
      errorCode            => x"0",

      LBAOn                => '0',
      LBAdisplay           => (others => '0'),

      errorLINE            => errorLINE,
      errorRECT            => errorRECT,
      errorPOLY            => errorPOLY,
      errorGPU             => errorGPU,
      errorMASK            => errorMASK,
      errorFIFO            => errorGPUFIFO,

      bus_addr             => bus_gpu_addr,
      bus_dataWrite        => bus_gpu_dataWrite,
      bus_read             => bus_gpu_read,
      bus_write            => bus_gpu_write,
      bus_dataRead         => bus_gpu_dataRead,
      bus_stall            => bus_gpu_stall,

      dmaOn                => dmaOn,
      gpu_dmaRequest       => gpu_dmaRequest,
      gpu_dmaDrawActive    => gpu_dmaDrawActive,
      DMA_GPU_waiting      => DMA_GPU_waiting,
      DMA_GPU_writeEna     => DMA_GPU_writeEna,
      DMA_GPU_readEna      => DMA_GPU_readEna,
      DMA_GPU_write        => DMA_GPU_write,
      DMA_GPU_read         => DMA_GPU_read,

      irq_VBLANK           => irq_VBLANK,
      irq_GPU              => irq_GPU,

      vram_pause           => vram_pause,
      vram_paused          => vram_paused,
      vram_BUSY            => vram_BUSY,
      vram_DOUT            => vram_DOUT,
      vram_DOUT_READY      => vram_DOUT_READY,
      vram_BURSTCNT        => vram_BURSTCNT,
      vram_ADDR            => gpu_vram_addr,
      vram_DIN             => vram_DIN,
      vram_BE              => vram_BE,
      vram_WE              => vram_WE,
      vram_RD              => vram_RD,

      hblank_tmr           => hblank_tmr,
      vblank_tmr           => vblank_tmr,
      dotclock             => dotclock,

      video_hsync          => hsync,
      video_vsync          => vsync,
      video_hblank         => hblank,
      video_vblank         => vblank,
      video_DisplayWidth   => open,
      video_DisplayHeight  => open,
      video_DisplayOffsetX => open,
      video_DisplayOffsetY => open,
      video_ce             => video_ce,
      video_interlace      => video_interlace,
      video_r              => video_r,
      video_g              => video_g,
      video_b              => video_b,
      video_isPal          => open,
      video_fbmode         => open,
      video_fb24           => open,
      video_hResMode       => video_hResMode,
      video_frameindex     => open,

-- synthesis translate_off
      export_gtm           => export_gtm,
      export_line          => export_line,
      export_gpus          => export_gpus,
      export_gobj          => export_gobj,
-- synthesis translate_on

      loading_savestate    => loading_savestate,
      SS_reset             => SS_reset,
      SS_DataWrite         => SS_DataWrite,
      SS_Adr               => SS_Adr(2 downto 0),
      SS_wren_GPU          => SS_wren(1),
      SS_wren_Timing       => SS_wren(2),
      SS_rden_GPU          => SS_rden(1),
      SS_rden_Timing       => SS_rden(2),
      SS_DataRead_GPU      => open,
      SS_DataRead_Timing   => open,
      SS_Idle              => SS_Idle_gpu
   );

   -- -------------------------------------------------------------------------
   -- MDEC Macroblock Decoder (50 MHz / 100 MHz)
   -- -------------------------------------------------------------------------
   imdec : entity work.mdec
   port map
   (
      clk1x                => clk_50m,
      clk2x                => clk_100m,
      clk2xIndex           => clk2xIndex,
      ce                   => ce,
      reset                => reset_intern,

      bus_addr             => bus_mdec_addr,
      bus_dataWrite        => bus_mdec_dataWrite,
      bus_read             => bus_mdec_read,
      bus_write            => bus_mdec_write,
      bus_dataRead         => bus_mdec_dataRead,

      dmaWriteRequest      => mdec_dmaWriteRequest,
      dmaReadRequest       => mdec_dmaReadRequest,
      dma_write            => DMA_MDEC_writeEna,
      dma_writedata        => DMA_MDEC_write,
      dma_read             => DMA_MDEC_readEna,
      dma_readdata         => DMA_MDEC_read,

      SS_reset             => SS_reset,
      SS_DataWrite         => SS_DataWrite,
      SS_Adr               => SS_Adr(6 downto 0),
      SS_wren              => SS_wren(6),
      SS_rden              => SS_rden(6),
      SS_DataRead          => open,
      SS_Idle              => SS_Idle_mdec
   );

   -- -------------------------------------------------------------------------
   -- Sony CXD2925Q SPU (native 33.8688 MHz / 67.7376 MHz) + ZN-2 CDC & Sync Bridge
   -- -------------------------------------------------------------------------
   spu_audio_l    <= signed(spu_sound_left_slv);
   spu_audio_r    <= signed(spu_sound_right_slv);
   spu_audio_tick <= spu_tick_spu;

   ispu : entity work.spu
   port map
   (
      clk1x                => clk_spu1x,
      clk2x                => clk_spu2x,
      clk2xIndex           => spu_clk2xIndex,
      ce                   => ce_spu1x_s2,
      reset                => rst_spu1x_s2,

      SPUon                => '1',
      SPUIRQTrigger        => '0',
      useSDRAM             => '0',
      REPRODUCIBLESPUIRQ   => '1',
      REPRODUCIBLESPUDMA   => '0',
      REVERBOFF            => '0',

      cpuPaused            => cpuPaused_spu1x_s2,

      spu_tick             => spu_tick_spu,
      cd_left              => (others => '0'),
      cd_right             => (others => '0'),

      irqOut               => spu_irqOut_spu,

      sound_timeout        => errorSPUTIME,

      sound_out_left       => spu_sound_left_slv,
      sound_out_right      => spu_sound_right_slv,

      bus_addr             => spu_bus_addr_spu,
      bus_dataWrite        => spu_bus_wdata_spu,
      bus_read             => spu_bus_read_spu,
      bus_write            => spu_bus_write_spu,
      bus_dataRead         => spu_bus_rdata_spu,

      spu_dmaRequest       => spu_dmaRequest_spu,
      dma_read             => spu_dma_read_spu,
      dma_readdata         => spu_dma_rdata_spu,
      dma_write            => spu_dma_write_spu,
      dma_writedata        => spu_dma_wdata_spu,

      sdram_dataWrite      => open,
      sdram_dataRead       => (others => '0'),
      sdram_Adr            => open,
      sdram_be             => open,
      sdram_rnw            => open,
      sdram_ena            => open,
      sdram_done           => '0',

      mem_request          => memSPU_request,
      mem_BURSTCNT         => memSPU_BURSTCNT,
      mem_ADDR             => memSPU_ADDR,
      mem_DIN              => memSPU_DIN,
      mem_BE               => memSPU_BE,
      mem_WE               => memSPU_WE,
      mem_RD               => memSPU_RD,
      mem_ack              => memSPU_ack,
      mem_DOUT             => memSPU_DOUT,
      mem_DOUT_READY       => memSPU_DOUT_READY,

      SS_reset             => ss_rst_spu1x_s2,
      loading_savestate    => '0',
      SS_DataWrite         => (others => '0'),
      SS_Adr               => (others => '0'),
      SS_wren              => '0',
      SS_rden              => '0',
      SS_DataRead          => open,
      SS_idle              => SS_Idle_spu,

      SS_RAM_dataWrite     => (others => '0'),
      SS_RAM_Adr           => (others => '0'),
      SS_RAM_request       => '0',
      SS_RAM_rnw           => '1',
      SS_RAM_dataRead      => open,
      SS_RAM_done          => open
   );

   ispu_wr_mlab : entity mem.RamMLAB
   generic map
   (
      width     => 27,
      widthad   => 6
   )
   port map
   (
      inclock   => clk_50m,
      wren      => spu_wr_we,
      data      => spu_wr_d,
      wraddress => std_logic_vector(spu_wr_bin(5 downto 0)),
      rdaddress => std_logic_vector(spu_rd_bin(5 downto 0)),
      q         => spu_wr_q
   );

   spu_wr_we <= '1' when (reset_intern = '0' and (bus_spu_write = '1' or dma_skid_valid = '1' or DMA_SPU_writeEna = '1') and (spu_wr_bin - gray_to_bin7(spu_rd_gray_50_s2)) < 63) else '0';
   spu_wr_d  <= ('0' & std_logic_vector(bus_spu_addr) & bus_spu_dataWrite) when (bus_spu_write = '1') else
                ('1' & "0000000000" & dma_skid_data)                       when (dma_skid_valid = '1') else
                ('1' & "0000000000" & DMA_SPU_write);

   id100_rd_mlab : entity mem.RamMLAB
   generic map
   (
      width     => 64,
      widthad   => 3
   )
   port map
   (
      inclock   => clk_100m,
      wren      => d100_rd_we,
      data      => spu_ddr_dout,
      wraddress => std_logic_vector(to_unsigned(d100_idx, 3)),
      rdaddress => std_logic_vector(to_unsigned(s2x_rd_idx, 3)),
      q         => d100_rd_q
   );

   d100_rd_we <= '1' when ((d100_state = D100_RD_ACK and spu_ddr_ack = '1' and spu_ddr_dout_ready = '1') or
                           (d100_state = D100_RD_DATA and spu_ddr_dout_ready = '1')) else '0';

   -- 50 MHz side of SPU CDC bridge (async write/DMA4 FIFO + 0x1FA51C00 prefetch + direct read + IRQ9)
   process (clk_50m)
      variable wr_bin_next  : unsigned(6 downto 0);
      variable wr_gray_next : std_logic_vector(6 downto 0);
      variable rd_bin_sync  : unsigned(6 downto 0);
      variable wr_used      : unsigned(6 downto 0);
      variable push_en      : std_logic;
      variable push_item    : std_logic_vector(26 downto 0);
   begin
      if rising_edge(clk_50m) then
         spu_rd_gray_50_s1 <= spu_rd_gray;
         spu_rd_gray_50_s2 <= spu_rd_gray_50_s1;

         spu_dmaReq_50_s1  <= spu_dmaRequest_spu;
         spu_dmaReq_50_s2  <= spu_dmaReq_50_s1;

         spu_idle_50_s1    <= SS_Idle_spu;
         spu_idle_50_s2    <= spu_idle_50_s1;

         spu_rd_ack_50_s1  <= spu_rd_ack_tog_spu;
         spu_rd_ack_50_s2  <= spu_rd_ack_50_s1;

         spu_irq_req_50_s1 <= spu_irq_req_tog;
         spu_irq_req_50_s2 <= spu_irq_req_50_s1;

         rd_bin_sync  := gray_to_bin7(spu_rd_gray_50_s2);
         wr_used      := spu_wr_bin - rd_bin_sync;
         wr_bin_next  := spu_wr_bin + 1;
         wr_gray_next := std_logic_vector(wr_bin_next xor shift_right(wr_bin_next, 1));

         if (wr_used < 48) then
            spu_dmaRequest_50m <= spu_dmaReq_50_s2;
         else
            spu_dmaRequest_50m <= '0';
         end if;

         push_en   := '0';
         push_item := (others => '0');

         if (reset_intern = '0') then
            if (bus_spu_write = '1') then
               push_en   := '1';
               push_item := '0' & std_logic_vector(bus_spu_addr) & bus_spu_dataWrite;
               if (DMA_SPU_writeEna = '1') then
                  dma_skid_valid <= '1';
                  dma_skid_data  <= DMA_SPU_write;
               end if;
            elsif (dma_skid_valid = '1') then
               push_en        := '1';
               push_item      := '1' & "0000000000" & dma_skid_data;
               dma_skid_valid <= '0';
               if (DMA_SPU_writeEna = '1') then
                  dma_skid_valid <= '1';
                  dma_skid_data  <= DMA_SPU_write;
               end if;
            elsif (DMA_SPU_writeEna = '1') then
               push_en   := '1';
               push_item := '1' & "0000000000" & DMA_SPU_write;
            end if;
         end if;

         if (reset_intern = '1') then
            spu_wr_bin          <= (others => '0');
            spu_wr_gray         <= (others => '0');
            dma_skid_valid      <= '0';
            spu_dmaRequest_50m  <= '0';

            spu_sync_ready      <= '1';
            spu_prefetch_valid  <= '0';
            spu_prefetch_latch  <= (others => '0');
            spu_prefetch_addr   <= (others => '0');

            spu_rd_req_tog_50m  <= '0';
            spu_rd_addr_50m     <= (others => '0');
            spu_rd_busy_50m     <= '0';
            spu_rd_is_prefetch  <= '0';
            spu_deliver_to_bus  <= '0';
            spu_direct_queued   <= '0';
            spu_prefetch_queued <= '0';
            spu_rd_ack_seen_50  <= '0';
            bus_spu_busy        <= '0';
            bus_spu_dataRead    <= (others => '0');

            spu_irq_ack_tog_50  <= '0';
            irq_SPU             <= '0';
         else
            if (push_en = '1' and wr_used < 63) then
               spu_wr_bin  <= wr_bin_next;
               spu_wr_gray <= wr_gray_next;
            end if;

            if (bus_spu_write = '1' and bus_spu_addr = spu_prefetch_addr) then
               spu_prefetch_valid <= '0';
            end if;

            -- In-flight read completion from clk_spu1x
            if (spu_rd_busy_50m = '1' and spu_rd_ack_50_s2 /= spu_rd_ack_seen_50) then
               spu_rd_ack_seen_50 <= spu_rd_ack_50_s2;
               spu_rd_busy_50m    <= '0';

               if (spu_rd_is_prefetch = '1') then
                  spu_prefetch_latch <= spu_rd_rsp_data_spu;
                  spu_sync_ready     <= '1';
                  if (spu_deliver_to_bus = '1') then
                     bus_spu_dataRead   <= spu_rd_rsp_data_spu;
                     bus_spu_busy       <= '0';
                     spu_deliver_to_bus <= '0';
                     spu_prefetch_valid <= '0';
                  else
                     spu_prefetch_valid <= '1';
                  end if;
               else
                  bus_spu_dataRead <= spu_rd_rsp_data_spu;
                  bus_spu_busy     <= '0';
               end if;
            end if;

            -- 0x1FA51C00 + offset dummy-read trigger
            if (spu_sync_trig = '1') then
               spu_sync_ready     <= '0';
               spu_prefetch_valid <= '0';
               spu_prefetch_addr  <= unsigned(spu_sync_addr);
               if (spu_rd_busy_50m = '0' or spu_rd_ack_50_s2 /= spu_rd_ack_seen_50) then
                  spu_rd_addr_50m     <= unsigned(spu_sync_addr);
                  spu_rd_is_prefetch  <= '1';
                  spu_rd_busy_50m     <= '1';
                  spu_rd_req_tog_50m  <= not spu_rd_req_tog_50m;
                  spu_prefetch_queued <= '0';
               else
                  spu_prefetch_queued <= '1';
               end if;
            end if;

            -- CPU read of 0x1F801C00 + offset
            if (bus_spu_read = '1') then
               if (spu_prefetch_valid = '1' and bus_spu_addr = spu_prefetch_addr and spu_sync_trig = '0') then
                  bus_spu_dataRead   <= spu_prefetch_latch;
                  bus_spu_busy       <= '0';
                  spu_prefetch_valid <= '0';
               elsif (spu_rd_busy_50m = '1' and spu_rd_is_prefetch = '1' and bus_spu_addr = spu_prefetch_addr) then
                  bus_spu_busy       <= '1';
                  spu_deliver_to_bus <= '1';
               elsif (spu_rd_busy_50m = '0' and spu_sync_trig = '0') then
                  bus_spu_busy       <= '1';
                  spu_rd_addr_50m    <= bus_spu_addr;
                  spu_rd_is_prefetch <= '0';
                  spu_rd_busy_50m    <= '1';
                  spu_rd_req_tog_50m <= not spu_rd_req_tog_50m;
               else
                  bus_spu_busy       <= '1';
                  spu_direct_queued  <= '1';
                  spu_direct_addr_q  <= bus_spu_addr;
               end if;
            end if;

            -- Launch any queued read once current read finishes
            if (spu_rd_busy_50m = '0' and spu_sync_trig = '0' and bus_spu_read = '0') then
               if (spu_direct_queued = '1') then
                  spu_direct_queued  <= '0';
                  spu_rd_addr_50m    <= spu_direct_addr_q;
                  spu_rd_is_prefetch <= '0';
                  spu_rd_busy_50m    <= '1';
                  spu_rd_req_tog_50m <= not spu_rd_req_tog_50m;
               elsif (spu_prefetch_queued = '1') then
                  spu_prefetch_queued <= '0';
                  spu_rd_addr_50m     <= spu_prefetch_addr;
                  spu_rd_is_prefetch  <= '1';
                  spu_rd_busy_50m     <= '1';
                  spu_rd_req_tog_50m  <= not spu_rd_req_tog_50m;
               end if;
            end if;

            -- SPU IRQ9 pulse generation on clk_50m
            if (ce = '1') then
               if (irq_SPU = '1') then
                  irq_SPU <= '0';
               elsif (spu_irq_req_50_s2 /= spu_irq_ack_tog_50) then
                  irq_SPU            <= '1';
                  spu_irq_ack_tog_50 <= spu_irq_req_50_s2;
               end if;
            end if;
         end if;
      end if;
   end process;

   -- 33.8688 MHz side of SPU CDC bridge
   process (clk_spu1x)
      variable rd_bin_next : unsigned(6 downto 0);
      variable wr_empty    : std_logic;
      variable item        : std_logic_vector(26 downto 0);
   begin
      if rising_edge(clk_spu1x) then
         rst_spu1x_s1       <= reset_intern;
         rst_spu1x_s2       <= rst_spu1x_s1;
         ss_rst_spu1x_s1    <= SS_reset;
         ss_rst_spu1x_s2    <= ss_rst_spu1x_s1;
         ce_spu1x_s1        <= not pausing;
         ce_spu1x_s2        <= ce_spu1x_s1;
         cpuPaused_spu1x_s1 <= cpuPaused;
         cpuPaused_spu1x_s2 <= cpuPaused_spu1x_s1;

         spu_wr_gray_spu_s1 <= spu_wr_gray;
         spu_wr_gray_spu_s2 <= spu_wr_gray_spu_s1;

         spu_rd_req_spu_s1  <= spu_rd_req_tog_50m;
         spu_rd_req_spu_s2  <= spu_rd_req_spu_s1;

         spu_irq_ack_spu_s1 <= spu_irq_ack_tog_50;
         spu_irq_ack_spu_s2 <= spu_irq_ack_spu_s1;

         spu_bus_write_spu  <= '0';
         spu_bus_read_spu   <= '0';
         spu_dma_write_spu  <= '0';
         spu_dma_read_spu   <= '0';

         if (rst_spu1x_s2 = '1') then
            spu_rd_bin         <= (others => '0');
            spu_rd_gray        <= (others => '0');
            spu_rd_state       <= SPU_RD_IDLE;
            spu_rd_ack_tog_spu <= '0';
            spu_rd_rsp_data_spu<= (others => '0');
            spu_irq_req_tog    <= '0';
            spu_irq_queued     <= '0';
         else
            if (spu_rd_gray = spu_wr_gray_spu_s2) then
               wr_empty := '1';
            else
               wr_empty := '0';
            end if;

            -- Drain async writes/DMA4 before executing any SPU register read
            if (wr_empty = '0' and ce_spu1x_s2 = '1' and (spu_rd_state = SPU_RD_IDLE or spu_rd_state = SPU_RD_SETTLE)) then
               spu_rd_state <= SPU_RD_IDLE;
               item         := spu_wr_q;
               rd_bin_next  := spu_rd_bin + 1;
               spu_rd_bin   <= rd_bin_next;
               spu_rd_gray  <= std_logic_vector(rd_bin_next xor shift_right(rd_bin_next, 1));

               if (item(26) = '1') then
                  spu_dma_write_spu <= '1';
                  spu_dma_wdata_spu <= item(15 downto 0);
               else
                  spu_bus_write_spu <= '1';
                  spu_bus_addr_spu  <= unsigned(item(25 downto 16));
                  spu_bus_wdata_spu <= item(15 downto 0);
               end if;
            else
               case (spu_rd_state) is
                  when SPU_RD_IDLE =>
                     if (spu_rd_req_spu_s2 /= spu_rd_ack_tog_spu) then
                        spu_rd_state <= SPU_RD_SETTLE;
                     end if;

                  when SPU_RD_SETTLE =>
                     if (ce_spu1x_s2 = '1') then
                        spu_bus_addr_spu <= spu_rd_addr_50m;
                        spu_bus_read_spu <= '1';
                        spu_rd_state     <= SPU_RD_ISSUE;
                     end if;

                  when SPU_RD_ISSUE =>
                     -- spu_bus_read_spu asserted on prior cycle; spu_bus_rdata_spu latches on this rising edge
                     spu_rd_state <= SPU_RD_CAPTURE;

                  when SPU_RD_CAPTURE =>
                     spu_rd_rsp_data_spu <= spu_bus_rdata_spu;
                     spu_rd_ack_tog_spu  <= spu_rd_req_spu_s2;
                     spu_rd_state        <= SPU_RD_IDLE;
               end case;
            end if;

            -- Cross SPU IRQ9 pulse to clk_50m
            if (spu_irqOut_spu = '1') then
               if (spu_irq_req_tog = spu_irq_ack_spu_s2 and spu_irq_queued = '0') then
                  spu_irq_req_tog <= not spu_irq_req_tog;
               else
                  spu_irq_queued <= '1';
               end if;
            elsif (spu_irq_queued = '1' and spu_irq_req_tog = spu_irq_ack_spu_s2) then
               spu_irq_req_tog <= not spu_irq_req_tog;
               spu_irq_queued  <= '0';
            end if;
         end if;
      end if;
   end process;

   -- -------------------------------------------------------------------------
   -- SPU 64-bit DDR3 CDC & Burst-to-Single-Beat Adapter (clk_spu2x <-> clk_100m)
   -- -------------------------------------------------------------------------
   process (clk_spu2x)
   begin
      if rising_edge(clk_spu2x) then
         rst_spu2x_s1   <= reset_intern;
         rst_spu2x_s2   <= rst_spu2x_s1;
         ddr_ack_s2x_s1 <= ddr_ack_tog_100;
         ddr_ack_s2x_s2 <= ddr_ack_s2x_s1;

         memSPU_ack        <= '0';
         memSPU_DOUT_READY <= '0';

         if (rst_spu2x_s2 = '1') then
            s2x_state       <= S2X_IDLE;
            ddr_req_tog_s2x <= '0';
            s2x_rd_idx      <= 0;
         else
            case (s2x_state) is
               when S2X_IDLE =>
                  if (memSPU_request = '1') then
                     s2x_cmd_we      <= memSPU_WE;
                     s2x_cmd_rd      <= memSPU_RD;
                     s2x_cmd_cnt     <= unsigned(memSPU_BURSTCNT(3 downto 0));
                     s2x_cmd_addr    <= unsigned(memSPU_ADDR);
                     s2x_cmd_din     <= memSPU_DIN;
                     s2x_cmd_be      <= memSPU_BE;
                     ddr_req_tog_s2x <= not ddr_req_tog_s2x;

                     if (memSPU_WE = '1') then
                        s2x_state <= S2X_WAIT_WR_DONE;
                     else
                        memSPU_ack <= '1';
                        s2x_rd_idx <= 0;
                        s2x_state  <= S2X_WAIT_RD_DONE;
                     end if;
                  end if;

               when S2X_WAIT_WR_DONE =>
                  if (ddr_ack_s2x_s2 = ddr_req_tog_s2x) then
                     memSPU_ack <= '1';
                     s2x_state  <= S2X_WAIT_REQ_LOW;
                  end if;

               when S2X_WAIT_RD_DONE =>
                  if (ddr_ack_s2x_s2 = ddr_req_tog_s2x) then
                     s2x_rd_idx <= 0;
                     s2x_state  <= S2X_STREAM_RD;
                  end if;

               when S2X_STREAM_RD =>
                  memSPU_DOUT       <= d100_rd_q;
                  memSPU_DOUT_READY <= '1';
                  if (s2x_rd_idx + 1 >= to_integer(s2x_cmd_cnt)) then
                     s2x_state <= S2X_WAIT_REQ_LOW;
                  else
                     s2x_rd_idx <= s2x_rd_idx + 1;
                  end if;

               when S2X_WAIT_REQ_LOW =>
                  if (memSPU_request = '0') then
                     s2x_state <= S2X_IDLE;
                  end if;
            end case;
         end if;
      end if;
   end process;

   process (clk_100m)
   begin
      if rising_edge(clk_100m) then
         ddr_req_100_s1 <= ddr_req_tog_s2x;
         ddr_req_100_s2 <= ddr_req_100_s1;

         if (reset_intern = '1') then
            d100_state      <= D100_IDLE;
            spu_ddr_req     <= '0';
            spu_ddr_we      <= '0';
            spu_ddr_rd      <= '0';
            spu_ddr_addr    <= (others => '0');
            spu_ddr_din     <= (others => '0');
            spu_ddr_be      <= (others => '0');
            ddr_ack_tog_100 <= '0';
            d100_idx        <= 0;
            d100_rem        <= (others => '0');
         else
            case (d100_state) is
               when D100_IDLE =>
                  if (ddr_req_100_s2 /= ddr_ack_tog_100) then
                     d100_addr <= s2x_cmd_addr;
                     d100_rem  <= s2x_cmd_cnt;
                     d100_idx  <= 0;
                     if (s2x_cmd_we = '1') then
                        spu_ddr_req  <= '1';
                        spu_ddr_we   <= '1';
                        spu_ddr_rd   <= '0';
                        spu_ddr_addr <= std_logic_vector(s2x_cmd_addr);
                        spu_ddr_din  <= s2x_cmd_din;
                        spu_ddr_be   <= s2x_cmd_be;
                        d100_state   <= D100_WR_ACK;
                     else
                        spu_ddr_req  <= '1';
                        spu_ddr_we   <= '0';
                        spu_ddr_rd   <= '1';
                        spu_ddr_addr <= std_logic_vector(s2x_cmd_addr);
                        spu_ddr_be   <= x"FF";
                        d100_state   <= D100_RD_ACK;
                     end if;
                  end if;

               when D100_WR_ACK =>
                  if (spu_ddr_ack = '1') then
                     spu_ddr_req     <= '0';
                     spu_ddr_we      <= '0';
                     ddr_ack_tog_100 <= ddr_req_100_s2;
                     d100_state      <= D100_IDLE;
                  end if;

               when D100_RD_ACK =>
                  if (spu_ddr_ack = '1') then
                     spu_ddr_req <= '0';
                     spu_ddr_rd  <= '0';
                     if (spu_ddr_dout_ready = '1') then
                        if (d100_rem <= 1) then
                           ddr_ack_tog_100 <= ddr_req_100_s2;
                           d100_state      <= D100_IDLE;
                        else
                           d100_rem     <= d100_rem - 1;
                           d100_idx     <= d100_idx + 1;
                           d100_addr    <= d100_addr + 8;
                           spu_ddr_req  <= '1';
                           spu_ddr_rd   <= '1';
                           spu_ddr_addr <= std_logic_vector(d100_addr + 8);
                        end if;
                     else
                        d100_state <= D100_RD_DATA;
                     end if;
                  end if;

               when D100_RD_DATA =>
                  if (spu_ddr_dout_ready = '1') then
                     if (d100_rem <= 1) then
                        ddr_ack_tog_100 <= ddr_req_100_s2;
                        d100_state      <= D100_IDLE;
                     else
                        d100_rem     <= d100_rem - 1;
                        d100_idx     <= d100_idx + 1;
                        d100_addr    <= d100_addr + 8;
                        spu_ddr_req  <= '1';
                        spu_ddr_rd   <= '1';
                        spu_ddr_addr <= std_logic_vector(d100_addr + 8);
                        d100_state   <= D100_RD_ACK;
                     end if;
                  end if;
            end case;
         end if;
      end if;
   end process;

   -- -------------------------------------------------------------------------
   -- EXP2 Debug Stub (0x1F802000..3FFF)
   -- -------------------------------------------------------------------------
   iexp2 : entity work.exp2
   port map
   (
      clk1x                => clk_50m,
      ce                   => ce,
      reset                => reset_intern,

      bus_addr             => bus_exp2_addr,
      bus_dataWrite        => bus_exp2_dataWrite,
      bus_read             => bus_exp2_read,
      bus_write            => bus_exp2_write,
      bus_dataRead         => bus_exp2_dataRead
   );

   -- -------------------------------------------------------------------------
   -- ZN-2 Cycle-Accurate BIU / Memory Mux
   -- -------------------------------------------------------------------------
   imemorymux : entity work.memorymux
   port map
   (
      clk1x                => clk_50m,
      clk2x                => clk_100m,
      ce                   => ce,
      reset                => reset_intern,

      pauseNext            => cpuPaused or (dmaRequest and canDMA) or dmaPrioRequest or dmaListGapUsed,
      isIdle               => memMuxIdle,
      isBusFree            => memMuxBusFree,

      TURBO                => '0',
      ramsize_cfg          => ramsize_cfg,

      ram_dataWrite        => ram_cpu_dataWrite,
      ram_dataRead         => ram_dataRead32,
      ram_Adr              => ram_cpu_Adr,
      ram_be               => ram_cpu_be,
      ram_rnw              => ram_cpu_rnw,
      ram_ena              => ram_cpu_ena,
      ram_cache            => ram_cpu_cache,
      ram_done             => ram_cpu_done,

      mem_in_request       => mem_request,
      mem_in_rnw           => mem_rnw,
      mem_in_isData        => mem_isData,
      mem_in_isCache       => mem_isCache,
      mem_in_oldtagvalids  => mem_oldtagvalids,
      mem_in_addressInstr  => mem_addressInstr,
      mem_in_addressData   => mem_addressData,
      mem_in_reqsize       => mem_reqsize,
      mem_in_writeMask     => mem_writeMask,
      mem_in_dataWrite     => mem_dataWrite,
      mem_dataRead         => mem_dataRead,
      mem_done             => mem_done,
      mem_fifofull         => mem_fifofull,
      mem_tagvalids        => mem_tagvalids,

      bios_memctrl         => bios_memctrl,

      ex1_memctrl          => ex1_memctrl,
      exp1_addr            => exp1_addr,
      exp1_wdata           => exp1_wdata,
      exp1_width16         => exp1_width16,
      exp1_rd              => exp1_rd,
      exp1_wr              => exp1_wr,
      exp1_rdata           => exp1_rdata,
      exp1_busy            => exp1_busy,

      bus_memc_addr        => bus_memc_addr,
      bus_memc_dataWrite   => bus_memc_dataWrite,
      bus_memc_read        => bus_memc_read,
      bus_memc_write       => bus_memc_write,
      bus_memc_dataRead    => bus_memc_dataRead,

      bus_pad_addr         => bus_pad_addr,
      bus_pad_dataWrite    => bus_pad_dataWrite,
      bus_pad_read         => bus_pad_read,
      bus_pad_write        => bus_pad_write,
      bus_pad_writeMask    => bus_pad_writeMask,
      bus_pad_dataRead     => bus_pad_dataRead,
      bus_pad_stall        => bus_pad_stall,

      bus_sio_addr         => bus_sio_addr,
      bus_sio_dataWrite    => bus_sio_dataWrite,
      bus_sio_read         => bus_sio_read,
      bus_sio_write        => bus_sio_write,
      bus_sio_writeMask    => bus_sio_writeMask,
      bus_sio_dataRead     => bus_sio_dataRead,
      bus_sio_stall        => bus_sio_stall,

      bus_memc2_addr       => bus_memc2_addr,
      bus_memc2_dataWrite  => bus_memc2_dataWrite,
      bus_memc2_read       => bus_memc2_read,
      bus_memc2_write      => bus_memc2_write,
      bus_memc2_dataRead   => bus_memc2_dataRead,

      bus_irq_addr         => bus_irq_addr,
      bus_irq_dataWrite    => bus_irq_dataWrite,
      bus_irq_read         => bus_irq_read,
      bus_irq_write        => bus_irq_write,
      bus_irq_dataRead     => bus_irq_dataRead,

      bus_dma_addr         => bus_dma_addr,
      bus_dma_dataWrite    => bus_dma_dataWrite,
      bus_dma_read         => bus_dma_read,
      bus_dma_write        => bus_dma_write,
      bus_dma_dataRead     => bus_dma_dataRead,

      bus_tmr_addr         => bus_tmr_addr,
      bus_tmr_dataWrite    => bus_tmr_dataWrite,
      bus_tmr_read         => bus_tmr_read,
      bus_tmr_write        => bus_tmr_write,
      bus_tmr_dataRead     => bus_tmr_dataRead,
      bus_tmr_stall        => bus_tmr_stall,

      cd_memctrl           => cd_memctrl,
      bus_cd_addr          => bus_cd_addr,
      bus_cd_dataWrite     => bus_cd_dataWrite,
      bus_cd_read          => bus_cd_read,
      bus_cd_write         => bus_cd_write,
      bus_cd_dataRead      => x"FF",

      bus_gpu_addr         => bus_gpu_addr,
      bus_gpu_dataWrite    => bus_gpu_dataWrite,
      bus_gpu_read         => bus_gpu_read,
      bus_gpu_write        => bus_gpu_write,
      bus_gpu_dataRead     => bus_gpu_dataRead,
      bus_gpu_stall        => bus_gpu_stall,

      bus_mdec_addr        => bus_mdec_addr,
      bus_mdec_dataWrite   => bus_mdec_dataWrite,
      bus_mdec_read        => bus_mdec_read,
      bus_mdec_write       => bus_mdec_write,
      bus_mdec_dataRead    => bus_mdec_dataRead,

      spu_memctrl          => spu_memctrl,
      bus_spu_addr         => bus_spu_addr,
      bus_spu_dataWrite    => bus_spu_dataWrite,
      bus_spu_read         => bus_spu_read,
      bus_spu_write        => bus_spu_write,
      bus_spu_dataRead     => bus_spu_dataRead,
      bus_spu_busy         => bus_spu_busy,

      ex2_memctrl          => ex2_memctrl,
      bus_exp2_addr        => bus_exp2_addr,
      bus_exp2_dataWrite   => bus_exp2_dataWrite,
      bus_exp2_read        => bus_exp2_read,
      bus_exp2_write       => bus_exp2_write,
      bus_exp2_dataRead    => bus_exp2_dataRead,

      ex3_memctrl          => ex3_memctrl,
      exp3_addr            => exp3_addr,
      exp3_wdata           => exp3_wdata,
      exp3_width16         => exp3_width16,
      exp3_rd              => exp3_rd,
      exp3_wr              => exp3_wr,
      exp3_rdata           => exp3_rdata,
      exp3_busy            => exp3_busy,

      com0_delay           => com0_delay,
      com1_delay           => com1_delay,
      com2_delay           => com2_delay,
      com3_delay           => com3_delay,

      loading_savestate    => loading_savestate,
      SS_reset             => SS_reset,
      SS_DataWrite         => SS_DataWrite,
      SS_Adr               => SS_Adr(18 downto 0),
      SS_wren_SDRam        => SS_wren(16),
      SS_rden_SDRam        => SS_rden(16)
   );

   -- -------------------------------------------------------------------------
   -- CXD8661R (CW33000 / R3051) 50.000 MHz MIPS CPU + COP2 GTE
   -- -------------------------------------------------------------------------
   icpu : entity work.cpu
   port map
   (
      clk1x             => clk_50m,
      clk2x             => clk_100m,
      clk3x             => clk_100m,
      ce                => ce,
      reset             => reset_intern,

      TURBO             => '0',
      TURBO_CACHE       => '0',
      TURBO_CACHE50     => '0',

      irqRequest        => irqRequest,
      dmaStallCPU       => dmaStallCPU,
      cpuPaused         => cpuPaused,

      error             => errorCPU,
      error2            => errorCPU2,

      mem_request       => mem_request,
      mem_rnw           => mem_rnw,
      mem_isData        => mem_isData,
      mem_isCache       => mem_isCache,
      mem_oldtagvalids  => mem_oldtagvalids,
      mem_addressInstr  => mem_addressInstr,
      mem_addressData   => mem_addressData,
      mem_reqsize       => mem_reqsize,
      mem_writeMask     => mem_writeMask,
      mem_dataWrite     => mem_dataWrite,
      mem_dataRead      => mem_dataRead,
      mem_done          => mem_done,
      mem_fifofull      => mem_fifofull,
      mem_tagvalids     => mem_tagvalids,

      cache_wr          => cache_wr,
      cache_data        => cache_data,
      cache_addr        => cache_addr,

      stallNext         => stallNext,

      dma_cache_Adr     => dma_cache_Adr,
      dma_cache_data    => dma_cache_data,
      dma_cache_write   => dma_cache_write,

      ram_dataRead      => ram_dataRead32,
      ram_rnw           => ram_cpu_rnw,
      ram_done          => ram_cpu_done,

      gte_busy          => gte_busy,
      gte_readEna       => gte_readEna,
      gte_readAddr      => gte_readAddr,
      gte_readData      => gte_readData,
      gte_writeAddr     => gte_writeAddr,
      gte_writeData     => gte_writeData,
      gte_writeEna      => gte_writeEna,
      gte_cmdData       => gte_cmdData,
      gte_cmdEna        => gte_cmdEna,

      SS_reset          => SS_reset,
      SS_DataWrite      => SS_DataWrite,
      SS_Adr            => SS_Adr(7 downto 0),
      SS_wren_CPU       => SS_wren(0),
      SS_wren_SCP       => SS_wren(12),
      SS_rden_CPU       => SS_rden(0),
      SS_rden_SCP       => SS_rden(12),
      SS_DataRead_CPU   => open,
      SS_DataRead_SCP   => open,
      SS_idle           => SS_idle_cpu,

-- synthesis translate_off
      cpu_done          => cpu_done,
      cpu_export        => cpu_export,
-- synthesis translate_on

      debug_firstGTE    => debug_firstGTE
   );

   igte : entity work.gte
   port map
   (
      clk1x                => clk_50m,
      clk2x                => clk_100m,
      clk2xIndex           => clk2xIndex,
      ce                   => ce,
      reset                => reset_intern,

      WIDESCREEN           => "00",
      TURBO                => '0',

      gte_busy             => gte_busy,
      gte_readAddr         => gte_readAddr,
      gte_readData         => gte_readData,
      gte_readEna          => gte_readEna,
      gte_writeAddr_in     => gte_writeAddr,
      gte_writeData_in     => gte_writeData,
      gte_writeEna_in      => gte_writeEna,
      gte_cmdData          => gte_cmdData,
      gte_cmdEna           => gte_cmdEna,

      loading_savestate    => loading_savestate,
      SS_reset             => SS_reset,
      SS_DataWrite         => SS_DataWrite,
      SS_Adr               => SS_Adr(5 downto 0),
      SS_wren              => SS_wren(4),
      SS_rden              => SS_rden(4),
      SS_DataRead          => open,
      SS_idle              => SS_idle_gte,

      debug_firstGTE       => debug_firstGTE
   );

-- synthesis translate_off
   gexport : if is_simu = '1' generate
   begin
      iexport : entity work.export
      port map
      (
         clk               => clk_50m,
         ce                => ce,
         reset             => reset_intern,

         new_export        => cpu_done,
         export_cpu        => cpu_export,

         export_irq        => export_irq,

         export_gtm        => export_gtm,
         export_line       => export_line,
         export_gpus       => export_gpus,
         export_gobj       => export_gobj,

         export_t_current0 => export_t_current0,
         export_t_current1 => export_t_current1,
         export_t_current2 => export_t_current2,

         export_8          => export_8,
         export_16         => export_16,
         export_32         => export_32
      );
   end generate;
-- synthesis translate_on

end architecture;
