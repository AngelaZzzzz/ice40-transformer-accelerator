// STM32L432KC_DWT.c
// Source code for DWT cycle counter functions. The counter counts core clock
// cycles (SystemCoreClock) and wraps every 2^32 cycles (53 s at 80 MHz);
// intervals use unsigned subtraction, so they are correct across one wrap.

#include "STM32L432KC_DWT.h"

void initDWT(void) {
    CoreDebug->DEMCR |= CoreDebug_DEMCR_TRCENA_Msk;
    DWT->CTRL |= DWT_CTRL_CYCCNTENA_Msk;
}

uint32_t dwtCycles(void) {
    return DWT->CYCCNT;
}

uint32_t dwtElapsedMicros(uint32_t start_cycles) {
    return (DWT->CYCCNT - start_cycles) / (SystemCoreClock / 1000000u);
}

void dwtDelayMicros(uint32_t us) {
    uint32_t start = DWT->CYCCNT;
    uint32_t wait = us * (SystemCoreClock / 1000000u);
    while (DWT->CYCCNT - start < wait) {
    }
}
