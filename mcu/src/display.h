// display.h
// VGA text display control through the FPGA text buffer

#ifndef DISPLAY_H
#define DISPLAY_H

#include <stdint.h>

void display_init(void);
void display_info(const char *line);
void display_putc(char c, int generated);
void display_backspace(void);
void display_newline(void);

// From column 0, moves the cursor to the end of the word on the text row
// above and copies its letters and colors (generated[i] = 1 for green) into
// letters and generated. Returns the word length, at most max (the cursor
// stops there too), or -1 with the cursor unchanged when it is not at
// column 0 or is on the top text row.
int display_reopen(char *letters, uint8_t *generated, int max);

#endif // DISPLAY_H
