`ifdef HYBRID_STREAMING_SETUP
package HybridVCStreamLink;
import Vector::*;
import FIFOF::*;
import RWire::*;
import GetPut::*;
import Types::*;
import Parameters::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;

// One allocator per DIRECTED physical output. The upstream router is the
// sole writer of the downstream private banks. No neighbour ownership
// advertisement or speculative remote grant is required.
// This table is deliberately independent of fabric/source-port count.
typedef struct {
    Bool live;
    HybridConnectionKey key;
    Bool frontier;
    Bool acknowledged;
    Bool ended;
    HybridVCID vc;
    HybridCounter epoch;
    HybridCounter issued;
    HybridCounter granted;
} StreamLinkEntry deriving(Bits,Eq,FShow);

typedef Bit#(SizeOf#(Vector#(20,StreamLinkEntry))) StreamLinkSnapshot;

(* noinline *)
function Maybe#(Bit#(5)) streamLookup(StreamLinkSnapshot state, HybridConnectionKey key);
    Vector#(20,StreamLinkEntry) es=unpack(state);
    Maybe#(Bit#(5)) result=tagged Invalid;
    for(Integer i=19;i>=0;i=i-1) if(es[i].live && es[i].key==key) result=tagged Valid fromInteger(i);
    return result;
endfunction
(* noinline *)
function Maybe#(Bit#(5)) streamVacant(StreamLinkSnapshot state);
    Vector#(20,StreamLinkEntry) es=unpack(state);
    Maybe#(Bit#(5)) result=tagged Invalid;
    for(Integer i=19;i>=0;i=i-1) if(!es[i].live) result=tagged Valid fromInteger(i);
    return result;
endfunction
(* noinline *)
function Maybe#(HybridVCID) streamFreeVC(StreamLinkSnapshot state);
    Vector#(20,StreamLinkEntry) es=unpack(state);
    Maybe#(HybridVCID) result=tagged Invalid;
    for(Integer v=valueOf(HybridPrivateVCs)-1;v>=0;v=v-1) begin
        Bool used=False;
        for(Integer i=0;i<20;i=i+1) used=used || (es[i].live && !es[i].frontier && es[i].vc==fromInteger(v));
        if(!used) result=tagged Valid fromInteger(v);
    end
    return result;
endfunction
(* noinline *)
function Bool streamNeedsOpen(StreamLinkSnapshot state,HybridDataFlit f,Bool local_output);
    Vector#(20,StreamLinkEntry) es=unpack(state);
    return f.private_mode && !isValid(streamLookup(state,f.key)) && (local_output || !isValid(streamFreeVC(state)));
endfunction
(* noinline *)
function Bool streamReady(StreamLinkSnapshot state,HybridDataFlit f,Bool local_output);
    Vector#(20,StreamLinkEntry) es=unpack(state);
    Bool result=!f.private_mode;
    if(f.private_mode) begin
        result=!local_output && isValid(streamFreeVC(state)) && isValid(streamVacant(state));
        for(Integer i=0;i<20;i=i+1) begin
            let e=es[i];
            if(e.live && e.key==f.key)
                result=!e.ended && (!e.frontier || (e.acknowledged && (local_output || e.issued<e.granted)));
        end
    end
    return result;
endfunction
(* noinline *)
function HybridVCID streamNextVC(StreamLinkSnapshot state,HybridDataFlit f);
    Vector#(20,StreamLinkEntry) es=unpack(state);
    HybridVCID vc=f.vc;
    if(f.private_mode) begin
        vc=fromMaybe(0,streamFreeVC(state));
        for(Integer i=0;i<20;i=i+1) if(es[i].live && es[i].key==f.key) vc=es[i].vc;
    end
    return vc;
endfunction
(* noinline *)
function HybridDataFlit streamTranslate(StreamLinkSnapshot state,
    Vector#(HybridPrivateVCs,HybridCounter) epochs, HybridDataFlit f,Bool local_output);
    Vector#(20,StreamLinkEntry) es=unpack(state);
    if(f.private_mode) begin
        f.vc=fromMaybe(0,streamFreeVC(state)); f.allocation_epoch=epochs[f.vc]+1;
        for(Integer i=0;i<20;i=i+1) begin
            let e=es[i];
            if(e.live && e.key==f.key) begin
                f.vc=e.vc; f.allocation_epoch=e.epoch; f.private_mode=!e.frontier || local_output;
            end
        end
    end
    return f;
endfunction

interface HybridStreamLink;
    method Maybe#(Bit#(5)) vacant_slot;
    method Maybe#(HybridVCID) free_private;
    method Bit#(20) ready_mask;
    method StreamLinkSnapshot snapshot;
    method Vector#(HybridPrivateVCs,HybridCounter) allocation_epochs;
    method Bool opening_ready;
    method Bool needs_open(HybridDataFlit f);
    method Bool can_open(HybridDataFlit f);
    method Action open(HybridDataFlit f, Location here);
    method Bool ready(HybridDataFlit f);
    method HybridDataFlit translated(HybridDataFlit f);
    method Action sent(HybridDataFlit f);
    method Action response(HybridControl c);
    method Action complete(HybridControl c);
    interface FIFOF#(HybridControl) requests;
endinterface

(* synthesize *)
module mkHybridStreamLink#(Bool local_output)(HybridStreamLink);
    StreamLinkEntry empty = StreamLinkEntry {live:False,key:unpack(0),
        frontier:False,acknowledged:False,ended:False,vc:0,epoch:0,issued:0,granted:0};
    Vector#(20,Reg#(StreamLinkEntry)) entries <- replicateM(mkReg(empty));
    Vector#(HybridPrivateVCs,Reg#(HybridCounter)) epochs <- replicateM(mkReg(0));
    FIFOF#(HybridControl) rq <- mkUGSizedFIFOF(2);
    Reg#(Maybe#(HybridControl)) pending_mode <- mkReg(tagged Invalid);
    RWire#(HybridDataFlit) opening <- mkRWire;
    RWire#(HybridDataFlit) transmitting <- mkRWire;
    RWire#(HybridControl) received <- mkRWire;
    RWire#(HybridControl) closed <- mkRWire;

    function Maybe#(Bit#(5)) lookup(HybridConnectionKey key);
        Maybe#(Bit#(5)) result=tagged Invalid;
        for(Integer i=19;i>=0;i=i-1)
            if(entries[i].live && entries[i].key==key) result=tagged Valid fromInteger(i);
        return result;
    endfunction
    function Maybe#(Bit#(5)) vacant;
        Maybe#(Bit#(5)) result=tagged Invalid;
        for(Integer i=19;i>=0;i=i-1)
            if(!entries[i].live) result=tagged Valid fromInteger(i);
        return result;
    endfunction
    function Maybe#(HybridVCID) free_vc;
        Maybe#(HybridVCID) result=tagged Invalid;
        for(Integer v=valueOf(HybridPrivateVCs)-1;v>=0;v=v-1) begin
            Bool used=False;
            for(Integer i=0;i<20;i=i+1)
                used=used || (entries[i].live && !entries[i].frontier && entries[i].vc==fromInteger(v));
            if(!used) result=tagged Valid fromInteger(v);
        end
        return result;
    endfunction
    let available_slot=vacant;
    let available_vc=free_vc;
    function Bool must_open(HybridDataFlit f);
        return f.private_mode && !isValid(lookup(f.key)) && (local_output || !isValid(available_vc));
    endfunction
    function Bool allowed(HybridDataFlit f);
        Bool result=!f.private_mode;
        if(f.private_mode) begin
            if(lookup(f.key) matches tagged Valid .s) begin
                let e=entries[s];
                result=!e.ended && (!e.frontier || (e.acknowledged && (local_output || e.issued<e.granted)));
            end else result=!local_output && isValid(available_vc) && isValid(available_slot);
        end
        return result;
    endfunction
    rule send_mode (pending_mode matches tagged Valid .c &&& rq.notFull);
        rq.enq(c); pending_mode<=tagged Invalid;
    endrule
    (* fire_when_enabled, no_implicit_conditions *)
    rule update;
        let sending=transmitting.wget;
        let send_flit=fromMaybe(?,sending);
        let send_slot=lookup(send_flit.key);
        if(sending matches tagged Valid .f &&& f.private_mode && !allowed(f)) begin
            $display("FATAL streaming send without permission");$finish(1);
        end
        for(Integer i=0;i<20;i=i+1) begin
            let e=entries[i];
            if(opening.wget matches tagged Valid .f &&& available_slot==tagged Valid fromInteger(i)) begin
                e=empty; e.live=True; e.key=f.key; e.frontier=True;
                e.vc=fromInteger(valueOf(HybridPrivateVCs));
            end
            if(transmitting.wget matches tagged Valid .f &&& f.private_mode) begin
                let slot=send_slot;
                if(slot==tagged Valid fromInteger(i) || (!isValid(slot) && available_slot==tagged Valid fromInteger(i))) begin
                    if(!isValid(slot)) begin
                        e=empty; e.live=True; e.key=f.key;
                        e.vc=fromMaybe(?,available_vc);
                        e.epoch=epochs[e.vc]+1;
                    end
                    if(e.issued!=f.sequence_number || e.issued==maxBound) begin
                        $display("FATAL streaming link credit/sequence violation"); $finish(1);
                    end
                    e.issued=e.issued+1;
                    ChannelMessage cm=unpack(f.payload);
                    case(cm.body) matches tagged Tag_EndToken: e.ended=True; default:noAction; endcase
                end
            end
            if(received.wget matches tagged Valid .c &&& e.live && e.key==c.key && e.frontier) begin
                if(c.tag==HStreamResponse) e.acknowledged=True;
                if(c.tag==HStreamGrant && c.count>e.granted) e.granted=c.count;
            end
            if(closed.wget matches tagged Valid .c &&& e.live && e.key==c.key) begin
                if(!e.ended || c.count!=e.issued) begin
                    $display("FATAL streaming link premature close"); $finish(1);
                end
                e=empty;
            end
            entries[i]<=e;
        end
        if(transmitting.wget matches tagged Valid .f &&& f.private_mode && !isValid(lookup(f.key))) begin
            if(!isValid(available_slot) || !isValid(available_vc) || local_output) begin
                $display("FATAL streaming link allocation overflow"); $finish(1);
            end else begin
                let v=fromMaybe(?,available_vc);
                if(epochs[v]==maxBound) begin $display("FATAL streaming link epoch overflow"); $finish(1); end
                epochs[v]<=epochs[v]+1;
            end
        end
    endrule
    method Maybe#(Bit#(5)) vacant_slot=available_slot;
    method Maybe#(HybridVCID) free_private=available_vc;
    method Bit#(20) ready_mask;
        Bit#(20) mask=0;
        for(Integer i=0;i<20;i=i+1) begin
            let e=entries[i];
            mask[i]=pack(e.live && !e.ended && (!e.frontier ||
                (e.acknowledged && (local_output || e.issued<e.granted))));
        end
        return mask;
    endmethod
    method StreamLinkSnapshot snapshot=pack(readVReg(entries));
    method Vector#(HybridPrivateVCs,HybridCounter) allocation_epochs=readVReg(epochs);
    method Bool opening_ready=rq.notFull && !isValid(pending_mode);
    method Bool needs_open(HybridDataFlit f)=must_open(f);
    method Bool can_open(HybridDataFlit f)=must_open(f) && isValid(available_slot) && rq.notFull && !isValid(pending_mode);
    method Action open(HybridDataFlit f,Location here) if(rq.notFull && !isValid(pending_mode));
        if(!must_open(f) || !isValid(available_slot) || f.sequence_number!=0) begin
            $display("FATAL streaming frontier invalid open"); $finish(1);
        end
        opening.wset(f);
        HybridControl c=HybridControl {tag:HEndpointRequest,key:f.key,setup_id:0,
            mode_epoch:0,count:0,age:0,allocation_epoch:0,vc:0,target:f.key.target,
            waiter:here,request_ctr:f.request_ctr,private_possible:local_output,upgrade:False,reverse_path:False,
            target_upper:hybridUpper(f.key.target),waiter_upper:hybridUpper(here)};
        rq.enq(c); c.tag=HInitialMode; pending_mode<=tagged Valid c;
    endmethod
    method Bool ready(HybridDataFlit f)=allowed(f);
    method HybridDataFlit translated(HybridDataFlit f);
        if(f.private_mode) begin
            if(lookup(f.key) matches tagged Valid .s) begin
                let e=entries[s]; f.vc=e.vc; f.allocation_epoch=e.epoch;
                f.private_mode=!e.frontier || local_output;
            end else begin
                f.vc=fromMaybe(0,available_vc); f.allocation_epoch=epochs[f.vc]+1;
            end
        end
        return f;
    endmethod
    method Action sent(HybridDataFlit f); transmitting.wset(f); endmethod
    method Action response(HybridControl c); received.wset(c); endmethod
    method Action complete(HybridControl c); closed.wset(c); endmethod
    interface requests=rq;
endmodule
endpackage

`else
package HybridVCStreamLink;
endpackage
`endif
