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

typedef UInt#(TLog#(MAX_STREAM_IDS_PER_TYPE)) PrefetchOrder;
typedef struct {
    PrefetchOrder order;
    AddressStreamCfg stream;
    StreamID sid;
    Bit#(8) phase;
    UInt#(16) quota;
} PrefetchDescriptor deriving (Bits,Eq,FShow);
typedef struct {
    GlobalPortID id;
    UInt#(32) bits;
    Bool transposed;
    StopToken st;
    TileSt lt;
    Bool last;
    Bool emptyEnd;
} PrefetchResponseMeta deriving (Bits,Eq,FShow);

// A private candidate for the existing IO frontend, not another simulator.
// Replaces the frontend's existing response window; never instantiate beside
// that frontend. Descriptor/response ownership can advance independently.
interface IOPrefetchIssue;
    method Action write_config(PrefetchDescriptor descriptor);
    method Action start();
    method Bool request_ready();
    method Bool request_headroom(UInt#(4) inFlightDemands);
    method Bit#(8) request_phase();
    method Action read_grant(Bool allowed, Bit#(8) phase);
    interface Get#(AddressRequest) request;
    interface Put#(Tile) response;
    interface Get#(PrefetchDescriptor) store_context;
    interface Get#(ChannelMessageBits) output_stream;
    method Bool has_unissued();
    method Bool done();
    method UInt#(9) reserved_slots();
    method Int#(32) request_file_id();
    method Bool request_scalar_metadata();
endinterface

module mkIOPrefetchIssue(IOPrefetchIssue);
    RegFile#(PrefetchOrder,PrefetchDescriptor) descriptors <- mkRegFileFull;
    Reg#(Bit#(MAX_STREAM_IDS_PER_TYPE)) present <- mkReg(0);
    Reg#(Bit#(MAX_STREAM_IDS_PER_TYPE)) pending <- mkReg(0);
    Reg#(Bool) running <- mkReg(False);
`ifndef SYNTHESIS
    Reg#(Bool) traceReads <- mkReg(False);
`endif
    Reg#(Vector#(8,UInt#(32))) index <- mkReg(replicate(0));
    Reg#(Bool) first <- mkReg(True);
    FIFOF#(PrefetchOrder) storeOrders <- mkSizedFIFOF(valueOf(MAX_STREAM_IDS_PER_TYPE));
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

    // Metadata only. One record per accepted memory read or empty-stream End.
`ifdef RAMULATOR_IO
    Integer readWindow=256;
`else
    Integer readWindow=8;
`endif
    FIFOF#(PrefetchResponseMeta) responses <- mkSizedFIFOF(readWindow);
    // Exactly the existing large frontend's 256-slot output window.
`ifdef RAMULATOR_IO
    FIFOF#(Tile) outputQueue <- mkAddressStreamHBMQueue;
`else
    FIFOF#(Tile) outputQueue <- mkAddressStreamQueue;
`endif
    Reg#(UInt#(9)) slots[2] <- mkCReg(2,0);
    Reg#(UInt#(9)) responsesPending[2] <- mkCReg(2,0);
    Reg#(Maybe#(GlobalPortID)) pendingEnd <- mkReg(tagged Invalid);
    Wire#(Bool) grant <- mkDWire(False);
    Wire#(Bit#(8)) grantPhase <- mkDWire('1);

    function PrefetchOrder earliest(Bit#(MAX_STREAM_IDS_PER_TYPE) mask);
        PrefetchOrder n=0;
        for(Integer i=valueOf(MAX_STREAM_IDS_PER_TYPE)-1;i>=0;i=i-1)
            if(mask[i]==1) n=fromInteger(i);
        return n;
    endfunction
    let order=earliest(pending);
    let descriptor=descriptors.sub(order);
    let cfg=descriptor.stream;
    let suffixes=suffixTables.sub(order);
    let ext=addressStreamExtents(cfg,index,suffixes);
    Bool metadataReady=!addressStreamRagged(cfg) || prepared[order]==1;
    Bool empty=addressStreamEmpty(cfg,index,suffixes);
    match {.st,.lt,.last}=addressStreamStops(ext,index);
    UInt#(9) needed=last ? 2 : 1; // reserve the End slot as well as its data
    Bool ready=running && pending!=0 && metadataReady && !empty && slots[1]+needed<=fromInteger(readWindow);

`ifdef IO_ASYNC_DIAGNOSTICS
    Reg#(Maybe#(Bit#(256))) previousDiagnostic <- mkReg(tagged Invalid);
    // Observe only beginning-of-cycle reservation state; port1 belongs to
    // request issue and must not be mixed into this rule with output port0.
    rule diagnostic_issue_state (running && present!=0);
        let owner=descriptors.sub(earliest(pending!=0 ? pending : present));
        Bool hasWork=pending!=0;
        Bool meta=!hasWork || metadataReady;
        Bool noLeaf=hasWork && empty;
        Bool preReady=hasWork && meta && !noLeaf && slots[0]+needed<=fromInteger(readWindow);
        Bool permitted=hasWork && grant && grantPhase==owner.phase;
        Bit#(256) state=zeroExtend(pack(tuple2(tuple8(pending,slots[0],meta,noLeaf,grant,grantPhase,first,owner.sid),tuple2(preReady,last))));
        if(previousDiagnostic!=tagged Valid state) begin
            let ticks <- $time;
            $display("ASYNC_ISSUE cc=%0d file=%0d sid=%0d phase=%0d active=%0d pending=%0d metadata=%0d occupied=%0d window=%0d pre_request_ready=%0d permitted=%0d grant_phase=%0d",
                ticks/10,owner.stream.file_path_id,owner.sid.id,owner.phase,pack(hasWork),pack(hasWork),pack(meta),slots[0],readWindow,pack(preReady),pack(permitted),grantPhase);
            previousDiagnostic<=tagged Valid state;
        end
    endrule
`endif

    // End belongs to the output stream, not the response input. Existing
    // per-read metadata owns the stream; the data window holds raw Tiles.
    // Both final-data Ends and empty contexts leave response acceptance free.

    // Empty ragged subtrees have no external read. Preserve stream End in
    // the same ordered response-metadata FIFO, so it cannot bypass old data.
    rule skip_empty (running && pending!=0 && metadataReady && empty && slots[1]<fromInteger(readWindow));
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
        index<=next;
        if(carry) begin
            if(!first) $fatal(1,"ragged final leaf did not terminate stream");
            PortID port=0;
            if(cfg.direction matches tagged Read .r) port=zeroExtend(r.output_idx);
            responses.enq(PrefetchResponseMeta{id:GlobalPortID{sid:descriptor.sid,pid:port},bits:cfg.bits_per_beat,
                transposed:cfg.transposed,st:0,lt:0,last:True,emptyEnd:True});
            storeOrders.enq(order);slots[1]<=slots[1]+1;
            Bit#(MAX_STREAM_IDS_PER_TYPE) bits=pending;bits[order]=0;pending<=bits;
            first<=True;
        end
    endrule

    method Action write_config(PrefetchDescriptor d) if(!running);
        if(zeroExtend(d.order)>=UInt#(TAdd#(1,TLog#(MAX_STREAM_IDS_PER_TYPE)))'(fromInteger(valueOf(MAX_STREAM_IDS_PER_TYPE)))) $fatal(1,"prefetch order outside descriptor capacity");
        if(present[d.order]==1) $fatal(1,"duplicate prefetch order");
        if(!addressStreamReads(d.stream) || d.stream.start!=tagged Self)
            $fatal(1,"prefetch issue requires a static read");
        for(Integer n=0;n<7;n=n+1)
            if(d.stream.ragged[n] && d.stream.shape[n]>64) $fatal(1,"prefetch ragged index exceeds table");
        if(addressStreamRagged(d.stream)) preparation.enq(d.order);
        if(d.stream.bits_per_beat==0 || d.stream.bits_per_beat>fromInteger(valueOf(SizeOf#(Tile))))
            $fatal(1,"invalid prefetch useful width");
        if(d.stream.transposed && d.stream.bits_per_beat!=fromInteger(valueOf(SizeOf#(Tile))))
            $fatal(1,"prefetch transpose requires full tile");
        descriptors.upd(d.order,d);
        Bit#(MAX_STREAM_IDS_PER_TYPE) bits=present; bits[d.order]=1;
        present<=bits;pending<=bits;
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
        UInt#(16) committed=zeroExtend(slots[1])+2*zeroExtend(inFlightDemands)+zeroExtend(needed);
        return ready && committed<=fromInteger(readWindow);
    endmethod

    method Bit#(8) request_phase=pending!=0 ? descriptor.phase : '1;
    method Action read_grant(Bool allowed,Bit#(8) phase);
        grant<=allowed;grantPhase<=phase;
    endmethod
    interface Get request;
        method ActionValue#(AddressRequest) get if(ready && grant && grantPhase==descriptor.phase);
            UInt#(128) address=zeroExtend(cfg.base);
            for(Integer d=0;d<8;d=d+1) address=address+zeroExtend(index[d])*zeroExtend(cfg.stride[d]);
            if(address>zeroExtend(UInt#(64)'(maxBound))) $fatal(1,"prefetch address overflow");
`ifndef SYNTHESIS
            if(traceReads) begin
                let ticks <- $time;
                $display("[AR_TRACE CC:%0d file_path_id:%0d address:%0d bits:%0d]",ticks/10,cfg.file_path_id,address,cfg.bits_per_beat);
            end
`endif
            PortID port=0;
            if(cfg.direction matches tagged Read .r) port=zeroExtend(r.output_idx);
            responses.enq(PrefetchResponseMeta{id:GlobalPortID{sid:descriptor.sid,pid:port},bits:cfg.bits_per_beat,
                transposed:cfg.transposed,st:st,lt:cfg.scalar_metadata ? 0 : lt,last:last,emptyEnd:False});
            if(first) storeOrders.enq(order);
            slots[1]<=slots[1]+needed;
            responsesPending[1]<=responsesPending[1]+1;
            Vector#(8,UInt#(32)) next=index;
            Bool carry=True;
            for(Integer d=7;d>=0;d=d-1) if(cfg.shape[d]!=0 && carry) begin
                if(index[d]==ext[d]-1) next[d]=0;
                else begin next[d]=index[d]+1;carry=False;end
            end
            index<=next;first<=last;
            if(last) begin
                Bit#(MAX_STREAM_IDS_PER_TYPE) remaining=pending;remaining[order]=0;pending<=remaining;
            end
            return AddressRequest{address:truncate(address),bits:cfg.bits_per_beat,data:0,write:False
`ifdef RAMULATOR_IO
                ,file_id:cfg.file_path_id,scalar_metadata:cfg.scalar_metadata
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
            slots[0]<=slots[0]-1;
            return message;
        endmethod
    endinterface
    method Bool has_unissued=pending!=0;
    method Bool done=running && pending==0 && slots[0]==0 && !storeOrders.notEmpty;
    method UInt#(9) reserved_slots=slots[0];
    method Int#(32) request_file_id=cfg.file_path_id;
    method Bool request_scalar_metadata=cfg.scalar_metadata;
endmodule
endpackage
