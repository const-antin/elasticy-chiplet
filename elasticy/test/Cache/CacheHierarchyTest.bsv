package CacheHierarchyTest;
import Vector::*;
import GetPut::*;
import ClientServer::*;
import Connectable::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import CacheTypes::*;
import L1Cache::*;
import L2Cache::*;
import L2Banked::*;
import OffChipMemory::*;
import TestBase::*;

// Two capacity splits of the same 512-tile budget. Working data exceeds both
// levels, exercising L1 eviction, L2 replacement, AXI backing and both refills.
`ifdef TEST_MORE_L1
typedef 4 TestL1Sets;
typedef 8 TestL2Sets;
`else
typedef 2 TestL1Sets;
typedef 12 TestL2Sets;
`endif
function VirtualAddr addr(Integer p, UInt#(16) tile);
    return VirtualAddr {stream:StreamID {id:fromInteger(p),compute_type:ComputeType_IO},tile_idx:extend(tile)};
endfunction
function CacheTile value(Integer p, UInt#(16) tile);
    UInt#(32) v=fromInteger(p*1024)+extend(tile);
    return CacheTile {t:extend(pack(v)),st:truncate(v),t_st:truncate(v>>4),et:truncate(pack(v>>8))};
endfunction
(* synthesize *)
module mkCacheHierarchyTest(Test);
    Vector#(2,L1Cache#(8,TestL1Sets,4)) l1<-replicateM(mkL1Cache);
    L2Cache#(8,8,TestL2Sets,4,2) l2<-mkBankedL2Cache(4'b0,8'b0,4);
    OffChipMemory#(512,8,8,4194304) mem<-mkOffChipMemory;
    mkConnection(l2.toOffChip_Data,mem.axi_data); mkConnection(l2.toOffChip_Meta,mem.axi_meta);
    Vector#(2,Reg#(UInt#(16))) written<-replicateM(mkReg(0));
    Vector#(2,Reg#(UInt#(16))) issued<-replicateM(mkReg(0));
    Vector#(2,Reg#(UInt#(16))) received<-replicateM(mkReg(0));
    Vector#(2,Reg#(Bool)) flushing<-replicateM(mkReg(False));
    Vector#(2,Reg#(Bool)) reading<-replicateM(mkReg(False));
    Reg#(UInt#(32)) cycle<-mkReg(0);
    rule tick;
        cycle<=cycle+1;
        l2.offchip_read_credit_grant(cycle%3!=0);
        l2.offchip_write_credit_grant(cycle%5!=0);
        if(cycle>200000) begin $display("ERROR: hierarchy timeout"); test_failure_with_code(1); end
    endrule
    for(Integer p=0;p<2;p=p+1) begin
        mkConnection(l1[p].toL2,l2.fromL1[p]);
        rule store(written[p]<512);
            l1[p].write.put(L1WriteReq {addr:addr(p,written[p]),data:value(p,written[p])});
            written[p]<=written[p]+1;
        endrule
        rule flush(written[p]==512 && !flushing[p]);
            l1[p].flush; flushing[p]<=True;
        endrule
        rule flushed(flushing[p] && !reading[p] && l1[p].flush_done);
            reading[p]<=True;
        endrule
        rule load(reading[p] && issued[p]<512);
            l1[p].read.request.put(L1ReadReq {addr:addr(p,issued[p]),markDead:False}); issued[p]<=issued[p]+1;
        endrule
        rule response(reading[p] && (cycle+fromInteger(p))%7!=0);
            let r<-l1[p].read.response.get;
            if(r!=value(p,received[p])) begin
                $display("ERROR: hierarchy payload/metadata p=%0d tile=%0d",p,received[p]); test_failure_with_code(1);
            end
            received[p]<=received[p]+1;
        endrule
    end
    rule done(received[0]==512 && received[1]==512);
        $display("Hierarchy PASS L1_tiles_each=%0d L2_tiles=%0d total_tiles=512 cycles=%0d",valueOf(TestL1Sets)*32,valueOf(TestL2Sets)*32,cycle);
        l2.displayStats; test_success;
    endrule
endmodule
endpackage
