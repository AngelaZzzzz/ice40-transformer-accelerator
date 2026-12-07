# Generated memory files and test vectors

Every file below is written by `python model/export.py` (run from `model/`) and must not be edited by hand. All files are `$readmemh` text: one value per line, lowercase hex, two's complement for signed values, no `0x` prefix. Lines of different widths in one file can all be read into a memory at least as wide as the widest line.

Regenerate after retraining with `python train.py` then `python export.py`. `python check.py` prints the losses, the format and shift table, and the ref_int versus isa_sim agreement.

## Memory images (`fpga/mem/`)

| File | Lines | Contents |
|---|---|---|
| `spram.mem` | 13,440 | SPRAM words 0x0000 to 0x347F, 16 hex digits each; lane l (signed byte) at bits 8l+7:8l; the KV region (0x3280 and up) is zero. Gitignored. |
| `prog.mem` | 54 | One 48-bit instruction per line, 12 hex digits, MSB first. Gitignored. |
| `exp_lut.mem`, `recip_lut.mem`, `rsqrt_lut.mem` | 256 each | 16-bit table entries, 4 hex digits. |

`mcu/src/model_weights.h` holds the same data for the MCU: `model_spram[]` is SPRAM words 0 to 12,927 (8 bytes per word, byte k = lane k), `model_prog[]` is 6 bytes per instruction MSB first, plus `MODEL_NWORDS`, `MODEL_NINSTR` and `MODEL_LOGIT_FRAC` (fractional bits of the int16 scores). `model/out/program.lst` is a readable listing of the program.

## Whole-program vectors (`fpga/sim/vectors/prefix_<name>/`)

Prefixes: `empty` (""), `a`, `em`, `ja`, `kri`, `mar`, `zoe`. Each is fed as BOS at position 0, then its letters at positions 1 to n, starting from an all-zero KV cache. For each position p:

| File | Lines | Contents |
|---|---|---|
| `pos<p>_vreg.mem` | 53 x 1,024 | The vector register file (1,024 words, 4 hex digits) after each of the 53 instructions before HALT, in program order, concatenated. 53 x 1,024 = 54,272 lines. |
| `pos<p>_kv.mem` | 512 | SPRAM words 0x3280 to 0x347F (K and V caches of both layers) after the letter, 16 hex digits. |
| `pos<p>_scores.mem` | 27 | Score buffer entries 0 to 26 after HALT, 4 hex digits (int16). |

## Unit vectors (`fpga/sim/vectors/unit/`)

Each file is a sequence of fixed-length cases. Header words pack small fields into 4 hex digits as shown.

| File | Cases | Lines per case |
|---|---|---|
| `requant.mem` | 1,024 | 1 line of 14 hex digits: acc (8), shift (1), sat8 (1), y (4) |
| `rmsnorm.mem` | 64 | header `{a[7:4], o[3:0]}`, 64 inputs, 64 outputs (case 0 is all zero) |
| `softmax.mem` | 64 | header `{pos[11:8], k[3:0]}`, 16 scores, 16 outputs |
| `matvec.mem` | 64 | instruction (12 hex digits, R = C = 16, src 16, dst 48, base 0x0100, random shift and flags), 16 inputs vr[128..143], 32 SPRAM words 0x0100 to 0x011F, 16 outputs (vr[384..399], or score[0..15] when ALT) |
| `embed.mem` | 64 | header `{letter[12:8], pos[7:4], shift[3:0]}` (C = 64, base 0), 8 letter-table words, 8 position-table words, 64 outputs vr[0..63] |
| `kvstore.mem` | 64 | header `{pos[7:4], alt[0]}` (src 24, base 0x3280), 64 inputs vr[192..255], 128 SPRAM words 0x3280 to 0x32FF after the store (those words are all zero before the store) |
| `vadd.mem` | 64 | 64 dst inputs vr[0..63], 64 src inputs vr[448..511], 64 outputs vr[0..63] |
| `vrelu.mem` | 64 | 64 inputs vr[448..511], 64 outputs vr[0..63] |

Unit inputs are random, with the int16 edge values -32768, -32767, -1, 0, 1, 32766 and 32767 at the start of each input vector, scaled by a random right shift so that every magnitude range occurs.

## Running the testbenches

All testbenches use Icarus Verilog and print `PASSED` or `TEST PASSED` on success (`FAILED: n errors` or `TEST FAILED` on failure). Run from `fpga/` (`lut_rom_tb` runs `vvp` from `fpga/mem` so that `exp_lut.mem` is found):

```
iverilog -g2012 -o spi_slave_tb.vvp sim/tb/spi_slave_tb.sv sim/models/spi_master_bfm.sv rtl/ctrl/spi_slave.sv rtl/ctrl/synchronizer.sv
vvp -n spi_slave_tb.vvp

iverilog -g2012 -o cmd_decoder_tb.vvp sim/tb/cmd_decoder_tb.sv sim/models/spi_master_bfm.sv rtl/ctrl/spi_slave.sv rtl/ctrl/cmd_decoder.sv rtl/ctrl/synchronizer.sv
vvp -n cmd_decoder_tb.vvp

iverilog -g2012 -o lut_rom_tb.vvp sim/tb/lut_rom_tb.sv rtl/ctrl/lut_rom.sv
cd mem && vvp -n ../lut_rom_tb.vvp

iverilog -g2012 -o sequencer_tb.vvp rtl/gpt_pkg.sv sim/tb/sequencer_tb.sv rtl/ctrl/sequencer.sv rtl/ctrl/prog_mem.sv
cd mem && vvp -n ../sequencer_tb.vvp
```

`sequencer_tb` runs `vvp` from `fpga/mem` because it loads `prog.mem`, and `vreg_file_tb` because it loads `bringup_vreg.mem`:

```
iverilog -g2012 -o vreg_file_tb.vvp sim/tb/vreg_file_tb.sv rtl/mem/vreg_file.sv
cd mem && vvp -n ../vreg_file_tb.vvp
```

`sim/models/` holds simulation-only models (`HSOSC`, `PLL_B`, `SP256K`, `pmi_dsp`, and the SPI master bus-functional model `spi_master_bfm`); they are never added to a synthesis project.

VGA testbenches (`font_rom_tb`, `text_buffer_tb` and `text_renderer_tb` read `font.mem`, so they run `vvp` from `fpga/mem`; `text_renderer_tb` also writes one rendered frame to `text_renderer_tb.ppm` there (gitignored), which can be opened in an image viewer). `fpga/mem/font.mem` is written by `python tools/make_font.py unscii-16.hex` from the public-domain unscii-16 font (http://viznut.fi/unscii/unscii-16.hex):

```
iverilog -g2012 -o vga_timing_tb.vvp sim/tb/vga_timing_tb.sv rtl/vga/vga_timing.sv
vvp -n vga_timing_tb.vvp

iverilog -g2012 -o vga_pll_tb.vvp sim/tb/vga_pll_tb.sv rtl/vga/vga_pll.sv sim/models/PLL_B.sv
vvp -n vga_pll_tb.vvp

iverilog -g2012 -o scroll_cdc_tb.vvp sim/tb/scroll_cdc_tb.sv rtl/vga/scroll_cdc.sv rtl/ctrl/synchronizer.sv
vvp -n scroll_cdc_tb.vvp

iverilog -g2012 -o font_rom_tb.vvp sim/tb/font_rom_tb.sv rtl/vga/font_rom.sv
iverilog -g2012 -o text_buffer_tb.vvp sim/tb/text_buffer_tb.sv rtl/vga/text_buffer.sv
iverilog -g2012 -o text_renderer_tb.vvp sim/tb/text_renderer_tb.sv rtl/vga/text_renderer.sv rtl/vga/vga_timing.sv rtl/vga/text_buffer.sv rtl/vga/font_rom.sv
cd mem && vvp -n ../font_rom_tb.vvp && vvp -n ../text_buffer_tb.vvp && vvp -n ../text_renderer_tb.vvp

```

The execution-unit testbenches (`kv_store_tb`, `mac_lane_tb`, `matvec_engine_tb`, `requant_tb`, `rmsnorm_unit_tb`, `softmax_unit_tb`, `spram_mem_tb`, `vecop_tb`) compile with the full source list, `-s` naming the top. `rmsnorm_unit_tb` and `softmax_unit_tb` read `sim/vectors/unit`, so run `vvp` from `fpga/mem`; for example:

```
iverilog -g2012 -s vecop_tb -o vecop_tb.vvp rtl/gpt_pkg.sv sim/tb/vecop_tb.sv rtl/ctrl/*.sv rtl/exec/*.sv rtl/mem/*.sv rtl/vga/*.sv sim/models/*.sv
cd mem && vvp -n ../vecop_tb.vvp
```

## Bring-up

`python tools/make_bringup.py` (from the repository root, after `python model/export.py`) writes `fpga/mem/bringup_vreg.mem` (the register file before the output-layer MATVEC for BOS at position 0), `fpga/mem/bringup_prog.mem` (that MATVEC and HALT), `fpga/mem/bringup_text.mem` (the power-up screen) and `mcu/src/bringup_data.h`. They are not gitignored, so the hardware can be built without Python. `fpga/syn/gpt_top/build.tcl` builds the demo bitstream by default, `gpt_top` with `TEXT_INIT = "bringup_text.mem"` (the power-up screen), and with `GPT_BUILD=bringup` the bring-up bitstream, which also sets `VREG_INIT = "bringup_vreg.mem"`. `GPT_CLK_MHZ=24` builds either for the 24 MHz core clock (`CLKHF_DIV = "0b01"`).

## Whole-program test (`gpt_top_tb`)

`gpt_top_tb` runs once per build configuration. Both need `spram.mem`, `prog.mem` and `sim/vectors/` from `python model/export.py`. Both check the READ_STATUS byte (the reset flag after power-up, a forced PLL lock dip that sets only the lock-lost flag, a reset-button press that sets only the reset flag, each cleared by the read), WRITE_CHAR into the text buffer and the hsync period. `-DCLK_24MHZ` simulates the 24 MHz core clock with 2.5 MHz SCK; the cycle counts are the same and each letter takes 728.12 us.

- Demo build (default, power-up screen preloaded): loads `spram.mem` into the four SP256K models and `prog.mem` into the program memory by back door. For each prefix in `sim/vectors/` it zeroes the KV region (0x3280 to 0x347F) and the vector registers, the reference model's starting state, then sends RUN for BOS at position 0 and for each letter over SPI, waits for DONE and reads the scores with READ_SCORES, as `mcu/src/fpga.c` does. After each position it compares the 27 scores with `pos<p>_scores.mem` and the KV region with `pos<p>_kv.mem`. It then runs `em` again without zeroing, after `zoe` has filled one more position, and checks the scores, as `generate()` relies on. On a mismatch it prints the prefix, position, index, expected and actual values, and the first instruction after which the vector registers differ from `pos<p>_vreg.mem`. It prints the core clock cycles from the RUN pulse to DONE for every position: 17,475 (364.06 us at 48 MHz) for every position with the current program. About a minute in Icarus.
- Bring-up build (`-DBRINGUP`, with the bring-up preloads): PLL lock, output-layer weights written and read back over SPI, the two-instruction program run twice with DONE timing, and the scores against `prefix_empty/pos0_scores.mem`.

Run `vvp` from `fpga/mem`:

```
iverilog -g2012 -o gpt_top_tb.vvp rtl/gpt_pkg.sv sim/tb/gpt_top_tb.sv rtl/gpt_top.sv rtl/ctrl/*.sv rtl/exec/*.sv rtl/mem/*.sv rtl/vga/*.sv sim/models/HSOSC.sv sim/models/PLL_B.sv sim/models/SP256K.sv sim/models/pmi_dsp.sv sim/models/spi_master_bfm.sv
iverilog -g2012 -DBRINGUP -o gpt_top_tb_bringup.vvp rtl/gpt_pkg.sv sim/tb/gpt_top_tb.sv rtl/gpt_top.sv rtl/ctrl/*.sv rtl/exec/*.sv rtl/mem/*.sv rtl/vga/*.sv sim/models/HSOSC.sv sim/models/PLL_B.sv sim/models/SP256K.sv sim/models/pmi_dsp.sv sim/models/spi_master_bfm.sv
iverilog -g2012 -DCLK_24MHZ -o gpt_top_tb_24mhz.vvp rtl/gpt_pkg.sv sim/tb/gpt_top_tb.sv rtl/gpt_top.sv rtl/ctrl/*.sv rtl/exec/*.sv rtl/mem/*.sv rtl/vga/*.sv sim/models/HSOSC.sv sim/models/PLL_B.sv sim/models/SP256K.sv sim/models/pmi_dsp.sv sim/models/spi_master_bfm.sv
cd mem && vvp -n ../gpt_top_tb.vvp && vvp -n ../gpt_top_tb_bringup.vvp && vvp -n ../gpt_top_tb_24mhz.vvp
```

## Host C tests

The PS/2 decoder, the next-letter sampler and the display logic have host-side C tests, run from the repository root:

```
gcc -std=c99 -Wall -Wextra -I mcu/src mcu/test/ps2_decode_test.c mcu/src/ps2_decode.c -o ps2_decode_test
./ps2_decode_test

gcc -std=c99 -Wall -Wextra -I mcu/src mcu/test/sample_test.c mcu/src/sample.c -lm -o sample_test
./sample_test

gcc -std=c99 -Wall -Wextra -I mcu/src mcu/test/display_test.c mcu/src/display.c -o display_test
./display_test
```
