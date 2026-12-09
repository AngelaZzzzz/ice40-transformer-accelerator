// sample.c
// Softmax sampling of the next token from int16 scores with logit_frac
// fractional bits. Hardware-independent; the random source is in
// sample_rng.c. sample_index can also return the softmax probabilities it
// samples from, and sample_format turns them into the line shown on the
// screen: the chosen token and its probability, then the most likely
// tokens, highest first (ties to the lower token), with integer
// percentages and '.' for end of word (token 26). Every percentage has
// three digits, so each entry keeps its screen column and 100 fits.

#include <math.h>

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

// Appends pct (0 to 100) as three zero-padded digits and returns the new
// length. The digits are written here because the SEGGER runtime's printf
// printed %02d as "2d" on the board.
static int append_percent(char *line, int len, int pct) {
    line[len++] = (char) ('0' + pct / 100);
    line[len++] = (char) ('0' + (pct / 10) % 10);
    line[len++] = (char) ('0' + pct % 10);
    return len;
}

void sample_format(char line[SAMPLE_LINE_SIZE], const float prob[27],
                   uint8_t chosen) {
    int used[N_TOKENS] = {0};
    int len = 0;

    line[len++] = token_char(chosen);
    line[len++] = ' ';
    len = append_percent(line, len, percent(prob[chosen]));
    line[len++] = '%';
    line[len++] = ' ';
    line[len++] = '|';

    for (int k = 0; k < SAMPLE_TOP; k++) {
        int best = -1;
        for (int i = 0; i < N_TOKENS; i++) {
            if (!used[i] && (best < 0 || prob[i] > prob[best])) {
                best = i;
            }
        }
        used[best] = 1;
        line[len++] = ' ';
        line[len++] = token_char(best);
        line[len++] = ' ';
        len = append_percent(line, len, percent(prob[best]));
    }
    line[len] = '\0';
}
