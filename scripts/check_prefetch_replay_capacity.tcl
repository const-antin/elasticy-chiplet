sim step 2
sim cd dut
set h [sim lookup rank_count]
for {set i 2} {$i<20000} {incr i} {
 set v [sim get {*}$h]
 if {![regexp {32'h([0-9a-fA-F]+)} $v all hex]} {error "unexpected rank_count: $v"}
 scan $hex %x count
 if {$count>1} {error "capacity accounting violated at cycle=$i count=$count"}
 if {[catch {sim step 1} message]} {
  if {[string match {*finish has been called*} $message]} {puts "PASS CAPACITY_ACCOUNTING cycles_checked=$i live_chunks_max=1"; break}
  error $message
 }
}
