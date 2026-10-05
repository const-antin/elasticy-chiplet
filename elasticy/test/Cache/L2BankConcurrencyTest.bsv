package L2BankConcurrencyTest;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import ClientServer::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import CacheTypes::*;
import L2Banked::*;
import TestBase::*;

function CacheLineReq#(8) req(Bool wr, UInt#(24) tile, UInt#(3) txn);
    Vector#(8,CacheTile) d=newVector;
    for(Integer i=0;i<8;i=i+1) d[i]=CacheTile {t:extend(pack(tile))+fromInteger(i),st:0,t_st:0,et:0};
    return CacheLineReq {reqType:wr ? CacheReq_Write : CacheReq_Read,
        addr:VirtualAddr {stream:StreamID {id:0,compute_type:ComputeType_IO},tile_idx:tile},
        data:d,deadMask:0,writeMask:wr ? ~0 : 0,txn:cacheTxn(wr,txn)};
endfunction
(* synthesize *)
module mkL2BankConcurrencyTest(Test);
    L2Bank#(8,4,4,8) bank<-mkL2Bank(8,1,4);
    FIFOF#(BankMemoryReq#(8)) pending<-mkSizedFIFOF(16);
    Reg#(Bool) releaseMemory<-mkReg(False);
    Reg#(UInt#(32)) issued<-mkReg(0);
    Reg#(UInt#(32)) cycle<-mkReg(0);
    Reg#(UInt#(4)) index<-mkReg(0);
    Reg#(Bit#(8)) seen<-mkReg(0);
    Reg#(Bool) hitDone<-mkReg(False);
    Reg#(Bool) checkingHit<-mkReg(False);
    rule tick;
        cycle<=cycle+1;
        if(cycle>2000) begin $display("ERROR: bank concurrency timeout issued=%0d",issued); test_failure_with_code(1); end
    endrule
    rule collect;
        let r<-bank.memory.request.get;
        if(r.req.reqType!=CacheReq_Read) begin $display("ERROR: unexpected writeback"); test_failure_with_code(1); end
        pending.enq(r); issued<=issued+1;
    endrule
    rule fill(releaseMemory);
        let r=pending.first; pending.deq;
        bank.memory.response.put(BankMemoryResp {slot:r.slot,data:req(False,r.req.addr.tile_idx,0).data,write:False});
    endrule
    rule residentHit(checkingHit && !hitDone);
        let r<-bank.upstream[3].response.get;
        if(r.data!=req(False,0,0).data || r.txn!=cacheTxn(False,3)) test_failure_with_code(1);
        hitDone<=True;
    endrule
    Stmt s=seq
        bank.upstream[0].request.put(req(True,0,0));
        action let r<-bank.upstream[0].response.get; endaction
        // Fill every MSHR while withholding all responses. A secondary
        // read must still merge, an unrelated hit must finish, and a ninth
        // distinct miss must wait without losing its request.
        for(index<=0;index<8;index<=index+1)
            bank.upstream[0].request.put(req(False,(extend(index)+1)*8,truncate(index)));
        bank.upstream[1].request.put(req(False,8,2));
        bank.upstream[2].request.put(req(False,72,2));
        bank.upstream[3].request.put(req(False,0,3));
        checkingHit<=True;
        await(hitDone && issued==8);
        delay(30);
        action
            if(issued!=8) begin $display("ERROR: miss limit or merging violated"); test_failure_with_code(1); end
            releaseMemory<=True;
        endaction
        for(index<=0;index<8;index<=index+1) action
            let r<-bank.upstream[0].response.get;
            if(r.txn.is_write || seen[r.txn.slot]==1 || r.data!=req(False,(extend(r.txn.slot)+1)*8,0).data)
                test_failure_with_code(1);
            seen<=seen | (1<<r.txn.slot);
        endaction
        action let r<-bank.upstream[1].response.get; if(r.data!=req(False,8,2).data || r.txn!=cacheTxn(False,2)) test_failure_with_code(1); endaction
        action let r<-bank.upstream[2].response.get; if(r.data!=req(False,72,2).data || r.txn!=cacheTxn(False,2)) test_failure_with_code(1); endaction
        action $display("Bank hit-under-eight-misses, MSHR exhaustion, merge and routing PASS"); bank.displayStats; test_success; endaction
    endseq;
    mkAutoFSM(s);
endmodule
endpackage
