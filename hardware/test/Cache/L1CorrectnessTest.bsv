package L1CorrectnessTest;

import Vector::*;
import ConfigReg::*;
import RegFile::*;
import FIFOF::*;
import GetPut::*;
import ClientServer::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import CacheTypes::*;
import L1Cache::*;
import TestBase::*;

// Small geometry forces conflicts. Backing memory has distinct payloads and
// metadata, masked writes, delayed/out-of-order fills and delayed write acks.
function VirtualAddr ca(UInt#(8) tile);
    return VirtualAddr {stream: StreamID {id:0, compute_type:ComputeType_IO}, tile_idx:extend(tile)};
endfunction
function CacheTile cv(UInt#(16) n);
    return CacheTile {t:extend(pack(n)), st:truncate(n), t_st:truncate(n >> 4), et:0};
endfunction

(* synthesize *)
module mkL1CorrectnessTest(Test);
    L1Cache#(8, 2, 4) c <- mkL1Cache;
    RegFile#(Bit#(5), Vector#(8, CacheTile)) mem <- mkRegFileFull;
    RegFile#(Bit#(5), Vector#(8, CacheTile)) golden <- mkRegFileFull;
    Reg#(Bit#(16)) rng <- mkReg(16'h1234);
    Reg#(UInt#(6)) init <- mkReg(0);
    Reg#(UInt#(32)) cc <- mkConfigReg(0);
    Vector#(8, Reg#(Bool)) pending <- replicateM(mkReg(False));
    Vector#(8, Reg#(UInt#(32))) due <- replicateM(mkReg(0));
    Vector#(8, Reg#(CacheLineResp#(8))) reply <- replicateM(mkRegU);
    FIFOF#(Tuple2#(UInt#(32), CacheTxnId)) acks <- mkSizedFIFOF(16);
    Reg#(UInt#(32)) fills <- mkReg(0);
    Reg#(UInt#(32)) writes <- mkReg(0);
    Reg#(UInt#(8)) idx <- mkReg(0);
    Reg#(UInt#(32)) fillsBefore <- mkReg(0);

    rule tick;
        cc <= cc+1;
        if (cc > 20000) begin $display("ERROR: L1 correctness timeout state=%0d", c.getState); test_failure_with_code(1); end
    endrule
    rule initialize (init < 32);
        Vector#(8, CacheTile) v = newVector;
        for (Integer j=0; j<8; j=j+1) v[j] = cv(100 + extend(init)*8 + fromInteger(j));
        mem.upd(truncate(pack(init)),v);
        init <= init+1;
    endrule
    rule backing (init == 32);
        let r <- c.toL2.request.get;
        $display("BACK cc=%0d write=%0d tile=%0d slot=%0d",cc, r.reqType==CacheReq_Write,r.addr.tile_idx,r.txn.slot);
        Bit#(5) ix = truncate(pack(r.addr.tile_idx >> 3));
        if (r.reqType == CacheReq_Write) begin
            Vector#(8, CacheTile) v = mem.sub(ix);
            for (Integer j=0; j<8; j=j+1)
                if (r.writeMask[j] == 1) v[j] = r.data[j];
            mem.upd(ix,v);
            acks.enq(tuple2(cc+7, r.txn));
            writes <= writes+1;
        end else begin
            let sl = r.txn.slot;
            pending[sl] <= True;
            // Alternating latency makes younger independent misses return first.
            due[sl] <= cc + ((pack(r.addr.tile_idx))[3] == 0 ? 70 : 12);
            reply[sl] <= CacheLineResp {data:mem.sub(ix),txn:r.txn};
            fills <= fills+1;
        end
    endrule
    rule ack (acks.notEmpty && cc >= tpl_1(acks.first));
        c.toL2.response.put(CacheLineResp {data:replicate(defaultCacheTile()),txn:tpl_2(acks.first)});
        acks.deq;
    endrule
    for (Integer sl=0; sl<8; sl=sl+1) begin
        rule response (pending[sl] && cc >= due[sl]);
            c.toL2.response.put(reply[sl]);
            $display("FILL cc=%0d slot=%0d",cc,sl);
            pending[sl] <= False;
        endrule
    end

    function Action check(CacheTile got, UInt#(16) expected);
        action
            if (got.t != cv(expected).t || got.st != cv(expected).st || got.t_st != cv(expected).t_st) begin
                $display("ERROR: payload/metadata expected=%0d got=",expected,fshow(got));
                test_failure_with_code(1);
            end
        endaction
    endfunction

    Stmt s = seq
        await(init == 32);
        // Sector fill followed by a conflicting write: the returning snapshot
        // must not restore 11 over 22. A second missing tile merges on the fill.
        c.write.put(L1WriteReq {addr:ca(0),data:cv(11)});
        delay(100);
        c.read.request.put(L1ReadReq {addr:ca(1),markDead:False});
        c.read.request.put(L1ReadReq {addr:ca(2),markDead:False});
        delay(12);
        c.write.put(L1WriteReq {addr:ca(0),data:cv(22)});
        action let r <- c.read.response.get; check(r,101); endaction
        action let r <- c.read.response.get; check(r,102); endaction
        c.read.request.put(L1ReadReq {addr:ca(0),markDead:False});
        action let r <- c.read.response.get; check(r,22); endaction
        // Fill more than all ways with partial lines in the same set. Every
        // write must make progress and eviction must preserve unwritten tiles.
        for(idx<=1; idx<9; idx<=idx+1)
            c.write.put(L1WriteReq {addr:ca(idx*16),data:cv(1000+extend(idx))});
        // Flush immediately, with operations and acknowledgements outstanding.
        action $display("FLUSH request cc=%0d",cc); c.flush; endaction
        await(c.flush_done);
        action $display("FLUSH done cc=%0d",cc); endaction
        for(idx<=0; idx<9; idx<=idx+1) action
            Bit#(5) ix=truncate(pack(idx*2));
            let v=mem.sub(ix);
            check(v[0], idx==0 ? 22 : 1000+extend(idx));
            check(v[1],101+extend(idx)*16);
        endaction
        // Clean partial lines after flush still need sector fills on reads.
        c.read.request.put(L1ReadReq {addr:ca(129),markDead:False});
        action let r <- c.read.response.get; check(r,229); endaction
        // Independent misses, reordered below the cache. Delay consuming the
        // responses to exercise the completion buffer and output backpressure.
        for(idx<=0; idx<8; idx<=idx+1)
            c.read.request.put(L1ReadReq {addr:ca(144+idx*8),markDead:False});
        delay(120);
        for(idx<=0; idx<8; idx<=idx+1) action
            let r <- c.read.response.get; check(r,244+extend(idx)*8);
        endaction
        // Exact LRU: install four tags in set 0, repeatedly touch newest,
        // then install a fifth. B must remain cached; A must be evicted.
        for(idx<=0; idx<4; idx<=idx+1) seq
            c.read.request.put(L1ReadReq {addr:ca(idx*16),markDead:False});
            action let r <- c.read.response.get; check(r,idx==0 ? 22 : 1000+extend(idx)); endaction
        endseq
        for(idx<=0; idx<8; idx<=idx+1) seq
            c.read.request.put(L1ReadReq {addr:ca(48),markDead:False});
            action let r <- c.read.response.get; check(r,1003); endaction
        endseq
        c.read.request.put(L1ReadReq {addr:ca(64),markDead:False});
        action let r <- c.read.response.get; check(r,1004); endaction
        fillsBefore <= fills;
        c.read.request.put(L1ReadReq {addr:ca(16),markDead:False});
        action let r <- c.read.response.get; check(r,1001); endaction
        action if(fills != fillsBefore) begin $display("ERROR: LRU evicted B instead of A"); test_failure_with_code(1); end endaction
        c.read.request.put(L1ReadReq {addr:ca(0),markDead:False});
        action let r <- c.read.response.get; check(r,22); endaction
        action if(fills != fillsBefore+1) begin $display("ERROR: LRU retained oldest A"); test_failure_with_code(1); end endaction
        // Repeated flush is legal and must finish, including dirty sector fills.
        action $display("FLUSH request cc=%0d",cc); c.flush; endaction
        await(c.flush_done);
        action $display("FLUSH done cc=%0d",cc); endaction
        // Deterministic mixed traffic over a working set four times the L1.
        // A separate architectural memory is updated at stores and checked at
        // loads; replacement and no-fetch policy cannot affect expectations.
        for(idx<=0;idx<32;idx<=idx+1) action
            golden.upd(truncate(pack(idx)), mem.sub(truncate(pack(idx))));
        endaction
        for(idx<=0;idx<200;idx<=idx+1) seq
            action
                Bit#(16) next = rng;
                next = next ^ (next << 7);
                next = next ^ (next >> 9);
                next = next ^ (next << 8);
                rng <= next;
            endaction
            if(rng[8] == 1) action
                UInt#(8) tile = unpack(truncate(rng));
                Bit#(5) line = truncate(pack(tile >> 3));
                Bit#(3) off = truncate(pack(tile));
                Vector#(8,CacheTile) v = golden.sub(line);
                v[off] = cv(2000+extend(idx));
                golden.upd(line,v);
                c.write.put(L1WriteReq {addr:ca(tile),data:cv(2000+extend(idx))});
            endaction
            else seq
                c.read.request.put(L1ReadReq {addr:ca(unpack(truncate(rng))),markDead:False});
                action
                    let r <- c.read.response.get;
                    Bit#(5) line = truncate(rng >> 3);
                    Bit#(3) off = truncate(rng);
                    let expected = golden.sub(line)[off];
                    if(r != expected) begin $display("ERROR: mixed traffic step=%0d tile=%0d",idx,rng); test_failure_with_code(1); end
                endaction
            endseq
        endseq
        c.flush;
        await(c.flush_done);
        for(idx<=0;idx<32;idx<=idx+1) action
            Bit#(5) line=truncate(pack(idx));
            if(mem.sub(line)!=golden.sub(line)) begin $display("ERROR: final backing memory line=%0d",line); test_failure_with_code(1); end
        endaction
        action $display("L1 correctness PASS fills=%0d writebacks=%0d",fills,writes); test_success; endaction
    endseq;
    mkAutoFSM(s);
endmodule
endpackage
