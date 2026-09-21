package VCBoundaryRetryTest;
import FIFOF::*;
import Vector::*;
import CommitIfc::*;
import InterconnectTypes::*;
import Types::*;
import ChipletBandwidth::*;
import ChipletSystem::*;

(* synthesize *)
module mkVCBoundaryRetryTest(Empty);
    FIFOF#(VCDataFlit) source <- mkFIFOF;
    ChipletBandwidth#(1) egress <- mkChipletBandwidth(1,32,False);
    ChipletBandwidth#(1) ingress <- mkChipletBandwidth(1,32,False);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) fed <- mkReg(False);
    Reg#(UInt#(32)) attempts <- mkReg(0);
    Reg#(UInt#(32)) acceptedCount <- mkReg(0);
    SendCommit#(VCDataFlit) outputStream = interface SendCommit;
        method VCDataFlit dataout if(source.notEmpty) = source.first;
        method Action ack; source.deq; endmethod
    endinterface;
    // No FIFO guard: this endpoint explicitly rejects the first three attempts.
    function ActionValue#(Bool) accept(VCDataFlit f);
        actionvalue
            if(f.data != 777) begin $display("FAIL retry changed payload"); $finish(1); end
            attempts <= attempts+1;
            if(attempts >= 3) acceptedCount <= acceptedCount+1;
            return attempts >= 3;
        endactionvalue
    endfunction
    Empty lane <- mkChipletDataLane(outputStream,accept,egress.ports[0],ingress.ports[0]);
    rule feed(!fed);
        fed <= True;
        source.enq(VCDataFlit{vc:0,eject_port:0,src_x:0,src_y:0,x:1,y:0,data:777});
    endrule
    rule tick;
        cycle <= cycle+1;
        if(attempts > 0 && attempts < 4 &&
           (!egress.ports[0].available || !ingress.ports[0].available)) begin
            $display("FAIL rejection consumed bandwidth grant"); $finish(1);
        end
        if(cycle == 50) begin
            if(attempts != 4 || acceptedCount != 1 || source.notEmpty ||
               egress.ports[0].available || ingress.ports[0].available) begin
                $display("FAIL pending retry/grant accounting attempts=%0d accepts=%0d source=%0d grants=%0d,%0d",attempts,acceptedCount,source.notEmpty,egress.ports[0].available,ingress.ports[0].available);
                $finish(1);
            end
            $display("PASS boundary retries preserve flit and both grants until acceptance");
            $finish(0);
        end
    endrule
endmodule
endpackage
