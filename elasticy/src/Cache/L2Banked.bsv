package L2Banked;

import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import ClientServer::*;
import RegFile::*;
import CacheTypes::*;
import L2Cache::*;
import Types::*;
import Parameters::*;
import ConfigReg::*;

`ifdef DAM_RUNTIME_KNOBS
// The shared L2 node reads the cache limits once at reset (node_bridge.cpp):
// it pools the (100 - DAM_CACHE_L1_PERCENT)% of every memory endpoint's
// DAM_PMU_SETS capacity that the L1s do not keep, and DAM_CACHE_HINTS selects
// whether deallocation hints are honored.
import "BDPI" dam_pmu_sets_limit = function ActionValue#(Bit#(32)) l2BaseSets();
import "BDPI" dam_cache_l1_percent = function ActionValue#(Bit#(32)) l2L1Percent();
import "BDPI" dam_cache_hints = function ActionValue#(Bit#(32)) l2Hints();
`endif
import PMUTypes::*;
import Semi_FIFOF::*;
import AXI4_Types::*;

// Bounded, address-interleaved, nonblocking L2. Data arrays are behavioral
// SRAM models: each bank budgets one tile transfer per cycle, hence a line
// data access occupies lineSize cycles. Tag-only miss admission can overlap
// data transfers. This is an architectural model, not a SRAM timing model.

typedef enum { MFree, MWriteback, MRead, MReading, MReady } MissState
    deriving (Bits, Eq, FShow);
typedef struct {
    MissState state;
    VirtualAddr addr;
    VirtualAddr victim;
    UInt#(32) set;
    UInt#(32) way;
    Bool victimPending;
} BankMiss deriving (Bits, Eq, FShow);
typedef struct {
    CacheLineReq#(n) req;
    UInt#(32) port;
} BankWaiter#(numeric type n) deriving (Bits, Eq, FShow);
typedef struct {
    CacheLineReq#(n) req;
    UInt#(32) port;
    UInt#(32) way;
    UInt#(32) freeSlot;
    Maybe#(UInt#(32)) mergeSlot;
    Bool hit;
} BankDecision#(numeric type n) deriving (Bits, Eq, FShow);
typedef struct {
    CacheLineReq#(n) req;
    UInt#(32) slot;
} BankMemoryReq#(numeric type n) deriving (Bits, Eq, FShow);
typedef struct {
    Vector#(n, CacheTile) data;
    UInt#(32) slot;
    Bool write;
} BankMemoryResp#(numeric type n) deriving (Bits, Eq, FShow);
typedef struct {
    Bool valid;
    Bool dirty;
    VirtualAddr addr;
    Bit#(n) dead;
} BankTag#(numeric type n) deriving (Bits, Eq, FShow);

interface L2Bank#(numeric type n, numeric type ports, numeric type ways, numeric type mshrs);
    interface Vector#(ports, Server#(CacheLineReq#(n), CacheLineResp#(n))) upstream;
    interface Client#(BankMemoryReq#(n), BankMemoryResp#(n)) memory;
    method Action displayStats();
endinterface

// Integer configuration is constant at elaboration, allowing non-power-of-two
// capacities without throwing away sets or aliasing addresses.
module mkL2Bank#(Integer sets, Integer banks, Integer wbDepth)(L2Bank#(n, ports, ways, mshrs))
    provisos (Add#(1, a, ports), Add#(1, b, n));
    Integer ways=valueOf(ways);
    Integer mshrs=valueOf(mshrs);
    // Run-time limits: only the first rg_active_sets sets of this bank are
    // indexed (tags keep the full line address), and rg_hints gates the
    // deallocation hints. Outside DAM nodes the build applies unchanged.
    Reg#(UInt#(32)) rg_active_sets <- mkConfigReg(fromInteger(sets));
`ifdef CACHE_NO_DEALLOC
    Reg#(Bool) rg_hints <- mkConfigReg(False);
`else
    Reg#(Bool) rg_hints <- mkConfigReg(True);
`endif
`ifdef DAM_RUNTIME_KNOBS
`ifdef CACHE_CHIP_ENDPOINTS
    Reg#(Bool) rg_knobs_read <- mkReg(False);
    rule read_cache_knobs (!rg_knobs_read);
        let limit <- l2BaseSets;
        let percent <- l2L1Percent;
        let hints <- l2Hints;
        UInt#(32) base = limit == 0 ? fromInteger(valueOf(SETS)) : unpack(limit);
        UInt#(32) tiles = fromInteger(`CACHE_CHIP_ENDPOINTS) * base
            * fromInteger(valueOf(FRAMES_PER_SET)) * (100 - unpack(percent)) / 100;
        UInt#(32) set_tiles = fromInteger(banks * ways * valueOf(n));
        if (tiles == 0 || tiles % set_tiles != 0 || tiles / set_tiles > fromInteger(sets))
            $fatal(1, "L2: a %0d-tile run-time capacity is not a whole number of %0d-tile set groups within the built %0d sets per bank (an all-L1 split needs the bypass L2)",
                   tiles, set_tiles, sets);
        rg_active_sets <= tiles / set_tiles;
        rg_hints <= hints != 0;
        rg_knobs_read <= True;
    endrule
`endif
`endif
    // Geometry and scoreboard sizes are compile-time parameters.
    Vector#(ways, RegFile#(UInt#(32), BankTag#(n))) tags <- replicateM(mkRegFile(0, fromInteger(sets-1)));
    Vector#(ways, RegFile#(UInt#(32), UInt#(32))) ranks <- replicateM(mkRegFile(0, fromInteger(sets-1)));
    Vector#(ways, RegFile#(UInt#(32), Vector#(n,CacheTile))) data <- replicateM(mkRegFile(0, fromInteger(sets-1)));
    Vector#(mshrs, Reg#(BankMiss)) miss <- replicateM(mkReg(BankMiss {
        state:MFree, addr:unpack(0), victim:unpack(0), set:0, way:0, victimPending:False}));
    Vector#(mshrs, FIFOF#(BankWaiter#(n))) waiters <- replicateM(mkSizedFIFOF(8));
    Vector#(ports, FIFOF#(CacheLineReq#(n))) requests <- replicateM(mkSizedFIFOF(2));
    Vector#(ports, FIFOF#(CacheLineResp#(n))) responses <- replicateM(mkSizedFIFOF(2));
    FIFOF#(BankMemoryReq#(n)) writebacks <- mkSizedFIFOF(wbDepth);
    FIFOF#(BankMemoryReq#(n)) memReq <- mkSizedFIFOF(2);
    FIFOF#(BankMemoryResp#(n)) memResp <- mkSizedFIFOF(2);
    Reg#(Maybe#(BankDecision#(n))) decision<-mkReg(tagged Invalid);
    Reg#(UInt#(32)) wbUsed <- mkReg(0);
    Reg#(UInt#(32)) initSet <- mkReg(0);
    Reg#(Bool) initialized <- mkReg(False);
    Reg#(UInt#(32)) rr <- mkReg(0);
    Reg#(UInt#(32)) missRR <- mkReg(0);
    Reg#(UInt#(32)) retireRR <- mkReg(0);
    Reg#(UInt#(32)) dataBusy <- mkReg(0);
    Reg#(UInt#(32)) hits <- mkReg(0);
    Reg#(UInt#(32)) misses <- mkReg(0);
    Reg#(UInt#(32)) merges <- mkReg(0);
    Reg#(UInt#(32)) fills <- mkReg(0);
    Reg#(UInt#(32)) evictions <- mkReg(0);

    function VirtualAddr aligned(VirtualAddr addr);
        addr.tile_idx = (addr.tile_idx / fromInteger(valueOf(n))) * fromInteger(valueOf(n));
        return addr;
    endfunction
    function UInt#(32) setOf(VirtualAddr addr);
        // Same hash as the bank selector; remove bank bits before set modulo.
        Bit#(VAddrWidth) raw = pack(addr);
        Bit#(VAddrWidth) h = (raw / fromInteger(valueOf(n))) ^ (raw >> 34);
        return unpack(truncate((h / fromInteger(banks)) % zeroExtend(pack(rg_active_sets))));
    endfunction
    function Action touch(UInt#(32) s, UInt#(32) w);
        action
            let old = ranks[w].sub(s);
            for(Integer j=0;j<ways;j=j+1) begin
                let r=ranks[j].sub(s);
                ranks[j].upd(s, fromInteger(j)==w ? 0 : (r<old ? r+1 : r));
            end
        endaction
    endfunction
    function Bool locked(UInt#(32) s, UInt#(32) w);
        Bool busy=False;
        for(Integer m=0;m<mshrs;m=m+1)
            busy=busy || (miss[m].state!=MFree && miss[m].set==s && miss[m].way==w);
        return busy;
    endfunction
    rule initialize (!initialized);
        for(Integer w=0;w<ways;w=w+1) begin
            tags[w].upd(initSet, BankTag {valid:False,dirty:False,addr:unpack(0),dead:0});
            ranks[w].upd(initSet,fromInteger(w));
        end
        if(initSet==fromInteger(sets-1)) initialized<=True;
        else initSet<=initSet+1;
    endrule
    rule transferTick(dataBusy!=0);
        dataBusy<=dataBusy-1;
    endrule

    // Dirty victim writes are acknowledged before a dependent read is issued.
    // The victim address remains protected until acknowledgement, preventing
    // a re-request from fetching stale backing data.
    rule sendWriteback;
        memReq.enq(writebacks.first); writebacks.deq;
    endrule
    function Bool hasState(MissState state);
        Bool found=False;
        for(Integer m=0;m<mshrs;m=m+1) found=found || miss[m].state==state;
        return found;
    endfunction
    rule sendRead (!writebacks.notEmpty && hasState(MRead));
        Maybe#(UInt#(32)) chosen=tagged Invalid;
        for(Integer j=0;j<mshrs;j=j+1) begin
            UInt#(32) m=(missRR+fromInteger(j)) % fromInteger(mshrs);
            if(!isValid(chosen) && miss[m].state==MRead) chosen=tagged Valid m;
        end
        if(chosen matches tagged Valid .m) begin
            let e=miss[m];
            memReq.enq(BankMemoryReq {slot:m,req:CacheLineReq {
                reqType:CacheReq_Read,addr:e.addr,data:replicate(defaultCacheTile()),
                deadMask:0,writeMask:0,txn:cacheTxn(False,0)}});
            e.state=MReading; miss[m]<=e;
            missRR<=(m+1)%fromInteger(mshrs);
        end
    endrule
    rule memoryCompletion (initialized && dataBusy==0 && !isValid(decision));
        let r=memResp.first;
        let e=miss[r.slot];
        if(r.write) begin
            e.victimPending=False;
            // Full-line allocations already have their data installed.
            let first=waiters[r.slot].first.req;
            e.state=(first.reqType==CacheReq_Write && first.writeMask==~0) ? MReady : MRead;
            wbUsed<=wbUsed-1;
        end else begin
            data[e.way].upd(e.set,r.data);
            tags[e.way].upd(e.set,BankTag {valid:True,dirty:False,addr:e.addr,dead:0});
            e.state=MReady;
            fills<=fills+1;
            dataBusy<=fromInteger(valueOf(n)-1);
        end
        miss[r.slot]<=e;
        memResp.deq;
    endrule

    // Apply queued same-line requests in order. Reads share one refill;
    // writes arriving during a miss wait rather than racing the refill.
    rule retire (initialized && dataBusy==0 && !memResp.notEmpty && hasState(MReady) && !isValid(decision));
        Maybe#(UInt#(32)) chosen=tagged Invalid;
        for(Integer j=0;j<mshrs;j=j+1) begin
            UInt#(32) m=(retireRR+fromInteger(j))%fromInteger(mshrs);
            if(!isValid(chosen) && miss[m].state==MReady) chosen=tagged Valid m;
        end
        if(chosen matches tagged Valid .m) begin
            let e=miss[m];
            if(waiters[m].notEmpty) begin
                let x=waiters[m].first;
                let t=tags[e.way].sub(e.set);
                Vector#(n,CacheTile) d=data[e.way].sub(e.set);
                if(x.req.reqType==CacheReq_Write) begin
                    for(Integer j=0;j<valueOf(n);j=j+1)
                        if(x.req.writeMask[j]==1) d[j]=x.req.data[j];
                    t.dirty=True;
                    t.dead=(t.dead & ~x.req.writeMask) | (x.req.deadMask & x.req.writeMask);
                    data[e.way].upd(e.set,d);
                end else begin
                    if(rg_hints) begin
                        t.dead=t.dead | x.req.deadMask;
                        if(t.dead==~0) t.dirty=False;
                    end
                end
                tags[e.way].upd(e.set,t);
                responses[x.port].enq(CacheLineResp {data:d,txn:x.req.txn});
                waiters[m].deq;
                touch(e.set,e.way);
                dataBusy<=fromInteger(valueOf(n)-1);
            end else begin
                e.state=MFree; miss[m]<=e;
            end
            retireRR<=(m+1)%fromInteger(mshrs);
        end
    endrule

    // Round-robin input arbitration: one tag lookup/admission per bank.
    // A stalled input loses its turn, allowing unrelated ports to progress.
    rule accept (initialized && !memResp.notEmpty && !hasState(MReady) && !isValid(decision));
        Bool readyMiss=False;
        Maybe#(UInt#(32)) free=tagged Invalid;
        for(Integer m=0;m<mshrs;m=m+1) begin
            if(miss[m].state==MReady) readyMiss=True;
            if(!isValid(free) && miss[m].state==MFree) free=tagged Valid fromInteger(m);
        end
        Maybe#(UInt#(32)) chosen=tagged Invalid;
        UInt#(32) chosenWay=0;
        Maybe#(UInt#(32)) chosenMerge=tagged Invalid;
        Bool chosenHit=False;
        Maybe#(UInt#(32)) candidate=tagged Invalid;
        for(Integer p=0;p<valueOf(ports);p=p+1) begin
            UInt#(32) k=(rr+fromInteger(p))%fromInteger(valueOf(ports));
            if(requests[k].notEmpty && !isValid(candidate)) candidate=tagged Valid k;
        end
        if(candidate matches tagged Valid .k) begin
                // Rotate even if this head cannot proceed, avoiding starvation
                // without assuming simultaneous tag lookups for every port.
                rr<=(k+1)%fromInteger(valueOf(ports));
                let q=requests[k].first;
                let a=aligned(q.addr); let s=setOf(a);
                Maybe#(UInt#(32)) merging=tagged Invalid;
                Bool hazard=False;
                for(Integer m=0;m<mshrs;m=m+1) begin
                    if(miss[m].state!=MFree && miss[m].addr==a) merging=tagged Valid fromInteger(m);
                    if(miss[m].victimPending && miss[m].victim==a) hazard=True;
                end
                Maybe#(UInt#(32)) hit=tagged Invalid;
                Maybe#(UInt#(32)) victim=tagged Invalid;
                Bool invalid=False; UInt#(32) oldest=0;
                for(Integer w=0;w<ways;w=w+1) begin
                    let t=tags[w].sub(s); let rank=ranks[w].sub(s);
                    if(t.valid && t.addr==a) hit=tagged Valid fromInteger(w);
                    if(!locked(s,fromInteger(w))) begin
                        if(!t.valid && !invalid) begin victim=tagged Valid fromInteger(w); invalid=True; end
                        else if(!invalid && (!isValid(victim) || rank>=oldest)) begin
                            victim=tagged Valid fromInteger(w); oldest=rank;
                        end
                    end
                end
                Bool can=False; UInt#(32) w=fromMaybe(0,victim);
                if(merging matches tagged Valid .m)
                    can=q.reqType==CacheReq_Read && waiters[m].notFull && !readyMiss;
                else if(hit matches tagged Valid .h) begin
                    w=h; can=dataBusy==0 && !readyMiss && !locked(s,h) && responses[k].notFull;
                end else if(isValid(victim) && isValid(free)) begin
                    let t=tags[w].sub(s);
                    can=!readyMiss && dataBusy==0 && (!t.valid || !t.dirty || wbUsed<fromInteger(wbDepth));
                end
                if(can && !hazard) begin chosen=tagged Valid k; chosenWay=w;
                    chosenMerge=merging; chosenHit=isValid(hit); end
        end
        if(chosen matches tagged Valid .p) begin
            decision<=tagged Valid BankDecision {req:requests[p].first,port:p,
                way:chosenWay,freeSlot:fromMaybe(0,free),mergeSlot:chosenMerge,hit:chosenHit};
            requests[p].deq;
        end
    endrule

    // Register the lookup result before selecting a wide data line. Apart
    // from a shorter hardware path, this avoids duplicating tag/victim logic
    // into every payload bit during elaboration. Array-changing completions
    // wait for this stage, preserving the lookup snapshot.
    rule execute (decision matches tagged Valid .dcn);
            let p=dcn.port; let q=dcn.req; let a=aligned(q.addr); let s=setOf(a);
            let w=dcn.way; let t=tags[w].sub(s);
            if(dcn.mergeSlot matches tagged Valid .m) begin
                waiters[m].enq(BankWaiter {req:q,port:p}); merges<=merges+1;
            end else if(dcn.hit) begin
                Vector#(n,CacheTile) d=data[w].sub(s);
                if(q.reqType==CacheReq_Write) begin
                    for(Integer j=0;j<valueOf(n);j=j+1) if(q.writeMask[j]==1) d[j]=q.data[j];
                    data[w].upd(s,d); t.dirty=True;
                    t.dead=(t.dead & ~q.writeMask) | (q.deadMask & q.writeMask);
                end else begin
                    if(rg_hints) begin
                        t.dead=t.dead | q.deadMask;
                        if(t.dead==~0) t.dirty=False;
                    end
                end
                tags[w].upd(s,t); touch(s,w);
                responses[p].enq(CacheLineResp {data:d,txn:q.txn});
                dataBusy<=fromInteger(valueOf(n)-1); hits<=hits+1;
            end else begin
                let m=dcn.freeSlot;
                Bool wb=t.valid && t.dirty;
                Bool full=q.reqType==CacheReq_Write && q.writeMask==~0;
                miss[m]<=BankMiss {state:wb ? MWriteback : (full ? MReady : MRead),
                    addr:a,victim:t.addr,set:s,way:w,victimPending:wb};
                waiters[m].enq(BankWaiter {req:q,port:p});
                if(wb) begin
                    let wr=CacheLineReq {reqType:CacheReq_Write,addr:t.addr,data:data[w].sub(s),
                        deadMask:0,writeMask:~0,txn:cacheTxn(True,0)};
                    writebacks.enq(BankMemoryReq {slot:m,req:wr});
                    wbUsed<=wbUsed+1; evictions<=evictions+1;
                end
                tags[w].upd(s,BankTag {valid:full,dirty:False,addr:a,dead:0});
                if(wb) dataBusy<=fromInteger(valueOf(n)-1);
                touch(s,w); misses<=misses+1;
            end
            decision<=tagged Invalid;
    endrule

    Vector#(ports,Server#(CacheLineReq#(n),CacheLineResp#(n))) up=newVector;
    for(Integer p=0;p<valueOf(ports);p=p+1) begin
        up[p]=interface Server;
            interface request=toPut(requests[p]);
            interface response=toGet(responses[p]);
        endinterface;
    end
    interface upstream=up;
    interface Client memory;
        interface request=toGet(memReq);
        interface response=toPut(memResp);
    endinterface
    method Action displayStats();
        $display("L2_BANK sets=%0d built_sets=%0d ways=%0d mshrs=%0d hints=%0d hits=%0d misses=%0d merges=%0d fills=%0d writebacks=%0d",rg_active_sets,sets,ways,mshrs,pack(rg_hints),hits,misses,merges,fills,evictions);
    endmethod
endmodule

// Shared AXI transport. Read addresses may be outstanding concurrently;
// responses are ordered on ID 0 and routed by an explicit bounded FIFO.
// Writes retain ownership through their last beat, as required by AXI4
// (W has no transaction ID). Data and metadata always advance together.
typedef struct {
    UInt#(32) bank;
    UInt#(32) slot;
} MemoryRoute deriving (Bits, Eq, FShow);

module mkBankedL2Cache#(Bit#(bankCount) bankConfig, Bit#(mshrCount) missConfig, Integer wbDepth)
    (L2Cache#(n,n,sets,ways,ports))
    provisos(Add#(1,a,n), Add#(1,b,ports),
             Add#(AXI_Data_Width,0,SizeOf#(Tile)),
             Add#(VAddrWidth,pad,AXI_Addr_Width));
    Integer bankCount=valueOf(bankCount);
    Integer mshrCount=valueOf(mshrCount);
    if(bankCount<1 || bankCount>16 || valueOf(sets)<bankCount || valueOf(sets)%bankCount!=0)
        errorM("Banked L2: total sets must be positive and divisible by bank count (1..16)");
    if(mshrCount<1 || mshrCount>16 || wbDepth<1 || valueOf(ways)<1 || valueOf(ways)>16)
        errorM("Banked L2: MSHRs and ways must be 1..16, writeback depth positive");
    if(valueOf(n)<1 || (2**valueOf(TLog#(n)))!=valueOf(n))
        errorM("Banked L2: line size must be a power of two");
    // Bank and MSHR counts come from the widths of the configuration witnesses.
    Vector#(bankCount,L2Bank#(n,ports,ways,mshrCount)) banks=newVector;
    for(Integer k=0;k<bankCount;k=k+1)
        banks[k]<-mkL2Bank(valueOf(sets)/bankCount,bankCount,wbDepth);
    Vector#(ports,FIFOF#(CacheLineReq#(n))) inputs<-replicateM(mkSizedFIFOF(2));
    Vector#(ports,FIFOF#(CacheLineResp#(n))) outputs<-replicateM(mkSizedFIFOF(2));
    Vector#(ports,Reg#(UInt#(32))) responseRR<-replicateM(mkReg(0));
    // Per bank/port response staging avoids dynamic interface selection
    // introducing false scheduling conflicts between independent banks.
    Vector#(bankCount,Vector#(ports,FIFOF#(CacheLineResp#(n)))) returning<-replicateM(replicateM(mkFIFOF));
    Vector#(bankCount,FIFOF#(BankMemoryReq#(n))) memoryInputs<-replicateM(mkSizedFIFOF(2));
    Vector#(bankCount,FIFOF#(BankMemoryResp#(n))) memoryOutputs<-replicateM(mkSizedFIFOF(2));
    function UInt#(32) bankOf(VirtualAddr addr);
        Bit#(VAddrWidth) raw=pack(addr);
        Bit#(VAddrWidth) h=(raw / fromInteger(valueOf(n))) ^ (raw>>34);
        return unpack(truncate(h % fromInteger(bankCount)));
    endfunction
    for(Integer p=0;p<valueOf(ports);p=p+1) begin
        Rules routes=emptyRules;
        for(Integer k=0;k<bankCount;k=k+1) begin
            routes=rJoinMutuallyExclusive(routes,rules
                rule routeRequest(bankOf(inputs[p].first.addr)==fromInteger(k));
                    banks[k].upstream[p].request.put(inputs[p].first); inputs[p].deq;
                endrule
            endrules);
            rule stageResponse;
                let r<-banks[k].upstream[p].response.get; returning[k][p].enq(r);
            endrule
        end
        addRules(routes);
        rule routeResponse;
            Maybe#(UInt#(32)) selected=tagged Invalid;
            for(Integer j=0;j<bankCount;j=j+1) begin
                UInt#(32) k=(responseRR[p]+fromInteger(j))%fromInteger(bankCount);
                if(!isValid(selected) && returning[k][p].notEmpty) selected=tagged Valid k;
            end
            if(selected matches tagged Valid .k) begin
                outputs[p].enq(returning[k][p].first); returning[k][p].deq;
                responseRR[p]<=(k+1)%fromInteger(bankCount);
            end
        endrule
    end
    for(Integer k=0;k<bankCount;k=k+1) begin
        rule collectMemory;
            let q<-banks[k].memory.request.get; memoryInputs[k].enq(q);
        endrule
        rule deliverMemory;
            banks[k].memory.response.put(memoryOutputs[k].first); memoryOutputs[k].deq;
        endrule
    end
    AXI4_Buffer_IFC#(AXI_Id_Width,AXI_Addr_Width,AXI_Data_Width,AXI_User_Width) db<-mkAXI4_Buffer;
    AXI4_Buffer_IFC#(AXI_Id_Width,AXI_Addr_Width,AXI_Meta_Width,AXI_User_Width) mb<-mkAXI4_Buffer;
    FIFOF#(MemoryRoute) readRoutes<-mkSizedFIFOF(bankCount*mshrCount);
    FIFOF#(MemoryRoute) writeRoutes<-mkSizedFIFOF(bankCount*wbDepth);
    Reg#(Bool) writing<-mkReg(False);
    Reg#(CacheLineReq#(n)) writeReq<-mkRegU;
    Reg#(UInt#(32)) writeBeat<-mkReg(0);
    Reg#(UInt#(32)) readBeat<-mkReg(0);
    Reg#(Vector#(n,CacheTile)) readLine<-mkRegU;
    Reg#(UInt#(32)) memoryRR<-mkReg(0);
    Wire#(Bool) readGrant<-mkDWire(False);
    Wire#(Bool) writeGrant<-mkDWire(False);
    function Maybe#(UInt#(32)) selectMemory();
        Maybe#(UInt#(32)) selected=tagged Invalid;
        for(Integer j=0;j<bankCount;j=j+1) begin
            UInt#(32) k=(memoryRR+fromInteger(j))%fromInteger(bankCount);
            if(!isValid(selected) && memoryInputs[k].notEmpty) begin
                let q=memoryInputs[k].first.req;
                Bool eligible = q.reqType==CacheReq_Read ? readRoutes.notFull : (!writing && writeRoutes.notFull);
                if(eligible)
                    selected=tagged Valid k;
            end
        end
        return selected;
    endfunction
    function Bit#(AXI_Addr_Width) address(VirtualAddr a);
        return zeroExtend(pack(a)) << valueOf(TLog#(TDiv#(SizeOf#(Tile),8)));
    endfunction
    rule issueRead (selectMemory() matches tagged Valid .k
                    &&& memoryInputs[k].first.req.reqType==CacheReq_Read &&& readGrant);
        let q=memoryInputs[k].first;
        let a=address(q.req.addr);
                db.ifc_S.i_AR.enq(AXI4_AR {arid:0,araddr:a,arlen:fromInteger(valueOf(n)-1),
                    arsize:fv_num_bytes_to_AXI4_Size(fromInteger(valueOf(TDiv#(SizeOf#(Tile),8)))),
                    arburst:axburst_incr,arlock:axlock_normal,arcache:arcache_norm_noncache_nonbuf,
                    arprot:0,arqos:0,arregion:0,aruser:0});
                mb.ifc_S.i_AR.enq(AXI4_AR {arid:0,araddr:a,arlen:fromInteger(valueOf(n)-1),
                    arsize:axsize_4,arburst:axburst_incr,arlock:axlock_normal,
                    arcache:arcache_norm_noncache_nonbuf,arprot:0,arqos:0,arregion:0,aruser:0});
                readRoutes.enq(MemoryRoute {bank:k,slot:q.slot});
                memoryInputs[k].deq; memoryRR<=(k+1)%fromInteger(bankCount);
    endrule
    rule issueWrite (!writing &&& selectMemory() matches tagged Valid .k
                     &&& memoryInputs[k].first.req.reqType==CacheReq_Write);
        let q=memoryInputs[k].first;
        let a=address(q.req.addr);
            db.ifc_S.i_AW.enq(AXI4_AW {awid:0,awaddr:a,awlen:fromInteger(valueOf(n)-1),
                awsize:fv_num_bytes_to_AXI4_Size(fromInteger(valueOf(TDiv#(SizeOf#(Tile),8)))),
                awburst:axburst_incr,awlock:axlock_normal,awcache:arcache_norm_noncache_nonbuf,
                awprot:0,awqos:0,awregion:0,awuser:0});
            mb.ifc_S.i_AW.enq(AXI4_AW {awid:0,awaddr:a,awlen:fromInteger(valueOf(n)-1),
                awsize:axsize_4,awburst:axburst_incr,awlock:axlock_normal,
                awcache:arcache_norm_noncache_nonbuf,awprot:0,awqos:0,awregion:0,awuser:0});
            writeRoutes.enq(MemoryRoute {bank:k,slot:q.slot});
            writeReq<=q.req; writeBeat<=0; writing<=True;
            memoryInputs[k].deq; memoryRR<=(k+1)%fromInteger(bankCount);    endrule
    rule writeData(writing && writeGrant);
        let t=writeReq.data[writeBeat]; Bool last=writeBeat==fromInteger(valueOf(n)-1);
        db.ifc_S.i_W.enq(AXI4_W {wdata:pack(t.t),wstrb:~0,wlast:last,wuser:0});
        mb.ifc_S.i_W.enq(AXI4_W {wdata:packTileMeta(t.st,t.t_st,t.et),wstrb:~0,wlast:last,wuser:0});
        if(last) writing<=False; else writeBeat<=writeBeat+1;
    endrule
    rule readData;
        let d=db.ifc_S.o_R.first; let m=mb.ifc_S.o_R.first;
        let route=readRoutes.first;
        let {st,t_st,et}=unpackTileMeta(m.rdata);
        Vector#(n,CacheTile) line=readLine; line[readBeat]=CacheTile {t:unpack(d.rdata),st:st,t_st:t_st,et:et};
        Bool last=readBeat==fromInteger(valueOf(n)-1);
        if(d.rlast!=last || m.rlast!=last || d.rresp!=0 || m.rresp!=0) begin
            $display("ERROR: banked L2 AXI read protocol/response"); $finish(1);
        end
        if(last) begin
            memoryOutputs[route.bank].enq(BankMemoryResp {data:line,slot:route.slot,write:False});
            readRoutes.deq; readBeat<=0;
        end else readBeat<=readBeat+1;
        readLine<=line; db.ifc_S.o_R.deq; mb.ifc_S.o_R.deq;
    endrule
    rule writeResponse;
        let d=db.ifc_S.o_B.first; let m=mb.ifc_S.o_B.first; let route=writeRoutes.first;
        if(d.bresp!=0 || m.bresp!=0) begin $display("ERROR: banked L2 AXI write response"); $finish(1); end
        memoryOutputs[route.bank].enq(BankMemoryResp {data:replicate(defaultCacheTile()),slot:route.slot,write:True});
        writeRoutes.deq; db.ifc_S.o_B.deq; mb.ifc_S.o_B.deq;
    endrule
    Vector#(ports,Server#(CacheLineReq#(n),CacheLineResp#(n))) up=newVector;
    for(Integer p=0;p<valueOf(ports);p=p+1) begin
        up[p]=interface Server;
            interface request=toPut(inputs[p]); interface response=toGet(outputs[p]);
        endinterface;
    end
    interface fromL1=up;
    interface toOffChip_Data=db.ifc_M;
    interface toOffChip_Meta=mb.ifc_M;
    method Bool offchip_read_credit_wanted();
        let k=fromMaybe(0,selectMemory());
        return isValid(selectMemory()) && memoryInputs[k].first.req.reqType==CacheReq_Read
            && db.ifc_S.i_AR.notFull && mb.ifc_S.i_AR.notFull;
    endmethod
    method Bool offchip_write_credit_wanted()=writing && db.ifc_S.i_W.notFull && mb.ifc_S.i_W.notFull;
    method Action offchip_read_credit_grant(Bool g); readGrant<=g; endmethod
    method Action offchip_write_credit_grant(Bool g); writeGrant<=g; endmethod
    method Bit#(4) dbg_l2_state()=writing ? 1 : 0;
    method Bit#(TAdd#(ports,ports)) dbg_portQ_status();
        Bit#(TAdd#(ports,ports)) v=0;
        for(Integer p=0;p<valueOf(ports);p=p+1) begin
            v[2*p]=pack(inputs[p].notEmpty); v[2*p+1]=pack(inputs[p].notFull);
        end
        return v;
    endmethod
    method Action displayStats();
        $display("L2_BANKED banks=%0d sets=%0d ways=%0d tiles=%0d mshrs_per_bank=%0d wb_per_bank=%0d",bankCount,valueOf(sets),valueOf(ways),valueOf(sets)*valueOf(ways)*valueOf(n),mshrCount,wbDepth);
        for(Integer k=0;k<bankCount;k=k+1) begin $display("L2 bank %0d",k); banks[k].displayStats; end
    endmethod
endmodule

endpackage
