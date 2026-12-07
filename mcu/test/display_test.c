// display_test.c
// Host-side test of display.c against a model of the FPGA text buffer.
// Build and run from the repository root:
//   gcc -std=c99 -Wall -Wextra -I mcu/src mcu/test/display_test.c
//       mcu/src/display.c -o display_test && ./display_test
//
// fpga_write_chars and fpga_scroll are replaced by a 1,024-cell buffer
// and a scroll register that behave as interface spec sections 7 and 8
// describe (auto-increment cell index, scroll 0 to 14). The screen is
// rebuilt from them the way text_renderer shows it and compared with the
// expected layout (interface spec section 9): the title or status line on
// row 0, the instructions on row 1, and on rows 2 to 14 the last 13 lines
// of a simple terminal model, each cell's character and color (white or
// green). The scroll register must stay 0.

#include <stdio.h>
#include <string.h>

#include "display.h"
#include "fpga.h"

#define COLS 40
#define ROWS 15
#define HEADER_ROWS 2
#define TEXT_ROWS (ROWS - HEADER_ROWS)
#define CELLS 1024
#define MAX_LINES 2000

static int errors;

// ---------------------------------------------------------------------------
// FPGA model
// ---------------------------------------------------------------------------

static uint8_t text_buf[CELLS];
static uint8_t scroll_reg;
static int n_writes;

void fpga_write_chars(uint16_t cell, const uint8_t *bytes, int n) {
    if (n < 1 || cell + n > ROWS * COLS) {
        errors++;
        printf("FAILED: write of %d cells at %u\n", n, (unsigned) cell);
        return;
    }
    memcpy(&text_buf[cell], bytes, (size_t) n);
    n_writes++;
}

void fpga_scroll(uint8_t offset) {
    if (offset >= ROWS) {
        errors++;
        printf("FAILED: scroll %u\n", (unsigned) offset);
    }
    scroll_reg = offset;
}

// ---------------------------------------------------------------------------
// Terminal model
// ---------------------------------------------------------------------------

static const char title[] = "iCE40 Transformer by A. Zheng & Z. Wood";
static char row0[COLS + 1];
static const char usage[] = "Type a prefix, Enter=complete, Bksp=edit";

static char line_ch[MAX_LINES][COLS];
static char line_gen[MAX_LINES][COLS];
static int n_lines;
static int cur_col;

static void model_reset(void) {
    memset(line_ch, ' ', sizeof line_ch);
    memset(line_gen, 0, sizeof line_gen);
    n_lines = 1;
    cur_col = 0;
}

static void model_newline(void) {
    n_lines++;
    cur_col = 0;
}

static void model_putc(char c, int generated) {
    if (cur_col == COLS) {
        model_newline();
    }
    line_ch[n_lines - 1][cur_col] = c;
    line_gen[n_lines - 1][cur_col] = (char) (generated != 0);
    cur_col++;
}

static void model_backspace(void) {
    if (cur_col > 0) {
        cur_col--;
        line_ch[n_lines - 1][cur_col] = ' ';
        line_gen[n_lines - 1][cur_col] = 0;
    }
}

// Both at once
static void putc_both(char c, int generated) {
    display_putc(c, generated);
    model_putc(c, generated);
}

static void puts_both(const char *s, int generated) {
    for (; *s; s++) {
        putc_both(*s, generated);
    }
}

static void newline_both(void) {
    display_newline();
    model_newline();
}

static void backspace_both(void) {
    display_backspace();
    model_backspace();
}

// ---------------------------------------------------------------------------
// Checks
// ---------------------------------------------------------------------------

static int check_cell(const char *what, int r, int c, char exp_ch,
                      int exp_gen) {
    uint8_t b = text_buf[((r + scroll_reg) % ROWS) * COLS + c];
    char ch = (char) (b & 0x7F);
    int gen = (b >> 7) & 1;

    // 0x00 and 0x20 both render blank; a blank's color is unseen
    if (ch == 0) {
        ch = ' ';
    }
    if (ch != exp_ch || (ch != ' ' && gen != exp_gen)) {
        errors++;
        if (errors <= 20) {
            printf("FAILED: %s: screen (%d,%d) is '%c' %s, "
                   "expected '%c' %s\n", what, r, c, ch,
                   gen ? "green" : "white", exp_ch,
                   exp_gen ? "green" : "white");
        }
        return 0;
    }
    return 1;
}

static char header_char(const char *line, int c) {
    return (c < (int) strlen(line)) ? line[c] : ' ';
}

// Compare the rendered screen with the header lines and the last
// TEXT_ROWS lines of the model
static void check_screen(const char *what) {
    int first = (n_lines > TEXT_ROWS) ? n_lines - TEXT_ROWS : 0;

    if (scroll_reg != 0) {
        errors++;
        printf("FAILED: %s: scroll %u\n", what, (unsigned) scroll_reg);
    }
    for (int c = 0; c < COLS; c++) {
        if (!check_cell(what, 0, c, header_char(row0, c), 0) ||
            !check_cell(what, 1, c, header_char(usage, c), 0)) {
            return;
        }
    }
    for (int r = 0; r < TEXT_ROWS; r++) {
        int line = first + r;
        for (int c = 0; c < COLS; c++) {
            char exp_ch = (line < n_lines) ? line_ch[line][c] : ' ';
            int exp_gen = (line < n_lines) ? line_gen[line][c] : 0;
            if (!check_cell(what, HEADER_ROWS + r, c, exp_ch, exp_gen)) {
                return;
            }
        }
    }
}

// The app's Enter sequence (main.c): the generated word in green after
// the typed prefix on the same line, then a new, empty input line
static void enter(const char *word) {
    puts_both(word, 1);
    newline_both();
}

int main(void) {
    char text[COLS + 1];

    // Power-up contents are replaced by the header and a blank
    // screen at scroll 0
    memset(text_buf, 'x', sizeof text_buf);
    scroll_reg = 7;
    display_init();
    model_reset();
    snprintf(row0, sizeof row0, "%s", title);
    check_screen("init");

    // Status line: replaces the title, clipped to 40 columns
    display_status("48MHz ref PASS 0/1 lock 0 rst 0");
    snprintf(row0, sizeof row0, "%s", "48MHz ref PASS 0/1 lock 0 rst 0");
    check_screen("status");
    display_status("0123456789012345678901234567890123456789overflow");
    snprintf(row0, sizeof row0, "%s",
             "0123456789012345678901234567890123456789");
    check_screen("long status");

    // Typing and backspace
    puts_both("emx", 0);
    check_screen("typing");
    backspace_both();
    check_screen("backspace");
    backspace_both();
    backspace_both();
    backspace_both();   // at column 0: nothing happens
    check_screen("backspace at column 0");
    puts_both("em", 0);

    // Enter: "emily" with "ily" green on the typed line, then an empty
    // input line
    enter("ily");
    check_screen("enter");
    puts_both("ja", 0);
    enter("xon");
    puts_both("ja", 0);
    enter("");                  // empty generated word
    enter("zoey");              // empty prefix
    check_screen("enters");

    // Fill past the bottom: the text rows scroll one row per line, many
    // times, while the header stays
    for (int i = 0; i < 1000; i++) {
        snprintf(text, sizeof text, "line %d", i);
        puts_both(text, i & 1);
        newline_both();
        check_screen("scrolling");
    }
    puts_both("kri", 0);
    enter("sten");
    check_screen("enter after scrolling");

    // A line longer than 40 cells wraps onto the next row
    for (int i = 0; i < 95; i++) {
        putc_both((char) ('a' + i % 26), i >= 50);
    }
    check_screen("wrap");
    backspace_both();
    check_screen("backspace after wrap");

    printf("display: %d SPI writes, %d lines, scroll %u\n", n_writes,
           n_lines, (unsigned) scroll_reg);
    if (errors == 0) {
        printf("TEST PASSED\n");
    } else {
        printf("TEST FAILED\n");
    }
    return errors != 0;
}
