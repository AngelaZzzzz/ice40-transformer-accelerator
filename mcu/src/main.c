// main.c
// Transformer text generator host: keyboard input, FPGA inference, sampling
// and display. MODE selects the SPI, PS/2 or bring-up hardware test, or the
// application. With TIMING_REPORT defined, the application prints the FPGA
// compute time per letter, the time from Enter to the finished name on the
// screen and the word length after each word.

#include <stdio.h>

#include "STM32L432KC.h"
#include "bringup.h"
#include "display.h"
#include "fpga.h"
#include "generate.h"
#include "model_load.h"
#include "pins.h"
#include "ps2.h"
#include "sample.h"
#include "timing.h"

#define MODE_APP      0
#define MODE_SPI_TEST 1
#define MODE_PS2_TEST 2
#define MODE_BRINGUP  3

#ifndef MODE
#define MODE MODE_APP
#endif

#define LOAD_RETRY_US   100000
#define LOAD_TIMEOUT_US 2000000

#define TEST_WORDS     256
#define TEST_BYTES     (8 * TEST_WORDS)
#define TEST_PASSES    5
#define DONE_TIMEOUT_US 1000
#define N_SCORES       27
#define SCORE_PATTERN  0xA5A5

static uint8_t lcg_byte(uint32_t *seed) {
    *seed = *seed * 1664525u + 1013904223u;
    return (uint8_t) (*seed >> 24);
}

static void spi_test(void) {
    static uint8_t wbuf[TEST_BYTES];
    static uint8_t rbuf[TEST_BYTES];
    int16_t scores[N_SCORES];
    int errors = 0;

    for (int pass = 0; pass < TEST_PASSES; pass++) {
        uint32_t seed = (uint32_t) pass + 1;
        int mismatches = 0;
        for (int i = 0; i < TEST_BYTES; i++) {
            wbuf[i] = lcg_byte(&seed);
        }
        fpga_write_spram(0, wbuf, TEST_WORDS);
        fpga_read_spram(0, rbuf, TEST_WORDS);
        for (int i = 0; i < TEST_BYTES; i++) {
            mismatches += (rbuf[i] != wbuf[i]);
        }
        printf("pass %d: %d of %d bytes mismatched\n", pass, mismatches,
               TEST_BYTES);
        errors += mismatches;
    }

    fpga_run(3, 2);
    if (!fpga_wait_done(DONE_TIMEOUT_US)) {
        printf("DONE did not go high after RUN\n");
        errors++;
    }

    fpga_read_scores(scores);
    for (int i = 0; i < N_SCORES; i++) {
        if ((uint16_t) scores[i] != (SCORE_PATTERN ^ i)) {
            printf("score %d: got %04x\n", i, (uint16_t) scores[i]);
            errors++;
        }
    }

    printf("SPI test %s: %d errors\n", errors ? "FAILED" : "PASSED", errors);
}

static void ps2_test(void) {
    uint32_t dropped = 0;
    char key;

    printf("PS/2 test: press keys\n");
    while (1) {
        if (ps2_get(&key)) {
            if (key == '\n') {
                printf("key: Enter\n");
            } else if (key == '\b') {
                printf("key: Backspace\n");
            } else {
                printf("key: %c\n", key);
            }
        }
        if (ps2_dropped() != dropped) {
            dropped = ps2_dropped();
            printf("dropped frames: %lu\n", (unsigned long) dropped);
        }
    }
}

static void put_letters(const char *letters, int n, int generated) {
    for (int i = 0; i < n; i++) {
        display_putc(letters[i], generated);
    }
}

static int load_model(void) {
    uint32_t start = timing_cycles();

    while (1) {
        model_load();
        uint32_t mismatches = model_verify_weights();
        if (mismatches == 0) {
            return 1;
        }
        if (timing_elapsed_us(start) >= LOAD_TIMEOUT_US) {
            printf("model load failed: %lu bytes mismatched after %lu ms\n",
                   (unsigned long) mismatches,
                   (unsigned long) (timing_elapsed_us(start) / 1000));
            return 0;
        }
        delay_us(LOAD_RETRY_US);
    }
}

#ifdef TIMING_REPORT
static void report_timing(uint32_t word_us, int typed, int generated) {
    generate_timing_t timing;
    uint32_t mean_tenths = 0;

    generate_timing(&timing);
    if (timing.runs > 0) {
        mean_tenths = 10 * timing.total_us / timing.runs;
    }
    printf("compute per letter: %lu runs, min %lu us, mean %lu.%lu us, "
           "max %lu us\n", (unsigned long) timing.runs,
           (unsigned long) timing.min_us,
           (unsigned long) (mean_tenths / 10),
           (unsigned long) (mean_tenths % 10),
           (unsigned long) timing.max_us);
    printf("Enter to name on screen: %lu us\n", (unsigned long) word_us);
    printf("word length: %d letters (%d typed, %d generated)\n",
           typed + generated, typed, generated);
}
#endif

static void app(void) {
    char prefix[GENERATE_MAX_LETTERS + 1];
    char word[GENERATE_MAX_LETTERS + 1];
    int length = 0;
    char key;

    fpga_init();
    if (!load_model()) {
        return;
    }
    sample_init();
    ps2_init();
    display_init();
    prefix[0] = '\0';

    while (1) {
        if (!ps2_get(&key)) {
            continue;
        }
        if (key >= 'a' && key <= 'z') {
            if (length < GENERATE_MAX_LETTERS) {
                prefix[length++] = key;
                prefix[length] = '\0';
                display_putc(key, 0);
            }
        } else if (key == '\b') {
            if (length > 0) {
                prefix[--length] = '\0';
                display_backspace();
            }
        } else if (key == '\n') {
#ifdef TIMING_REPORT
            uint32_t start = timing_cycles();
#endif
            int count = generate(prefix, word, sizeof word);
            if (count < 0) {
                printf("generate failed: %d\n", count);
                count = 0;
            }
            display_newline();
            put_letters(prefix, length, 0);
            put_letters(word, count, 1);
#ifdef TIMING_REPORT
            report_timing(timing_elapsed_us(start), length, count);
#endif
            display_newline();
            put_letters(prefix, length, 0);
        }
    }
}

int main(void) {
    configureFlash();
    configureClock();
    SystemCoreClockUpdate();

    switch (MODE) {
        case MODE_SPI_TEST:
            fpga_init();
            spi_test();
            break;
        case MODE_PS2_TEST:
            ps2_init();
            ps2_test();
            break;
        case MODE_BRINGUP:
            fpga_init();
            bringup_run();
            break;
        default:
            app();
            break;
    }

    while (1) {
    }
}
