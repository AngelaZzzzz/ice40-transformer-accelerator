// main.c
// Transformer text generator host: keyboard input, FPGA inference, sampling
// and display. MODE selects the application or the hardware bring-up
// test. The application logs the records described in diag.c and, at boot
// and after every word, reads the FPGA status byte and runs the reference
// sequence check, with the results on the screen's status line in place
// of the title:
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
#include "probe.h"
#include "ps2.h"
#include "sample.h"
#include "timing.h"

#define MODE_APP     0
#define MODE_BRINGUP 3
#define MODE_PROBE   4

#ifndef MODE
#define MODE MODE_APP
#endif

#define LOAD_RETRY_US   100000
#define LOAD_TIMEOUT_US 2000000
#define STATUS_COLS     40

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
        case MODE_BRINGUP:
            fpga_init();
            bringup_run();
            break;
        case MODE_PROBE:
            diag_init();
            fpga_init();
            model_load();
            probe_run();
            break;
        default:
            app();
            break;
    }

    while (1) {
    }
}
