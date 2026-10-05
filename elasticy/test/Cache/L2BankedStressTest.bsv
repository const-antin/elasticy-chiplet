package L2BankedStressTest;
import Vector::*;
import RegFile::*;
import GetPut::*;
import ClientServer::*;
import Connectable::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import CacheTypes::*;
import L2Cache::*;
import L2Banked::*;
import OffChipMemory::*;
import TestBase::*;

`ifndef TEST_L2_SETS
`define TEST_L2_SETS 16
`endif
`ifndef TEST_L2_BANKS
`define TEST_L2_BANKS 4
`endif
`ifndef TEST_L2_MSHRS
`define TEST_L2_MSHRS 8
`endif
function Bit#(32) advance(Bit#(32) x);
    x=x^(x<<13); x=x^(x>>17); x=x^(x<<5); return x;
endfunction
(* synthesize *)
module mkL2BankedStressTest(Test);
    Bit#(`TEST_L2_BANKS) bankConfig=0;
    Bit#(`TEST_L2_MSHRS) missConfig=0;
    L2Cache#(8,8,`TEST_L2_SETS,4,4) c<-mkBankedL2Cache(bankConfig,missConfig,4);
    OffChipMemory#(512,8,8,4194304) mem<-mkOffChipMemory;
    mkConnection(c.toOffChip_Data,mem.axi_data); mkConnection(c.toOffChip_Meta,mem.axi_meta);
    Reg#(UInt#(32)) cycle<-mkReg(0);
    Vector#(4,Reg#(UInt#(32))) count<-replicateM(mkReg(0));
    Vector#(4,Reg#(Bool)) pending<-replicateM(mkReg(False));
    Vector#(4,Reg#(CacheLineReq#(8))) active<-replicateM(mkRegU);
    Vector#(4,RegFile#(Bit#(6),Vector#(8,CacheTile))) golden<-replicateM(mkRegFileFull);
    Vector#(4,Reg#(Bit#(32))) rng=newVector;
    for(Integer p=0;p<4;p=p+1) rng[p]<-mkReg(fromInteger(171+p*193));
    rule tick;
        cycle<=cycle+1;
        c.offchip_read_credit_grant(cycle%5!=0);
        c.offchip_write_credit_grant(cycle%3!=0);
        if(cycle>200000) begin $display("ERROR: banked stress timeout"); test_failure_with_code(1); end
    endrule
    for(Integer p=0;p<4;p=p+1) begin
        rule send(!pending[p] && count[p]<512);
            Bit#(6) line=count[p]<64 ? truncate(pack(count[p])) : truncate(rng[p]);
            Bool wr=count[p]<64 || rng[p][8]==1;
            Bit#(8) mask=count[p]<64 ? ~0 : truncate(rng[p]>>10);
            Vector#(8,CacheTile) d=newVector;
            for(Integer j=0;j<8;j=j+1) begin
                UInt#(32) v=unpack(rng[p])+fromInteger(j);
                d[j]=CacheTile {t:extend(pack(v)),st:truncate(v),t_st:truncate(v>>4),et:truncate(pack(v>>8))};
            end
            CacheLineReq#(8) q=CacheLineReq {reqType:wr ? CacheReq_Write : CacheReq_Read,
                addr:VirtualAddr {stream:StreamID {id:fromInteger(p),compute_type:ComputeType_IO},tile_idx:extend(unpack(line))*8},
                data:d,deadMask:0,writeMask:wr ? mask : 0,txn:cacheTxn(wr,truncate(unpack(rng[p]>>20)))};
            c.fromL1[p].request.put(q); active[p]<=q; pending[p]<=True; rng[p]<=advance(rng[p]);
        endrule
        rule receive(pending[p] && (cycle+fromInteger(p))%7!=0);
            let r<-c.fromL1[p].response.get;
            let q=active[p]; Bit#(6) line=truncate(pack(q.addr.tile_idx/8));
            if(r.txn!=q.txn) begin $display("ERROR: response identity port=%0d",p); test_failure_with_code(1); end
            Vector#(8,CacheTile) expected=golden[p].sub(line);
            if(q.reqType==CacheReq_Write) begin
                for(Integer j=0;j<8;j=j+1) if(q.writeMask[j]==1) expected[j]=q.data[j];
                golden[p].upd(line,expected);
            end else if(r.data!=expected) begin
                $display("ERROR: stress data/metadata port=%0d operation=%0d line=%0d",p,count[p],line);
                test_failure_with_code(1);
            end
            pending[p]<=False; count[p]<=count[p]+1;
        endrule
    end
    rule done(count[0]==512 && count[1]==512 && count[2]==512 && count[3]==512);
        $display("Banked L2 randomized reference-memory test PASS: 2048 operations, cycle=%0d",cycle);
        c.displayStats; test_success;
    endrule
endmodule
endpackage
