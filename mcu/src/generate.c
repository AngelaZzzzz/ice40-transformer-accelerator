// generate.c
// Word completion. Tokens are BOS at position 0, then the prefix letters
// at positions 1 to n; each runs the program once. After the last, letters
// are sampled and run in turn until BOS is sampled or the word has 15
// letters. The KV cache needs no clearing between words: every position up
// to the current one is rewritten, and SOFTMAX zeroes later positions.
// Returns the number of generated letters (written NUL-terminated to out,
// at most max_out - 1 of them), GENERATE_TIMEOUT if DONE does not rise, or
// GENERATE_INVALID for a prefix with characters outside a to z or more
// than 15 letters, or max_out < 1.
//
// generate_one runs the same prefix and samples a single token: a letter
// 0 to 25, or GENERATE_END (BOS) for the end of the word. It reruns the
// whole prefix each time (about 0.36 ms per letter) rather than reuse the
// KV cache, and refuses a prefix that already has 15 letters.
//
// generate_last_step returns the token sampled last in the latest call,
// with the probabilities it was sampled from, or -1 if that call sampled
// nothing.
//
// generate_timing reports the FPGA compute time of each run in the last
// call: from the end of the RUN frame to DONE, which leaves out about 1 us
// between the run pulse and chip select rising.

#include "generate.h"
#include "fpga.h"
#include "sample.h"
#include "timing.h"

#define BOS             26
#define N_SCORES        27
#define DONE_TIMEOUT_US 5000

static generate_timing_t last_timing;
static float step_prob[N_SCORES];
static int step_token = -1;

static int run_token(uint8_t token, uint8_t pos) {
    fpga_run(token, pos);
    uint32_t start = timing_cycles();
    int done = fpga_wait_done(DONE_TIMEOUT_US);
    uint32_t elapsed = timing_elapsed_us(start);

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
