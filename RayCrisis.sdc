derive_pll_clocks
derive_clock_uncertainty

# 100 MHz SDR SDRAM external pad clock (+4000 ps = +144 deg via altddio_out)
# All SDRAM_* data/cmd/addr registers are locked in dedicated Cyclone V IOE cells
# (FAST_INPUT_REGISTER / FAST_OUTPUT_REGISTER / FAST_OUTPUT_ENABLE_REGISTER).
create_generated_clock -name sdram_clk_pin \
    -source [get_pins -compatibility_mode {emu|u_pll_sys|altera_pll_i|*[2].*|divclk}] \
    [get_ports {SDRAM_CLK}]

# Decouple each core PLL asynchronously from all framework clocks (including 100 MHz spi_sck and h2f_user0_clk)
set_clock_groups -asynchronous -group [get_clocks {sdram_clk_pin emu|u_pll_sys|altera_pll_i|*[*].*|divclk}]
set_clock_groups -asynchronous -group [get_clocks {emu|u_pll_zn|altera_pll_i|*[*].*|divclk}]
set_clock_groups -asynchronous -group [get_clocks {emu|u_pll_vid|altera_pll_i|*[*].*|divclk}]

set_false_path -from [get_ports {SDRAM_DQ[*]}]
set_false_path -to   [get_ports {SDRAM_A[*] SDRAM_BA[*] SDRAM_DQML SDRAM_DQMH SDRAM_nCS SDRAM_nRAS SDRAM_nCAS SDRAM_nWE SDRAM_CKE SDRAM_DQ[*]}]

# Quasi-static 3-FF toggle-handshake CDC payload latches in gnet_ddr3_arb (clk_50m <-> clk_100m_sys)
set_false_path -from [get_registers {emu|u_gnet_sys|u_ddr3_arb|fc_*_lat* emu|u_gnet_sys|u_ddr3_arb|md_*_lat*}]

# MN1020012A synchronous ce_6m25 (/16 = 160 ns) machine-cycle registers on clk_100m_sys
set mn_all  [get_registers {emu|u_zoom_board|u_mn10200|*}]
set mn_1x   [get_registers {emu|u_zoom_board|u_mn10200|sram_* emu|u_zoom_board|u_mn10200|sub_cyc[*] emu|u_zoom_board|u_mn10200|u_sfr|irq0_catch*}]
set mn_ce   [remove_from_collection $mn_all $mn_1x]
set mn_sfr  [get_registers {emu|u_zoom_board|u_mn10200|sram_sfr_reg[*]}]
set mn_bus  [get_registers {emu|u_zoom_board|bus_done_mn emu|u_zoom_board|mn_rdata_mn[*]}]

set_multicycle_path -from $mn_ce  -to $mn_ce  -setup 16
set_multicycle_path -from $mn_ce  -to $mn_ce  -hold  15
set_multicycle_path -from $mn_ce  -to $mn_sfr -setup 3
set_multicycle_path -from $mn_ce  -to $mn_sfr -hold  2
set_multicycle_path -from $mn_sfr -to $mn_ce  -setup 13
set_multicycle_path -from $mn_sfr -to $mn_ce  -hold  12
set_multicycle_path -from $mn_bus -to $mn_ce  -setup 7
set_multicycle_path -from $mn_bus -to $mn_ce  -hold  6

# TMS57002DPHA synchronous ce_12m5 (/8 = 80 ns) DSP instruction registers on clk_100m_sys
set tms_ce [get_registers {
    emu|u_zoom_board|u_tms57002|st0[*]
    emu|u_zoom_board|u_tms57002|st1[*]
    emu|u_zoom_board|u_tms57002|pc[*]
    emu|u_zoom_board|u_tms57002|ca[*]
    emu|u_zoom_board|u_tms57002|id[*]
    emu|u_zoom_board|u_tms57002|ba0[*]
    emu|u_zoom_board|u_tms57002|ba1[*]
    emu|u_zoom_board|u_tms57002|rptc[*]
    emu|u_zoom_board|u_tms57002|halted
    emu|u_zoom_board|u_tms57002|br_flush[*]
    emu|u_zoom_board|u_tms57002|aacc[*]
    emu|u_zoom_board|u_tms57002|macc[*]
    emu|u_zoom_board|u_tms57002|mw[*]
    emu|u_zoom_board|u_tms57002|creg[*]
    emu|u_zoom_board|u_tms57002|treg[*]
    emu|u_zoom_board|u_tms57002|si_reg*
    emu|u_zoom_board|u_tms57002|so_reg*
    emu|u_zoom_board|u_tms57002|so_left[*]
    emu|u_zoom_board|u_tms57002|so_right[*]
    emu|u_zoom_board|u_tms57002|host_out_buf*
    emu|u_zoom_board|u_tms57002|xba[*]
    emu|u_zoom_board|u_tms57002|xoa[*]
    emu|u_zoom_board|u_tms57002|xrd[*]
    emu|u_zoom_board|u_tms57002|xwr[*]
    emu|u_zoom_board|u_tms57002|xm_busy_cnt[*]
    emu|u_zoom_board|u_tms57002|xm_is_rd
    emu|u_zoom_board|u_tms57002|xm_is_wr
}]
set tms_mw    [get_registers {emu|u_zoom_board|u_tms57002|m_out32[*] emu|u_zoom_board|u_tms57002|m_raw48[*]}]
set tms_macd  [get_registers {
    emu|u_zoom_board|u_tms57002|mac_d_reg[*]
    emu|u_zoom_board|u_tms57002|mac_c_reg[*]
    emu|u_zoom_board|u_tms57002|alu_c_reg[*]
    emu|u_zoom_board|u_tms57002|alu_d24_reg[*]
    emu|u_zoom_board|u_tms57002|alu_fir_reg[*]
    emu|u_zoom_board|u_tms57002|upd_hit_reg
    emu|u_zoom_board|u_tms57002|upd_val_reg[*]
    emu|u_zoom_board|u_tms57002|cma_reg[*]
    emu|u_zoom_board|u_tms57002|dma0_reg[*]
    emu|u_zoom_board|u_tms57002|dma1_reg[*]
    emu|u_zoom_board|u_tms57002|cat2_c_reg[*]
    emu|u_zoom_board|u_tms57002|cat2_d_reg[*]
}]
set tms_pram  [get_keepers   {emu|u_zoom_board|u_tms57002|pram_rtl_0|*ram_block*}]
set tms_cdram [get_keepers   {emu|u_zoom_board|u_tms57002|cmem_rtl_0|*ram_block* emu|u_zoom_board|u_tms57002|dmem0_rtl_0|*ram_block* emu|u_zoom_board|u_tms57002|dmem1_rtl_0|*ram_block*}]

set_multicycle_path -from $tms_ce    -to $tms_ce   -setup 8
set_multicycle_path -from $tms_ce    -to $tms_ce   -hold  7
set_multicycle_path -from $tms_ce    -to $tms_mw   -setup 2
set_multicycle_path -from $tms_ce    -to $tms_mw   -hold  1
set_multicycle_path -from $tms_mw    -to $tms_ce   -setup 6
set_multicycle_path -from $tms_mw    -to $tms_ce   -hold  5
set_multicycle_path -from $tms_ce    -to $tms_macd -setup 3
set_multicycle_path -from $tms_ce    -to $tms_macd -hold  2
set_multicycle_path -from $tms_macd  -to $tms_ce   -setup 5
set_multicycle_path -from $tms_macd  -to $tms_ce   -hold  4
set_multicycle_path -from $tms_pram  -to $tms_macd -setup 2
set_multicycle_path -from $tms_pram  -to $tms_macd -hold  1
set_multicycle_path -from $tms_pram  -to $tms_ce   -setup 7
set_multicycle_path -from $tms_pram  -to $tms_ce   -hold  6
set_multicycle_path -from $tms_cdram -to $tms_ce   -setup 6
set_multicycle_path -from $tms_cdram -to $tms_ce   -hold  5
