# Taito RayCrisis (1998) for MiSTer FPGA

Hardware-accurate FPGA implementation of Taito's 1998 arcade shoot-'em-up **RayCrisis** on the **Sony ZN-2 (`COH-3002T`)** motherboard, **Taito G-NET FC PCB (`K91X0721A/B`)**, **`RO-055A` Type-1 PCMCIA G-Card**, and **Taito Zoom** wavetable/DSP sound subsystem for the MiSTer FPGA DE10-Nano (`5CSEBA6U23I7`).

## Prebuilt Release (`v2026.12.19a`)

Prebuilt Cyclone V bitstream and `.mra` descriptors are available in [`releases/`](releases/) and on the [Releases](https://github.com/bender65816/RayCrisis_MiSTer/releases) page:

| File | Size | MD5 | SHA-256 / Notes |
| --- | --- | --- | --- |
| [`releases/RayCrisis_20261219.rbf`](releases/RayCrisis_20261219.rbf) | 4,237,380 B | `6813f902f400b3a3a4c3ad65c2ef85c4` | `ce197e5a7393bbc02b8bee137aa390d55d44bc959dc09d38dbef6de9b05b7feb` |
| [`releases/RayCrisis.mra`](releases/RayCrisis.mra) | 1,850 B | `9f85cf8b11fc41fedefce27ccc9587a9` | World (`V2.03O 1998/11/15 15:43`) |
| [`releases/RayCrisis (Japan).mra`](releases/RayCrisis%20(Japan).mra) | 1,857 B | `c691b52acad347f247e1c73982a5fa7e` | Japan (`V2.03J 1998/11/15 15:43`) |

### Quick Setup

1. Copy `RayCrisis_20261219.rbf` into `/media/fat/_Arcade/cores/` on your MiSTer SD card.
2. Copy `RayCrisis.mra` and `RayCrisis (Japan).mra` from `releases/` into `/media/fat/_Arcade/` (if updating from `v2026.12.19`, replace both `.mra` files as well and re-run `Define raycris buttons` once if you saved a custom button map).
3. Prepare `gnet_raycris.zip` (and/or `gnet_raycrisj.zip`) using [`tools/prepare_raycrisis_media.py`](tools/prepare_raycrisis_media.py) as shown in [Hardware Requirements & Media Preparation](#hardware-requirements--media-preparation), and place them alongside `coh3002t.zip` in your MiSTer arcade ROM directory.

---

## Hardware Architecture

- **Sony ZN-2 (`COH-3002T`) Base Board**:
  - `CXD8661R` 32-bit MIPS R3000A CPU + GTE + MDEC + 8-channel DMA running at native ZN-2 **50.000000 MHz** (`100.000000 MHz` 2x internal fabric) with `4 KB` 4-way set-associative I-Cache, `1 KB` D-Scratchpad, programmable `EXP1`/`EXP3` BIU bus sizing and wait-state counters, and `4 MB` 4-bank open-page EDO-timed Main DRAM (`0x1FA10200 == 0x69`).
  - `CXD8654Q` Type-2 Arcade GPU (`208-pin PQFP`, `53.693175 MHz` video crystal) with **`2 MB` (`1024 x 1024 x 16-bit`) SGRAM** framebuffer, `GP1(0x09)` 2 MB VRAM unlock, Gouraud shading, semi-transparency, dithering, texture windows, and dynamic horizontal 4:3 `15.732 kHz` `240p` dot-clock switching (`256 / 320 / 512 / 640 x 240p @ 59.82 Hz`, constant `3413` `VCLKN` clocks/line for zero-jitter 15 kHz CRT sync).
  - `CXD2925Q` 24-voice ADPCM SPU (`33.868800 / 67.737600 MHz` crystal domain, `512 KB` SPU RAM, `44.1 kHz` DAC, hardware reverb) with ZN-2 `0x1FA30000` `SPUSYNC` / `IRQ9` host synchronization.
  - `M534002C-60` `512 KB` Mask BIOS, Atmel `AT28C16-15PC` `2 KB` parallel EEPROM (`~IO7` data-polling + automatic `.nvm` persistence), dual `CAT702` security ASICs (`TT10` on ZN-2 `IC652`, `TT16` on FC PCB `U17`), `60 ms` coin-jam lockout timer, and NEC `uPD78081G503` `SIO0` `S551` DIP-switch / controller MCU.
- **Taito G-NET FC PCB (`K91X0721A/B`) & `RO-055A` Type-1 PCMCIA G-Card**:
  - Ricoh `RF5C296` PCMCIA PC Card controller (`0x1FB003E0..0x1FB003E1` ExCA) + `RO-055A` `40 MB` (`80,000`-sector) Type-1 PCMCIA Flash Card (`TE6350B` controller + `TC58V32FT` NAND timing, CIS Tuple `0x80` 5-byte security key unlock, `COR`/`CCSR`/`PRR`, and ATA Taskfile `0x1FB00000..0x1FB0000F` in both LBA and `800 / 2 / 50` CHS modes).
  - Five onboard Intel/Sharp FlashFile 16-bit NOR flashes (`U30` `TE28F160S5` `2 MB` Sub-BIOS + game executable, `U27` `E28F400B5` `512 KB` sound program, `U56`/`U55`/`U29` `3 x 2 MB` `TE28F160S5` wave ROMs) with full Write State Machine command/block-erase/word-program/erase-suspend support (`XC95108` `EXP1` bank decoder) and optional `U26` `M27C800` `JP1` Sub-BIOS flasher EPROM.
  - Fujitsu `MB3773` hardware watchdog (`fc_ctrl[5]` falling-edge kick + reset pulse), Fujitsu `MB87078` 6-bit (`0.5 dB`/step) stereo electronic volume control (`0x1FB80000` / `0x1FB80002`), and Mitsubishi `M66220FP` `256 x 8` dual-port mailbox RAM (`0x1FBE0000..0x1FBE01FF`).
- **Taito Zoom Sound Subsystem**:
  - Panasonic `MN1020012A` 24-bit MCU (`12.500 MHz` crystal / `6.250 MHz` machine cycle, `32 KB` `LH52B256N` work SRAM, prescalers, 8-bit & 16-bit cascaded timers, `IRQ0` host doorbell, `240 Hz` Timer 2 audio sequencer tick).
  - ZOOM `ZSG-2` (`25.000 MHz`) 48-channel compressed 4:1 PCM wavetable synthesizer (`768` clocks/frame = `32,552.0833 Hz`, per-voice state-variable IIR filter and gain ramping, 4 output buses: Left, Right, Chorus, Reverb).
  - Texas Instruments `TMS57002DPHA` (`12.500 MHz`, `384` instructions/sample) chorus/reverb Digital Audio Signal Processor with `256 x 24` program RAM, `256 x 32` coefficient RAM, dual data RAMs, and `64K x 16` (`128 KB` `LC321664AM-80`) external delay memory in on-chip M10K.
  - Dual-DAC fractional-phase linear resampler (`zoom_mixer`) combining `CXD2925Q` (`44,100.00 Hz`) and Taito Zoom (`32,552.0833 Hz`) into `24.576 MHz` / `48 kHz` stereo (`CN504`) or cabinet mono (`S301`).

---

## Accuracy, Design Quality & Engineering Tradeoffs

### Accuracy

1. **Three Independent Native Crystal Domains**:
   - The core synthesizes all three physical PCB oscillator trees simultaneously rather than rational approximations from a single system clock:
     - **`50.000000 MHz` / `100.000000 MHz`** (`u_pll_sys`): ZN-2 `CXD8661R` CPU/GTE/DMA/BIU (`50 MHz`), open-page SDRAM (`100 MHz`), and synchronous `/4`, `/8`, `/16` clock enables for `ZSG-2` (`25.000 MHz`), `TMS57002DPHA` (`12.500 MHz`), and `MN1020012A` (`6.250 MHz`).
     - **`33.868800 MHz` / `67.737600 MHz`** (`u_pll_zn`): `CXD2925Q` SPU (`44.1 kHz * 768`), PlayStation root counters, and `SIO0` serial baud generator, bridged cleanly across clock domains with explicit `RamMLAB` async-read queues and 2-FF/toggle handshakes.
     - **`53.693175 MHz`** (`u_pll_vid`): Exact NTSC master video crystal (`11/7` of `34.168 MHz`) driving dynamic `/10`, `/8`, `/7`, `/5`, `/4` dot-clock dividers (`3413` clocks/line = `15.732 kHz`, `59.82 Hz` at `263` lines).
   - As a result, CPU/GTE polygon throughput, `240 Hz` Zuntata BGM tempo, `44.1 kHz` SPU pitch, `32.552 kHz` `ZSG-2` pitch, and `59.82 Hz` Encroachment timer pacing all run at hardware rates without drift or 15 kHz CRT sync jitter.
2. **True ZN-2 Silicon Upgrades Over Home-Console Hardware**:
   - Unlike a `33.8688 MHz` `2 MB` home console, Sony's ZN-2 `CXD8661R` runs at **`50.000 MHz`** with a **`4 KB` 4-way set-associative I-Cache**, **`4 MB` Main RAM**, and the **`CXD8654Q` Type-2 Arcade GPU with `2 MB` (`1024 x 1024 x 16-bit`) SGRAM** unlocked via `GP1(0x09)`. *RayCrisis* relies heavily on the upper `1 MB` of VRAM (`Y = 512..1023`) and the 50 MHz CPU/GTE budget during dense cyberspace/fortress scenes; all of these execute natively here.
3. **Unmodified Factory ROMs & Complete Security / PCMCIA / NOR Flash Boot Path**:
   - Zero ROM patches or HLE boot shortcuts are used. Every boot runs the stock `COH-3002T` Mask BIOS (`TT10` + `TT16` `CAT702` LFSR verification over `SIO0`), jumps into Taito's G-NET Sub-BIOS on `U30`, unlocks the `RO-055A` PCMCIA G-Card via `RF5C296` ExCA + CIS Tuple `0x80`, verifies flash CRCs across `U30`/`U27`/`U56`/`U55`/`U29`, and decompresses `RAY.SDH` into Main RAM.
   - Triggering **`Cold Reinstall FC Flash`** in the OSD runs the exact ~90-second real-cabinet factory installation routine: `RO-055A` ATA sector reads (`22 us` initial / `18 us` sequential NAND page timing) -> Intel/Sharp `TE28F160S5` & `E28F400B5` block erases and word programs (`9.24 us` / `8.50 us` WSM timing) -> `MB3773` watchdog reboot into the newly flashed game.
4. **Cycle-Accurate Low-Level Taito Zoom Execution**:
   - Rather than high-level audio replacement, the core executes Taito's original `MN1020012A` sound driver out of `U27` flash, processes live R3000A commands through the `M66220FP` dual-port mailbox, decodes 4:1 compressed wave packets from `U56`/`U55`/`U29` across all 48 `ZSG-2` voices, runs Taito's downloaded reverb/chorus DSP microcode on the `TMS57002DPHA` (`384` instructions per `32.552 kHz` sample against `128 KB` of on-chip M10K delay RAM), and scales the stereo output through the `MB87078` `0.5 dB`/step attenuator.

### Tradeoffs, Approximations & Missing Features

1. **Shared HPS DDR3 Bandwidth vs. Dedicated Board Buses**:
   - An actual ZN-2 + FC PCB stack has physically separate buses for `4 MB` 32-bit EDO Main DRAM, `2 MB` 32/64-bit `CXD8654Q` SGRAM, `512 KB` `CXD2925Q` SPU DRAM, `10 MB` of FC NOR flashes, and the `40 MB` `RO-055A` G-Card.
   - Because the Cyclone V `5CSEBA6` only has `691 KB` of on-chip M10K RAM, `4 MB` Main RAM + `512 KB` Mask BIOS are placed on the MiSTer **16-bit `100 MHz` CL2 SDR SDRAM** module (using 4-bank open-page tracking to match EDO page-hit/miss behavior, though each 32-bit CPU/DMA word requires two 16-bit `100 MHz` beats), while **`2 MB` GPU VRAM, `512 KB` SPU RAM, `10 MB` FC NOR Flashes, and the `40 MB` G-Card** share the 64-bit HPS DDR3 controller (`gnet_ddr3_arb`) alongside MiSTer's `ascal` HDMI scaler.
   - On-chip caches (`ZSG-2` wave cache, `MN10200` 8-line `U27` instruction cache, `gnet_flash_wsm` read cache, and GPU texture/line buffers) absorb most traffic, and a cooperative `vram_pause` arbiter yields DDR3 cleanly between GPU bursts, but heavy simultaneous VRAM blits + 48-voice wave fetches + SPU ADPCM reads can experience several cycles of DDR3 arbitration jitter that do not exist on discrete hardware.
2. **Inherited Base-Core Simplifications (`PSX_MiSTer` VHDL)**:
   - **`CPU <-> GTE` Pipeline & Bus Errors**: `CFC2`/`CTC2`/`MFC2`/`MTC2` COP2 register-transfer interlock latency is slightly idealized relative to real `CXD8661R` silicon, and CPU bus-error exceptions on unmapped instruction/data reads are not generated.
   - **GPU Masking & Same-Line Copy Edge Cases**: `CPU -> VRAM` mask-bit (`GPUSTAT` mask-AND) checking is not implemented (unused by *RayCrisis*), and overlapping `VRAM -> VRAM` copies within the same scanline have a slightly different read-modify-write FIFO window than original silicon.
   - **MDEC Block Timing**: Macroblock IDCT + YUV-to-RGB decode completes slightly faster than hardware (`~4,996` vs. `5,376` cycles per block).
3. **Behavioral NEC `uPD78081G503` Protocol State Machine**:
   - The ZN-2 motherboard's NEC `uPD78081G503` (78K/0-family I/O MCU) internal mask ROM is undumped on arcade PCBs. `gnet_upd78081.sv` models its synchronous `SIO0` `znsecsel` + `DSR` packet protocol directly in RTL: in digital JAMMA mode (used by *RayCrisis*), it reports exact live `S551` DIP switch states, whereas its optional analog/trackball packet modes (`znsecsel[5:4]`) return neutral `0x00` axis bytes rather than live analog ADC or quadrature inputs.
4. **Digital Resampling vs. Analog DAC Reconstruction Stages**:
   - The FC PCB's NEC `uPD6379GR` 16-bit serial DAC + post-DAC analog RC low-pass filter network and Sony's `CXD2925Q` analog output stage are combined digitally via fractional-phase linear interpolation (`zoom_mixer.sv` into MiSTer's IIR/DC-blocker `audio_out` chain) rather than analog circuit transfer-function modeling.
5. **Dedicated *RayCrisis* Scope (Not a Multi-Game G-NET Core Yet)**:
   - Scoped specifically to *RayCrisis* (`V2.03O` World / `V2.03J` Japan): horizontal 4:3 CRT timing and 2-player 8-way + 3-button JAMMA controls only. Vertical (TATE) screen rotation, analog/rotary/mahjong panels, other G-NET titles' per-game `CAT702` / CIS / daughterboard variations, and MiSTer savestates (excluded due to the multi-processor ZN-2 + NOR WSM + Zoom DSP state graph) are not implemented.

---

## FPGA Resource Usage & 4-Corner Timing Closure

Compiled with **Quartus Prime 17.0.2 Build 602 Lite Edition** targeting the MiSTer DE10-Nano **Cyclone V SE `5CSEBA6U23I7`** (`SEED 5`, `TIMEQUEST_MULTICORNER_ANALYSIS ON`, `OPTIMIZATION_MODE "HIGH PERFORMANCE EFFORT"`, `PHYSICAL_SYNTHESIS_REGISTER_DUPLICATION OFF`).

### Device Resource Summary

| Resource | Used | Available | Utilization | Notes |
| --- | ---: | ---: | ---: | --- |
| **Logic (ALMs)** | `38,587` | `41,910` | **92.1%** | `860` ALMs used as dual-clock `RamMLAB` FIFOs |
| **Registers** | `43,212` | `167,640` | **25.8%** | `43,107` fabric + `105` dedicated I/O pad FFs (`FAST_*_REGISTER` on all `SDRAM_*` pins) |
| **Block Memory (M10K)** | `383` | `553` | **69.3%** | `2,646,622 / 5,662,720` bits (**46.7%**); includes `128 KB` `TMS57002` delay RAM & `32 KB` `MN10200` SRAM |
| **DSP Blocks (`18x18`)** | `97` | `112` | **86.6%** | `GTE` 3D geometry MACs, `CXD8654Q` shading/modulation, `MDEC` IDCT, `CXD2925Q` SPU, `TMS57002`, `ZSG-2`, `zoom_mixer`, `ascal` |
| **PLLs** | `5` | `6` | **83.3%** | `u_pll_sys`, `u_pll_zn` (Dual-Regional), `u_pll_vid`, `pll_hdmi`, `pll_audio` (`<= 9/10` chip `GCLK` spines) |

### Subsystem ALM Breakdown (Post-Fit)

| Subsystem | ALMs | Major Blocks |
| --- | ---: | --- |
| **Sony ZN-2 Base (`psx_top`)** | `19,924` | `CXD8654Q` 2 MB GPU (`5,591`), `CXD2925Q` SPU (`4,403`), `GTE` (`3,685`), `CXD8661R` R3000A CPU (`2,370`), 8-ch DMA (`1,384`), BIU `memorymux` (`760`), `MDEC` (`661`), `SIO0` (`240`) |
| **Taito Zoom Sound (`zoom_board` + `zoom_mixer`)** | `8,382` | `MN1020012A` MCU + SFRs (`4,187`), `TMS57002DPHA` DASP (`1,964`), 48-voice `ZSG-2` (`1,605`), dual-DAC `zoom_mixer` (`233`), `MB87078` (`64`), `U27`/mailbox bus (`329`) |
| **ZN-2 / G-NET I/O, PCMCIA, NOR WSM & Memory (`gnet_system` + `sdram_zn2`)** | `3,408` | `RO-055A` G-Card (`624`), 5x NOR Flash WSM (`588`), 6-master DDR3 arbiter (`~580`), 100 MHz open-page `sdram_zn2` (`505`), media persistence (`~450`), `RF5C296` (`300`), ZN-2 I/O + `CAT702` + `uPD78081` + FC regs (`~361`) |
| **MiSTer Framework (`sys_top`, `ascal`, `audio_out`, `hps_io`, OSD)** | `6,873` | `ascal` 1080p scaler (`1,868`), `osd` (`1,092`), `audio_out` IIR/DC-blocker (`911`), `hps_io` + `pll_hdmi_adj` + video chain (`3,002`) |

### 4-Corner TimeQuest Timing Closure (`0.000 ns` TNS Across All Corners)

All synchronous clocks, multicycle enable domains (`MN1020012A` `/16 = 160 ns`, `TMS57002DPHA` `/8 = 80 ns`), and `+4000 ps` (`+144°`) `altddio_out`-forwarded `100 MHz` `SDRAM_CLK` close **Setup, Hold, Recovery, Removal, and Minimum Pulse Width with `0.000 ns` Total Negative Slack (`TNS`) across all four Cyclone V temperature/voltage corners**:

| Clock Domain | Freq | Slow `1100mV 100°C` Setup / Hold | Slow `1100mV -40°C` Setup / Hold | Fast `1100mV 100°C` Setup / Hold | Fast `1100mV -40°C` Setup / Hold | TNS (All 4) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `pll_hdmi` (`1080p60` HDMI scaler) | `148.500 MHz` | `+0.531` / `+0.254 ns` | **`+0.276`** / `+0.238 ns` | `+3.040` / `+0.136 ns` | `+3.625` / `+0.118 ns` | **`0.000 ns`** |
| `u_pll_sys[1]` (`clk_100m_sys` core/SDRAM/DDR3/Zoom) | `100.000 MHz` | **`+0.375`** / `+0.253 ns` | `+0.468` / `+0.244 ns` | `+4.599` / `+0.136 ns` | `+5.457` / `+0.114 ns` | **`0.000 ns`** |
| `h2f_user0_clk` (HPS bridge) | `100.000 MHz` | `+1.430` / `+0.315 ns` | `+1.404` / `+0.285 ns` | `+4.823` / `+0.176 ns` | `+5.743` / `+0.157 ns` | **`0.000 ns`** |
| `u_pll_zn[1]` (`clk_spu2x` SPU 2x) | `67.738 MHz` | `+5.506` / `+0.371 ns` | `+6.071` / `+0.352 ns` | `+9.311` / `+0.187 ns` | `+10.276` / `+0.157 ns` | **`0.000 ns`** |
| `u_pll_vid[0]` (`clk_vid` NTSC master) | `53.693 MHz` | `+7.718` / `+0.264 ns` | `+7.470` / `+0.251 ns` | `+12.617` / `+0.140 ns` | `+13.433` / `+0.123 ns` | **`0.000 ns`** |
| `u_pll_sys[0]` (`clk_50m` R3000A/G-NET I/O) | `50.000 MHz` | `+0.589` / `+0.223 ns` | `+0.454` / `+0.197 ns` | `+4.609` / `+0.139 ns` | `+5.414` / `+0.112 ns` | **`0.000 ns`** |
| `u_pll_zn[0]` (`clk_spu1x` SPU/Timers/`SIO0`) | `33.869 MHz` | `+4.549` / `+0.281 ns` | `+4.692` / `+0.271 ns` | `+8.785` / `+0.149 ns` | `+9.584` / **`+0.105 ns`** | **`0.000 ns`** |
| `pll_audio` (`CLK_AUDIO` resampler/I2S) | `24.576 MHz` | `+13.440` / `+0.368 ns` | `+12.814` / `+0.313 ns` | `+26.728` / `+0.183 ns` | `+28.391` / `+0.149 ns` | **`0.000 ns`** |

---

## Hardware Requirements & Media Preparation

- **SDRAM**: Standard MiSTer SDR SDRAM module (`32 MB`, `64 MB`, or dual-rank `128 MB` — validated on both single-rank and dual-rank 128 MB hardware).
- **ROM Sets**: Place `coh3002t.zip` alongside `gnet_raycris.zip` (World `V2.03O`) and/or `gnet_raycrisj.zip` (Japan `V2.03J`) in your standard MiSTer arcade ROM folder.

To generate `gnet_raycris.zip` (`raycris.img`, `raycris.meta`, and pre-installed `raycris.flash`) from a `raycris.chd` G-Card dump and `coh3002t.zip`:

```bash
python3 tools/prepare_raycrisis_media.py \
  --chd /path/to/raycris.chd \
  --bios-zip /path/to/coh3002t.zip \
  --out-zip /path/to/gnet_raycris.zip \
  --prefix raycris
```

For the Japanese release (`raycrisj.chd`), pass `--out-zip /path/to/gnet_raycrisj.zip --prefix raycrisj`.

---

## Controls & OSD Options

- **Player 1 / Player 2**: 8-way Joystick + **Shot** (`A` / `LCtrl`), **Lock-On Laser** (`B` / `LAlt`), **Round Divider** (`X` / `Space`), **Start** (`1` / `2`), **Coin** (`5` / `6`), **Test** (`F2`), **Service** (`9`), **Tilt** (`T`).

| OSD Option | Values | Description |
| --- | --- | --- |
| `Aspect Ratio` | `Original 4:3`, `Full Screen`, `[ARC1]`, `[ARC2]` | Display aspect ratio |
| `Scanlines` | `Off`, `25%`, `50%`, `75%` | CRT scanline overlay intensity |
| `Fixed HBlank` | `On`, `Off` | Centered per-resolution horizontal blanking window (`On` default for 15 kHz CRTs & OSD) vs. raw GPU `HBlank` |
| `Audio Output` | `Stereo (CN504)`, `Mono (JAMMA S301)` | Stereo line-out vs. cabinet `S301` summed mono |
| `SPU/Zoom Balance` | `Cabinet Default`, `+3 dB SPU`, `-3 dB SPU`, `Zoom Only` | Relative `CXD2925Q` SPU SFX to Taito Zoom BGM mix |
| `Test Menu (S551-4)` | `Off`, `On` | Motherboard `S551` DIP switch 4 (boot into `<<TEST MODE>>`) |
| `BIOS Diag (S551-2)` | `Off`, `On` | Motherboard `S551` DIP switch 2 (G-NET Sub-BIOS diagnostics) |
| `Pause` | `Off`, `On` | Core execution freeze |
| `Storage & Factory Flash` | `G-Card Write Overlay`, `FC NOR Flash Image`, `JP1 Flasher Mode`, `Cold Reinstall FC Flash` | Optional persistent overlays, `U26` `JP1` Sub-BIOS flasher, and ~90s `RO-055A` -> 5x NOR Flash factory cold reinstall |

---

## Building & Simulation

- **Quartus Prime 17.0.2**:
  ```bash
  quartus_sh --flow compile RayCrisis
  ```
- **Verilator `-Wall` Unit & Subsystem Testbenches (`sim/`)**:
  - `sim/tb_zn2_core_sdram.cpp` — 100 MHz 4-bank open-page SDRAM (`SDRAM_A[12:11]` DQM + dual-rank init + burst/page timing).
  - `sim/tb_gnet_fc.cpp` — `CAT702` `TT10`/`TT16`, `uPD78081G503` `SIO0`, ZN-2 I/O + `AT28C16` EEPROM, `RF5C296` + `RO-055A` CIS/ATA, 5x Intel/Sharp NOR Flash WSMs, `MB3773` watchdog, `MB87078`, `M66220FP` mailbox, and 6-master DDR3 arbiter.
  - `sim/tb_zoom_cpu_dsp.cpp` — Cycle-accurate `MN1020012A` CPU/SFR/timer suite + `TMS57002DPHA` MAC/ALU/delay-DRAM suite.
  - `sim/tb_zoom_zsg2.cpp` — 48-voice `ZSG-2` 4:1 wave decoder/filter/ramping, `MB87078` 64-step attenuator, and dual-DAC `zoom_mixer`.

---

## Credits & Acknowledgments

- **[`MiSTer-devel/PSX_MiSTer`](https://github.com/MiSTer-devel/PSX_MiSTer)** — **Robert Peip (`FPGAzumSpass` / `RobertPeip`)** and contributors (`Kuba-J`, `birdybro`, `sorgelig`, `TheJesusFish`, `markun`, `NolanNicholson`, `blue212`, `unlimitedcodeworks`, `Kitrinx`, `zakk4223`, `paulb-nl`, `CharlesLove`, `Fuzzybane`, `sonik-br`) for the foundational PlayStation R3000A CPU, GTE, MDEC, DMA, GPU, and SPU VHDL implementation (`rtl/*.vhd`), which I adapted to Sony ZN-2 (`COH-3002T`) `50.000 / 100.000 MHz` clocking, `4 KB` 4-way set-associative I-Cache, `CXD8654Q` `2 MB` Type-2 Arcade GPU, 8/16-bit `EXP1`/`EXP3` arcade BIU, and asynchronous `33.8688 MHz` SPU/Timer/`SIO0` CDC.
- **[`MiSTer-devel/Template_MiSTer`](https://github.com/MiSTer-devel/Template_MiSTer)** — **Alexey Melnikov (`Sorgelig`)**, **Till Harbaum**, **TEMLIB** (`ascal.vhd`), **Ludvig Strigeus**, **Mike Simone**, **Grabulosaure**, and contributors for the verbatim MiSTer Cyclone V `sys/*` framework, HDMI scaler, IIR/DC-blocking audio output pipeline, and HPS I/O controller.
- **Original Arcade Hardware & Software** — **Taito Corporation**, **Zuntata**, and **Sony Computer Entertainment** for the 1998 *RayCrisis* arcade game, Taito G-NET / Zoom hardware, and Sony ZN-2 hardware.

---

## License & Trademarks

- **Original Core RTL, Simulation & Tooling (`RayCrisis.sv`, `rtl/sdram_zn2.sv`, `rtl/pll/`, `rtl/gnet/`, `rtl/zoom/`, `sim/`, `tools/`)**: Copyright (c) 2026 `bender`, licensed under the **GNU General Public License v2.0 or later (`GPL-2.0-or-later`)** — meaning all newly written ZN-2 I/O, Taito G-NET FC PCB, `RO-055A` PCMCIA G-Card, `MN1020012A`, `ZSG-2`, `TMS57002DPHA`, `MB87078`, `zoom_mixer`, and open-page SDRAM modules may be freely reused under **either GPLv2 or GPLv3 (and later)**.
- **Adapted `PSX_MiSTer` Base Modules (`rtl/*.vhd`)**: Copyright Robert Peip and `PSX_MiSTer` contributors under the **GNU General Public License v2.0 (`GPL-2.0`)** — see [`LICENSE`](LICENSE). Because the combined core links these `GPL-2.0` VHDL modules, the combined repository/bitstream as a whole is distributed under `GPL-2.0` ([`LICENSE`](LICENSE)), while my standalone SystemVerilog/C++/Python files remain dual-compatible with `GPL-3.0-or-later` via `GPL-2.0-or-later`.
- **MiSTer Framework (`sys/`)**: Copyright Alexey Melnikov (`Sorgelig`) and `Template_MiSTer` contributors under `GPL-2.0-or-later`, `GPL-3.0-or-later`, `LGPL`, and Altera/Intel PLD terms as stated in individual `sys/` file headers.
- **No ROMs Included**: This repository contains zero proprietary BIOS, flash, security key, or game ROM binaries.
- **Non-Affiliation**: Independent open-source FPGA hardware preservation project; not affiliated with, endorsed by, or sponsored by Taito Corporation, Square Enix, or Sony Interactive Entertainment.
