set handles {}
set names {}
sim cd sys
set units {}
foreach x [sim ls] {
 if {[regexp {^(pmu_units|io_units|compute_units|matmul_units)} [lindex $x 0]] && [lindex $x 1] eq "module"} {lappend units [lindex $x 0]}
}
foreach unit $units {
 sim cd $unit
 foreach x [sim ls] {
  set n [lindex $x 0]
  if {[lindex $x 1] eq "module with value" && [regexp {(internal_fifos_[0-9]+_[0-3]_rv|datapath_taken|datapath_completed|datapath_decision|datapath_consumed|datapath_acknowledged|input_fifos_[0-3]_rv|output_fifos_[0-3]_rv|relocated_location|configured$|datapath_state|instruction$|input_selector|output_selector|input_used|output_enqueued|input_idx$|output_idx$|binarymap_opc|binarymap_input_messages|binarymap_output_message|scheduler.*active)} $n]} {
   lappend handles [sim lookup $n]
   lappend names "$unit.$n"
  }
 }
 sim cd
 sim cd sys
}
sim cd
set out [open $env(TRACE_OUTPUT) w]
puts $out "# names $names"
set previous {}
sim step 6200
for {set i 6200} {$i < 11000} {incr i} {
 sim step 1
 set vals [sim get {*}$handles]
 if {$i == 6200} {puts $out "[sim time]\t$vals"} else {
  set changes {}; set j 0
  foreach v $vals old $previous {if {$v ne $old} {lappend changes $j $v}; incr j}
  if {[llength $changes]} {puts $out "[sim time]\t$changes"}
 }
 set previous $vals
}
close $out
sim run
