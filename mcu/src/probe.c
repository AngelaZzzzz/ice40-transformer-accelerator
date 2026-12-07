// probe.c
// Instruction-by-instruction hardware check of the model program. For
// k = 1 to N - 1, where N is the program length before HALT, instruction
// k is replaced by a probe and instruction k + 1 by HALT, and BOS is run
// at position 0, so the FPGA executes instructions 0 to k - 1 and then
// the probe. The probe is the program's last instruction (the output
// MATVEC into the score buffer) with its source set to the destination of
// instruction k - 1 and its column count to the number of values that
// instruction wrote, at most 64 (register 0, 64 columns, after a
// KVSTORE). The 27 scores are then a fixed linear function of exactly
// those values, never of stale registers. Each step prints one line over
// RTT:
//   PROBE k= op= src= cols= done= s=
// tools/probe_expect.py computes the same lines from the instruction
// simulator; the first k that differs is the first instruction the
// hardware executes differently. The model program is restored at the end.

#include "probe.h"

#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "fpga.h"
#include "model_load.h"
#include "timing.h"

#define N_SCORES        27
#define INSTR_BYTES     6
#define DONE_TIMEOUT_US 5000
#define LINE_GAP_US     20000   // lets the J-Link drain the RTT buffer
#define OP_MATVEC       2
#define OP_KVSTORE      3
#define OP_SOFTMAX      8
#define MAX_COLS        64

static const uint8_t halt[INSTR_BYTES] = {0};

// Fields of a 48-bit instruction stored MSB first (interface spec
// section 3): op [47:44], src [43:37], dst [36:30], rows_m1 [15:11],
// cols_m1 [10:6]; R = 8 (rows_m1 + 1), C = 8 (cols_m1 + 1)
static int op_of(const uint8_t *ins) {
    return ins[0] >> 4;
}

static int dst_of(const uint8_t *ins) {
    return ((ins[1] & 0x1F) << 2) | (ins[2] >> 6);
}

static int rows_of(const uint8_t *ins) {
    return 8 * ((ins[4] >> 3) + 1);
}

static int cols_of(const uint8_t *ins) {
    return 8 * ((((ins[4] & 7) << 2) | (ins[5] >> 6)) + 1);
}

static void set_src(uint8_t *ins, int src) {
    ins[0] = (uint8_t) ((ins[0] & 0xF0) | (src >> 3));
    ins[1] = (uint8_t) ((ins[1] & 0x1F) | ((src & 7) << 5));
}

static void set_cols(uint8_t *ins, int cols) {
    int m1 = cols / 8 - 1;
    ins[4] = (uint8_t) ((ins[4] & 0xF8) | (m1 >> 2));
    ins[5] = (uint8_t) ((ins[5] & 0x3F) | ((m1 & 3) << 6));
}

// Number of vector-register values instruction ins writes
static int written(const uint8_t *ins) {
    switch (op_of(ins)) {
        case OP_MATVEC:  return rows_of(ins);
        case OP_SOFTMAX: return 16;
        default:         return cols_of(ins);
    }
}

void probe_run(void) {
    int n = model_ninstr() - 1;            // instructions before HALT
    uint8_t probe[INSTR_BYTES];
    int16_t scores[N_SCORES];

    printf("PROBE_START n=%d\n", n);
    for (int k = 1; k < n; k++) {
        const uint8_t *prev = model_instr(k - 1);
        int kv = (op_of(prev) == OP_KVSTORE);
        int src = kv ? 0 : dst_of(prev);
        int cols = kv ? MAX_COLS : written(prev);
        if (cols > MAX_COLS) {
            cols = MAX_COLS;
        }

        memcpy(probe, model_instr(n - 1), INSTR_BYTES);
        set_src(probe, src);
        set_cols(probe, cols);
        fpga_write_prog((uint8_t) k, probe, 1);
        fpga_write_prog((uint8_t) (k + 1), halt, 1);
        fpga_run(26, 0);
        int done = fpga_wait_done(DONE_TIMEOUT_US);
        fpga_read_scores(scores);
        printf("PROBE k=%d op=%d src=%d cols=%d done=%d s=", k, op_of(prev),
               src, cols, done);
        for (int i = 0; i < N_SCORES; i++) {
            printf(i ? ",%d" : "%d", scores[i]);
        }
        printf("\n");

        fpga_write_prog((uint8_t) k, model_instr(k), 2);
        delay_us(LINE_GAP_US);
    }
    printf("PROBE_END\n");
}
