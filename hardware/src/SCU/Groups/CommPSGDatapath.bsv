package CommPSGDatapath;
import Vector::*;
import FIFOF::*;
import RWire::*;
import ConfigReg::*;
import Parameters::*;
import Types::*;
import Configs::*;
import Reconfigurable_Any::*;
import ReconfigurableMetaUnit::*;
import ReconfigurableScalarUnit::*;

interface CommPSGDatapath;
    method Action configure(ReconfigurableCOMM_Config cfg);
    method Bool drained;
    method Bool finished;
endinterface

// Availability and head are pre-clock snapshots. Enqueue/dequeue requests
// are independent, so an idle handshake rule cannot suppress a transfer on
// the opposite side through notEmpty/notFull scheduling conflicts.
module mkCommFIFOWithStorage#(Vector#(depth,Reg#(t)) data)(FIFOF#(t))
    provisos(Bits#(t,n), Add#(1, depthMinusOne, depth));
    Reg#(UInt#(TLog#(depth))) head <- mkReg(0);
    Reg#(UInt#(TLog#(depth))) tail <- mkReg(0);
    Reg#(UInt#(TLog#(TAdd#(depth,1)))) count <- mkReg(0);
    RWire#(t) enqueue <- mkRWire;
    PulseWire dequeue <- mkPulseWire;
    PulseWire clearing <- mkPulseWire;
    rule update;
        if(clearing) begin head<=0; tail<=0; count<=0; end
        else begin
            if(enqueue.wget matches tagged Valid .value) begin
                data[tail]<=value;
                tail<=tail==fromInteger(valueOf(depth)-1) ? 0 : tail+1;
            end
            if(dequeue) head<=head==fromInteger(valueOf(depth)-1) ? 0 : head+1;
            count<=count+(isValid(enqueue.wget) ? 1 : 0)-(dequeue ? 1 : 0);
        end
    endrule
    method Action enq(t value) if(count<fromInteger(valueOf(depth))); enqueue.wset(value); endmethod
    method Action deq if(count>0); dequeue.send(); endmethod
    method t first if(count>0); return data[head]; endmethod
    method Bool notEmpty=count>0;
    method Bool notFull=count<fromInteger(valueOf(depth));
    method Action clear; clearing.send(); endmethod
endmodule

module mkCommSlotFIFO(FIFOF#(t)) provisos(Bits#(t,n));
    Vector#(2,Reg#(t)) data <- replicateM(mkRegU);
    let fifo <- mkCommFIFOWithStorage(data);
    return fifo;
endmodule

// External COMM buffering retains the required depth of twenty.
module mkCommPortFIFO(FIFOF#(t)) provisos(Bits#(t,n));
    Vector#(20,Reg#(t)) data <- replicateM(mkRegU);
    let fifo <- mkCommFIFOWithStorage(data);
    return fifo;
endmodule

// No fixed pipeline: every slot has four private input/output lanes. A static
// configuration connects each sink to one source. Broadcast is an operator.
module mkCommPSGDatapath#(Vector#(COMM_PORTS,FIFOF#(ChannelMessageBits)) inputs,
    Vector#(COMM_PORTS,FIFOF#(ChannelMessageBits)) outputs,
    Reg#(Maybe#(GlobalPortID)) id)(CommPSGDatapath);
    Vector#(12,Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits))) slot_in <- replicateM(replicateM(mkCommSlotFIFO));
    Vector#(12,Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits))) slot_out <- replicateM(replicateM(mkCommSlotFIFO));
    Vector#(10,ReconfigurableMetaUnit_IFC) meta=newVector;
    Vector#(2,ReconfigurableComputeUnit_IFC) arith=newVector;
    for(Integer i=0;i<10;i=i+1)
        meta[i] <- mkReconfigurableMetaUnit(slot_in[i],slot_out[i],id,fromInteger(i));
    for(Integer i=0;i<2;i=i+1)
        arith[i] <- mkReconfigurableComputeUnit(slot_in[10+i],slot_out[10+i],id,fromInteger(10+i));
    Vector#(60,FIFOF#(ChannelMessageBits)) sources=append(inputs,concat(slot_out));
    Vector#(60,FIFOF#(ChannelMessageBits)) sinks=append(outputs,concat(slot_in));
    Reg#(Vector#(60,Maybe#(CommRouteIndex))) routes <- mkConfigReg(replicate(tagged Invalid));
    Vector#(60,RWire#(ChannelMessageBits)) heads <- replicateM(mkRWire);
    Vector#(60,PulseWire) delivered <- replicateM(mkPulseWire);
    Vector#(COMM_PORTS,Reg#(Bool)) input_ended <- replicateM(mkReg(True));
    PulseWire reconfiguring <- mkPulseWire;
    for(Integer s=0;s<60;s=s+1) begin
        rule snapshot_source(sources[s].notEmpty);
            heads[s].wset(sources[s].first);
        endrule
        // Only the statically selected source is dequeued. No dynamic FIFO
        // method selection can accidentally require unrelated lanes to drain.
        rule retire_source(!reconfiguring && sources[s].notEmpty);
            Bool consumed=False;
            for(Integer d=0;d<60;d=d+1)
                consumed=consumed || (routes[d]==tagged Valid fromInteger(s) && delivered[d]);
            if(consumed) begin
                ChannelMessage cm=unpack(sources[s].first);
                sources[s].deq;
                if(s<12) begin
                    if(cm.body matches tagged Tag_EndToken) input_ended[s]<=True;
                end
            end
        endrule
    end
    function Maybe#(ChannelMessageBits) read_head(RWire#(ChannelMessageBits) w)=w.wget;
    for(Integer d=0;d<60;d=d+1) begin
        rule route_to_sink(!reconfiguring && sinks[d].notFull);
            Vector#(60,Maybe#(ChannelMessageBits)) values=map(read_head,heads);
            if(routes[d] matches tagged Valid .s &&& values[s] matches tagged Valid .bits) begin
                sinks[d].enq(bits);
                delivered[d].send();
            end
        endrule
    end
    function Bool all_drained();
        Bool empty=True;
        for(Integer i=0;i<60;i=i+1)
            empty=empty && !sources[i].notEmpty && !sinks[i].notEmpty;
        return empty;
    endfunction
    method Action configure(ReconfigurableCOMM_Config cfg);
        for(Integer d=0;d<60;d=d+1) begin
            if(cfg.routes[d] matches tagged Valid .s) begin
                if(s>=60) begin $display("FATAL COMM route source out of range"); $finish(1); end
                for(Integer other=0;other<d;other=other+1)
                    if(cfg.routes[other]==cfg.routes[d]) begin
                        $display("FATAL COMM implicit fanout; use Broadcast"); $finish(1);
                    end
            end
        end
        for(Integer i=0;i<12;i=i+1) begin
            Bool used=False;
            for(Integer d=0;d<60;d=d+1) used=used || cfg.routes[d]==tagged Valid fromInteger(i);
            input_ended[i]<=!used;
        end
        for(Integer i=0;i<10;i=i+1) meta[i].set_new_config(cfg.metadata[i],cfg.id);
        for(Integer i=0;i<2;i=i+1) arith[i].set_new_config(cfg.arithmetic[i]);
        routes<=cfg.routes;
        reconfiguring.send();
    endmethod
    method Bool drained=all_drained();
    method Bool finished;
        Bool done=all_drained();
        for(Integer i=0;i<12;i=i+1) done=done && input_ended[i];
        for(Integer i=0;i<10;i=i+1) done=done && meta[i].all_outputs_end_token_dequeued();
        for(Integer i=0;i<2;i=i+1) done=done && arith[i].all_outputs_end_token_dequeued();
        return done;
    endmethod
endmodule
endpackage
