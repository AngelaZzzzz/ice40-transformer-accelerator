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
// expected layout (interface spec section 9): the title on row 0, the
// instructions on row 1, the sampling line on row 2, and on rows 3 to
// 14 the 12 visible lines of a
// simple terminal model, each cell's character and color (white or
// green). The scroll register must stay 0. The model keeps every line
// and the index of the first visible one, so a line that scrolled off
// stays gone when display_reopen moves the cursor back up.

#include <stdio.h>
#include <string.h>

#include "display.h"
#include "fpga.h"

#define COLS 40
#define ROWS 15
#define HEADER_ROWS 3
#define MAX_WORD 15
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
static const char usage[] = "Enter=name, Space=letter, Bksp=delete";
static char info[COLS + 1];    // expected sampling line, row 2

static char line_ch[MAX_LINES][COLS];
static char line_gen[MAX_LINES][COLS];
static int cur_line;    // line of the cursor
static int top;         // first visible line, on text row 0
static int cur_col;

static void model_reset(void) {
    memset(line_ch, ' ', sizeof line_ch);
    memset(line_gen, 0, sizeof line_gen);
    cur_line = 0;
    top = 0;
    cur_col = 0;
}

static void model_newline(void) {
    cur_line++;
    if (cur_line - top == TEXT_ROWS) {
        top++;
    }
    cur_col = 0;
}

static void model_putc(char c, int generated) {
    if (cur_col == COLS) {
        model_newline();
    }
    line_ch[cur_line][cur_col] = c;
    line_gen[cur_line][cur_col] = (char) (generated != 0);
    cur_col++;
}

static void model_backspace(void) {
    if (cur_col > 0) {
        cur_col--;
        line_ch[cur_line][cur_col] = ' ';
        line_gen[cur_line][cur_col] = 0;
    }
}

// From column 0, move to the end of the word on the line above, unless
// the cursor is on the first visible line
static int model_reopen(int max) {
    int len = COLS;

    if (cur_col != 0 || cur_line == top) {
        return -1;
    }
    cur_line--;
    while (len > 0 && line_ch[cur_line][len - 1] == ' ') {
        len--;
    }
    if (len > max) {
        len = max;
    }
    cur_col = len;
    return len;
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

// Reopen in both; the returned length, letters and colors must agree
// with the model's line
static int reopen_both(const char *what) {
    char letters[MAX_WORD];
    uint8_t generated[MAX_WORD];
    int got = display_reopen(letters, generated, MAX_WORD);
    int exp = model_reopen(MAX_WORD);

    if (got != exp) {
        errors++;
        printf("FAILED: %s: reopen returned %d, expected %d\n", what, got,
               exp);
        return exp;
    }
    for (int i = 0; i < got; i++) {
        if (letters[i] != line_ch[cur_line][i] ||
            generated[i] != (uint8_t) line_gen[cur_line][i]) {
            errors++;
            printf("FAILED: %s: reopened letter %d is '%c' %d, expected "
                   "'%c' %d\n", what, i, letters[i], generated[i],
                   line_ch[cur_line][i], line_gen[cur_line][i]);
            break;
        }
    }
    return got;
}

// Delete the whole word on the cursor line, one Backspace per letter
static void clear_word_both(void) {
    while (cur_col > 0) {
        backspace_both();
    }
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

// Compare the rendered screen with the header lines and the visible
// TEXT_ROWS lines of the model
static void check_screen(const char *what) {

    if (scroll_reg != 0) {
        errors++;
        printf("FAILED: %s: scroll %u\n", what, (unsigned) scroll_reg);
    }
    for (int c = 0; c < COLS; c++) {
        if (!check_cell(what, 0, c, header_char(title, c), 0) ||
            !check_cell(what, 1, c, header_char(usage, c), 0) ||
            !check_cell(what, 2, c, header_char(info, c), 0)) {
            return;
        }
    }
    for (int r = 0; r < TEXT_ROWS; r++) {
        int line = top + r;
        for (int c = 0; c < COLS; c++) {
            char exp_ch = line_ch[line][c];
            int exp_gen = line_gen[line][c];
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
    check_screen("init");

    // Sampling line on row 2: written in place, clipped to 40 columns
    display_info("l 26% | l 26 i 26 e 12 a 08 y 07");
    snprintf(info, sizeof info, "%s", "l 26% | l 26 i 26 e 12 a 08 y 07");
    check_screen("sampling line");
    display_info("0123456789012345678901234567890123456789overflow");
    snprintf(info, sizeof info, "%s",
             "0123456789012345678901234567890123456789");
    check_screen("long sampling line");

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

    // Backspace across lines: from column 0, reopen the word above with
    // its colors, delete green and white letters alike, and type on it
    if (reopen_both("reopen zoey") != 4) {
        errors++;
        printf("FAILED: reopen of \"zoey\" did not return 4\n");
    }
    check_screen("reopen zoey");
    backspace_both();
    backspace_both();           // "zo", both green
    check_screen("delete generated letters");
    puts_both("a", 0);
    if (reopen_both("reopen mid-word") != -1) {
        errors++;
        printf("FAILED: reopen succeeded away from column 0\n");
    }
    enter("");
    check_screen("enter after reopen");
    reopen_both("reopen mixed colors");
    check_screen("reopen zoa");

    // Climb to the top text row, deleting each word, then stop
    for (int k = 0; k < 3; k++) {
        clear_word_both();
        reopen_both("climb");
        check_screen("climb");
    }
    clear_word_both();
    if (reopen_both("reopen at the top row") != -1) {
        errors++;
        printf("FAILED: reopen succeeded on the top text row\n");
    }
    check_screen("top row");
    puts_both("em", 0);
    enter("ma");
    check_screen("enter on the top row");

    // Fill past the bottom: the text rows scroll one row per line, many
    // times, while the header stays
    for (int i = 0; i < 1000; i++) {
        snprintf(text, sizeof text, "line %d", i);
        puts_both(text, i & 1);
        newline_both();
        check_screen("scrolling");
    }
    // After scrolling, reopening climbs only through the visible rows:
    // the lines that scrolled off are gone
    for (int k = 0; k < TEXT_ROWS - 1; k++) {
        if (reopen_both("climb after scrolling") < 0) {
            errors++;
            printf("FAILED: reopen stopped early after scrolling\n");
            break;
        }
        clear_word_both();
        check_screen("climb after scrolling");
    }
    if (reopen_both("reopen above the visible rows") != -1) {
        errors++;
        printf("FAILED: reopen reached a scrolled-off line\n");
    }
    check_screen("top after scrolling");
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
           cur_line + 1, (unsigned) scroll_reg);
    if (errors == 0) {
        printf("TEST PASSED\n");
    } else {
        printf("TEST FAILED\n");
    }
    return errors != 0;
}
