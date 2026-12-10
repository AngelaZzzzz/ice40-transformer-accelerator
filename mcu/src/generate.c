// generate.c
// Word completion on the FPGA. A prefix runs as BOS at position 0, then
// its letters at positions 1 to n, one program run each. The KV cache
// needs no clearing: every position up to the current one is
// rewritten, and SOFTMAX zeroes later ones.

#include "generate.h"
#include "fpga.h"
#include "sample.h"
#include "STM32L432KC_DWT.h"

#define BOS             26
#define N_SCORES        27
#define DONE_TIMEOUT_US 5000

static generate_timing_t last_timing;
static float step_prob[N_SCORES];
static int step_token = -1;

static int run_token(uint8_t token, uint8_t pos) {
    fpga_run(token, pos);
    uint32_t start = dwtCycles();
    int done = fpga_wait_done(DONE_TIMEOUT_US);
    uint32_t elapsed = dwtElapsedMicros(start);

    if (last_timing.runs == 0 || elapsed < last_timing.min_us) {
        last_timing.min_us = elapsed;
    }
    if (elapsed > last_timing.max_us) {
        last_timing.max_us = elapsed;
    }
    last_timing.total_us += elapsed;
    last_timing.runs++;
    return done;
}

void generate_timing(generate_timing_t *timing) {
    *timing = last_timing;
}

int generate_last_step(float prob[27]) {
    for (int i = 0; i < N_SCORES; i++) {
        prob[i] = step_prob[i];
    }
    return step_token;
}

static uint8_t sample_step(const int16_t scores[N_SCORES]) {
    uint8_t token = sample_next(scores, step_prob);

    step_token = token;
    return token;
}

// Length of a valid prefix, or GENERATE_INVALID
static int prefix_length(const char *prefix) {
    int length = 0;

    while (prefix[length] != '\0') {
        if (prefix[length] < 'a' || prefix[length] > 'z' ||
            length == GENERATE_MAX_LETTERS) {
            return GENERATE_INVALID;
        }
        length++;
    }
    return length;
}

// BOS at position 0, then the prefix letters at positions 1 to length;
// returns 0, or GENERATE_TIMEOUT
static int run_prefix(const char *prefix, int length) {
    if (!run_token(BOS, 0)) {
        return GENERATE_TIMEOUT;
    }
    for (int i = 0; i < length; i++) {
        if (!run_token((uint8_t) (prefix[i] - 'a'), (uint8_t) (i + 1))) {
            return GENERATE_TIMEOUT;
        }
    }
    return 0;
}

// Reruns the whole prefix (about 0.36 ms per letter) instead of reusing
// the KV cache
int generate_one(const char *prefix) {
    int16_t scores[N_SCORES];
    int length;
    int status;

    last_timing = (generate_timing_t) {0};
    step_token = -1;
    length = prefix_length(prefix);
    if (length < 0 || length == GENERATE_MAX_LETTERS) {
        return GENERATE_INVALID;
    }
    status = run_prefix(prefix, length);
    if (status < 0) {
        return status;
    }
    fpga_read_scores(scores);
    return sample_step(scores);
}

int generate(const char *prefix, char *out, int max_out) {
    int16_t scores[N_SCORES];
    int length;
    int status;
    int count = 0;

    last_timing = (generate_timing_t) {0};
    step_token = -1;
    if (max_out < 1) {
        return GENERATE_INVALID;
    }
    length = prefix_length(prefix);
    if (length < 0) {
        return length;
    }
    status = run_prefix(prefix, length);
    if (status < 0) {
        return status;
    }

    while (length < GENERATE_MAX_LETTERS && count < max_out - 1) {
        fpga_read_scores(scores);
        uint8_t token = sample_step(scores);
        if (token == BOS) {
            break;
        }
        out[count++] = (char) ('a' + token);
        length++;
        if (length < GENERATE_MAX_LETTERS && count < max_out - 1 &&
            !run_token(token, (uint8_t) length)) {
            out[count] = '\0';
            return GENERATE_TIMEOUT;
        }
    }
    out[count] = '\0';
    return count;
}
