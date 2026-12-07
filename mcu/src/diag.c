// diag.c
// Diagnostic log records over printf (SEGGER RTT) and the reference
// sequence check. Every record is one line: a record name, then
// space-separated key=value fields, integers only (prefix is the typed
// text, possibly empty), with score lists as 27 comma-separated int16
// values, score 0 first. n is the word number: 0 at boot, then 1, 2, ...
// for each Enter.
//
//   BOOT fpga_clk_mhz= spi_br= sck_khz= mcu_hz=
//   LOAD n= ok= attempts= mismatches= ms=
//   RNG n= hw=                   (1 = hardware RNG, 0 = xorshift)
//   STATUS n= byte= lock_lost= reset=
//   REF n= pass= bad_scores= bad_positions= timeouts= first_pos=
//   REF_GOT n= pos= s=           (only on a failure, at first_pos)
//   REF_EXP n= pos= s=
//   STEP n= prefix= pos= random24= token= s=
//   GEN_FAIL n= code=
//   TIME n= runs= min_us= max_us= total_us= word_us= typed= generated=
//
// STEP is one sample: s holds the scores of the run at position pos, u is
// random24 / 2^24, and token is the letter sampled for position pos + 1
// (26 = BOS ends the word). A timed-out reference position counts as 27
// bad scores. RTT channel 0 gets an 8 KB buffer in its default
// non-blocking mode, so output never stalls without a debugger and one
// word's records fit while the J-Link drains them.

#include "diag.h"

#include <stdio.h>
#include <string.h>

#include <RTT/SEGGER_RTT.h>

#include "STM32L432KC.h"
#include "fpga.h"
#include "generate.h"
#include "refcheck_data.h"

#define N_SCORES        27
#define DONE_TIMEOUT_US 5000
#define RTT_BUFFER_SIZE 8192
#define LINE_SIZE       320

static uint32_t word;
static char rtt_buffer[RTT_BUFFER_SIZE];

void diag_init(void) {
    SEGGER_RTT_ConfigUpBuffer(0, "Terminal", rtt_buffer, sizeof rtt_buffer,
                              SEGGER_RTT_MODE_NO_BLOCK_SKIP);
    word = 0;
}

void diag_next_word(void) {
    word++;
}

// Appends " s=" and the 27 scores to line at len; returns the new length
static int append_scores(char *line, int len, const int16_t scores[]) {
    len += snprintf(line + len, LINE_SIZE - len, " s=");
    for (int i = 0; i < N_SCORES; i++) {
        len += snprintf(line + len, LINE_SIZE - len, i ? ",%d" : "%d",
                        scores[i]);
    }
    return len;
}

static void print_scores(const char *record, int pos,
                         const int16_t scores[]) {
    char line[LINE_SIZE];
    int len = snprintf(line, sizeof line, "%s n=%lu pos=%d", record,
                       (unsigned long) word, pos);

    append_scores(line, len, scores);
    printf("%s\n", line);
}

void diag_boot(void) {
    printf("BOOT fpga_clk_mhz=%d spi_br=%d sck_khz=%lu mcu_hz=%lu\n",
           FPGA_CLK_MHZ, FPGA_SPI_BR,
           (unsigned long) ((SystemCoreClock / 1000u) >> (FPGA_SPI_BR + 1)),
           (unsigned long) SystemCoreClock);
}

void diag_load(int ok, uint32_t attempts, uint32_t mismatches, uint32_t ms) {
    printf("LOAD n=%lu ok=%d attempts=%lu mismatches=%lu ms=%lu\n",
           (unsigned long) word, ok, (unsigned long) attempts,
           (unsigned long) mismatches, (unsigned long) ms);
}

void diag_rng(int hw_rng) {
    printf("RNG n=%lu hw=%d\n", (unsigned long) word, hw_rng);
}

uint8_t diag_status(void) {
    uint8_t status = fpga_read_status();

    printf("STATUS n=%lu byte=%u lock_lost=%u reset=%u\n",
           (unsigned long) word, (unsigned) status,
           (unsigned) ((status & FPGA_STATUS_LOCK_LOST) != 0),
           (unsigned) ((status & FPGA_STATUS_RESET) != 0));
    return status;
}

int diag_refcheck(refcheck_t *result) {
    int16_t got[N_SCORES];
    int16_t first_got[N_SCORES];

    memset(result, 0, sizeof *result);
    result->first_pos = -1;
    for (int pos = 0; pos < REFCHECK_NTOKENS; pos++) {
        uint32_t bad = 0;

        fpga_run(refcheck_tokens[pos], (uint8_t) pos);
        int done = fpga_wait_done(DONE_TIMEOUT_US);
        fpga_read_scores(got);
        for (int i = 0; i < N_SCORES; i++) {
            bad += (got[i] != refcheck_scores[pos][i]);
        }
        if (!done) {
            result->timeouts++;
            bad = N_SCORES;
        }
        if (bad > 0) {
            result->bad_scores += bad;
            result->bad_positions++;
            if (result->first_pos < 0) {
                result->first_pos = pos;
                memcpy(first_got, got, sizeof got);
            }
        }
    }

    printf("REF n=%lu pass=%d bad_scores=%lu bad_positions=%lu "
           "timeouts=%lu first_pos=%d\n", (unsigned long) word,
           result->bad_positions == 0,
           (unsigned long) result->bad_scores,
           (unsigned long) result->bad_positions,
           (unsigned long) result->timeouts, result->first_pos);
    if (result->first_pos >= 0) {
        print_scores("REF_GOT", result->first_pos, first_got);
        print_scores("REF_EXP", result->first_pos,
                     refcheck_scores[result->first_pos]);
    }
    return result->bad_positions == 0;
}

void diag_step(const char *prefix, int pos, uint32_t random24,
               uint8_t token, const int16_t scores[27]) {
    char line[LINE_SIZE];
    int len = snprintf(line, sizeof line,
                       "STEP n=%lu prefix=%s pos=%d random24=%lu token=%u",
                       (unsigned long) word, prefix, pos,
                       (unsigned long) random24, (unsigned) token);

    append_scores(line, len, scores);
    printf("%s\n", line);
}

void diag_gen_fail(int code) {
    printf("GEN_FAIL n=%lu code=%d\n", (unsigned long) word, code);
}

void diag_timing(uint32_t word_us, int typed, int generated) {
    generate_timing_t timing;

    generate_timing(&timing);
    printf("TIME n=%lu runs=%lu min_us=%lu max_us=%lu total_us=%lu "
           "word_us=%lu typed=%d generated=%d\n", (unsigned long) word,
           (unsigned long) timing.runs, (unsigned long) timing.min_us,
           (unsigned long) timing.max_us, (unsigned long) timing.total_us,
           (unsigned long) word_us, typed, generated);
}
