# Source from a DC session with the same technology-library setup as the fabric.
# Set operator to io or mo before sourcing. Then use the normal timing/compile
# and reporting flow. This file deliberately does not choose a clock period.
if {![info exists operator] || $operator ni {io mo}} {
    error {Set operator to io or mo before sourcing read.tcl}
}
set operator_dir [file join [file dirname [file normalize [info script]]] $operator]
set operator_top [dict get {io mkStandaloneIO mo mkStandaloneMO} $operator]
set operator_list [open [file join $operator_dir files.f] r]
set operator_files {}
foreach name [split [read $operator_list] "\n"] {
    if {[string trim $name] ne ""} {lappend operator_files [file join $operator_dir $name]}
}
close $operator_list
analyze -format verilog $operator_files
elaborate $operator_top
current_design $operator_top
link
check_design
