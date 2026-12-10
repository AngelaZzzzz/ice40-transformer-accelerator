// STM32L432KC_DWT.h
// Header for DWT cycle counter functions

#ifndef STM32L4_DWT_H
#define STM32L4_DWT_H

#include <stdint.h>
#include <stm32l432xx.h>

////////////////////////////////////////////////////////////////////////////////
// Function prototypes
////////////////////////////////////////////////////////////////////////////////

void initDWT(void);
uint32_t dwtCycles(void);
uint32_t dwtElapsedMicros(uint32_t start_cycles);
void dwtDelayMicros(uint32_t us);

#endif // STM32L4_DWT_H
