package ReadPhasePriorityTest;
import ChipletReadFabric::*;
import Vector::*;
import GetPut::*;
(* synthesize *)
module mkReadPhasePriorityTest(Empty);
    ChipletReadFabric#(3) fabric <- mkChipletReadFabric;
    Vector#(3,Reg#(UInt#(3))) sent <- replicateM(mkReg(0));
    Vector#(3,Reg#(UInt#(3))) received <- replicateM(mkReg(0));
    Reg#(UInt#(12)) cycle <- mkReg(0);
    rule tick;
        cycle <= cycle+1;
        if (cycle==2000) $fatal(1,"priority arbiter timeout");
    endrule
    for (Integer r=0; r<3; r=r+1) begin
        rule feed(sent[r]<2);
            let rd=ChipletRead{address:fromInteger(r*1024),cookie:zeroExtend(pack(sent[r])),bytes:32};
            fabric.phasedRequests[r].put(PhasedRead{phase:r==0?13:11, request:rd});
            sent[r]<=sent[r]+1;
        endrule
        rule receiveTile;
            let rd<-fabric.responses[r].get;
            if(rd.cookie!=zeroExtend(pack(received[r]))) $fatal(1,"reader FIFO order");
            received[r]<=received[r]+1;
        endrule
    end
    for(Integer l=0;l<32;l=l+1)begin
        Reg#(Maybe#(Bit#(32))) returning <- mkReg(tagged Invalid);
        rule service;
            let req=fabric.lanes[l].request;
            fabric.lanes[l].accepted(isValid(req));
            fabric.lanes[l].complete(returning);
            if(req matches tagged Valid .b)begin
                // The generation is assigned at admission, before HBM issue.
                let generation=b.tag[31:8];
                Bit#(64) expected=case(generation)
                    1,3: 1024;
                    2,4: 2048;
                    default: 0;
                endcase;
                if(l!=0 || b.address!=expected) $fatal(1,"wrong phase/RR winner for grant %0d",generation);
                returning<=tagged Valid b.tag;
            end else returning<=tagged Invalid;
        endrule
    end
    rule done(received[0]==2 && received[1]==2 && received[2]==2 && fabric.idle);
        if(fabric.priorityOverrides==0) $fatal(1,"no priority overrides recorded");
        $display("READ_PHASE_PRIORITY_PASS overrides=%0d",fabric.priorityOverrides);
        $finish(0);
    endrule
endmodule
endpackage
