# RayCrisis MiSTer Release (`2026-12-19` / `v2026.12.19a`)

## Build Metadata

- **File**: `releases/RayCrisis_20261219.rbf`
- **Date**: `2026-12-19` (`v2026.12.19a`)
- **Source Commit (`main`)**: `e83bc63`
- **MD5**: `6813f902f400b3a3a4c3ad65c2ef85c4`
- **SHA-256**: `ce197e5a7393bbc02b8bee137aa390d55d44bc959dc09d38dbef6de9b05b7feb`
- **4-Corner TimeQuest STA (`5CSEBA6U23I7`, Quartus Prime 17.0.2, `SEED 5`)**:
  - Worst Setup Slack (`WNS`): `+0.276 ns` (`TNS = 0.000 ns` across all 4 Slow/Fast corners)
  - Worst Hold Slack (`WNS`): `+0.105 ns` (`TNS = 0.000 ns` across all 4 Slow/Fast corners)
  - Resource Utilization: `38,587 / 41,910` ALMs (`92.1%`), `43,212` registers, `383 / 553` M10Ks (`69.3%`), `97 / 112` DSPs (`86.6%`), `5 / 6` PLLs

## Included Files

| File | Size | MD5 | SHA-256 |
| --- | ---: | --- | --- |
| `RayCrisis_20261219.rbf` | 4,237,380 B | `6813f902f400b3a3a4c3ad65c2ef85c4` | `ce197e5a7393bbc02b8bee137aa390d55d44bc959dc09d38dbef6de9b05b7feb` |
| `RayCrisis.mra` | 1,850 B | `9f85cf8b11fc41fedefce27ccc9587a9` | `fce1a137974c167992850c988f1fb945134b8b2ca5f75bb3060ba0ec0f52d443` |
| `RayCrisis (Japan).mra` | 1,857 B | `c691b52acad347f247e1c73982a5fa7e` | `054e743fa3decd1f4a770c7daaaa605e35ec9d9cf581117f9583331ba95f8046` |

## Changelog

### `v2026.12.19a` (`e83bc63`)
- **Gamepad Button Mapping Fix (`RayCrisis.mra`, `RayCrisis (Japan).mra`, `RayCrisis.sv`)**: Removed three spurious `-,-,-` placeholders in `<buttons>` that shifted `Start,Coin,Test,Service` up by 3 `joystick` bits (mapping **Start** onto Taito JAMMA **Service Coin**). Update **both** `.rbf` and `.mra` files, and re-run `Define raycris buttons` once if you saved a custom button map under `v2026.12.19`. Player 2 gamepads can also trigger mapped `Test`/`Service`.
- **15 kHz CRT Sync & OSD Crispness Fix (`rtl/gpu_videoout_async.vhd`, `RayCrisis.sv`)**: Restored constant `3413` `VCLKN` (`53.693175 MHz`) clocks per NTSC scanline (`15.732 kHz`), eliminating alternating `ce_pix` sampling phase jumps on `VGA_HS`/`csync` and the odd/even scanline comb in the 15 kHz CRT OSD menu. Removed a duplicate core `scanlines` stage, wired `VGA_F1` for `480i` field parity, and added a `Fixed HBlank` (`On`/`Off`, default `On`) centered framing stage.

### `v2026.12.19` (`f6e9316`)
- Initial preview release of Taito *RayCrisis* (1998) on the Sony ZN-2 (`COH-3002T`), Taito G-NET FC PCB (`K91X0721A/B`), `RO-055A` Type-1 PCMCIA G-Card, and Taito Zoom (`MN1020012A` + `ZSG-2` + `TMS57002DPHA`) sound subsystem.

## Highlights, Credits & License

- Implements the Sony ZN-2 (`50.000 / 100.000 MHz` `CXD8661R`, `4 MB` 4-bank open-page SDRAM, `2 MB` `CXD8654Q` Type-2 Arcade GPU, `CXD2925Q` SPU with `SPUSYNC`/`IRQ9`, `AT28C16` `2 KB` EEPROM, dual `CAT702` `TT10`/`TT16`, and NEC `uPD78081G503` `SIO0` `S551` MCU), Taito G-NET FC PCB (`RF5C296` + `RO-055A` Type-1 PCMCIA G-Card, 5x Intel/Sharp FlashFile NOR flashes with full erase/program Write State Machine, `MB3773` watchdog, `MB87078` stereo volume, and `M66220FP` dual-port mailbox), and Taito Zoom sound board (`MN1020012A` + 48-voice `ZSG-2` + `TMS57002DPHA`).
- Credits: Adapted ZN-2 base R3000A/GTE/MDEC/DMA/GPU/SPU VHDL derives from [`MiSTer-devel/PSX_MiSTer`](https://github.com/MiSTer-devel/PSX_MiSTer) by Robert Peip (`FPGAzumSpass`) and contributors (`GPL-2.0`); `sys/*` comes verbatim from [`MiSTer-devel/Template_MiSTer`](https://github.com/MiSTer-devel/Template_MiSTer) by Alexey Melnikov (`Sorgelig`) and contributors. My original SystemVerilog, C++ testbenches, and Python media tooling are licensed under **`GPL-2.0-or-later`** (compatible with both GPLv2 and GPLv3+), and the combined core/bitstream is distributed under `GPL-2.0` (`../LICENSE`).
