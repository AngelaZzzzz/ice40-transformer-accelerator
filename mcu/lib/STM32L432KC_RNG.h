// STM32L432KC_RNG.h
// Header for RNG functions

#ifndef STM32L4_RNG_H
#define STM32L4_RNG_H

#include <stdint.h>
#include <stm32l432xx.h>

////////////////////////////////////////////////////////////////////////////////
// Function prototypes
////////////////////////////////////////////////////////////////////////////////

// Starts the RNG on HSI48; returns 1 if it is running without errors
int initRNG(void);

// Waits for the next value; returns 0 on a seed or clock error
int rngRead(uint32_t *value);

#endif // STM32L4_RNG_H
