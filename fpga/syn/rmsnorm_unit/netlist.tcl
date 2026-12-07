# netlist.tcl
#   Synthesizes rmsnorm_unit alone with LSE (the synthesis tool of the
#   gpt_top build) and keeps its gate-level netlist, to simulate the
#   synthesized unit against rmsnorm_unit_tb. Synthesis only: the unit has
#   more ports than the package has pins, so there is no map or PAR.
#   Run in the Radiant Tcl console (forward slashes), for example
#     source C:/.../fpga/syn/rmsnorm_unit/netlist.tcl
#   Results (not committed) are in build/: rmsnorm_unit_netlist.v, the
#   netlist, and synthesis.log. The script prints the files synthesis
#   wrote, in case the netlist has another name.

set here [file dirname [file normalize [info script]]]
set rtl  [file normalize [file join $here .. .. rtl]]
set out  [file join $here build]

file delete -force $out
file mkdir $out

prj_create -name rmsnorm_unit -dir $out -impl impl_1 \
    -dev iCE40UP5K-SG48I -performance "High-Performance_1.2V" \
    -synthesis "lse"
prj_add_source [file join $rtl gpt_pkg.sv]
prj_add_source [file join $rtl ctrl rmsnorm_unit.sv]
prj_set_top_module rmsnorm_unit
prj_save

prj_run Synthesis -impl impl_1
prj_close

# Keep the netlist under a fixed name and list everything synthesis wrote
set impl [file join $out impl_1]
foreach f [glob -nocomplain -directory $impl *.vm *.v] {
    file copy -force $f [file join $out rmsnorm_unit_netlist.v]
}
foreach f [glob -nocomplain -directory $impl *.log *.srp] {
    file copy -force $f [file join $out synthesis.log]
}
puts "Files in $impl:"
foreach f [lsort [glob -nocomplain -directory $impl *]] {
    puts "  [file tail $f]  [file size $f] bytes"
}
if {[file exists [file join $out rmsnorm_unit_netlist.v]]} {
    puts "Netlist: [file join $out rmsnorm_unit_netlist.v]"
} else {
    puts "No .vm or .v netlist found; send the file list above"
}
