// display.c
// VGA text display control through the FPGA text buffer
//
// Interface spec sections 8 and 9. The screen is 40 x 15 cells; a cell
// byte is {color, char[6:0]} with color 1 = generated (green). Rows 0 to
// 2 are the header: the title, the instructions, and the sampling line
// (display_info, blank until the first sample); rows 3 to 14 hold the
// typed and generated text. The hardware scroll register stays at 0 so the
// header never moves: once the cursor is on the last row, a new line
// shifts an MCU-side copy of the text rows up by one and rewrites them in
// one WRITE_CHAR command. That copy is also the record display_reopen reads
// back: the word on the row above, with each letter's color. Rows that
// scrolled off are gone, and the header rows are never touched.

#include "display.h"

#include <stdint.h>
#include <string.h>

#include "fpga.h"

#define COLS 40
#define ROWS 15
#define HEADER_ROWS 3
#define TEXT_ROWS (ROWS - HEADER_ROWS)
#define TITLE_ROW 0
#define USAGE_ROW 1
#define INFO_ROW 2
#define BLANK ((uint8_t) ' ')
#define GENERATED 0x80u

static const char title[] = "iCE40 Transformer by A. Zheng & Z. Wood";
static const char usage[] = "Enter=name, Space=letter, Bksp=delete";

static uint8_t text[TEXT_ROWS][COLS];   // cells of the text rows
static int row;                         // text row of the cursor
static int col;                         // cursor column, 0 to COLS

// Text-buffer cell of text row r, column c
static uint16_t cell(int r, int c) {
    return (uint16_t) ((HEADER_ROWS + r) * COLS + c);
}

// Header row in white, clipped or padded to COLS cells
static void write_header(int screen_row, const char *line) {
    uint8_t cells[COLS];
    int i = 0;

    for (; i < COLS && line[i] != '\0'; i++) {
        cells[i] = (uint8_t) ((uint8_t) line[i] & 0x7Fu);
    }
    for (; i < COLS; i++) {
        cells[i] = BLANK;
    }
    fpga_write_chars((uint16_t) (screen_row * COLS), cells, COLS);
}

static void write_text_rows(void) {
    fpga_write_chars(cell(0, 0), &text[0][0], TEXT_ROWS * COLS);
}

void display_init(void) {
    fpga_scroll(0);
    memset(text, BLANK, sizeof text);
    write_header(TITLE_ROW, title);
    write_header(USAGE_ROW, usage);
    write_header(INFO_ROW, "");
    write_text_rows();
    row = 0;
    col = 0;
}

void display_info(const char *line) {
    write_header(INFO_ROW, line);
}

void display_putc(char c, int generated) {
    uint8_t b = (uint8_t) ((uint8_t) c & 0x7Fu);

    if (generated) {
        b |= GENERATED;
    }
    if (col == COLS) {
        display_newline();
    }
    text[row][col] = b;
    fpga_write_chars(cell(row, col), &b, 1);
    col++;
}

void display_backspace(void) {
    if (col == 0) {
        return;
    }
    col--;
    text[row][col] = BLANK;
    fpga_write_chars(cell(row, col), &text[row][col], 1);
}

int display_reopen(char *letters, uint8_t *generated, int max) {
    int len = COLS;

    if (col != 0 || row == 0) {
        return -1;
    }
    row--;
    while (len > 0 && (text[row][len - 1] & 0x7Fu) == BLANK) {
        len--;
    }
    if (len > max) {
        len = max;
    }
    for (int i = 0; i < len; i++) {
        letters[i] = (char) (text[row][i] & 0x7Fu);
        generated[i] = (uint8_t) ((text[row][i] & GENERATED) != 0);
    }
    col = len;
    return len;
}

void display_newline(void) {
    if (row < TEXT_ROWS - 1) {
        row++;
    } else {
        memmove(text[0], text[1], (TEXT_ROWS - 1) * COLS);
        memset(text[TEXT_ROWS - 1], BLANK, COLS);
        write_text_rows();
    }
    col = 0;
}
