package EndpointAdmissionTest;
import Vector::*;
import ChipletReadFabric::*;
import RamulatorEndpoint::*;
(* synthesize *) module mkEndpointAdmissionTest(Empty);
    Vector#(32,Reg#(Bit#(32))) count<-replicateM(mkReg(0));
    Vector#(32,ReadBurstPort) ports=newVector;
    for(Integer l=0;l<32;l=l+1)begin
        ports[l]=interface ReadBurstPort;
            method Maybe#(ReadBurst) request;
                return (l==0 || l==16 || l==1 || l==18) ? tagged Valid ReadBurst{address:fromInteger(l*32),tag:count[l]+1}:tagged Invalid;
            endmethod
            method Action accepted(Bool ok);if(ok)count[l]<=count[l]+1;endmethod
            method Action complete(Maybe#(Bit#(32)) tag);noAction;endmethod
        endinterface;
    end
    RamulatorEndpoint endpoint<-mkRamulatorEndpoint(ports);
    Reg#(Bit#(32)) cycle<-mkReg(0);
    rule tick;cycle<=cycle+1;endrule
    rule start(cycle==0);endpoint.configure(0,1000000);endrule
    // The mock admits one request per controller only every FOUR cycles.
    // Clock-driven alternating priority aliases this availability and starves.
    rule finish(cycle==1025);
        if(count[0]<127 || count[16]<127 || count[0]>count[16]+1 || count[16]>count[0]+1)
            $fatal(1,"admission starvation pc0=%0d pc1=%0d",count[0],count[16]);
        if(count[1]<255 || count[18]<255)$fatal(1,"idle PC withheld bandwidth");
        endpoint.finish;
        $display("RAMIO_ADMISSION_PASS pc0=%0d pc1=%0d low_only=%0d high_only=%0d",count[0],count[16],count[1],count[18]);$finish;
    endrule
endmodule
endpackage
