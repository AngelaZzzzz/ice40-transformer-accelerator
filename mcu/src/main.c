// main.c
// Transformer text generator host: keyboard input, FPGA inference, sampling
// and display. MODE selects the SPI, PS/2 or bring-up hardware test, or the
// application. The application logs the records described in diag.c and,
// at boot and after every word, reads the FPGA status byte and runs the
// reference sequence check, with the results on the screen's status line
// in place of the title:
//   <clk>MHz ref <PASS or bad@pos> <failed>/<checks> lock <n> rst <n>
// where bad@pos is the last check's mismatching score count and first bad
// position, and lock and rst count the words after which the status byte
// showed a PLL lock loss or a core reset.

#include <stdio.h>

#include "STM32L432KC.h"
#include "bringup.h"
#include "diag.h"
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
#define STATUS_COLS     40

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

static uint32_t ref_checks;
static uint32_t ref_fails;
static uint32_t lock_events;
static uint32_t reset_events;
static char ref_result[16];

static int load_model(uint32_t *mismatches) {
    uint32_t start = timing_cycles();
    uint32_t attempts = 0;

    while (1) {
        model_load();
        attempts++;
        *mismatches = model_verify_weights();
        int ok = (*mismatches == 0);
        if (ok || timing_elapsed_us(start) >= LOAD_TIMEOUT_US) {
            diag_load(ok, attempts, *mismatches,
                      timing_elapsed_us(start) / 1000);
            return ok;
        }
        delay_us(LOAD_RETRY_US);
    }
}

static void show_status(void) {
    char line[STATUS_COLS + 1];

    snprintf(line, sizeof line, "%dMHz ref %s %lu/%lu lock %lu rst %lu",
             FPGA_CLK_MHZ, ref_result, (unsigned long) ref_fails,
             (unsigned long) ref_checks, (unsigned long) lock_events,
             (unsigned long) reset_events);
    display_status(line);
}

// Status byte and reference check; the boot read's flags (the power-up
// reset) are logged but not counted
static void run_checks(int boot) {
    refcheck_t ref;
    uint8_t status = diag_status();

    if (!boot) {
        lock_events += ((status & FPGA_STATUS_LOCK_LOST) != 0);
        reset_events += ((status & FPGA_STATUS_RESET) != 0);
    }
    ref_checks++;
    if (diag_refcheck(&ref)) {
        snprintf(ref_result, sizeof ref_result, "PASS");
    } else {
        ref_fails++;
        snprintf(ref_result, sizeof ref_result, "%lu@%d",
                 (unsigned long) ref.bad_scores, ref.first_pos);
    }
    show_status();
}

static void app(void) {
    char prefix[GENERATE_MAX_LETTERS + 1];
    char word[GENERATE_MAX_LETTERS + 1];
    char line[STATUS_COLS + 1];
    uint32_t mismatches;
    int length = 0;
    char key;

    diag_init();
    fpga_init();
    diag_boot();
    int loaded = load_model(&mismatches);
    sample_init();
    diag_rng(sample_hw_rng());
    ps2_init();
    display_init();
    if (!loaded) {
        snprintf(line, sizeof line, "model load FAILED: %lu bytes",
                 (unsigned long) mismatches);
        display_status(line);
        return;
    }
    run_checks(1);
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
            diag_next_word();
            uint32_t start = timing_cycles();
            int count = generate(prefix, word, sizeof word);
            if (count < 0) {
                diag_gen_fail(count);
                count = 0;
            }
            put_letters(word, count, 1);
            uint32_t word_us = timing_elapsed_us(start);
            display_newline();
            diag_timing(word_us, length, count);
            length = 0;
            prefix[0] = '\0';
            run_checks(0);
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
