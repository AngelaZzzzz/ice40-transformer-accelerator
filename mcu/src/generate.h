// generate.h
// Word completion: runs a prefix through the FPGA and samples the rest

#ifndef GENERATE_H
#define GENERATE_H

#include <stdint.h>

#define GENERATE_MAX_LETTERS 15
#define GENERATE_TIMEOUT     (-1)
#define GENERATE_INVALID     (-2)
#define GENERATE_END         26      // end of word (BOS) from generate_one

typedef struct {
    uint32_t runs;
    uint32_t min_us;
    uint32_t max_us;
    uint32_t total_us;
} generate_timing_t;

// Completes prefix (a to z, at most 15 letters) into out, NUL-terminated,
// at most max_out - 1 letters. Returns the letter count,
// GENERATE_TIMEOUT or GENERATE_INVALID.
int generate(const char *prefix, char *out, int max_out);

// One token after prefix (fewer than 15 letters): a letter 0 to 25 or
// GENERATE_END. Returns GENERATE_TIMEOUT or GENERATE_INVALID on error.
int generate_one(const char *prefix);

// FPGA time of each run in the last call, from the RUN frame to DONE
void generate_timing(generate_timing_t *timing);

// Token sampled last in the last call and its probabilities, or -1
int generate_last_step(float prob[27]);

#endif // GENERATE_H
