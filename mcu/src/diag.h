// diag.h
// Diagnostic log records and the reference sequence check

#ifndef DIAG_H
#define DIAG_H

#include <stdint.h>

typedef struct {
    uint32_t bad_scores;
    uint32_t bad_positions;
    uint32_t timeouts;
    int first_pos;
} refcheck_t;

void diag_init(void);
void diag_next_word(void);
void diag_boot(void);
void diag_load(int ok, uint32_t attempts, uint32_t mismatches, uint32_t ms);
void diag_rng(int hw_rng);
uint8_t diag_status(void);
int diag_refcheck(refcheck_t *result);
void diag_step(const char *prefix, int pos, uint32_t random24,
               uint8_t token, const int16_t scores[27]);
void diag_gen_fail(int code);
void diag_timing(uint32_t word_us, int typed, int generated);

#endif // DIAG_H
