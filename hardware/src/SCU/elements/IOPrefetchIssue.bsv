package IOPrefetchIssue;
import AddressStream::*;
import Configs::*;
import Types::*;
import Parameters::*;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import RegFile::*;
import Transpose_tile::*;
import SpecialFIFOs::*;

typedef UInt#(TLog#(MAX_STREAM_IDS_PER_TYPE)) PrefetchOrder;
typedef struct {
    PrefetchOrder order;
    AddressStreamCfg stream;
    StreamID sid;
    Bit#(8) phase;
    UInt#(16) quota;
    Maybe#(UInt#(16)) ooo_quota;
} PrefetchDescriptor deriving (Bits,Eq,FShow);
typedef struct {
    PrefetchOrder order;
    GlobalPortID id;
    UInt#(32) bits;
    Bool transposed;
    StopToken st;
    TileSt lt;
    Bool last;
    Bool emptyEnd;
} PrefetchResponseMeta deriving (Bits,Eq,FShow);

typedef struct {
    StreamID sid;
    Maybe#(UInt#(64)) value;
    StopToken st;
    TileSt lt;
    Bool eof;
} PrefetchTrigger deriving (Bits, Eq, FShow);

function PrefetchTrigger compactTrigger(ChannelMessageBits bits);
    ChannelMessage m=unpack(bits);
    PrefetchTrigger t=PrefetchTrigger{sid:m.id.sid,value:addressStreamControlValue(m),st:0,lt:0,eof:m.body==tagged Tag_EndToken};
    if(m.body matches tagged Tag_Data {.*, .st, .lt}) begin t.st=st;t.lt=lt;end
    return t;
endfunction

// A private candidate for the existing IO frontend, not another simulator.
// Replaces the frontend's existing response window; never instantiate beside
// that frontend. Descriptor/response ownership can advance independently.
interface IOPrefetchIssue;
    method Action write_config(PrefetchDescriptor descriptor);
    method Action start();
    interface Vector#(2, Put#(ChannelMessageBits)) triggers;
    method Maybe#(StreamID) trigger_owner();
    method Maybe#(LocalPortID) trigger_port0();
    method Maybe#(LocalPortID) trigger_port1();
    method Action storage_space(UInt#(32) available);
    method UInt#(16) request_quota();
    method Maybe#(UInt#(16)) request_ooo_quota();
    method PrefetchOrder request_order();
    method Bool request_ready();
    method Bool request_headroom(UInt#(4) inFlightDemands);
    method Bit#(8) request_phase();
    method Action read_grant(Bool allowed, Bit#(8) phase);
    interface Get#(AddressRequest) request;
    interface Put#(Tile) response;
    interface Get#(PrefetchDescriptor) store_context;
    interface Get#(ChannelMessageBits) output_stream;
    method Bool issued(PrefetchOrder order);
    method Bool has_unissued();
    method Bool request_is_ooo();
    method Bool in_order_ready();
    method Maybe#(StreamID) last_ooo_sid();
    method Maybe#(StreamID) highest_loaded_sid_after(PrefetchOrder exec_order, Bit#(MAX_STREAM_IDS_PER_TYPE) loaded);
    method Bool can_rewind();
    method ActionValue#(Maybe#(PrefetchOrder)) rewind_sid(StreamID sid, UInt#(16) count);
    method Bool done();
    method UInt#(32) reserved_slots();
    method Int#(32) request_file_id();
    method Bool request_scalar_metadata();
    method Bit#(MAX_STREAM_IDS_PER_TYPE) empty_pending_orders();
    method PrefetchOrder trigger_order();
    method Action trigger_ctx_room(Bool ok);
endinterface

module mkIOPrefetchIssue(IOPrefetchIssue);
    RegFile#(PrefetchOrder,PrefetchDescriptor) descriptors <- mkRegFileFull;
    Vector#(MAX_STREAM_IDS_PER_TYPE, Reg#(StreamID)) orderSids <- replicateM(mkReg(unpack(0)));
    Reg#(Bit#(MAX_STREAM_IDS_PER_TYPE)) present <- mkReg(0);
    Reg#(Bit#(MAX_STREAM_IDS_PER_TYPE)) pending <- mkReg(0);
    Reg#(Bit#(MAX_STREAM_IDS_PER_TYPE)) selfStartMask <- mkReg(0);
    Reg#(Bit#(MAX_STREAM_IDS_PER_TYPE)) raggedMask <- mkReg(0);
    Reg#(Bit#(MAX_STREAM_IDS_PER_TYPE)) walkActiveMask <- mkReg(0);
    Reg#(Bit#(MAX_STREAM_IDS_PER_TYPE)) firstMask <- mkReg('1);
    Reg#(Bool) running <- mkReg(False);
`ifndef SYNTHESIS
    Reg#(Bool) traceReads <- mkReg(False);
`endif
    RegFile#(PrefetchOrder,Vector#(8,UInt#(32))) indexTable <- mkRegFileFull;
    Vector#(2,FIFOF#(PrefetchTrigger)) control <- replicateM(mkPipelineFIFOF);
    RegFile#(PrefetchOrder,UInt#(64)) runBaseTable <- mkRegFileFull;
    RegFile#(PrefetchOrder,UInt#(64)) remainingTable <- mkRegFileFull;
    RegFile#(PrefetchOrder,StopToken) inputStTable <- mkRegFileFull;
    RegFile#(PrefetchOrder,TileSt) inputLtTable <- mkRegFileFull;
    Wire#(UInt#(32)) available <- mkDWire(0);
    FIFOF#(PrefetchOrder) storeOrders <- mkSizedFIFOF(valueOf(MAX_STREAM_IDS_PER_TYPE));
    Reg#(Maybe#(PrefetchOrder)) lastStoreOrder <- mkReg(tagged Invalid);
    Reg#(Bit#(MAX_STREAM_IDS_PER_TYPE)) emptyPendingMask <- mkReg(0);
    Wire#(Bool) trigCtxRoom <- mkDWire(False);
    // Ragged descriptor preparation may run while instructions are being
    // programmed or while earlier descriptors issue. These tables hold only
    // shape metadata, never tensor payloads.
    FIFOF#(PrefetchOrder) preparation <- mkSizedFIFOF(valueOf(MAX_STREAM_IDS_PER_TYPE));
    RegFile#(PrefetchOrder,AddressStreamSuffixes) suffixTables <- mkRegFileFull;
    Reg#(Bit#(MAX_STREAM_IDS_PER_TYPE)) prepared <- mkReg(0);
    Reg#(Bool) preparing <- mkReg(False);
    Reg#(PrefetchOrder) preparationOrder <- mkReg(0);
    Reg#(AddressStreamCfg) preparationConfig <- mkRegU;
    Reg#(AddressStreamSuffixes) preparationSuffixes <- mkReg(replicate(replicate(0)));
    Reg#(UInt#(3)) preparationDim <- mkReg(7);
    rule begin_preparation (!preparing);
        let n=preparation.first;preparation.deq;
        preparationOrder<=n;preparationConfig<=descriptors.sub(n).stream;
        preparationSuffixes<=replicate(replicate(0));preparationDim<=7;preparing<=True;
    endrule
    rule prepare_suffixes (preparing);
        AddressStreamSuffixes next=preparationSuffixes;
        if(preparationDim==7)
            for(Integer i=0;i<64;i=i+1) next[7][i]=fromInteger(i+1);
        for(Integer d=0;d<7;d=d+1)
            if(preparationDim==fromInteger(d)) next[d]=addressStreamSuffixPrefix(preparationConfig,d,preparationSuffixes[d+1]);
        preparationSuffixes<=next;
        if(preparationDim==0) begin
            suffixTables.upd(preparationOrder,next);
            Bit#(MAX_STREAM_IDS_PER_TYPE) bits=prepared;bits[preparationOrder]=1;prepared<=bits;
            preparing<=False;
        end else preparationDim<=preparationDim-1;
    endrule

    // Request ownership is metadata only. Payloads are written to the PMU;
    // only two response pipeline beats are staged here, never a deep FIFO.
    Integer readWindow=1024;
    FIFOF#(PrefetchResponseMeta) responses <- mkSizedFIFOF(readWindow);
    FIFOF#(Tile) outputQueue <- mkSizedFIFOF(2);
    Reg#(UInt#(32)) slots <- mkReg(0);
    Wire#(UInt#(32)) slots_added <- mkDWire(0);
    PulseWire slot_retired <- mkPulseWire;
    // Metadata capacity is sampled at the beginning of a cycle. Returning
    // a response must not make request admission depend combinationally on
    // the separately synthesized PMU accepting that response in this cycle.
    rule count_slots;
        slots <= slots + slots_added - (slot_retired ? 1 : 0);
    endrule
    Reg#(UInt#(32)) responsesPending[2] <- mkCReg(2,0);
    Reg#(Maybe#(GlobalPortID)) pendingEnd <- mkReg(tagged Invalid);
    Wire#(Bool) grant <- mkDWire(False);
    Wire#(Bit#(8)) grantPhase <- mkDWire('1);

    function PrefetchOrder earliest(Bit#(MAX_STREAM_IDS_PER_TYPE) mask);
        PrefetchOrder n=0;
        for(Integer i=valueOf(MAX_STREAM_IDS_PER_TYPE)-1;i>=0;i=i-1)
            if(mask[i]==1) n=fromInteger(i);
        return n;
    endfunction
    function PrefetchOrder latest(Bit#(MAX_STREAM_IDS_PER_TYPE) mask);
        PrefetchOrder n=0;
        for(Integer i=0;i<valueOf(MAX_STREAM_IDS_PER_TYPE);i=i+1)
            if(mask[i]==1) n=fromInteger(i);
        return n;
    endfunction
    Bit#(MAX_STREAM_IDS_PER_TYPE) readyMask = pending & (~raggedMask | prepared) & (selfStartMask | walkActiveMask);
    Bool hasReady = readyMask != 0;
    let triggerOrder = earliest(pending);
    let trigDescriptor = descriptors.sub(triggerOrder);
    let trigCfg = trigDescriptor.stream;
    Bool trigSelfStart = selfStartMask[triggerOrder] == 1;
    Bool trigMetadataReady = raggedMask[triggerOrder] == 0 || prepared[triggerOrder] == 1;

    let order = hasReady ? earliest(readyMask) : triggerOrder;
    let descriptor = descriptors.sub(order);
    let cfg = descriptor.stream;
    let suffixes = suffixTables.sub(order);
    let index = indexTable.sub(order);
    let runBase = runBaseTable.sub(order);
    let remaining = remainingTable.sub(order);
    let inputSt = inputStTable.sub(order);
    let inputLt = inputLtTable.sub(order);
    let ext = addressStreamExtents(cfg,index,suffixes);
    Bool empty = addressStreamEmpty(cfg,index,suffixes);
    match {.st,.lt,.last} = addressStreamStops(ext,index);
    Reg#(UInt#(16)) rewindRem <- mkReg(0);
    Reg#(PrefetchOrder) rewindOrder <- mkReg(0);
    Reg#(Bit#(MAX_STREAM_IDS_PER_TYPE)) oooPrefetchedMask <- mkReg(0);
    Bit#(MAX_STREAM_IDS_PER_TYPE) activeOooMask = 0;
    if (pending != 0) begin
        for (Integer i = 0; i < valueOf(MAX_STREAM_IDS_PER_TYPE); i = i + 1)
            if (oooPrefetchedMask[i] == 1 && fromInteger(i) > triggerOrder
                && selfStartMask[i] == 1 && raggedMask[i] == 0)
                activeOooMask[i] = 1;
    end
    Bool selfStart = selfStartMask[order] == 1;
    UInt#(32) needed = (selfStart && last) ? 2 : 1; // reserve the End slot as well as its data
    Bool trigPair = case(trigCfg.start) matches tagged IndexedRange .*: True; default: False; endcase;
    Bool trigPendingControl = !trigSelfStart && walkActiveMask[triggerOrder] == 0 && trigMetadataReady
        && control[0].notEmpty && (!trigPair || control[1].notEmpty);
    Bool ready = running && rewindRem == 0 && hasReady && !empty && available != 0
        && slots + needed <= fromInteger(readWindow)
        && (storeOrders.notFull || lastStoreOrder == tagged Valid order)
        && !(order != triggerOrder && trigPendingControl);

    // A trigger starts a whole address walk for the earliest pending order.
    // It is not consumed per Tile. End is an ordered response descriptor,
    // never an external memory request.
    rule start_trigger (running && pending != 0 && !trigSelfStart && walkActiveMask[triggerOrder] == 0 && trigMetadataReady);
        let a=control[0].first;
        Bool pair=case(trigCfg.start) matches tagged IndexedRange .*:True;default:False;endcase;
        PrefetchTrigger b=a;
        if(pair) b=control[1].first;
        if(a.sid!=trigDescriptor.sid || (pair && b.sid!=trigDescriptor.sid)) $fatal(1,"prefetch trigger SID mismatch");
        if(pair && a.eof!=b.eof) $fatal(1,"prefetch KV control End mismatch");
        if(a.eof) begin
            if(slots<fromInteger(readWindow) && trigCtxRoom) begin
                PortID port=0;
                if(trigCfg.direction matches tagged Read .r) port=zeroExtend(r.output_idx);
                responses.enq(PrefetchResponseMeta{order:triggerOrder,id:GlobalPortID{sid:trigDescriptor.sid,pid:port},bits:trigCfg.bits_per_beat,
                    transposed:trigCfg.transposed,st:0,lt:0,last:True,emptyEnd:True});
                if(lastStoreOrder != tagged Valid triggerOrder) begin
                    storeOrders.enq(triggerOrder);
                    Bit#(MAX_STREAM_IDS_PER_TYPE) ebits=emptyPendingMask;ebits[triggerOrder]=1;emptyPendingMask<=ebits;
                end
                lastStoreOrder <= tagged Invalid;
                slots_added<=1;
                Bit#(MAX_STREAM_IDS_PER_TYPE) bits=pending;bits[triggerOrder]=0;pending<=bits;
                Bit#(MAX_STREAM_IDS_PER_TYPE) fbits=firstMask;fbits[triggerOrder]=1;firstMask<=fbits;
                control[0].deq;if(pair) control[1].deq;
            end
        end else begin
            UInt#(132) base=zeroExtend(trigCfg.base);
            UInt#(64) count=1;Bool launch=True;
            case(trigCfg.start) matches
                tagged Pulse .p: launch=a.st>=p.trigger_rank;
                tagged IndexedPulse .p: begin
                    launch=a.st>=p.trigger_rank;
                    if(!isValid(a.value)) $fatal(1,"invalid IndexedPulse value");
                    base=base+zeroExtend(fromMaybe(0,a.value))*zeroExtend(p.scale);
                end
                tagged Address .p: begin
                    if(!isValid(a.value)) $fatal(1,"invalid Address value");
                    base=base+zeroExtend(fromMaybe(0,a.value))*zeroExtend(p.scale);
                end
                tagged IndexedRange .k: begin
                    if(!isValid(a.value) || !isValid(b.value)) $fatal(1,"invalid KV controls");
                    let len=fromMaybe(0,b.value);
                    base=base+zeroExtend(fromMaybe(0,a.value))*zeroExtend(k.row_stride);
                    if(k.last_only) base=base+zeroExtend(len==0 ? 0 : len-1)*zeroExtend(k.position_stride);
                    else count=len;
                    launch=count!=0;
                end
                default: $fatal(1,"unsupported read start");
            endcase
            control[0].deq;if(pair) control[1].deq;
            if(launch) begin
                if(base>zeroExtend(UInt#(64)'(maxBound))) $fatal(1,"prefetch base overflow");
                runBaseTable.upd(triggerOrder,truncate(base));
                remainingTable.upd(triggerOrder,count);
                inputStTable.upd(triggerOrder,a.st);
                inputLtTable.upd(triggerOrder,a.lt);
                Bit#(MAX_STREAM_IDS_PER_TYPE) wbits=walkActiveMask;wbits[triggerOrder]=1;walkActiveMask<=wbits;
            end
        end
    endrule

`ifdef IO_ASYNC_DIAGNOSTICS
    Reg#(Maybe#(Bit#(256))) previousDiagnostic <- mkReg(tagged Invalid);
    // Observe only beginning-of-cycle reservation state; port1 belongs to
    // request issue and must not be mixed into this rule with output port0.
    rule diagnostic_issue_state (running && present!=0);
        let owner=descriptors.sub(hasReady ? order : earliest(pending!=0 ? pending : present));
        Bool hasWork=pending!=0;
        Bool meta=!hasWork || hasReady;
        Bool noLeaf=hasWork && hasReady && empty;
        Bool preReady=ready;
        Bool permitted=hasWork && grant && grantPhase==owner.phase;
        Bit#(256) state=zeroExtend(pack(tuple2(tuple8(pending,slots,meta,noLeaf,grant,grantPhase,firstMask[order]==1,owner.sid),tuple4(preReady,last,hasReady,available))));
        if(previousDiagnostic!=tagged Valid state) begin
            let ticks <- $time;
            $display("ASYNC_ISSUE cc=%0d file=%0d sid=%0d phase=%0d active=%0d pending=%0d metadata=%0d occupied=%0d window=%0d pre_request_ready=%0d permitted=%0d grant_phase=%0d walking=%0d storage_space=%0d",
                ticks/10,owner.stream.file_path_id,owner.sid.id,owner.phase,pack(hasWork),pack(hasWork),pack(meta),slots,readWindow,pack(preReady),pack(permitted),grantPhase,pack(hasReady),available);
            previousDiagnostic<=tagged Valid state;
        end
    endrule
`endif

    // End belongs to the output stream, not the response input. Existing
    // per-read metadata owns the stream; the data window holds raw Tiles.
    // Both final-data Ends and empty contexts leave response acceptance free.

    // Empty ragged subtrees have no external read. Preserve stream End in
    // the same ordered response-metadata FIFO, so it cannot bypass old data.
    rule skip_empty (running && hasReady && empty && available != 0 && rewindRem == 0 && slots<fromInteger(readWindow));
        Vector#(8,UInt#(32)) next=index;
        Int#(5) emptyDim=8;
        for(Integer d=7;d>=0;d=d-1)
            if(cfg.shape[d]!=0 && ext[d]==0) emptyDim=fromInteger(d);
        Bool carry=True;
        for(Integer d=7;d>=0;d=d-1) begin
            if(fromInteger(d)>=emptyDim) next[d]=0;
            else if(cfg.shape[d]!=0 && carry) begin
                if(index[d]==ext[d]-1) next[d]=0;
                else begin next[d]=index[d]+1;carry=False;end
            end
        end
        indexTable.upd(order,next);
        if(carry && selfStart) begin
            if(firstMask[order]==0) $fatal(1,"ragged final leaf did not terminate stream");
            PortID port=0;
            if(cfg.direction matches tagged Read .r) port=zeroExtend(r.output_idx);
            responses.enq(PrefetchResponseMeta{order:order,id:GlobalPortID{sid:descriptor.sid,pid:port},bits:cfg.bits_per_beat,
                transposed:cfg.transposed,st:0,lt:0,last:True,emptyEnd:True});
            if(lastStoreOrder != tagged Valid order) begin
                storeOrders.enq(order);
                Bit#(MAX_STREAM_IDS_PER_TYPE) ebits=emptyPendingMask;ebits[order]=1;emptyPendingMask<=ebits;
            end
            lastStoreOrder <= tagged Invalid;
            slots_added<=1;
            Bit#(MAX_STREAM_IDS_PER_TYPE) bits=pending;bits[order]=0;pending<=bits;
            Bit#(MAX_STREAM_IDS_PER_TYPE) fbits=firstMask;fbits[order]=1;firstMask<=fbits;
        end else if(carry) begin
            if(remaining>1) begin
                remainingTable.upd(order,remaining-1);
                if(cfg.start matches tagged IndexedRange .k) begin
                    if(runBase>maxBound-k.position_stride) $fatal(1,"prefetch KV overflow");
                    runBaseTable.upd(order,runBase+k.position_stride);
                end
            end else begin
                Bit#(MAX_STREAM_IDS_PER_TYPE) wbits=walkActiveMask;wbits[order]=0;walkActiveMask<=wbits;
            end
        end
    endrule

    rule do_rewind (rewindRem != 0);
        AddressStreamCfg scfg = descriptors.sub(rewindOrder).stream;
        Vector#(8, UInt#(32)) cur = indexTable.sub(rewindOrder);
        if (pending[rewindOrder] == 0) begin
            for (Integer d = 0; d < 8; d = d + 1)
                cur[d] = (scfg.shape[d] > 0) ? (scfg.shape[d] - 1) : 0;
            Bit#(MAX_STREAM_IDS_PER_TYPE) pbits = pending; pbits[rewindOrder] = 1; pending <= pbits;
        end else begin
            Bool borrow = True;
            for (Integer d = 7; d >= 0; d = d - 1) begin
                if (borrow && scfg.shape[d] > 0) begin
                    if (cur[d] > 0) begin
                        cur[d] = cur[d] - 1;
                        borrow = False;
                    end else begin
                        cur[d] = scfg.shape[d] - 1;
                    end
                end
            end
        end
        indexTable.upd(rewindOrder, cur);
        if (rewindRem == 1 && cur == replicate(0)) begin
            Bit#(MAX_STREAM_IDS_PER_TYPE) obits = oooPrefetchedMask;
            obits[rewindOrder] = 0;
            oooPrefetchedMask <= obits;
            Bit#(MAX_STREAM_IDS_PER_TYPE) fbits = firstMask;
            fbits[rewindOrder] = 1;
            firstMask <= fbits;
        end
        rewindRem <= rewindRem - 1;
    endrule

    Vector#(2,Put#(ChannelMessageBits)) triggerPorts;
    for(Integer i=0;i<2;i=i+1) triggerPorts[i]=interface Put;
        method Action put(ChannelMessageBits bits);control[i].enq(compactTrigger(bits));endmethod
    endinterface;

    method Action write_config(PrefetchDescriptor d) if(!running);
        if(zeroExtend(d.order)>=UInt#(TAdd#(1,TLog#(MAX_STREAM_IDS_PER_TYPE)))'(fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE)))) $fatal(1,"prefetch order outside descriptor capacity");
        if(present[d.order]==1) $fatal(1,"duplicate prefetch order");
        if(!addressStreamReads(d.stream))
            $fatal(1,"prefetch issue requires a read");
        if(d.stream.bits_per_beat==0 || d.stream.bits_per_beat>fromInteger(valueOf(SizeOf#(Tile))))
            $fatal(1,"invalid prefetch useful width");
        if(d.stream.transposed && d.stream.bits_per_beat!=fromInteger(valueOf(SizeOf#(Tile))))
            $fatal(1,"prefetch transpose requires full tile");
        descriptors.upd(d.order,d);
        orderSids[d.order] <= d.sid;
        indexTable.upd(d.order,replicate(0));
        Bit#(MAX_STREAM_IDS_PER_TYPE) bits=present; bits[d.order]=1;
        Bit#(MAX_STREAM_IDS_PER_TYPE) sbits=selfStartMask; sbits[d.order]=(d.stream.start==tagged Self) ? 1 : 0;
        Bit#(MAX_STREAM_IDS_PER_TYPE) rbits=raggedMask; rbits[d.order]=addressStreamRagged(d.stream) ? 1 : 0;
        Bit#(MAX_STREAM_IDS_PER_TYPE) fbits=firstMask; fbits[d.order]=1;
        present<=bits;pending<=bits;
        selfStartMask<=sbits;raggedMask<=rbits;firstMask<=fbits;
        if (addressStreamRagged(d.stream)) preparation.enq(d.order);
    endmethod
    method Action start() if(!running);
`ifdef IO_ASYNC_DIAGNOSTICS
        // Observe the accepted start edge itself. The ordinary issue-state
        // rule runs only after the running register has changed. Preserve
        // that distinction instead of pretending a request was ready here.
        if(pending!=0) begin
            let ticks <- $time;
            $display("ASYNC_ISSUE_START cc=%0d file=%0d sid=%0d phase=%0d pending=1 running=%0d request_ready=%0d permitted=%0d grant_phase=%0d",
                ticks/10,cfg.file_path_id,descriptor.sid.id,descriptor.phase,
                pack(running),pack(ready),pack(grant && grantPhase==descriptor.phase),grantPhase);
        end
`endif
`ifndef SYNTHESIS
        let tracing <- $test$plusargs("trace-memory-addresses");traceReads<=tracing;
`endif
        running<=True;
    endmethod
    method Bool request_ready=ready;
    // Each advertised demand can return a grant after the registered hub
    // path. Reserve two frontend slots per outstanding demand (data + End).
    // These are promises against the existing window, not new payload RAM.
    method Bool request_headroom(UInt#(4) inFlightDemands);
        UInt#(32) committed=slots+2*zeroExtend(inFlightDemands)+needed;
        return ready && committed<=fromInteger(readWindow) && available>zeroExtend(inFlightDemands);
    endmethod

    method PrefetchOrder request_order=order;
    method Bit#(8) request_phase=hasReady ? descriptor.phase : '1;
    method Action read_grant(Bool allowed,Bit#(8) phase);
        grant<=allowed;grantPhase<=phase;
    endmethod
    interface Get request;
        method ActionValue#(AddressRequest) get if(ready && grant && grantPhase==descriptor.phase);
            UInt#(128) address=zeroExtend(selfStart ? cfg.base : runBase);
            for(Integer d=0;d<8;d=d+1) address=address+zeroExtend(index[d])*zeroExtend(cfg.stride[d]);
            if(address>zeroExtend(UInt#(64)'(maxBound))) $fatal(1,"prefetch address overflow");
`ifndef SYNTHESIS
            if(traceReads) begin
                let ticks <- $time;
                $display("[AR_TRACE CC:%0d file_path_id:%0d address:%0d bits:%0d]",ticks/10,cfg.file_path_id,address,cfg.bits_per_beat);
            end
`endif
            match {.st, .lt, .last} = addressStreamStops(ext,index);
            StopToken trigger = 0; StopToken addSt = 0; TileSt addLt = 0;
            Bool merge = False;
            case (cfg.start) matches
                tagged Pulse .p: begin trigger = p.trigger_rank; addSt = inputSt; addLt = inputLt; merge = True; end
                tagged IndexedPulse .p: begin trigger = p.trigger_rank; addSt = inputSt; addLt = inputLt; merge = True; end
                tagged IndexedRange .k: if (!k.last_only) begin
                    trigger = k.trigger_rank; merge = True;
                    if (remaining == 1) begin
                        if (inputSt == maxBound || inputLt == maxBound) $fatal(1, "AddressStream KV stop overflow");
                        addSt = inputSt+1; addLt = inputLt+1;
                    end
                end
                default: begin end
            endcase
            // Widen before arithmetic so malformed ranks cannot silently wrap.
            if (merge) begin
                UInt#(16) sumSt = zeroExtend(st)+zeroExtend(addSt);
                UInt#(16) sumLt = zeroExtend(lt)+zeroExtend(addLt);
                TileSt ltTrigger = trigger > 2 ? trigger-2 : 0;
                Bool finalLogical = True;
                StopToken rank = 0;
                for (Integer d=7; d>=0; d=d-1) if (cfg.shape[d] != 0) begin
                    rank = rank+1;
                    if (rank > 2) finalLogical = finalLogical && index[d] == ext[d]-1;
                end
                if (last) begin
                    if (sumSt < zeroExtend(trigger) || sumSt-zeroExtend(trigger) > zeroExtend(StopToken'(maxBound)))
                        $fatal(1, "AddressStream stop rank underflow/overflow");
                    st = truncate(sumSt-zeroExtend(trigger));
                end
                if (finalLogical) begin
                    if (sumLt < zeroExtend(ltTrigger) || sumLt-zeroExtend(ltTrigger) > zeroExtend(TileSt'(maxBound)))
                        $fatal(1, "AddressStream logical stop rank underflow/overflow");
                    lt = truncate(sumLt-zeroExtend(ltTrigger));
                end
            end
            // Scalar metadata carries no logical-tile level; the
            // pipelined path computes stops here rather than in put.
            if (cfg.scalar_metadata) lt = 0;
            PortID port=0;
            if(cfg.direction matches tagged Read .r) port=zeroExtend(r.output_idx);
            responses.enq(PrefetchResponseMeta{order:order,id:GlobalPortID{sid:descriptor.sid,pid:port},bits:cfg.bits_per_beat,
                transposed:cfg.transposed,st:st,lt:cfg.scalar_metadata ? 0 : lt,last:selfStart && last,emptyEnd:False});
            if(lastStoreOrder != tagged Valid order) begin
                storeOrders.enq(order);
            end
            lastStoreOrder <= (last && selfStart) ? tagged Invalid : tagged Valid order;
            if(order != triggerOrder && selfStart && raggedMask[order] == 0) begin
                Bit#(MAX_STREAM_IDS_PER_TYPE) obits = oooPrefetchedMask;
                obits[order] = 1;
                oooPrefetchedMask <= obits;
            end
            slots_added<=needed;
            responsesPending[1]<=responsesPending[1]+1;
            Vector#(8,UInt#(32)) next=index;
            Bool carry=True;
            for(Integer d=7;d>=0;d=d-1) if(cfg.shape[d]!=0 && carry) begin
                if(index[d]==ext[d]-1) next[d]=0;
                else begin next[d]=index[d]+1;carry=False;end
            end
            indexTable.upd(order,next);
            Bit#(MAX_STREAM_IDS_PER_TYPE) fbits=firstMask;fbits[order]=(selfStart && last) ? 1 : 0;firstMask<=fbits;
            if(last && selfStart) begin
                Bit#(MAX_STREAM_IDS_PER_TYPE) rem=pending;rem[order]=0;pending<=rem;
            end else if(last) begin
                if(remaining>1) begin
                    remainingTable.upd(order,remaining-1);
                    if(cfg.start matches tagged IndexedRange .k) begin
                        if(runBase>maxBound-k.position_stride) $fatal(1,"prefetch KV overflow");
                        runBaseTable.upd(order,runBase+k.position_stride);
                    end
                end else begin
                    Bit#(MAX_STREAM_IDS_PER_TYPE) wbits=walkActiveMask;wbits[order]=0;walkActiveMask<=wbits;
                end
            end
            return AddressRequest{address:truncate(address),bits:cfg.bits_per_beat,data:0,write:False
`ifdef RAMULATOR_IO
                ,file_id:cfg.file_path_id,scalar_metadata:cfg.scalar_metadata,occ_tier:0
`endif
                };
        endmethod
    endinterface
    interface Put response;
        // Accept data independently of response ownership and End markers.
        // The existing payload window now holds raw Tiles. Metadata is joined
        // only when the store side consumes a Tile; no second data FIFO exists.
        method Action put(Tile tile) if(responsesPending[0]!=0);
            outputQueue.enq(tile);
            responsesPending[0]<=responsesPending[0]-1;
        endmethod
    endinterface
    interface Get store_context;
        method ActionValue#(PrefetchDescriptor) get;
            let n=storeOrders.first;storeOrders.deq;
            Bit#(MAX_STREAM_IDS_PER_TYPE) ebits=emptyPendingMask;ebits[n]=0;emptyPendingMask<=ebits;
            return descriptors.sub(n);
        endmethod
    endinterface
    interface Get output_stream;
        method ActionValue#(ChannelMessageBits) get;
            ChannelMessageBits message=?;
            if(pendingEnd matches tagged Valid .owner) begin
                message=pack(ChannelMessage{id:owner,body:tagged Tag_EndToken});
                pendingEnd<=tagged Invalid;
            end else begin
                let m=responses.first;responses.deq;
                if(m.emptyEnd) begin
                    message=pack(ChannelMessage{id:m.id,body:tagged Tag_EndToken});
                end else begin
                    let tile=outputQueue.first;outputQueue.deq;
                    Tile transformed=m.transposed ? transpose_tile(tile) : tile;
                    Tile mask='1;
                    if(m.bits<fromInteger(valueOf(SizeOf#(Tile)))) mask=(1<<m.bits)-1;
                    message=pack(ChannelMessage{id:m.id,body:tagged Tag_Data tuple3(tagged Tag_Tile (transformed&mask),m.st,m.lt)});
                    if(m.last) pendingEnd<=tagged Valid m.id;
                end
            end
            slot_retired.send;
            return message;
        endmethod
    endinterface
    method Bool issued(PrefetchOrder n)=running && present[n]==1 && pending[n]==0;
    method Bool has_unissued=pending!=0;
    method Bool request_is_ooo=hasReady && order!=triggerOrder;
    method Bool in_order_ready=hasReady && order==triggerOrder;
    method Maybe#(StreamID) last_ooo_sid=(running && activeOooMask!=0) ? tagged Valid orderSids[latest(activeOooMask)] : tagged Invalid;
    method Maybe#(StreamID) highest_loaded_sid_after(PrefetchOrder exec_order, Bit#(MAX_STREAM_IDS_PER_TYPE) loaded);
        UInt#(TAdd#(1, TLog#(MAX_STREAM_IDS_PER_TYPE))) shiftAmt = zeroExtend(exec_order) + 1;
        Bit#(MAX_STREAM_IDS_PER_TYPE) allOnes = '1;
        Bit#(MAX_STREAM_IDS_PER_TYPE) afterMask = allOnes << shiftAmt;
        Bit#(MAX_STREAM_IDS_PER_TYPE) candMask = present & loaded & selfStartMask & ~raggedMask & afterMask;
        return (running && candMask != 0) ? tagged Valid orderSids[latest(candMask)] : tagged Invalid;
    endmethod
    method Bool can_rewind=running && rewindRem==0 && slots==0 && responsesPending[0]==0 && !storeOrders.notEmpty;
    method ActionValue#(Maybe#(PrefetchOrder)) rewind_sid(StreamID sid, UInt#(16) count) if (running && rewindRem==0 && slots==0 && responsesPending[0]==0 && !storeOrders.notEmpty);
        Maybe#(PrefetchOrder) matchedOrder = tagged Invalid;
        for (Integer i = 0; i < valueOf(MAX_STREAM_IDS_PER_TYPE); i = i + 1)
            if (present[i] == 1 && orderSids[i] == sid)
                matchedOrder = tagged Valid fromInteger(i);
        if (count != 0 &&& matchedOrder matches tagged Valid .mo) begin
            rewindOrder <= mo;
            rewindRem <= count;
            return tagged Valid mo;
        end else begin
            return tagged Invalid;
        end
    endmethod
    method Bool done=running && rewindRem==0 && pending==0 && slots==0 && !storeOrders.notEmpty;
    interface triggers=triggerPorts;
    method Maybe#(StreamID) trigger_owner=running && pending!=0 && !trigSelfStart ? tagged Valid trigDescriptor.sid : tagged Invalid;
    method Maybe#(LocalPortID) trigger_port0;
        Maybe#(LocalPortID) port=tagged Invalid;
        case(trigCfg.start) matches
            tagged Pulse .p:port=tagged Valid p.input_idx;
            tagged IndexedPulse .p:port=tagged Valid p.input_idx;
            tagged Address .p:port=tagged Valid p.input_idx;
            tagged IndexedRange .k:port=tagged Valid k.idx_in_idx;
            default: begin end
        endcase
        return port;
    endmethod
    method Maybe#(LocalPortID) trigger_port1;
        Maybe#(LocalPortID) port=tagged Invalid;
        if(trigCfg.start matches tagged IndexedRange .k) port=tagged Valid k.len_in_idx;
        return port;
    endmethod
    method Action storage_space(UInt#(32) freeSlots);available<=freeSlots;endmethod
    method UInt#(16) request_quota=descriptor.quota;
    method Maybe#(UInt#(16)) request_ooo_quota=descriptor.ooo_quota;
    method UInt#(32) reserved_slots=slots;
    method Int#(32) request_file_id=cfg.file_path_id;
    method Bool request_scalar_metadata=cfg.scalar_metadata;
    method Bit#(MAX_STREAM_IDS_PER_TYPE) empty_pending_orders=emptyPendingMask;
    method PrefetchOrder trigger_order=triggerOrder;
    method Action trigger_ctx_room(Bool ok); trigCtxRoom <= ok; endmethod
endmodule
endpackage
