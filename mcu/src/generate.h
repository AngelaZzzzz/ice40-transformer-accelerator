// generate.h
// Word completion: runs a prefix through the FPGA and samples the rest

#ifndef GENERATE_H
#define GENERATE_H

#include <stdint.h>

#define GENERATE_MAX_LETTERS 15
#define GENERATE_TIMEOUT     (-1)
#define GENERATE_INVALID     (-2)

typedef struct {
    uint32_t runs;
    uint32_t min_us;
    uint32_t max_us;
    uint32_t total_us;
} generate_timing_t;

int generate(const char *prefix, char *out, int max_out);
void generate_timing(generate_timing_t *timing);

#endif // GENERATE_H
