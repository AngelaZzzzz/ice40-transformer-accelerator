// sample_rng.c
// Random source for sampling: the STM32L432 RNG, or a xorshift32 generator
// seeded from the DWT cycle counter if the RNG does not start or reports a
// seed or clock error.

#include "sample.h"
#include "STM32L432KC.h"
#include "model_load.h"

static int hw_rng;
static uint32_t xorshift_state;

static uint32_t xorshift32(void) {
    xorshift_state ^= xorshift_state << 13;
    xorshift_state ^= xorshift_state >> 17;
    xorshift_state ^= xorshift_state << 5;
    return xorshift_state;
}

static uint32_t random32(void) {
    uint32_t value;

    if (hw_rng && rngRead(&value)) {
        return value;
    }
    hw_rng = 0;
    return xorshift32();
}

void sample_init(void) {
    hw_rng = initRNG();
    xorshift_state = dwtCycles() | 1u;
}

uint8_t sample_next(const int16_t scores[27], float prob[27]) {
    float u = (float) (random32() >> 8) / 16777216.0f;
    return sample_index(scores, u, SAMPLE_TEMPERATURE, model_logit_frac(),
                        prob);
}
