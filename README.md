# iCE40 Transformer Accelerator

E155 (Microprocessor-Based Systems, Harvey Mudd College) final project by Angela Zheng and Zachary Wood.

An iCE40UP5K FPGA runs a two-layer character-level transformer, adapted from Andrej Karpathy's microgpt, that generates names. You type the start of a name on a PS/2 keyboard and press Enter; an STM32L432KC microcontroller sends the letters to the FPGA over SPI, samples each next letter from the 27 scores the FPGA returns, and the FPGA draws the result on a VGA monitor (typed letters in white, generated letters in green).

Project report: <https://angelazzzzz.github.io/ice40-transformer-accelerator>

![System block diagram](system_block_diagram.png)

## How it works

- **FPGA, transformer vector processor (48 MHz):** a sequencer runs a 54-instruction program per letter (embedding, matrix-vector products, RMSNorm, attention with a K/V cache, softmax, MLP) on dedicated execution units. The matrix-vector engine has 8 multiply-accumulate lanes on the sysDSP blocks, fed 8 weights per cycle from SPRAM. All arithmetic is fixed-point and bit-exact with the Python integer model.
- **FPGA, VGA text controller (25.125 MHz):** 640 x 480 at 60 Hz, a 40 x 15 grid of 8 x 16 glyphs drawn at 2x, with a scroll register.
- **MCU host (80 MHz):** loads the weights and program into the FPGA at power-up, decodes the PS/2 keyboard with interrupts, runs the generation loop (softmax in floating point, sampling with the hardware RNG) and writes characters to the FPGA's text buffer.

The interface between the two halves (instruction set, memory maps, SPI commands, pins) is specified in [`docs/interface_spec.md`](docs/interface_spec.md), which is authoritative.

## Repository layout

| Path | Contents | Author |
|---|---|---|
| [`docs/interface_spec.md`](docs/interface_spec.md) | Interface contract between the FPGA and MCU halves | both |
| [`docs/workflow_diagram.svg`](docs/workflow_diagram.svg) | Model-to-hardware workflow | |
| **FPGA** | | |
| [`fpga/rtl/gpt_top.sv`](fpga/rtl/gpt_top.sv) | Top level: clocks, reset, SPI, processor and VGA wiring | both |
| [`fpga/rtl/gpt_pkg.sv`](fpga/rtl/gpt_pkg.sv) | Shared constants and the instruction format | Zach |
| [`fpga/rtl/ctrl/`](fpga/rtl/ctrl) | SPI slave, command decoder, sequencer, program memory, reset, lookup-table ROMs (Zach); RMSNorm and softmax units (Angela) | both |
| [`fpga/rtl/exec/`](fpga/rtl/exec) | MAC lanes, matrix-vector engine, requantizer, element-wise unit (vecop), K/V cache writer | Angela |
| [`fpga/rtl/mem/`](fpga/rtl/mem) | SPRAM wrapper, vector register file, score buffer | Angela |
| [`fpga/rtl/vga/`](fpga/rtl/vga) | PLL, VGA timing, text buffer, font ROM, renderer, scroll clock crossing | Angela |
| [`fpga/constraints/`](fpga/constraints) | Pin constraints (`.pdc`) | |
| [`fpga/mem/`](fpga/mem) | ROM and preload images: font, exp/reciprocal/rsqrt tables, bring-up data | |
| [`fpga/sim/tb/`](fpga/sim/tb) | Self-checking testbenches (`<module>_tb.sv`) for every module except `prog_mem` (covered by `sequencer_tb`), `reset_gen`, `synchronizer` and `score_buf` | both |
| [`fpga/sim/models/`](fpga/sim/models) | Simulation models of Lattice primitives (HSOSC, PLL_B, SP256K, pmi_dsp) and an SPI master | |
| [`fpga/sim/README.md`](fpga/sim/README.md) | Test vectors, memory-file formats and the command to run each testbench | |
| [`fpga/syn/gpt_top/`](fpga/syn/gpt_top) | Radiant build script for the full design (demo, or bring-up with `GPT_BUILD=bringup`) | Zach |
| **MCU** | | |
| [`mcu/src/`](mcu/src) | Firmware: `main.c` (mode select and application loop), `fpga.c` (SPI commands), `model_load.c`, `generate.c`, `sample.c`, `ps2.c`, `ps2_decode.c`, `display.c`, `bringup.c` | both |
| [`mcu/src/model_weights.h`](mcu/src/model_weights.h) | Model weights and program for the MCU's flash (generated) | |
| [`mcu/lib/`](mcu/lib) | STM32L432KC device drivers from the E155 labs (GPIO, RCC, SPI, TIM, EXTI, USART, FLASH) | |
| [`mcu/test/`](mcu/test) | Host-side unit tests for the PS/2 decoder, sampling and display logic | both |
| [`mcu/segger_project/`](mcu/segger_project) | SEGGER Embedded Studio project | Zach |
| **Model and tools** | | |
| [`model/`](model) | Training (`train.py`), float model (`model.py`), bit-exact integer model (`ref_int.py`), quantization, lookup tables, assembler and instruction-set simulator, `export.py` for every generated file | Zach |
| [`model/tests/`](model/tests) | pytest tests of the models, tables and instruction set | Zach |
| [`model/out/`](model/out) | Trained float weights and the program listing | |
| [`tools/`](tools) | Scripts that write the font ROM and the bring-up data (including the power-up screen) | both |
| [`website/`](website) | Project report website (Quarto, published to GitHub Pages) | both |

Generated files (test vectors, `fpga/mem/spram.mem`, `fpga/mem/prog.mem`, build and simulation output) are not committed; see [`.gitignore`](.gitignore). The files the hardware needs (`mcu/src/model_weights.h`, the bring-up images and the lookup tables) are committed, so the hardware can be built without Python.

## Hardware

- UPduino v3.1 (iCE40UP5K), with the OSC jumper (R16) connecting the 12 MHz oscillator to pin 20
- NUCLEO-L432KC
- PS/2 keyboard on a mini-DIN-6 breakout, with 4.7 kOhm pull-ups to 5 V
- VGA monitor through an HD15 connector, with 270 Ohm resistors on red, green and blue

FPGA and SPI pins are listed in sections 7 and 8 of [`docs/interface_spec.md`](docs/interface_spec.md), and the PS/2 pins in [`mcu/src/pins.h`](mcu/src/pins.h); the wiring schematic is [`website/images/system_schematic.png`](website/images/system_schematic.png).

## Building and running

### 1. Model and generated files (Python 3)

```sh
cd model
pip install -r requirements.txt
python train.py      # only to retrain; writes out/float.pt (committed)
python export.py     # memory images, mcu/src/model_weights.h, test vectors
python check.py      # optional: float vs integer loss, ref_int vs isa_sim
pytest tests         # optional
```

`mcu/src/model_weights.h` is committed, so the firmware builds without Python unless the model is retrained. `export.py` is needed for simulation (`fpga/mem/spram.mem`, `fpga/mem/prog.mem` and `fpga/sim/vectors/` are gitignored). After a retrain, the bring-up build also needs `python tools/make_bringup.py` (from the repository root); its outputs are committed.

### 2. Simulation (Icarus Verilog)

Each testbench prints `PASSED` or `TEST PASSED` on success (`FAILED: n errors` or `TEST FAILED` on failure). The compile command for every testbench, and the test vectors they read, are in [`fpga/sim/README.md`](fpga/sim/README.md). For example, from `fpga/`:

```sh
iverilog -g2012 -o gpt_top_tb.vvp rtl/gpt_pkg.sv sim/tb/gpt_top_tb.sv rtl/gpt_top.sv rtl/ctrl/*.sv rtl/exec/*.sv rtl/mem/*.sv rtl/vga/*.sv sim/models/HSOSC.sv sim/models/PLL_B.sv sim/models/SP256K.sv sim/models/pmi_dsp.sv sim/models/spi_master_bfm.sv
cd mem && vvp -n ../gpt_top_tb.vvp
```

Testbenches that read memory files run `vvp` from `fpga/mem`.

### 3. FPGA bitstream (Lattice Radiant)

```sh
radiantc fpga/syn/gpt_top/build.tcl                     # demo, 48 MHz
GPT_BUILD=bringup radiantc fpga/syn/gpt_top/build.tcl   # bring-up (bash)
GPT_CLK_MHZ=24 radiantc fpga/syn/gpt_top/build.tcl      # demo, 24 MHz
```

Two environment variables select the build: `GPT_BUILD` (`demo`, the default, or `bringup`) and `GPT_CLK_MHZ` (`48`, the default, or `24`), the FPGA core clock. The clock option sets the HSOSC divider and the `clk` period constraint; a 24 MHz bitstream needs firmware built with `FPGA_CLK_MHZ=24` (section 4). In PowerShell, set `$env:GPT_BUILD = "bringup"` or `$env:GPT_CLK_MHZ = "24"` before the build and remove it (`Remove-Item Env:GPT_BUILD`) afterwards. Where `radiantc` is blocked (lab machines), open the Radiant GUI, then View > TCL Console, and run `source <repo>/fpga/syn/gpt_top/build.tcl` (first `set ::env(GPT_BUILD) bringup` or `set ::env(GPT_CLK_MHZ) 24` as needed, and `unset` them before the next default build).

Both builds preload the power-up screen ("waiting for MCU"). The demo build has no other preloads: the MCU writes the weights and program over SPI at power-up. The bring-up build also preloads the vector registers for the MCU bring-up test.

| Build | Bitstream |
|---|---|
| demo, 48 MHz | `fpga/syn/gpt_top/build/demo_48mhz/impl_1/gpt_top_impl_1.bin` |
| demo, 24 MHz | `fpga/syn/gpt_top/build/demo_24mhz/impl_1/gpt_top_impl_1.bin` |
| bring-up | `fpga/syn/gpt_top/build/bringup_48mhz/impl_1/gpt_top_impl_1.bin` |

The resource (`.mrp`) and timing (`.twr`) reports are in the same folder. Program the demo `.bin` into the UPduino flash with Radiant Programmer.

### 4. MCU firmware (SEGGER Embedded Studio)

Open `mcu/segger_project/E155_Final_Project.emProject`, build, and download to the Nucleo. `MODE` in `mcu/src/main.c` selects the program:

| `MODE` | Purpose |
|---|---|
| `MODE_APP` (0, default) | The demo: type a prefix, press Enter to generate a name or Space for one more letter, Backspace to edit any letter on screen |
| `MODE_BRINGUP` (3) | Hardware bring-up: loads and verifies the weights, runs the output layer on the FPGA and compares the scores with the Python model (needs the bring-up bitstream) |

The FPGA core clock the firmware expects is `FPGA_CLK_MHZ` in `mcu/src/fpga.h` (48 by default; 24 selects SPI divider 32, 2.5 MHz SCK). For a 24 MHz bitstream, add `FPGA_CLK_MHZ=24` to the project's Preprocessor Definitions option (Code, Preprocessor) in the configuration being built.

For per-word timing over the debug console, add `TIMING_REPORT` to the project's Preprocessor Definitions option (Code, Preprocessor) in the configuration being built. After each word the firmware then prints the FPGA compute time per letter (min, mean and max, from the end of the RUN command to DONE), the time from Enter to the finished name in the text buffer, and the word length. Nothing extra appears on the VGA screen. From the command line (from `mcu/segger_project/`; `emBuild.exe` is in the `bin` folder of the SEGGER Embedded Studio installation):

```sh
emBuild -config Debug E155_Final_Project.emProject
emBuild -config Debug -property "c_preprocessor_definitions=ARM_MATH_CM4;STM32L432xx;__STM32L432_SUBFAMILY;__STM32L4XX_FAMILY;TIMING_REPORT" E155_Final_Project.emProject
```

The `-property` option replaces the project's definitions, so the list repeats them.

Host-side MCU tests build with any C99 compiler, for example:

```sh
gcc -std=c99 -Wall -Wextra -I mcu/src mcu/test/display_test.c mcu/src/display.c -o display_test && ./display_test
```

### 5. Power-up order

1. Power the UPduino and let it configure from flash.
2. Start the MCU (power, or press its reset button). It loads the weights and program over SPI and reads the weights back, retrying every 100 ms for about 2 s. If they never match, it prints the failure on the debug console and stops; press the MCU reset once the FPGA is configured.
3. Type a prefix on the PS/2 keyboard and press Enter to complete the name, or Space to add one generated letter at a time (Enter then completes from there). Backspace deletes the last letter, typed or generated, and at the start of an empty line reopens the word on the line above, so a finished name can be shortened and completed again from what remains. After each Enter or Space, the third header row shows the last sampling step: the chosen letter and its probability, then the five most likely next tokens ("." is end of word), for example `l 026% | l 026 i 026 e 012 a 008 y 007`. On the debug branch, the first row shows the diagnostics line instead of the title.

The FPGA reset button does not clear the weights or the program, but reconfiguring the FPGA (power cycle or reprogramming) does: reset the MCU afterwards so it loads the model again.

## Code conventions

- Every source file starts with a header naming the file or module and describing its purpose; each SystemVerilog module except `prog_mem`, `reset_gen`, `synchronizer` and `score_buf` has a matching self-checking testbench `<module>_tb.sv`.
- SystemVerilog: `always_ff` / `always_comb`, synchronous active-high reset, 4-space indentation, lines of at most 80 characters, every port declared in the module header. Shared buses follow the OR-bus rule of the interface spec: every unit drives 0 when idle.
- Generated files are written only by scripts in `model/` and `tools/`, never edited by hand.

## References

See the [References](https://angelazzzzz.github.io/ice40-transformer-accelerator/team.html) page of the project report.

## License

Apache 2.0; see [`LICENSE`](LICENSE).
