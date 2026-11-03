package RamulatorEndpoint;
import ChipletReadFabric::*;
import Vector::*;
import RWire::*;
import "BDPI" function ActionValue#(Bit#(32)) ramio_create(Bit#(32) chiplet, Bit#(64) fabricPeriodFs);
import "BDPI" function ActionValue#(Bool) ramio_send(Bit#(32) handle, Bit#(32) lane, Bit#(64) address, Bit#(32) tag, Bool valid);
import "BDPI" function Action ramio_tick(Bit#(32) handle);
import "BDPI" function ActionValue#(Bit#(64)) ramio_pop(Bit#(32) handle, Bit#(32) lane);
import "BDPI" function ActionValue#(Bit#(64)) ramio_stat(Bit#(32) handle, Bit#(32) field);
import "BDPI" function Action ramio_destroy(Bit#(32) handle);
interface RamulatorEndpoint;
    method Action configure(Bit#(32) chiplet,Bit#(64) periodFs);
    method Action finish;
    method Bool ready;
    method Bit#(32) instance_handle;
endinterface
module mkRamulatorEndpoint#(Vector#(32,ReadBurstPort) lanes)(RamulatorEndpoint);
    Reg#(Bit#(32)) handle<-mkReg(0);Reg#(Bool) running<-mkReg(False);
    Vector#(16,Reg#(Bool)) upperFirst<-replicateM(mkReg(False));
    // Single rule establishes deterministic order: submit, tick, then collect.
    // All 32 independent lanes can issue/complete in the same fabric cycle.
    rule step(running);
        // Each pair of pseudochannels shares a finite controller queue.
        // Arbitrate admission per controller, advancing priority on accepted
        // work rather than time. An idle PC never withholds a queue slot.
        for(Integer c=0;c<16;c=c+1)begin
            let lo=lanes[c].request;let hi=lanes[c+16].request;
            let first=upperFirst[c]?hi:lo;let second=upperFirst[c]?lo:hi;
            let a=fromMaybe(ReadBurst{address:0,tag:0},first);
            let b=fromMaybe(ReadBurst{address:0,tag:0},second);
            let okA<-ramio_send(handle,upperFirst[c]?fromInteger(c+16):fromInteger(c),a.address,a.tag,isValid(first));
            let okB<-ramio_send(handle,upperFirst[c]?fromInteger(c):fromInteger(c+16),b.address,b.tag,isValid(second));
            lanes[c].accepted(upperFirst[c]?okB:okA);
            lanes[c+16].accepted(upperFirst[c]?okA:okB);
            if(okA && !okB)upperFirst[c]<=!upperFirst[c];
        end
        ramio_tick(handle);
        for(Integer l=0;l<32;l=l+1)begin
            let c<-ramio_pop(handle,fromInteger(l));
            lanes[l].complete(c[32]==1 ? tagged Valid truncate(c) : tagged Invalid);
        end
    endrule
    method Action configure(Bit#(32) chiplet,Bit#(64) periodFs) if(!running);
        let h<-ramio_create(chiplet,periodFs);handle<=h;running<=True;
    endmethod
    method Action finish if(running);
        let cycles<-ramio_stat(handle,0);let reads<-ramio_stat(handle,2);let returns<-ramio_stat(handle,3);
        $display("RAMIO_STATS cycles=%0d bursts=%0d returns=%0d",cycles,reads,returns);
        let chiplet<-ramio_stat(handle,9);let logical<-ramio_stat(handle,7);let bytes<-ramio_stat(handle,8);let tickFs<-ramio_stat(handle,6);
        let physicalBytes<-ramio_stat(handle,11);
        $display("RAMIO_CHIPLET id=%0d logical_reads=%0d logical_bytes=%0d physical_bytes=%0d memory_tick_fs=%0d",chiplet,logical,bytes,physicalBytes,tickFs);
        ramio_destroy(handle);running<=False;
    endmethod
    method Bool ready=running;
    method instance_handle=handle;
endmodule
endpackage
