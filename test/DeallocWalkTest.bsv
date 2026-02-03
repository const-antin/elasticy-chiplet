package DeallocWalkTest;
import Parameters::*;
import Types::*;
import Vector::*;

// Minimal test harness to tick CPMU grid and trigger dealloc-walk

// BDPI shims expected by CPMU grid (declared at package scope)
import "BDPI" function Action c_grid_tick_compute();
import "BDPI" function Action c_grid_tick_commit();
import "BDPI" function Action c_grid_init();
import "BDPI" function Action c_grid_seed_chain(UInt#(32) x0, UInt#(32) y0, UInt#(32) length, Bool remoteTail);
import "BDPI" function Action c_grid_issue_token(UInt#(32) x0, UInt#(32) y0, Bool deallocate);

(* synthesize *)
module mkDeallocWalkTest(Empty);

  // Initialize grid and seed a chain spanning neighbors
  Reg#(Bool) inited <- mkReg(False);
  rule init_once (inited == False);
    c_grid_init();
    // Seed a chain starting at (0,0), length=3, tail on a neighbor
    c_grid_seed_chain(0, 0, 3, True);
    // Issue a token with deallocate=true from origin
    c_grid_issue_token(0, 0, True);
    $display("[DeallocWalkTest] Initialized and issued token with dealloc=true");
    inited <= True;
  endrule

  // Run for a bounded number of cycles
  UInt#(32) cycles = 2000;
  Reg#(UInt#(32)) ctr <- mkReg(0);
  rule step (ctr < fromInteger(cycles));
    c_grid_tick_compute();
    c_grid_tick_commit();
    ctr <= ctr + 1;
  endrule

  rule done (ctr == fromInteger(cycles));
    $display("[DeallocWalkTest] Completed %0d cycles", cycles);
    $finish(0);
  endrule
endmodule
endpackage
