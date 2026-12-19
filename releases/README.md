# RayCrisis MiSTer Release (`2026-12-19`)

## Build Metadata

- **File**: `releases/RayCrisis_20261219.rbf`
- **Date**: `2026-12-19`
- **Source Commit (`main`)**: `f6e9316`
- **MD5**: `ad01f8fcbf4ccfaa5c3287457621a921`
- **SHA-256**: `c1927cf0bc8aab8db215c09657fec4766a1d6b6290b12898271b5f8a92cc13d1`
- **4-Corner TimeQuest STA (`5CSEBA6U23I7`, Quartus Prime 17.0.2, `SEED 20`)**:
  - Worst Setup Slack (`WNS`): `+0.175 ns` (`TNS = 0.000 ns` across all 4 Slow/Fast corners)
  - Worst Hold Slack (`WNS`): `+0.095 ns` (`TNS = 0.000 ns` across all 4 Slow/Fast corners)
  - Resource Utilization: `38,868 / 41,910` ALMs (`92.7%`), `43,217` registers, `383 / 553` M10Ks (`69.3%`), `97 / 112` DSPs (`86.6%`), `5 / 6` PLLs

## Included Files

| File | Size | MD5 | SHA-256 |
| --- | ---: | --- | --- |
| `RayCrisis_20261219.rbf` | 4,241,720 B | `ad01f8fcbf4ccfaa5c3287457621a921` | `c1927cf0bc8aab8db215c09657fec4766a1d6b6290b12898271b5f8a92cc13d1` |
| `RayCrisis.mra` | 1,856 B | `002a3c6380813aac20f1c7abcb97e0d5` | `cb708944ae54c89c075628ba91be1fc741bccb6c26583c5a3f349dfb3574a8ac` |
| `RayCrisis (Japan).mra` | 1,863 B | `dc3882e11a1277bcebda0277b0ce407a` | `4f61ce33557d3266e2653424fb387ec3f81a2b1fbc670839985576264c854665` |

## Highlights, Credits & License

- Implements the Sony ZN-2 (`50.000 / 100.000 MHz` `CXD8661R`, `4 MB` 4-bank open-page SDRAM, `2 MB` `CXD8654Q` Type-2 Arcade GPU, `CXD2925Q` SPU with `SPUSYNC`/`IRQ9`, `AT28C16` `2 KB` EEPROM, dual `CAT702` `TT10`/`TT16`, and NEC `uPD78081G503` `SIO0` `S551` MCU), Taito G-NET FC PCB (`RF5C296` + `RO-055A` Type-1 PCMCIA G-Card, 5x Intel/Sharp FlashFile NOR flashes with full erase/program Write State Machine, `MB3773` watchdog, `MB87078` stereo volume, and `M66220FP` dual-port mailbox), and Taito Zoom sound board (`MN1020012A` + 48-voice `ZSG-2` + `TMS57002DPHA`).
- Credits: Adapted ZN-2 base R3000A/GTE/MDEC/DMA/GPU/SPU VHDL derives from [`MiSTer-devel/PSX_MiSTer`](https://github.com/MiSTer-devel/PSX_MiSTer) by Robert Peip (`FPGAzumSpass`) and contributors (`GPL-2.0`); `sys/*` comes verbatim from [`MiSTer-devel/Template_MiSTer`](https://github.com/MiSTer-devel/Template_MiSTer) by Alexey Melnikov (`Sorgelig`) and contributors. My original SystemVerilog, C++ testbenches, and Python media tooling are licensed under **`GPL-2.0-or-later`** (compatible with both GPLv2 and GPLv3+), and the combined core/bitstream is distributed under `GPL-2.0` (`../LICENSE`).
