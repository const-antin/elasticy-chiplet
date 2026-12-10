package L2CorrectnessTest;
import Vector::*;
import GetPut::*;
import ClientServer::*;
import Connectable::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import CacheTypes::*;
import L2Cache::*;
import L2Banked::*;
import OffChipMemory::*;
import TestBase::*;

function CacheTile val(UInt#(16) n);
    return CacheTile {t:extend(pack(n)),st:truncate(n),t_st:truncate(n>>4),et:truncate(pack(n>>8))};
endfunction
function CacheLineReq#(8) request(Bool wr, UInt#(24) tile, UInt#(16) base, Bit#(8) mask);
    Vector#(8,CacheTile) v = newVector;
    for(Integer j=0;j<8;j=j+1) v[j]=val(base+fromInteger(j));
    return CacheLineReq {reqType:wr ? CacheReq_Write : CacheReq_Read,
        addr:VirtualAddr {stream:StreamID {id:0,compute_type:ComputeType_IO},tile_idx:tile},
        data:v,deadMask:0,writeMask:mask,txn:cacheTxn(wr,3)};
endfunction

(* synthesize *)
module mkL2CorrectnessTest(Test);
`ifdef L2_BYPASS
    L2Cache#(8,8,2,2,1) c <- mkL2CacheBypass;
`elsif L2_BANKED
    L2Cache#(8,8,2,2,1) c <- mkBankedL2Cache(1'b0,8'b0,4);
`else
    L2Cache#(8,8,2,2,1) c <- mkL2Cache;
`endif
    OffChipMemory#(64,8,8,4194304) mem <- mkOffChipMemory;
    mkConnection(c.toOffChip_Data,mem.axi_data);
    mkConnection(c.toOffChip_Meta,mem.axi_meta);
    Reg#(UInt#(32)) cc <- mkReg(0);
    Reg#(UInt#(32)) reads <- mkReg(0);
    Reg#(UInt#(32)) writes <- mkReg(0);
    Reg#(UInt#(8)) i <- mkReg(0);
    Reg#(UInt#(32)) readsBefore <- mkReg(0);
    Reg#(UInt#(32)) writesBefore <- mkReg(0);
    rule credits;
        cc<=cc+1;
        Bool allow = cc % 3 == 0;
        c.offchip_read_credit_grant(allow);
        c.offchip_write_credit_grant(allow);
        if(allow && c.offchip_read_credit_wanted) reads<=reads+1;
        if(allow && c.offchip_write_credit_wanted) writes<=writes+1;
        if(cc>20000) begin $display("ERROR: L2 timeout"); test_failure_with_code(1); end
    endrule
    function Action check(CacheLineResp#(8) r, UInt#(16) base, Bool modified);
        action
            Bool bad = r.txn != cacheTxn(False,3);
            for(Integer j=0;j<8;j=j+1)
                if(r.data[j] != val(modified && j==0 ? 999 : base+fromInteger(j))) bad=True;
            if(bad) begin $display("ERROR: L2 data/metadata mismatch base=%0d",base,fshow(r)); test_failure_with_code(1); end
        endaction
    endfunction
    Stmt s=seq
        // Full writes allocate without a read. Third colliding line forces
        // the first through the real AXI/off-chip path (including metadata).
        for(i<=0;i<3;i<=i+1) seq
            c.fromL1[0].request.put(request(True,extend(i)*16,300+extend(i)*16,255));
            action let r<-c.fromL1[0].response.get; if(r.txn!=cacheTxn(True,3)) test_failure_with_code(1); endaction
        endseq
        action if(reads!=0) begin $display("ERROR: full write unnecessarily fetched"); test_failure_with_code(1); end endaction
        c.fromL1[0].request.put(request(False,0,0,0));
        action let r<-c.fromL1[0].response.get; check(r,300,False); endaction
        action if(reads!=1) begin $display("ERROR: expected 1 burst read grant, got %0d",reads); test_failure_with_code(1); end endaction
        // A masked write changes only tile 0. It must work on both hit and
        // miss, and survive a subsequent dirty eviction to backing memory.
        c.fromL1[0].request.put(request(True,0,999,1));
        action let r<-c.fromL1[0].response.get; endaction
        for(i<=3;i<5;i<=i+1) seq
            c.fromL1[0].request.put(request(True,extend(i)*16,300+extend(i)*16,255));
            action let r<-c.fromL1[0].response.get; endaction
        endseq
        c.fromL1[0].request.put(request(False,0,0,0));
        action let r<-c.fromL1[0].response.get; check(r,300,True); endaction
        c.fromL1[0].request.put(request(True,16,999,1));
        action let r<-c.fromL1[0].response.get; endaction
        c.fromL1[0].request.put(request(False,16,0,0));
        action let r<-c.fromL1[0].response.get; check(r,316,True); endaction
`ifndef L2_BYPASS
        // Both ways resident: repeatedly hit newest B, then insert C. Exact
        // 2-way LRU must evict A, never B (the old modulo ages did).
        for(i<=0;i<4;i<=i+1) seq
            c.fromL1[0].request.put(request(False,16,0,0));
            action let r<-c.fromL1[0].response.get; check(r,316,True); endaction
        endseq
        c.fromL1[0].request.put(request(True,32,332,255));
        action let r<-c.fromL1[0].response.get; endaction
        readsBefore<=reads;
        c.fromL1[0].request.put(request(False,16,0,0));
        action let r<-c.fromL1[0].response.get; check(r,316,True); endaction
        action if(reads!=readsBefore) begin $display("ERROR: L2 LRU evicted MRU"); test_failure_with_code(1); end endaction
`endif
        // Exceed the eight-entry TLB, then revisit an old virtual page.
        // Translation must recover the allocated frame, not allocate a new
        // page or trust an uninitialised page-table entry.
        for(i<=5;i<18;i<=i+1) seq
            c.fromL1[0].request.put(request(True,extend(i)*16,300+extend(i)*16,255));
            action let r<-c.fromL1[0].response.get; endaction
        endseq
        c.fromL1[0].request.put(request(False,0,0,0));
        action let r<-c.fromL1[0].response.get; check(r,300,True); endaction
        // The same tile index in another stream names distinct memory.
        action
            CacheLineReq#(8) r=request(True,0,700,255);
            r.addr.stream.id=1;
            c.fromL1[0].request.put(r);
        endaction
        action let r<-c.fromL1[0].response.get; endaction
        action
            CacheLineReq#(8) r=request(False,0,0,0);
            r.addr.stream.id=1;
            c.fromL1[0].request.put(r);
        endaction
        action let r<-c.fromL1[0].response.get; check(r,700,False); endaction
        c.fromL1[0].request.put(request(False,0,0,0));
        action let r<-c.fromL1[0].response.get; check(r,300,True); endaction
`ifndef L2_BYPASS
        // Deallocation must suppress a fully dead dirty victim, without
        // suppressing live writebacks when hints are disabled.
        c.fromL1[0].request.put(request(True,0,900,255));
        action let r<-c.fromL1[0].response.get; endaction
        c.fromL1[0].request.put(request(True,16,916,255));
        action let r<-c.fromL1[0].response.get; endaction
        action
            let q=request(False,0,0,0); q.deadMask=255;
            c.fromL1[0].request.put(q);
        endaction
        action let r<-c.fromL1[0].response.get; check(r,900,False); endaction
        c.fromL1[0].request.put(request(False,16,0,0));
        action let r<-c.fromL1[0].response.get; check(r,916,False); endaction
        writesBefore<=writes;
        c.fromL1[0].request.put(request(True,32,932,255));
        action let r<-c.fromL1[0].response.get; endaction
        action
`ifdef CACHE_NO_DEALLOC
            if(writes!=writesBefore+8) begin $display("ERROR: live writeback suppressed"); test_failure_with_code(1); end
`else
            if(writes!=writesBefore) begin $display("ERROR: dead victim written back"); test_failure_with_code(1); end
`endif
        endaction
`endif
        action $display("L2 correctness PASS read grants=%0d write grants=%0d",reads,writes); test_success; endaction
    endseq;
    mkAutoFSM(s);
endmodule
endpackage
