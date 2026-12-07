# build.tcl
#   gpt_top build: synthesis, map, place-and-route and bitstream for the
#   iCE40UP5K with fpga/constraints/gpt_top.pdc. Two environment variables
#   select the build:
#     GPT_BUILD    demo (default): the text buffer shows the power-up
#                  screen from bringup_text.mem; the MCU loads the model
#                  bringup: the vector registers are also preloaded from
#                  bringup_vreg.mem, for the MCU bring-up test
#                  (both files from python tools/make_bringup.py)
#     GPT_CLK_MHZ  24 (default on the debug branch) or 48: core clock,
#                  from the HSOSC divider
#                  (CLKHF_DIV) with the matching clk period constraint;
#                  the MCU must be built with the same FPGA_CLK_MHZ
#   Run from any directory with
#     radiantc fpga/syn/gpt_top/build.tcl
#   or, for example (bash; in PowerShell set $env:GPT_CLK_MHZ)
#     GPT_CLK_MHZ=48 radiantc fpga/syn/gpt_top/build.tcl
#   Results (not committed) are in build/<variant>_<mhz>mhz/impl_1/:
#     gpt_top_impl_1.bin  bitstream to program
#     gpt_top_impl_1.mrp  resource usage (8 DSP, 4 SPRAM expected)
#     gpt_top_impl_1.twr  timing report
#   The memory images in fpga/mem are copied next to the project so
#   $readmemh finds them.

proc env_or {name default} {
    if {[info exists ::env($name)]} {
        return $::env($name)
    }
    return $default
}

proc set_default {src_name pattern replacement} {
    upvar $src_name src
    if {[regsub -- $pattern $src $replacement src] != 1} {
        error "pattern not found once: $pattern"
    }
}

set variant [env_or GPT_BUILD demo]
# debug branch: 24 MHz by default. The design is about 96% full and its
# extra status logic fails timing at 48 MHz; main builds at 48.
set mhz     [env_or GPT_CLK_MHZ 24]
if {$variant ni {demo bringup}} {
    error "GPT_BUILD must be demo or bringup, got '$variant'"
}
array set clkhf_div {48 0b00 24 0b01}
array set clk_period {48 20.833 24 41.667}
if {![info exists clkhf_div($mhz)]} {
    error "GPT_CLK_MHZ must be 48 or 24, got '$mhz'"
}

set here [file dirname [file normalize [info script]]]
set rtl  [file normalize [file join $here .. .. rtl]]
set mem  [file normalize [file join $here .. .. mem]]
set cons [file normalize [file join $here .. .. constraints gpt_top.pdc]]
set out  [file join $here build ${variant}_${mhz}mhz]

file delete -force $out
file mkdir [file join $out impl_1]

# Copy of the top with this build's parameter defaults
set f [open [file join $rtl gpt_top.sv] r]
set src [read $f]
close $f
set_default src {parameter TEXT_INIT = ""} \
    {parameter TEXT_INIT = "bringup_text.mem"}
set_default src {parameter CLKHF_DIV = "0b00"} \
    "parameter CLKHF_DIV = \"$clkhf_div($mhz)\""
set images {font.mem exp_lut.mem recip_lut.mem rsqrt_lut.mem
            bringup_text.mem}
if {$variant eq "bringup"} {
    set_default src {parameter VREG_INIT = ""} \
        {parameter VREG_INIT = "bringup_vreg.mem"}
    lappend images bringup_vreg.mem
}
set top [file join $out gpt_top.sv]
set f [open $top w]
puts -nonewline $f $src
close $f

# Copy of the constraints with this build's clk period
set f [open $cons r]
set src [read $f]
close $f
set_default src {-period 20\.833 \[get_nets clk\]} \
    "-period $clk_period($mhz) \[get_nets clk\]"
set pdc [file join $out gpt_top.pdc]
set f [open $pdc w]
puts -nonewline $f $src
close $f

# Memory images where synthesis looks for them
foreach m $images {
    file copy -force [file join $mem $m] $out
    file copy -force [file join $mem $m] [file join $out impl_1]
}

prj_create -name gpt_top -dir $out -impl impl_1 \
    -dev iCE40UP5K-SG48I -performance "High-Performance_1.2V" \
    -synthesis "lse"
prj_set_strategy_value -strategy Strategy1 par_place_iterator=15
prj_set_strategy_value -strategy Strategy1 partrce_endpoint_number=100

prj_add_source [file join $rtl gpt_pkg.sv]
foreach m {synchronizer reset_gen spi_slave cmd_decoder prog_mem
           sequencer rmsnorm_unit softmax_unit lut_rom} {
    prj_add_source [file join $rtl ctrl $m.sv]
}
foreach m {mac_lane requant matvec_engine vecop kv_store} {
    prj_add_source [file join $rtl exec $m.sv]
}
foreach m {spram_mem vreg_file score_buf} {
    prj_add_source [file join $rtl mem $m.sv]
}
foreach m {vga_pll vga_timing text_buffer font_rom scroll_cdc
           text_renderer} {
    prj_add_source [file join $rtl vga $m.sv]
}
prj_add_source $top
prj_add_source $pdc
prj_set_top_module gpt_top
prj_save

prj_run Synthesis -impl impl_1
prj_run Map -impl impl_1
prj_run PAR -impl impl_1
prj_run Export -impl impl_1
prj_close
