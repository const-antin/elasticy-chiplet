package MMUSpillInterfaceTest;
import Vector::*;
import Types::*;
import Parameters::*;
import Reconfigurable_Any::*;
import PMUSpillPort::*;
import Reconfigurable_MATMUL_2BUF_1BUF::*;
(* synthesize *)
module mkMMUSpillInterfaceTest(Empty);
    Vector#(3, Location) locations = replicate(Location { x: 0, y: 0 });
    Vector#(3, Bit#(4)) flags = replicate(0);
    let mmu <- mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors(Location { x: 0, y: 0 }, locations, flags);
    rule credits;
        for (Integer i = 0; i < 3; i = i + 1) begin
            mmu.spill_ports[i].offchip_read_credit_grant(True);
            mmu.spill_ports[i].offchip_write_credit_grant(True);
        end
    endrule
endmodule
endpackage
