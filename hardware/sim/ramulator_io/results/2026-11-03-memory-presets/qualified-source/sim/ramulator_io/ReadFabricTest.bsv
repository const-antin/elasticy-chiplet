package ReadFabricTest;
import Vector::*;
import GetPut::*;
import ChipletReadFabric::*;
import RamulatorEndpoint::*;
import "BDPI" function ActionValue#(Bit#(32)) ramio_test_param(Bit#(32) field);
(* synthesize *) module mkReadFabricTest(Empty);
    ChipletReadFabric#(16) fabric<-mkChipletReadFabric;
    RamulatorEndpoint endpoint<-mkRamulatorEndpoint(fabric.lanes);
    Reg#(Bool) started<-mkReg(False);
    Reg#(UInt#(32)) cycle<-mkReg(0);
    Reg#(UInt#(32)) readers<-mkReg(0);
    Reg#(UInt#(32)) count<-mkReg(0);
    Reg#(UInt#(32)) stall<-mkReg(0);
    Vector#(16,Reg#(UInt#(32))) sent<-replicateM(mkReg(0));
    Vector#(16,Reg#(UInt#(32))) received<-replicateM(mkReg(0));
    rule init(!started);
        let r<-ramio_test_param(0);let c<-ramio_test_param(1);let s<-ramio_test_param(2);let period<-ramio_test_param(3);
        readers<=unpack(r);count<=unpack(c);stall<=unpack(s);endpoint.configure(0,zeroExtend(period));started<=True;
    endrule
    rule tick;
        cycle<=cycle+1;if(cycle>200000000)$fatal(1,"read fabric timeout");
    endrule
    for(Integer r=0;r<16;r=r+1)begin
        rule feed(started && fromInteger(r)<readers && sent[r]<count);
            Bit#(64) addr=(zeroExtend(pack(sent[r]))*zeroExtend(pack(readers))+fromInteger(r))*512;
            fabric.requests[r].put(ChipletRead{address:addr,cookie:zeroExtend(pack(sent[r])),bytes:512});sent[r]<=sent[r]+1;
        endrule
        rule drain(started && (r!=0 || cycle>stall));
            let result<-fabric.responses[r].get;
            if(result.cookie!=zeroExtend(pack(received[r])) || result.address!=(zeroExtend(pack(received[r]))*zeroExtend(pack(readers))+fromInteger(r))*512)
                $fatal(1,"bad/misordered response reader %0d index %0d",r,received[r]);
            received[r]<=received[r]+1;
        endrule
    end
    rule fairness(started && stall>10000 && cycle==stall-1);
        for(Integer r=1;r<16;r=r+1)
            if(fromInteger(r)<readers && received[r]!=count)
                $fatal(1,"stalled consumer blocked reader %0d",r);
    endrule
    rule finish(started);
        Bool done=True;
        for(Integer r=0;r<16;r=r+1)if(fromInteger(r)<readers && received[r]!=count)done=False;
        if(done && fabric.idle)begin
            endpoint.finish;
            $display("RAMIO_BSV_PASS readers=%0d tiles=%0d cycles=%0d stall=%0d",readers,readers*count,cycle,stall);$finish;
        end
    endrule
endmodule
endpackage
