# ice40-transformer-accelerator

E155 final project: a 2-layer character-level transformer running on an iCE40UP5K, with an STM32L432KC host, PS/2 keyboard input and VGA text output.

![System block diagram](system_block_diagram.png)

## Layout

| Path | Contents | Owner |
|---|---|---|
| `docs/interface_spec.md` | interface contract between both halves (authoritative) | both |
| `fpga/rtl/gpt_pkg.sv` | shared constants, instruction format | Zach |
| `fpga/rtl/gpt_top.sv` | top-level wiring | shared |
| `fpga/rtl/spi_test_top.sv` | SPI hardware bring-up top | Zach |
| `fpga/rtl/exec/` | MAC lanes, MATVEC, requantize, vecop, KVSTORE | Angela |
| `fpga/rtl/mem/` | SPRAM wrapper, vector registers, score buffer | Angela |
| `fpga/rtl/ctrl/` | SPI slave, command decoder, sequencer, RMSNorm, softmax | Zach |
| `fpga/rtl/vga/` | VGA timing, text buffer, font ROM, renderer | Angela |
| `fpga/ip/` | Radiant IP Catalog output (PLL) | |
| `fpga/mem/` | ROM contents (font, lookup tables) | |
| `fpga/constraints/` | pin constraints (`.pdc`) | |
| `fpga/sim/tb/` | testbenches | |
| `fpga/sim/models/` | simulation-only models of Lattice primitives | |
| `fpga/syn/` | Radiant command-line build scripts | |
| `fpga/syn/feasibility/` | feasibility synthesis top | Angela |
| `fpga/syn/gpt_top/` | Radiant build of `gpt_top` (demo, or bring-up with `GPT_BUILD=bringup`) | Zach |
| `model/` | training, bit-exact reference model, assembler | Zach |
| `model/golden/` | small Python models of single instructions | Angela |
| `mcu/` | MCU firmware | both |
| `tools/` | helper scripts | |
| `website/` | project report website (Quarto, published to GitHub Pages) | both |
| `tools/make_bringup.py` | bring-up memory images and `mcu/src/bringup_data.h` | Zach |

Generated files (test vectors, `spram.mem`, `prog.mem`, build output) are not committed; see `.gitignore`.

## Building and running the demo

### 1. Python (model and generated files)

From `model/`, after `pip install -r requirements.txt`:

```
python train.py      # only to retrain; writes out/float.pt (committed)
python export.py     # memory images, mcu/src/model_weights.h, test vectors
python check.py      # optional: losses, shift table, ref_int vs isa_sim
pytest tests         # optional
```

`mcu/src/model_weights.h` is committed, so the demo firmware builds without Python unless the model is retrained. `export.py` is needed for simulation (`fpga/mem/spram.mem`, `fpga/mem/prog.mem` and `fpga/sim/vectors/` are gitignored); see `fpga/sim/README.md`. The bring-up build also needs `python tools/make_bringup.py` (from the repository root) after a retrain; its outputs are committed.

### 2. FPGA bitstream (Radiant)

```
radiantc fpga/syn/gpt_top/build.tcl                     # demo
GPT_BUILD=bringup radiantc fpga/syn/gpt_top/build.tcl   # bring-up (bash)
```

In PowerShell, set `$env:GPT_BUILD = "bringup"` before the bring-up build and remove it (`Remove-Item Env:GPT_BUILD`) before the demo build. The demo build has no preloads: the MCU writes the weights and program over SPI at power-up. The bring-up build preloads the vector registers and the power-up screen for the MCU bring-up test. Outputs:

| Build | Bitstream |
|---|---|
| demo | `fpga/syn/gpt_top/build/demo/impl_1/gpt_top_impl_1.bin` |
| bring-up | `fpga/syn/gpt_top/build/bringup/impl_1/gpt_top_impl_1.bin` |

Program the demo `.bin` into the UPduino flash.

### 3. MCU firmware (SEGGER Embedded Studio)

Open `mcu/segger_project/E155_Final_Project.emProject` and build. `MODE` in `mcu/src/main.c` defaults to `MODE_APP`, the demo; define `MODE` as 1, 2 or 3 for the SPI, PS/2 or bring-up test (the bring-up test needs the bring-up bitstream).

For per-word timing over the debug console, add `TIMING_REPORT` to the project's Preprocessor Definitions option (Code, Preprocessor) in the configuration being built. After each word the firmware then prints the FPGA compute time per letter (min, mean and max, from the end of the RUN command to DONE), the time from Enter to the finished name in the text buffer, and the word length. Nothing extra appears on the VGA screen. From the command line (from `mcu/segger_project/`; `emBuild.exe` is in the `bin` folder of the SEGGER Embedded Studio installation):

```
emBuild -config Debug E155_Final_Project.emProject
emBuild -config Debug -property "c_preprocessor_definitions=ARM_MATH_CM4;STM32L432xx;__STM32L432_SUBFAMILY;__STM32L4XX_FAMILY;TIMING_REPORT" E155_Final_Project.emProject
```

The `-property` option replaces the project's definitions, so the list repeats them.

### 4. Power-up order

1. Power the UPduino and let it configure from flash.
2. Start the MCU (power, or press its reset button). It loads the weights and program over SPI and reads the weights back, retrying every 100 ms for about 2 s. If they never match, it prints the failure on the debug console and stops; press the MCU reset once the FPGA is configured.
3. Type a prefix on the PS/2 keyboard and press Enter.

The FPGA reset button does not clear the weights or the program, but reconfiguring the FPGA (power cycle or reprogramming) does: reset the MCU afterwards so it loads the model again.
