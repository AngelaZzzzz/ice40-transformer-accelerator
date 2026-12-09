// sample.c
// Softmax sampling of the next token from int16 scores with logit_frac
// fractional bits. Hardware-independent; the random source is in
// sample_rng.c. sample_index can also return the softmax probabilities it
// samples from, and sample_format turns them into the 40-column line shown
// on the screen: the chosen token and its probability, then the most
// likely tokens, highest first (ties to the lower token), with integer
// percentages and '.' for end of word (token 26).

#include <math.h>
#include <stdio.h>

#include "sample.h"

#define N_TOKENS 27
#define END_TOKEN 26

uint8_t sample_index(const int16_t scores[27], float u, float temperature,
                     int logit_frac, float prob[27]) {
    float weight[N_TOKENS];
    float scale = 1.0f / ((float) (1L << logit_frac) * temperature);
    float total = 0.0f;
    float cumulative = 0.0f;
    int16_t max_score = scores[0];
    uint8_t last_nonzero = 0;

    for (int i = 1; i < N_TOKENS; i++) {
        if (scores[i] > max_score) {
            max_score = scores[i];
        }
    }
    for (int i = 0; i < N_TOKENS; i++) {
        weight[i] = expf((float) ((int32_t) scores[i] - max_score) * scale);
        total += weight[i];
        if (weight[i] > 0.0f) {
            last_nonzero = (uint8_t) i;
        }
    }

    if (prob != 0) {
        for (int i = 0; i < N_TOKENS; i++) {
            prob[i] = weight[i] / total;
        }
    }

    float target = u * total;
    for (int i = 0; i < N_TOKENS; i++) {
        cumulative += weight[i];
        if (cumulative > target) {
            return (uint8_t) i;
        }
    }
    return last_nonzero;
}

static char token_char(int token) {
    return (token == END_TOKEN) ? '.' : (char) ('a' + token);
}

static int percent(float p) {
    return (int) (100.0f * p + 0.5f);
}

void sample_format(char line[SAMPLE_LINE_SIZE], const float prob[27],
                   uint8_t chosen) {
    int used[N_TOKENS] = {0};
    int len = snprintf(line, SAMPLE_LINE_SIZE, "%c %d%% |",
                       token_char(chosen), percent(prob[chosen]));

    for (int k = 0; k < SAMPLE_TOP; k++) {
        int best = -1;
        for (int i = 0; i < N_TOKENS; i++) {
            if (!used[i] && (best < 0 || prob[i] > prob[best])) {
                best = i;
            }
        }
        used[best] = 1;
        len += snprintf(line + len, (size_t) (SAMPLE_LINE_SIZE - len),
                        " %c %02d", token_char(best), percent(prob[best]));
    }
}
