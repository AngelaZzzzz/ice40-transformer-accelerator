// sample.h
// Next-letter sampling from FPGA scores

#ifndef SAMPLE_H
#define SAMPLE_H

#include <stdint.h>

#define SAMPLE_TEMPERATURE 0.5f
#define SAMPLE_TOP         5
#define SAMPLE_LINE_SIZE   41      // 40 columns and the terminator

// prob, if not null, receives the 27 probabilities sampled from
uint8_t sample_index(const int16_t scores[27], float u, float temperature,
                     int logit_frac, float prob[27]);
void sample_format(char line[SAMPLE_LINE_SIZE], const float prob[27],
                   uint8_t chosen);
void sample_init(void);
int sample_hw_rng(void);
uint8_t sample_next(const int16_t scores[27], float prob[27]);

#endif // SAMPLE_H
