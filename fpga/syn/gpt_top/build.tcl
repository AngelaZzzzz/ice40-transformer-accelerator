# build.tcl
#   gpt_top build: synthesis, map, place-and-route and bitstream for the
#   iCE40UP5K at a 48 MHz core clock, with fpga/constraints/gpt_top.pdc.
#   The environment variable GPT_BUILD selects the variant:
#     demo     (default) no preloads; the MCU loads the model at power-up
#     bringup  vector registers and text buffer preloaded from
#              bringup_vreg.mem and bringup_text.mem
#              (python tools/make_bringup.py) for the MCU bring-up test
#   Run from any directory with
#     radiantc fpga/syn/gpt_top/build.tcl
#   or, for the bring-up variant (bash; in PowerShell set $env:GPT_BUILD)
#     GPT_BUILD=bringup radiantc fpga/syn/gpt_top/build.tcl
#   Results (not committed) are in build/<variant>/impl_1/:
#     gpt_top_impl_1.bin  bitstream to program
#     gpt_top_impl_1.mrp  resource usage (8 DSP, 4 SPRAM expected)
#     gpt_top_impl_1.twr  timing report
#   The memory images in fpga/mem are copied next to the project so
#   $readmemh finds them.

if {[info exists ::env(GPT_BUILD)]} {
    set variant $::env(GPT_BUILD)
} else {
    set variant demo
}
if {$variant ni {demo bringup}} {
    error "GPT_BUILD must be demo or bringup, got '$variant'"
}

set here [file dirname [file normalize [info script]]]
set rtl  [file normalize [file join $here .. .. rtl]]
set mem  [file normalize [file join $here .. .. mem]]
set pdc  [file normalize [file join $here .. .. constraints gpt_top.pdc]]
set out  [file join $here build $variant]

file delete -force $out
file mkdir [file join $out impl_1]

set images {font.mem exp_lut.mem recip_lut.mem rsqrt_lut.mem}
if {$variant eq "bringup"} {
    # Copy of the top with the bring-up preloads as parameter defaults
    set f [open [file join $rtl gpt_top.sv] r]
    set src [read $f]
    close $f
    regsub {parameter VREG_INIT = ""} $src \
        {parameter VREG_INIT = "bringup_vreg.mem"} src
    regsub {parameter TEXT_INIT = ""} $src \
        {parameter TEXT_INIT = "bringup_text.mem"} src
    set top [file join $out gpt_top.sv]
    set f [open $top w]
    puts -nonewline $f $src
    close $f
    lappend images bringup_vreg.mem bringup_text.mem
} else {
    set top [file join $rtl gpt_top.sv]
}

# Memory images where synthesis looks for them
foreach m $images {
    file copy -force [file join $mem $m] $out
    file copy -force [file join $mem $m] [file join $out impl_1]
}

prj_create -name gpt_top -dir $out -impl impl_1 \
    -dev iCE40UP5K-SG48I -performance "High-Performance_1.2V" \
    -synthesis "lse"
prj_set_strategy_value -strategy Strategy1 par_place_iterator=3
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
