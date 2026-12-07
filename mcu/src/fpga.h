// fpga.h
// SPI command interface to the FPGA accelerator

#ifndef FPGA_H
#define FPGA_H

#include <stdint.h>

// FPGA core clock the bitstream was built for (GPT_CLK_MHZ in
// fpga/syn/gpt_top/build.tcl). spi_slave requires SCK <= fclk / 8, so the
// SPI1 divider is 2^(FPGA_SPI_BR + 1): 16 (5 MHz) at 48 MHz, 32 (2.5 MHz)
// at 24 MHz, from the 80 MHz core clock.
// debug branch: 24 MHz by default, to match the debug bitstream
// (build.tcl); main uses 48.
#ifndef FPGA_CLK_MHZ
#define FPGA_CLK_MHZ 24
#endif

#if FPGA_CLK_MHZ == 48
#define FPGA_SPI_BR 3
#elif FPGA_CLK_MHZ == 24
#define FPGA_SPI_BR 4
#else
#error "FPGA_CLK_MHZ must be 48 or 24"
#endif

#define FPGA_STATUS_LOCK_LOST 0x01
#define FPGA_STATUS_RESET     0x02

void fpga_init(void);
void fpga_write_spram(uint16_t addr, const uint8_t *bytes, uint32_t nwords);
void fpga_read_spram(uint16_t addr, uint8_t *bytes, uint32_t nwords);
void fpga_write_prog(uint8_t addr, const uint8_t *bytes, uint32_t ninstr);
void fpga_run(uint8_t letter, uint8_t pos);
int fpga_done(void);
int fpga_wait_done(uint32_t timeout_us);
void fpga_read_scores(int16_t scores[27]);
void fpga_write_chars(uint16_t cell, const uint8_t *bytes, int n);
void fpga_scroll(uint8_t offset);
uint8_t fpga_read_status(void);

#endif // FPGA_H
