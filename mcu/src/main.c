// main.c
// Transformer text generator host: keyboard input, FPGA inference, sampling
// and display. MODE selects the application or the hardware bring-up
// test. With TIMING_REPORT defined, the application prints the FPGA
// compute time per letter, the time from Enter to the finished name on the
// screen and the word length after each word.

#include <stdio.h>

#include "STM32L432KC.h"
#include "bringup.h"
#include "display.h"
#include "fpga.h"
#include "generate.h"
#include "model_load.h"
#include "ps2.h"
#include "sample.h"
#include "timing.h"

#define MODE_APP     0
#define MODE_BRINGUP 3

#ifndef MODE
#define MODE MODE_APP
#endif

#define LOAD_RETRY_US   100000
#define LOAD_TIMEOUT_US 2000000

static void put_letters(const char *letters, int n, int generated) {
    for (int i = 0; i < n; i++) {
        display_putc(letters[i], generated);
    }
}

// The latest sampling step on header row 2 (display_info); unchanged when
// the last Enter or Space sampled nothing
static void show_last_step(void) {
    float prob[27];
    char line[SAMPLE_LINE_SIZE];
    int token = generate_last_step(prob);

    if (token >= 0) {
        sample_format(line, prob, (uint8_t) token);
        display_info(line);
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

// The current line's word, typed (white) and generated (green) letters
// alike, is the prefix the next Enter completes. Backspace removes its last
// letter whatever the color; on an empty line it reopens the word on the
// row above (display_reopen), whose letters and colors then become the
// word. Space generates one letter from the word and appends it in green,
// or, if the model ends the word, moves to a new line as Enter does; on a
// line that already has 15 letters it does nothing. After Enter or Space,
// header row 2 shows the last sampling step: for Enter usually the end of
// the word, for Space its one letter. Each line holds one word, so the
// cursor line is always the last one with text and the line after it is
// blank.
static void app(void) {
    char word[GENERATE_MAX_LETTERS + 1];
    uint8_t generated[GENERATE_MAX_LETTERS];
    char completion[GENERATE_MAX_LETTERS + 1];
    int length = 0;
    char key;

    fpga_init();
    if (!load_model()) {
        return;
    }
    sample_init();
    ps2_init();
    display_init();
    word[0] = '\0';

    while (1) {
        if (!ps2_get(&key)) {
            continue;
        }
        if (key >= 'a' && key <= 'z') {
            if (length < GENERATE_MAX_LETTERS) {
                generated[length] = 0;
                word[length++] = key;
                word[length] = '\0';
                display_putc(key, 0);
            }
        } else if (key == '\b') {
            if (length > 0) {
                word[--length] = '\0';
                display_backspace();
            } else {
                int n = display_reopen(word, generated,
                                       GENERATE_MAX_LETTERS);
                if (n >= 0) {
                    length = n;
                    word[length] = '\0';
                }
            }
        } else if (key == ' ') {
            if (length < GENERATE_MAX_LETTERS) {
                int token = generate_one(word);
                if (token < 0) {
                    printf("generate failed: %d\n", token);
                } else if (token == GENERATE_END) {
                    display_newline();
                    length = 0;
                    word[0] = '\0';
                } else {
                    char letter = (char) ('a' + token);
                    generated[length] = 1;
                    word[length++] = letter;
                    word[length] = '\0';
                    display_putc(letter, 1);
                }
                show_last_step();
            }
        } else if (key == '\n') {
#ifdef TIMING_REPORT
            uint32_t start = timing_cycles();
#endif
            int count = generate(word, completion, sizeof completion);
            if (count < 0) {
                printf("generate failed: %d\n", count);
                count = 0;
            }
            put_letters(completion, count, 1);
#ifdef TIMING_REPORT
            report_timing(timing_elapsed_us(start), length, count);
#endif
            show_last_step();
            display_newline();
            length = 0;
            word[0] = '\0';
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
        default:
            app();
            break;
    }

    while (1) {
    }
}
