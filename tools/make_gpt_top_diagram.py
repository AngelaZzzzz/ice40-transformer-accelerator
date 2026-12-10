"""Draw the gpt_top block diagram for the website.

Run from the repository root:
    python tools/make_gpt_top_diagram.py
Writes website/images/gpt_top_block_diagram.png. Instance names, module
names, ports and nets follow fpga/rtl/gpt_top.sv.
"""

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import Rectangle

OUT = "website/images/gpt_top_block_diagram.png"
LW = 0.9          # block borders and ordinary nets
THICK = 2.2       # buses wider than 16 bits
GRAY = "#555555"

fig, ax = plt.subplots(figsize=(20.6, 11.8))
ax.set_xlim(-110, 2070)
ax.set_ylim(1160, 15)
ax.axis("off")


def rect(x, y, w, h, lw=LW, ls="-", z=2, fill=True):
    ax.add_patch(Rectangle((x, y), w, h, fill=fill, fc="white", ec="black",
                           lw=lw, ls=ls, zorder=z))


def txt(x, y, s, size=6.5, ha="left", va="center", rot=0, bold=False,
        italic=False, color="black"):
    ax.text(x, y, s, fontsize=size, ha=ha, va=va, rotation=rot,
            fontweight="bold" if bold else "normal",
            fontstyle="italic" if italic else "normal", color=color,
            zorder=6, linespacing=1.25)


def text_width(s, size, bold=False):
    """Width of a text label in data units, as rendered."""
    t = ax.text(0, 0, s, fontsize=size,
                fontweight="bold" if bold else "normal")
    bb = t.get_window_extent(fig.canvas.get_renderer())
    t.remove()
    x0 = ax.transData.inverted().transform((bb.x0, 0))[0]
    x1 = ax.transData.inverted().transform((bb.x1, 0))[0]
    return x1 - x0


def block(x, y, w, h, inst, module, res="", hard=False, notes=(),
          notes_y=None):
    """Instance name above, module name in a tab, resource note at right."""
    rect(x, y, w, h)
    if hard:
        rect(x + 3, y + 3, w - 6, h - 6, z=3, fill=False)
    tab_w = text_width(module, 7.5, bold=True) + 12
    rect(x, y, tab_w, 18, z=4)
    txt(x + 6, y + 9.5, module, size=7.5, bold=True)
    txt(x, y - 8, inst)
    if res:
        txt(x + w, y - 8, res, ha="right", italic=True, color=GRAY)
    ny = y + 34 if notes_y is None else notes_y
    for i, line in enumerate(notes):
        txt(x + 10, ny + 13 * i, line, size=6.2, color="#222222")


def port(x, y, name, side):
    """Port name just inside a block edge at (x, y)."""
    if side == "L":
        txt(x + 5, y, name, size=6.2)
    elif side == "R":
        txt(x - 5, y, name, size=6.2, ha="right")
    elif side == "T":
        txt(x, y + 5, name, size=6.2, ha="center", va="top", rot=90)
    else:
        txt(x, y - 5, name, size=6.2, ha="center", va="bottom", rot=90)


def wire(points, thick=False, arrow=True, both=False):
    lw = THICK if thick else LW
    xs = [p[0] for p in points]
    ys = [p[1] for p in points]
    ax.plot(xs, ys, color="black", lw=lw, zorder=5, solid_capstyle="butt",
            solid_joinstyle="miter")
    head = dict(arrowstyle="-|>", color="black", lw=lw, shrinkA=0,
                shrinkB=0, mutation_scale=7 if not thick else 10)
    if arrow:
        ax.annotate("", xy=points[-1], xytext=points[-2], zorder=5,
                    arrowprops=head)
    if both:
        ax.annotate("", xy=points[0], xytext=points[1], zorder=5,
                    arrowprops=head)


def dot(x, y):
    ax.plot([x], [y], marker="o", ms=3.2, color="black", zorder=6)


# --- Frame and domains ----------------------------------------------------
txt(40, 28, "Transformer text-generation accelerator: iCE40UP5K top-level "
    "block diagram", size=10, bold=True)
rect(40, 45, 1920, 1100, lw=1.2, z=1, fill=False)
rect(40, 45, 110, 30, z=4)
txt(50, 61, "gpt_top", size=10, bold=True)
ax.plot([1465, 1465], [70, 1145], color="black", lw=LW, ls=(0, (5, 4)),
        zorder=1)
txt(1455, 1134, "core clock domain: clk = 48 MHz (HSOSC)", ha="right",
    italic=True)
txt(1475, 1134, "pixel clock domain: pix_clk = 25.125 MHz (PLL_B)",
    italic=True)

# --- Clock and reset (core) ----------------------------------------------
block(100, 125, 180, 80, "hf_osc", "HSOSC", "HSOSC 1/1", hard=True)
for y, name in ((158, "CLKHFPU"), (185, "CLKHFEN")):
    port(100, y, name, "L")
    wire([(78, y), (100, y)], arrow=False)
    txt(74, y, "1'b1", ha="right")
port(280, 170, "CLKHF", "R")
wire([(280, 170), (345, 170)])
txt(350, 170, "clk (every core-domain block)", italic=True)

block(100, 245, 180, 60, "reset", "reset_gen",
      notes=["power-on hold + button"], notes_y=295)
port(100, 272, "rst_n_async", "L")
wire([(-100, 272), (100, 272)])
txt(-98, 264, "rst_n (P43)")
port(280, 272, "rst", "R")
wire([(280, 272), (345, 272)])
txt(350, 272, "rst (every core-domain block)", italic=True)

# --- SPI ------------------------------------------------------------------
block(150, 365, 190, 170, "spi", "spi_slave")
for y, name, pin in ((395, "sck", "sck (P26 - PA5)"),
                     (425, "mosi", "mosi (P10 - PB5)"),
                     (455, "cs_n", "cs_n (P13 - PA11)")):
    port(150, y, name, "L")
    wire([(-100, y), (150, y)])
    txt(-98, y - 8, pin)
port(150, 505, "miso", "L")
wire([(150, 505), (-100, 505)])
txt(-98, 497, "miso (P12 - PB4)")

block(440, 340, 230, 260, "decoder", "cmd_decoder",
      notes=["WRITE_SPRAM  READ_SPRAM", "WRITE_PROG  RUN  READ_SCORES",
             "WRITE_CHAR  SCROLL"], notes_y=524)
for y, name, net, into in ((395, "rx_byte", "rx_byte[7:0]", True),
                           (425, "rx_valid", "rx_valid", True),
                           (455, "cs_active, cs_start", "", True),
                           (505, "tx_byte", "tx_byte[7:0]", False)):
    if name != "cs_active, cs_start":
        port(340, y, name, "R")
        port(440, y, name, "L")
    else:
        port(340, y, "cs_*", "R")
        port(440, y, "cs_*", "L")
        net = "cs_active/start"
    wire([(340, y), (440, y)] if into else [(440, y), (340, y)])
    txt(390, y - 8, net, ha="center", size=5.8)

# --- Sequencer and program memory ----------------------------------------
block(760, 95, 240, 235, "seq", "sequencer",
      notes=["program counter, decode,", "one-cycle start, wait for",
             "unit_done; HALT sets done"], notes_y=268)
block(1100, 105, 220, 135, "pmem", "prog_mem", "EBR x3",
      notes=["256 x 48 b"], notes_y=225)

port(760, 175, "busy", "L")
wire([(760, 175), (625, 175), (625, 340)])
port(625, 340, "busy", "T")
port(670, 370, "run", "R")
port(760, 205, "run", "L")
wire([(670, 370), (700, 370), (700, 205), (760, 205)])
port(670, 395, "run_letter, run_pos", "R")
port(760, 232, "run_letter, run_pos", "L")
wire([(670, 395), (722, 395), (722, 232), (760, 232)])
txt(734, 318, "[4:0], [3:0]", size=5.8, rot=90, va="center", ha="left")

port(870, 95, "done_flag", "T")
wire([(870, 95), (870, 84), (-100, 84)])
txt(-98, 76, "done (P27 - PA6)")

port(1000, 150, "pm_raddr", "R")
port(1100, 150, "raddr", "L")
wire([(1000, 150), (1100, 150)])
txt(1050, 142, "[7:0]", ha="center", size=5.8)
port(1000, 205, "pm_rdata", "R")
port(1100, 205, "rdata", "L")
wire([(1100, 205), (1000, 205)], thick=True)
txt(1050, 195, "[47:0]", ha="center", size=5.8)

port(590, 340, "pm_*", "T")
port(1215, 105, "we, waddr, wdata", "T")
wire([(590, 340), (590, 68), (1215, 68), (1215, 105)], thick=True)
txt(890, 58, "pm_we, pm_waddr[7:0], pm_wdata[47:0]", ha="center")

port(935, 330, "instr ...", "B")
port(975, 330, "unit_done", "B")
wire([(935, 330), (935, 390)], thick=True)
wire([(975, 390), (975, 330)])
txt(990, 352, "to every unit: instr[47:0], letter[4:0], pos[3:0], start", )
txt(990, 367, "unit_done = OR of the five units' done pulses")

# --- Execution units ------------------------------------------------------
rect(720, 390, 730, 400, ls=(0, (5, 4)), z=1, fill=False)
txt(730, 402, "execution units", italic=True,
    size=6)

block(760, 440, 280, 330, "matvec", "matvec_engine", "sysDSP 8/8",
      notes=["8 rows in parallel,", "1 shared activation per cycle"],
      notes_y=476)
for i in range(8):
    lx = 775 + 66 * (i % 4)
    ly = 520 + 56 * (i // 4)
    rect(lx, ly, 58, 46, z=3)
    rect(lx + 3, ly + 3, 52, 40, z=4, fill=False)
    txt(lx + 29, ly + 17, f"lane{i}", ha="center", size=6)
    txt(lx + 29, ly + 30, "MAC16", ha="center", size=6)
rect(775, 680, 256, 60, z=3)
rect(775, 680, text_width("requant", 7.5, bold=True) + 12, 18, z=4)
txt(781, 689.5, "requant", size=7.5, bold=True)
txt(785, 712, "round, shift, saturate to 16 or 8 bits", size=6.2)
txt(785, 726, "4 stages, one row per cycle", size=6.2)
wire([(903, 622), (903, 680)], thick=True)
txt(910, 652, "acc[31:0]", size=5.8)

UNITS = [
    (440, 60, "vec", "vecop", ["EMBED VADD VRELU"]),
    (520, 60, "kv", "kv_store", ["KVSTORE"]),
    (600, 70, "rmsnorm", "rmsnorm_unit", ["RMSNORM"]),
    (690, 70, "softmax", "softmax_unit", ["SOFTMAX"]),
]
TRUNK_X = 1075
for y, h, inst, module, notes in UNITS:
    block(1100, y, 140, h, inst, module, notes=notes, notes_y=y + h - 12)
    wire([(1100, y + 30), (TRUNK_X, y + 30)], arrow=False)
    dot(TRUNK_X, y + 30)
port(1040, 500, "shared", "R")
wire([(1040, 500), (TRUNK_X, 500)], arrow=False)
dot(TRUNK_X, 500)
txt(1062, 655, "shared ports, ORed in gpt_top", rot=90, ha="center",
    va="center", italic=True)

block(1290, 610, 140, 150, "*_rom (3 instances)", "lut_rom",
      notes=["3 x (256 x 16 b)", "EBR x3"], notes_y=690)
wire([(1240, 655), (1290, 655)], both=True)
port(1290, 655, "rsqrt", "L")
wire([(1240, 745), (1290, 745)], both=True)
port(1290, 745, "exp, recip", "L")

# Lane 0 borrow
L0_X = 1264
wire([(1240, 618), (L0_X, 618)], arrow=False)
wire([(1240, 708), (L0_X, 708), (L0_X, 418), (915, 418), (915, 440)],
     thick=False, both=False)
dot(L0_X, 618)
port(915, 440, "l0_*", "T")
txt(1258, 410, "lane 0 borrow: l0_req, l0_a, l0_b, l0_en, l0_clr; "
    "l0_acc[31:0]", size=5.8, ha="right")

# --- Memories (core) ------------------------------------------------------
block(760, 860, 290, 180, "spram", "spram_mem", "SPRAM 4/4",
      notes=["weights: 12,928 words", "K/V cache: 512 words",
             "13,440 of 16,384 x 64 b (82%)"],
      notes_y=890)
for i, bits in enumerate(("[15:0]", "[31:16]", "[47:32]", "[63:48]")):
    bx = 772 + 68 * i
    rect(bx, 975, 62, 50, z=3)
    rect(bx + 3, 978, 56, 44, z=4, fill=False)
    txt(bx + 31, 993, "SP256K", ha="center", size=6)
    txt(bx + 31, 1007, bits, ha="center", size=6)
block(1090, 860, 150, 150, "vregs", "vreg_file",
      notes=["EBR x8", "1,024 x 16 b", "x, xn, q, k, v,", "a, s, t, h",
             "2 read ports, 1 write"], notes_y=915)
block(1270, 860, 150, 150, "scores", "score_buf",
      notes=["EBR x1", "32 x 16 b", "27 scores"], notes_y=925)

BAR_Y = 822
wire([(TRUNK_X, 470), (TRUNK_X, BAR_Y)], thick=True, arrow=False)
wire([(950, BAR_Y), (1390, BAR_Y)], thick=True, arrow=False)
wire([(950, BAR_Y), (950, 860)], thick=True)
wire([(1200, BAR_Y), (1200, 860)], thick=True)
wire([(1390, BAR_Y), (1390, 860)], thick=True)
port(950, 860, "core", "T")
port(1200, 860, "ports", "T")
port(1390, 860, "write", "T")
txt(940, 800, "core_re, core_we, core_addr[13:0],", ha="right", size=5.8)
txt(940, 812, "core_wdata[63:0], core_bytemask[7:0];", ha="right",
    size=5.8)
txt(940, 824, "sp_rdata[63:0] back to the units", ha="right", size=5.8)
txt(1085, 800, "ra_addr[9:0], rb_addr[9:0], w_en, w_addr[9:0],", size=5.8)
txt(1085, 811, "w_data[15:0]; ra_data[15:0], rb_data[15:0] back",
    size=5.8)
txt(1295, 838, "sb_we, sb_waddr, sb_wdata", size=5.8, ha="center")

# cmd_decoder to the memories
port(480, 600, "spi_*", "B")
wire([(480, 600), (480, 950), (760, 950)], thick=True, both=True)
port(760, 950, "spi", "L")
txt(466, 770, "spi_re, spi_we, spi_addr[13:0], spi_wdata[63:0]; "
    "sp_rdata[63:0]", rot=90, ha="center", va="center", size=5.8)

port(530, 600, "sb_*", "B")
port(1345, 1010, "read", "B")
wire([(530, 600), (530, 1070), (1345, 1070), (1345, 1010)], both=True)
txt(900, 1063, "sb_raddr[4:0], sb_rdata[15:0]", ha="center", size=5.8)

port(580, 600, "tb_*", "B")
wire([(580, 600), (580, 1095), (1580, 1095), (1580, 1030)])
txt(900, 1088, "tb_we, tb_addr[9:0], tb_data[7:0]", ha="center", size=5.8)

port(630, 600, "scroll_*", "B")
wire([(630, 600), (630, 1120), (1875, 1120), (1875, 1020)])
txt(900, 1113, "scroll_we, scroll_data[3:0]", ha="center", size=5.8)

# --- Pixel clock domain ---------------------------------------------------
block(1605, 125, 220, 80, "pll", "vga_pll", "PLL 1/1", hard=True,
      notes=["PLL_B: 12 MHz x 67 / 32"], notes_y=192)
port(1605, 165, "ref_clk", "L")
wire([(1490, 165), (1605, 165)])
txt(1492, 157, "clk_12m (P20)")
port(1825, 165, "pix_clk", "R")
wire([(1825, 165), (1855, 165)])
txt(1860, 159, "pix_clk (pixel", italic=True)
txt(1860, 171, "domain)", italic=True)

block(1520, 270, 260, 110, "timing", "vga_timing",
      notes=["800 x 525 total,", "640 x 480 visible"], notes_y=305)
block(1520, 450, 260, 280, "renderer", "text_renderer",
      notes=["40 x 15 cells,", "8 x 16 glyphs at 2x;", "white = typed,",
             "green = generated"], notes_y=570)
for x, name, width in ((1655, "hcount", "[9:0]"), (1683, "vcount", "[9:0]"),
                       (1711, "hsync", ""), (1739, "vsync", ""),
                       (1767, "blank", "")):
    port(x, 380, name, "B")
    port(x, 450, name, "T")
    wire([(x, 380), (x, 450)])
txt(1647, 415, "[9:0]", ha="right", size=5.8)

for y, name, pin in ((515, "vga_hs", "vga_hs (P44)"),
                     (540, "vga_vs", "vga_vs (P45)"),
                     (565, "vga_r", "vga_r (P46)"),
                     (590, "vga_g", "vga_g (P47)"),
                     (615, "vga_b", "vga_b (P48)")):
    port(1780, y, name, "R")
    wire([(1780, y), (2040, y)])
    txt(1975, y - 8, pin)
txt(1975, 630, "R, G, B through", size=5.8, color=GRAY, italic=True)
txt(1975, 641, "270 ohm", size=5.8, color=GRAY, italic=True)

block(1500, 900, 170, 130, "tbuf", "text_buffer",
      notes=["EBR x2", "wclk = clk", "rclk = pix_clk", "{color, char[6:0]}"],
      notes_y=945)
port(1618, 730, "tb_raddr", "B")
port(1645, 730, "tb_rdata", "B")
port(1618, 900, "raddr", "T")
port(1645, 900, "rdata", "T")
wire([(1618, 730), (1618, 900)])
wire([(1645, 900), (1645, 730)])
txt(1612, 765, "[9:0]", ha="right", size=5.8)
txt(1651, 765, "[7:0]", size=5.8)
port(1580, 1030, "write", "B")

block(1660, 800, 160, 95, "font", "font_rom",
      notes=["EBR x4", "128 glyphs x", "16 rows x 8 b"], notes_y=850)
port(1750, 730, "font_addr", "B")
port(1772, 730, "font_data", "B")
port(1750, 800, "addr", "T")
port(1772, 800, "data", "T")
wire([(1750, 730), (1750, 800)])
wire([(1772, 800), (1772, 730)])
txt(1744, 765, "[10:0]", ha="right", size=5.8)
txt(1778, 765, "[7:0]", size=5.8)

block(1800, 920, 150, 100, "scroll_sync", "scroll_cdc",
      notes=["2-FF synchronizer,", "loads in vertical blank"],
      notes_y=985)
port(1920, 920, "q", "T")
port(1875, 1020, "d", "B")
port(1780, 655, "scroll", "R")
wire([(1920, 920), (1920, 655), (1780, 655)])
txt(1914, 800, "scroll[3:0]", size=5.8, ha="right")

# --- Resources and legend -------------------------------------------------
rect(70, 640, 380, 480, z=2)
txt(85, 660, "Hard blocks used", size=7.5, bold=True)
ROWS = [
    ("sysDSP (MAC16)", "8 / 8"),
    ("SPRAM (256 kb)", "4 / 4"),
    ("EBR (4 kb)", "21 / 30"),
    ("PLL", "1 / 1"),
    ("HSOSC", "1 / 1"),
    ("I/O pins", "12"),
]
for i, (name, used) in enumerate(ROWS):
    txt(85, 684 + 19 * i, name)
    txt(330, 684 + 19 * i, used, ha="right")
txt(85, 806, "EBR: vregs 8, font 4, prog 3, lut 3, text buffer 2,",
    size=5.8)
txt(85, 818, "scores 1. SPRAM is 82% full.", size=5.8)

txt(85, 850, "Legend", size=7.5, bold=True)
rect(85, 868, 30, 16, z=3)
rect(88, 871, 24, 10, z=4, fill=False)
txt(125, 876, "double border: hard IP primitive")
ax.plot([85, 115], [900, 900], color="black", lw=THICK, zorder=5)
txt(125, 900, "thick line: bus wider than 16 bits")
ax.plot([85, 115], [922, 922], color="black", lw=LW, ls=(0, (5, 4)),
        zorder=5)
txt(125, 922, "dashed: clock-domain boundary or unit group")
dot(100, 944)
txt(125, 944, "dot: connected nets")
txt(85, 966, "gray italic: resources the block uses", italic=True,
    color=GRAY)
txt(85, 1000, "Every core-domain block is clocked by clk and reset by rst;",
    size=5.8)
txt(85, 1012, "every pixel-domain block is clocked by pix_clk, with a reset",
    size=5.8)
txt(85, 1024, "that pix_rst_sync brings over from rst. Pin labels give the",
    size=5.8)
txt(85, 1036, "FPGA pin, then the MCU pin it connects to.", size=5.8)
txt(85, 1060, "Each unit drives its shared-port outputs to 0 when it is",
    size=5.8)
txt(85, 1072, "idle, and gpt_top ORs them into one bus per memory port.",
    size=5.8)

fig.savefig(OUT, dpi=170, bbox_inches="tight", facecolor="white",
            pad_inches=0.1)
print("wrote", OUT)
