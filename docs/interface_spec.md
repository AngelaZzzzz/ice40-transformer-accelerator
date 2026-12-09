# Interface specification (authoritative)

## 1. Conventions

- Core clock `clk`: HSOSC at 48 MHz (CLKHF_DIV "0b00"). Nothing may depend on the exact frequency; the fallback is 24 MHz.
- Pixel clock `pix_clk`: PLL from the UPduino's 12 MHz oscillator (`clk_12m`, P20 through the OSC jumper R16) at 25.125 MHz (section 8). Only VGA logic and the text buffer read port use it.
- Reset `rst`: active high, synchronous, from `reset_gen` (power-on hold plus the P43 button); `pix_rst` is `rst` synchronized into `pix_clk`; a drop in PLL lock does not reset the pixel-clock logic.
- Radiant primitives: SP256K (SPRAM), MAC16 via `pmi_dsp`, PLL_B (instantiated directly in `vga_pll`), HSOSC.
- Shared ports use an OR-bus: every unit drives all of its shared-port outputs (SPRAM core port, vector-register ports, score-buffer write, lane-0 borrow) to 0 whenever it is not executing, and `gpt_top` ORs them together. `done` outputs are ORed into `unit_done`.
- Shared definitions live in `gpt_pkg.sv`; import it, never duplicate constants.

## 2. Arithmetic (bit-exact)

- Weights: signed int8. Activations: signed int16. Accumulators: signed int32.
- MAC: acc = sum over c of int16 activation x int8 weight (weight sign-extended to 16 bits). Bound: 2^15 x 2^7 x 256 = 2^30 < 2^31.
- Requantize rq(acc, s, sat8): t = acc if s = 0, otherwise (acc + 2^(s-1)) >>> s; saturate to [-32768, 32767], or [-128, 127] when sat8 = 1; store as int16.
- sat16(x): clamp to [-32768, 32767].
- Scales are powers of two chosen offline; hardware sees only shift amounts.

## 3. Instruction set

48-bit instruction, MSB to LSB:

| Bits | Field | Meaning |
|---|---|---|
| 47:44 | op | opcode |
| 43:37 | src | vector-register address / 8 |
| 36:30 | dst | vector-register address / 8 |
| 29:16 | base | SPRAM word address |
| 15:11 | rows_m1 | R = 8 x (rows_m1 + 1) |
| 10:6 | cols_m1 | C = 8 x (cols_m1 + 1) |
| 5:2 | shift | shift (meaning per opcode, 0 to 15) |
| 1:0 | flags | bit 0 = SAT8, bit 1 = ALT; RMSNORM: output offset o |

The sequencer also provides `letter[4:0]` (0 to 26) and `pos[3:0]` (0 to 15). vr[i] is vector-register word i; S8(a, l) is byte lane l of SPRAM word a, sign-extended (lane l = bits 8l+7:8l).

| Op | Code | Owner | Semantics |
|---|---|---|---|
| HALT | 0 | Zach | end of program; sets DONE |
| EMBED | 1 | Angela | for i < C, k = i/8, l = i%8: vr[8dst+i] = sat16((S8(base+8letter+k, l) + S8(base+256+8pos+k, l)) <<< shift) |
| MATVEC | 2 | Angela | for g < R/8, l < 8: acc = sum over c < C of vr[8src+c] x S8(base+gC+c, l); y = rq(acc, shift, SAT8); if ALT: score[8g+l] = y, else vr[8dst+8g+l] = y |
| KVSTORE | 3 | Angela | low bytes of vr[8src+c], c < 64, into the cache at base; ALT = 0 K layout, ALT = 1 V layout (section 4) |
| VADD | 4 | Angela | for i < C: vr[8dst+i] = sat16(vr[8dst+i] + vr[8src+i]) |
| VMUL | 5 | Angela | for i < C: vr[8dst+i] = rq(vr[8dst+i] x vr[8src+i], shift, 0); unused by the current program, so vecop implements it as a no-op (done, no writes) to save LUTs; isa_sim.py still models it |
| VRELU | 6 | Angela | for i < C: vr[8dst+i] = max(vr[8src+i], 0); src may equal dst |
| RMSNORM | 7 | Zach | C elements, src may equal dst; shift = pre-shift a, flags = output offset o; borrows lane 0; exact rule in model/ref_int.py |
| SOFTMAX | 8 | Zach | in place on C = 16 scores, shift = table index shift k; positions > pos become 0; borrows lane 0; exact rule in model/ref_int.py |

Program guarantees: MATVEC src and dst regions never overlap; the two operands of VADD and VMUL are in different vector-register banks.

Attention uses MATVEC. Head h: scores = MATVEC(base = K + 32h, R = 16, C = 16, src = q + 2h, dst = s + 2h); weighted values = MATVEC(base = V + 32h, R = 16, C = 16, src = s + 2h, dst = a + 2h).

Program per letter (about 54 instructions): EMBED x; RMSNORM x -> x; per layer: RMSNORM x -> xn; MATVEC Wq -> q, Wk -> k (SAT8), Wv -> v (SAT8); KVSTORE k (K layout); KVSTORE v (V layout); per head: MATVEC scores, SOFTMAX, MATVEC weighted values; MATVEC Wo a -> t; VADD x += t; RMSNORM x -> xn; MATVEC W1 xn -> h; VRELU h; MATVEC W2 h -> t; VADD x += t. Then MATVEC output layer x -> score buffer (ALT, R = 32); HALT.

`gpt_pkg.sv`:

```systemverilog
package gpt_pkg;

    // -------------------------------------------------------------------------
    // Model shape
    // -------------------------------------------------------------------------
    localparam int D     = 64;
    localparam int HEADS = 4;
    localparam int HD    = 16;
    localparam int T     = 16;
    localparam int V     = 27;
    localparam int BOS   = 26;
    localparam int LANES = 8;

    // -------------------------------------------------------------------------
    // Instructions
    // -------------------------------------------------------------------------
    typedef enum logic [3:0] {
        OP_HALT    = 4'h0,
        OP_EMBED   = 4'h1,
        OP_MATVEC  = 4'h2,
        OP_KVSTORE = 4'h3,
        OP_VADD    = 4'h4,
        OP_VMUL    = 4'h5,
        OP_VRELU   = 4'h6,
        OP_RMSNORM = 4'h7,
        OP_SOFTMAX = 4'h8
    } op_t;

    typedef struct packed {
        op_t         op;
        logic [6:0]  src;
        logic [6:0]  dst;
        logic [13:0] base;
        logic [4:0]  rows_m1;
        logic [4:0]  cols_m1;
        logic [3:0]  shift;
        logic [1:0]  flags;
    } instr_t;

    localparam int F_SAT8 = 0;
    localparam int F_ALT  = 1;

    // -------------------------------------------------------------------------
    // SPRAM map (64-bit word addresses)
    // -------------------------------------------------------------------------
    localparam logic [13:0] A_TOK  = 14'h0000;
    localparam logic [13:0] A_POS  = 14'h0100;
    localparam logic [13:0] A_L0   = 14'h0180;
    localparam logic [13:0] A_L1   = 14'h1980;
    localparam logic [13:0] A_OUT  = 14'h3180;
    localparam logic [13:0] A_K0   = 14'h3280;
    localparam logic [13:0] A_V0   = 14'h3300;
    localparam logic [13:0] A_K1   = 14'h3380;
    localparam logic [13:0] A_V1   = 14'h3400;

    localparam logic [13:0] O_WQ   = 14'h0000;
    localparam logic [13:0] O_WK   = 14'h0200;
    localparam logic [13:0] O_WV   = 14'h0400;
    localparam logic [13:0] O_WO   = 14'h0600;
    localparam logic [13:0] O_W1   = 14'h0800;
    localparam logic [13:0] O_W2   = 14'h1000;

    // -------------------------------------------------------------------------
    // Vector-register map (units of 8 words)
    // -------------------------------------------------------------------------
    localparam logic [6:0] VR_X  = 7'd0;
    localparam logic [6:0] VR_XN = 7'd8;
    localparam logic [6:0] VR_Q  = 7'd16;
    localparam logic [6:0] VR_K  = 7'd24;
    localparam logic [6:0] VR_V  = 7'd32;
    localparam logic [6:0] VR_A  = 7'd40;
    localparam logic [6:0] VR_S  = 7'd48;
    localparam logic [6:0] VR_T  = 7'd56;
    localparam logic [6:0] VR_H  = 7'd64;

endpackage
```

## 4. SPRAM

Four SP256K blocks share a 14-bit address and form one 64-bit word. Block b holds word bits 16b+15:16b, so lane l is in block l/2, low byte (MASKWE[1:0]) when l is even, high byte (MASKWE[3:2]) when l is odd. MASKWE = 1 enables a nibble. Read latency 1 cycle; no read and write in the same cycle.

Matrix layout (weight matrices, K cache, transposed V cache): matrix M (R rows, C columns) at `base` stores row group g, column c at word base + gC + c, lane l = M[8g+l][c]. Rows past the real row count are zero.

Vector layout (embedding tables only): row r at base + 8r + k, lane l = E[r][8k+l]. The letter table is padded to 32 rows (256 words).

| Region | Start | Words | Shape |
|---|---|---|---|
| letter embedding | 0x0000 | 256 | 32 x 64, vector layout |
| position embedding | 0x0100 | 128 | 16 x 64, vector layout |
| layer 0 | 0x0180 | 6,144 | Wq, Wk, Wv, Wo at +0x000, +0x200, +0x400, +0x600 (64 x 64); W1 at +0x800 (256 x 64); W2 at +0x1000 (64 x 256) |
| layer 1 | 0x1980 | 6,144 | same offsets |
| output layer | 0x3180 | 256 | 32 x 64 (27 real rows) |
| K cache L0, L1 | 0x3280, 0x3380 | 128 each | head h at +32h: 16 positions x 16 channels |
| V cache L0, L1 | 0x3300, 0x3400 | 128 each | head h at +32h: 16 channels x 16 positions |
| free | 0x3480 | 2,944 | |

KVSTORE, for c < 64, p = pos, byte = vr[8src+c][7:0]:
- K layout: word base + 32(c >> 4) + 16(p >> 3) + (c & 15), lane p & 7 (64 byte-masked writes).
- V layout: word base + 32(c >> 4) + 16((c >> 3) & 1) + p, lane c & 7 (8 full-word writes).

SPI load and readback happen only while the sequencer is idle; `spram_mem` selects its SPI port when `busy` is 0.

## 5. Vector register file and score buffer

- 1,024 x 16 bits in 8 EBRs: two identical copies, both written on every write, one per read port. Any two addresses may be read in one cycle.
- Map (words): x 0, xn 64, q 128, k 192 (bank 0); v 256, a 320, s 384, t 448 (bank 1); h 512 to 767 (bank 2); bank 3 free.
- Ports: read A, read B, one write; read latency 1 cycle.
- Score buffer: 32 x 16 bits, 1 EBR; written by MATVEC with ALT at 8g + l; read by the SPI decoder with 1-cycle latency.

## 6. Sequencer handshake and lane-0 sharing

- The sequencer holds `instr`, `letter`, `pos` stable, pulses `start` one cycle, and waits for `unit_done`. A unit acts only on its own opcodes and pulses `done` one cycle after its last write commits.
- MATVEC target: one column per cycle per row group, (R/8) x C cycles plus fill; issue pauses 8 cycles between row groups while one group's 8 results drain from the lane accumulators, so (R/8) x C + 8 x (R/8 - 1) + about 20 cycles.
- RMSNORM and SOFTMAX borrow lane 0's MAC16 through `l0_req, l0_a, l0_b, l0_clr, l0_en` (inputs to `matvec_engine`) and `l0_acc` (output). With `l0_clr` and `l0_en`: acc = a x b; with `l0_en` only: acc += a x b. The latency from inputs to `l0_acc` is documented in `mac_lane.sv`.

## 7. SPI commands

Mode 0, MSB first, SCK at most 1/8 of the FPGA core clock (6 MHz at 48 MHz, 3 MHz at 24 MHz); the MCU uses 5 MHz with the 48 MHz core clock and 2.5 MHz with the 24 MHz fallback (`GPT_CLK_MHZ` in `fpga/syn/gpt_top/build.tcl`, `FPGA_CLK_MHZ` in `mcu/src/fpga.h`). CS low starts a command, CS high ends it. First byte is the opcode; multi-byte fields are MSB first. The FPGA samples CS through a two-flop synchronizer in its core clock, so the MCU holds CS low at least 1 us before the first byte and keeps CS high at least 1 us between commands.

Pins (FPGA - MCU): SCK P26 - PA5, MOSI P10 - PB5, MISO P12 - PB4, CS_N P13 - PA11, DONE P27 - PA6; reset button P43 (`rst_n`, pull-up); 12 MHz oscillator `clk_12m` P20 (through the UPduino OSC jumper, R16).

| Command | Opcode | Bytes after the opcode |
|---|---|---|
| WRITE_SPRAM | 0x01 | 2-byte word address, then 8 bytes per word (byte k = lane k), auto-increment |
| READ_SPRAM | 0x02 | 2-byte address, 1 dummy byte, then 8 bytes per word, auto-increment |
| WRITE_PROG | 0x03 | 1-byte address, then 6 bytes per instruction |
| RUN | 0x04 | letter (0 to 26), position (0 to 15) |
| READ_SCORES | 0x05 | 1 dummy byte, then 27 x 2 bytes (int16, score 0 first) |
| WRITE_CHAR | 0x06 | 2-byte cell index, then 1 byte per cell, auto-increment |
| SCROLL | 0x07 | 1 byte, row offset 0 to 14 |

DONE (P27 to PA6) is cleared by the `run` pulse at the end of RUN (while CS is still low) and set by HALT.

## 8. VGA

- `pix_clk`: PLL_B from the 12 MHz oscillator on P20 (`clk_12m`, through the UPduino OSC jumper R16), 25.125 MHz (DIVR = 0, DIVF = 66, DIVQ = 5, FILTER_RANGE = 1; phase detector 12 MHz, VCO 804 MHz).
- Timing: 800 x 525 (H 640 + 16 + 96 + 48; V 480 + 10 + 2 + 33), syncs active low; 31.41 kHz line, 59.82 Hz frame.
- Pins: HS P44, VS P45, R P46, G P47, B P48; R, G, B through 270 ohm.
- Text: 40 x 15 cells, 8 x 16 glyphs at 2x (16 x 32 pixels). Screen row r shows memory row (r + scroll) mod 15; cell index = memrow x 40 + col.
- Text buffer: 1,024 x 8 bits, 2 EBRs, write in `clk`, read in `pix_clk`; byte = {color, char[6:0]}, color 0 = typed (white), 1 = generated (green); 0x00 and 0x20 render blank.
- Font ROM: 128 glyphs x 16 rows x 8 bits, 4 EBRs, address {char, row}, bit 7 = leftmost pixel, from `fpga/mem/font.mem` (public-domain 8 x 16 ASCII font).
- Scroll crosses into `pix_clk` with a 2-flop synchronizer per bit and loads during vertical blanking after two successive samples agree.

## 9. MCU display (Angela)

`display.c` uses `fpga_write_chars` and `fpga_scroll`. Screen rows 0 to 2 are the header, in white: row 0 is the title ("iCE40 Transformer by A. Zheng & Z. Wood"), row 1 the instructions ("Enter=name, Space=letter, Bksp=delete"), and row 2 the sampling line, blank until the first sample. On the debug branch, row 0 shows the diagnostics line instead of the title. Rows 3 to 14 hold the text. Each line holds one word. The user types a prefix in white on the current line. On Enter, the generated letters follow the prefix on the same line in green, the cursor moves to the start of the next line, and the next prefix starts empty. Space generates a single letter from the current word and appends it in green; if the model ends the word instead, the cursor moves to a new empty line as after Enter, and on a line that already has 15 letters Space does nothing. Enter after one or more Spaces completes the word from the whole line. After each Enter or Space, row 2 shows the last sampling step (for Enter usually the end of the word, for Space its one letter): the chosen token and its probability, then the five most likely tokens, highest first, with integer percentages at the sampling temperature and "." for end of word, for example "l 026% | l 026 i 026 e 012 a 008 y 007". Every percentage has three digits, so each entry keeps its column; every line is 38 characters. Backspace deletes the last letter of the current word, typed (white) or generated (green); whatever remains, in both colors, is the prefix the next Enter completes (at most 15 letters). Backspace at the start of an empty line reopens the word on the text row above: the cursor moves to the end of that word, whose letters and colors `display.c` reads back from its copy of the text rows, and further Backspaces delete from it. Reopening stops at row 3; rows that scrolled off are gone, and the header rows are never touched. A line longer than 40 cells continues on the next row. The hardware scroll register stays at 0 so the header never moves: when the cursor passes row 14, the MCU shifts its copy of rows 3 to 14 up by one row, clears the last, and rewrites the 12 rows with one WRITE_CHAR.
