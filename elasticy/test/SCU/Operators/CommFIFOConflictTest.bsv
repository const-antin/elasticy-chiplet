package CommFIFOConflictTest;
import FIFOF::*;
import RWire::*;
import CommPSGDatapath::*;
(* synthesize *)
module mkCommFIFOConflictTest(Empty);
`ifdef FIXED
    FIFOF#(UInt#(16)) q <- mkCommPortFIFO;
`else
    FIFOF#(UInt#(16)) q <- mkSizedFIFOF(20);
`endif
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(16)) tx <- mkReg(0);
    Reg#(UInt#(16)) rx <- mkReg(0);
    // Match COMM's output-drain rule: enabled even while empty.
    rule drain;
        if(q.notEmpty && cycle>50 && cycle%3!=0) begin
            if(q.first!=rx) begin $display("FAIL order expected=%0d got=%0d",rx,q.first); $finish(1); end
            q.deq; rx<=rx+1;
        end
    endrule
    rule route(tx<100 && q.notFull);
        q.enq(tx); tx<=tx+1;
    endrule
    rule tick;
        cycle<=cycle+1;
    endrule
    rule check;
        if(rx==100) begin $display("FIFO_CONFLICT_PASS cycles=%0d",cycle); $finish(0); end
        if(cycle==300) begin $display("FIFO_CONFLICT_TIMEOUT tx=%0d rx=%0d",tx,rx); $finish(0); end
    endrule
endmodule
endpackage
