// STM32L432KC_RNG.c
// Source code for RNG functions

#include "STM32L432KC_RNG.h"
#include "STM32L432KC_DWT.h"

#define START_TIMEOUT_US 1000
#define RNG_ERRORS (RNG_SR_SECS | RNG_SR_CECS | RNG_SR_SEIS | RNG_SR_CEIS)

int initRNG(void) {
    uint32_t start;

    initDWT();

    RCC->CRRCR |= RCC_CRRCR_HSI48ON;
    start = dwtCycles();
    while (!(RCC->CRRCR & RCC_CRRCR_HSI48RDY) &&
           dwtElapsedMicros(start) < START_TIMEOUT_US) {
    }
    RCC->CCIPR &= ~RCC_CCIPR_CLK48SEL;

    RCC->AHB2ENR |= RCC_AHB2ENR_RNGEN;
    RNG->CR |= RNG_CR_RNGEN;
    start = dwtCycles();
    while (!(RNG->SR & RNG_SR_DRDY) &&
           dwtElapsedMicros(start) < START_TIMEOUT_US) {
    }
    return (RNG->SR & RNG_SR_DRDY) && !(RNG->SR & RNG_ERRORS);
}

int rngRead(uint32_t *value) {
    while (!(RNG->SR & RNG_SR_DRDY)) {
        if (RNG->SR & RNG_ERRORS) {
            return 0;
        }
    }
    *value = RNG->DR;
    return 1;
}
