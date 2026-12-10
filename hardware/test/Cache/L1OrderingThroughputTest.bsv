package L1OrderingThroughputTest;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import ClientServer::*;
import StmtFSM::*;
import CacheTypes::*;
import L1Cache::*;
import PMUTypes::*;
import Types::*;
import Parameters::*;

// Streaming writes/reads expose cross-queue RAW ordering. The bulk control
// measures the unchanged one-response-per-cycle path after writes complete.
(* synthesize *)
module mkL1OrderingThroughputTest(Empty);
    L1Cache#(8,16,1) cache <- mkL1Cache;
    FIFOF#(CacheLineResp#(8)) replies <- mkFIFOF;
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) first <- mkReg(0);
    Reg#(UInt#(32)) last <- mkReg(0);
    Reg#(UInt#(32)) index <- mkReg(0);
    Reg#(UInt#(32)) streamWrites <- mkReg(0);
    Reg#(UInt#(32)) streamReads <- mkReg(0);
    Reg#(Bool) active <- mkReg(False);
    Reg#(Bool) streaming <- mkReg(False);
    function VirtualAddr address(UInt#(32) n);
        return VirtualAddr {stream: StreamID {id:0,compute_type:ComputeType_PMU},tile_idx:truncate(n)};
    endfunction
    rule tick;
        cycle <= cycle+1;
    endrule
    rule watchdog(cycle>5000);
        $fatal(1,"FAIL L1 ordering timeout received=%0d index=%0d",received,index);
    endrule
    rule backing;
        let req <- cache.toL2.request.get;
        replies.enq(CacheLineResp {txn:req.txn,data:replicate(CacheTile {t:0,st:0,t_st:0,et:0})});
    endrule
    rule backing_reply;
        cache.toL2.response.put(replies.first);replies.deq;
    endrule
    rule consume;
        let tile <- cache.read.response.get;
        if(tile.t!=zeroExtend(pack(received+1)) || tile.st!=truncate(received%4) || tile.t_st!=truncate(received%3))
            $fatal(1,"FAIL L1 write/read ordering index=%0d payload=%h",received,tile.t);
        if(received==0) first<=cycle;
        last<=cycle;received<=received+1;
    endrule
    rule stream_write(active && streamWrites<64);
        cache.write.put(L1WriteReq {addr:address(streamWrites),data:CacheTile {t:zeroExtend(pack(streamWrites+1)),st:truncate(streamWrites%4),t_st:truncate(streamWrites%3),et:0}});
        streamWrites<=streamWrites+1;
    endrule
    rule stream_read(active && streamReads<streamWrites);
        cache.read.request.put(L1ReadReq {addr:address(streamReads),markDead:False});
        streamReads<=streamReads+1;
    endrule
    mkAutoFSM(seq
        action let mode <- $test$plusargs("stream");streaming<=mode;endaction
        delay(100);
        if(streaming) seq
            action active<=True;endaction
            await(streamReads==64);
            action active<=False;endaction
        endseq else seq
            for(index<=0;index<64;index<=index+1) action
                cache.write.put(L1WriteReq {addr:address(index),data:CacheTile {t:zeroExtend(pack(index+1)),st:truncate(index%4),t_st:truncate(index%3),et:0}});
            endaction
            delay(400);
            for(index<=0;index<64;index<=index+1) action
                cache.read.request.put(L1ReadReq {addr:address(index),markDead:False});
            endaction
        endseq
        await(received==64);
        action
            $display("RESULT L1 count=%0d first=%0d last=%0d streaming=%0d",received,first,last,streaming);
            $display("PASS L1 ordering and throughput");
        endaction
    endseq);
endmodule
endpackage
