package L1DeallocTest;

// ============================================================================
// L1 cache: the two Ref-dealloc-bit read dispositions, in isolation.
//
// The `Ref` type is Tuple2#(Ref_Inner, Bool) -- "packed location + deallocate
// flag" (Types.bsv:115). That flag reaches the cache backend as
// L1ReadReq.markDead, and it is the only difference between the two read
// dispositions this file covers:
//
//   RETAIN  (markDead=False, the "reg" disposition)
//     The tile stays live. A dirty line still owes its data to L2, so evicting
//     it emits a CacheReq_Write writeback.
//
//   DEALLOC (markDead=True)
//     The read marks that tile dead in the per-line `deadTiles` bitmask
//     (L1Cache.bsv:387-394). Once EVERY tile of the line is dead the line owes
//     L2 nothing, so `lineIsAllDead` makes eviction skip the writeback
//     entirely (L1Cache.bsv:533,543 -> ctr_skipped_writebacks).
//
// So the observable, externally-visible consequence of the dealloc bit is
// whether a CacheReq_Write ever appears on the toL2 port. That is exactly what
// these two tests assert, and they are identical in every other respect --
// same geometry, same addresses, same access order -- so markDead is the only
// independent variable.
//
// WHAT THIS DOES NOT CHECK: tile payload values. The fake L2 below returns
// default tiles rather than modelling storage, deliberately. Bluesim cannot
// check numerics in this codebase anyway (mkALU is a stub, AR_Linear
// synthesizes payloads), so asserting on data here would be asserting on
// fiction. The claim under test is structural: dealloc suppresses a writeback,
// retain does not.
//
// Isolation note: this imports only L1Cache and CacheTypes. It deliberately
// does NOT import CacheImports, because that pulls in L2Cache/OffChipMemory
// and therefore bsc-contrib's Semi_FIFOF/AXI4_Types, which the parallel
// per-file `b_compile` path cannot resolve (no `-u`). Keeping those out means
// this file builds with a plain `make test_l1_dealloc`.
// ============================================================================

import Vector::*;
import FIFOF::*;
import GetPut::*;
import ClientServer::*;
import StmtFSM::*;

import Types::*;
import Parameters::*;
import PMUTypes::*;   // CacheTile is an alias of PMUTaggedTile (CacheTypes.bsv:18)
import CacheTypes::*;
import L1Cache::*;
import TestBase::*;

// Geometry. Mirrors the shipped default preset (CacheImports.bsv:36-39,62:
// L1_LINE_SIZE=8, L1_NUM_SETS=64, L1_NUM_WAYS=1) but is spelled out locally so
// this test does not inherit a -D CACHE_CFG_* override and silently change
// which set the two addresses below collide in.
typedef 8  TB_LINE_SIZE;
typedef 64 TB_NUM_SETS;
typedef 1  TB_NUM_WAYS;   // direct-mapped, so a tag collision is a guaranteed evict

Integer tb_line_size = valueOf(TB_LINE_SIZE);
Integer tb_num_sets  = valueOf(TB_NUM_SETS);

// Address layout. NOTE: CacheTypes.bsv:42-46 documents this as
// [ tag | set_index | offset ], but that is NOT what L1Cache implements. The
// real scheme (L1Cache.bsv:210-222) is:
//     offset = low TLog#(lineSize) bits of pack(addr)
//     tag    = the ENTIRE remainder above the offset (tag and set overlap)
//     set    = tag % numSets          <- modulo, which is what lets numSets
//                                        be a non-power-of-2
// So the tag array holds the full upper address, and two addresses collide in
// a set iff their upper halves are congruent mod numSets.
//
// Constructing tile_idx as off + lineSize*set + lineSize*numSets*tag gives
// upper = set + numSets*tag, hence upper % numSets == set for any tag. So the
// two lines below both land in set `tb_set` with distinct tags -- a genuine
// conflict, which is what forces the eviction this test hinges on.
//
// `stream` sits above tile_idx in pack(VirtualAddr), contributing at bit 24
// (bit 21 of `upper`). Since 21 >= TLog#(numSets)=6, that contribution is
// congruent to 0 mod numSets and cannot perturb the set index.
// The stimulus walks the offset with a register, so this takes it dynamically.
function VirtualAddr tbAddrDyn(Integer tag, Integer set, UInt#(8) off);
    return VirtualAddr {
        stream:   StreamID { id: 0, compute_type: ComputeType_IO },
        tile_idx: fromInteger(tb_line_size * set
                              + tb_line_size * tb_num_sets * tag) + extend(off)
    };
endfunction

// Both lines map to set 5; distinct tags, direct-mapped -> line B evicts line A.
Integer tb_set   = 5;
Integer tb_tag_a = 0;
Integer tb_tag_b = 1;

function CacheTile tbTile(Integer i);
    return CacheTile { t: fromInteger(i + 1), st: 0, t_st: 0 };
endfunction

// ----------------------------------------------------------------------------
// The shared body. `markDead` is the single independent variable.
// `expectWriteback` is what that choice implies for the toL2 port.
// ----------------------------------------------------------------------------
module mkL1DeallocBody#(Bool markDead, Bool expectWriteback, String label)(Test);

    L1Cache#(TB_LINE_SIZE, TB_NUM_SETS, TB_NUM_WAYS) cache <- mkL1Cache;

    // Observables.
    Reg#(UInt#(32)) wb_seen    <- mkReg(0);  // CacheReq_Write on toL2
    Reg#(UInt#(32)) fill_seen  <- mkReg(0);  // CacheReq_Read  on toL2
    Reg#(UInt#(32)) resp_seen  <- mkReg(0);  // read responses drained
    Reg#(Bool)      failed     <- mkReg(False);

    // ---- Fake L2 --------------------------------------------------------
    // L1 needs exactly one response per request: a fill (CacheReq_Read) is
    // answered by S_FILL_WAIT, and an eviction writeback (CacheReq_Write) is
    // answered by S_EVICT_ACK, which will not advance without it
    // (L1Cache.bsv:562). Answering both uniformly is therefore correct, and
    // omitting the write ack would wedge the cache rather than fail a check.
    FIFOF#(CacheLineResp#(TB_LINE_SIZE)) l2respQ <- mkSizedFIFOF(8);

    rule fake_l2_request;
        let req <- cache.toL2.request.get();
        if (req.reqType == CacheReq_Write) begin
            wb_seen <= wb_seen + 1;
            $display("[%s] toL2 WRITEBACK tile_idx=%0d deadMask=%b",
                     label, req.addr.tile_idx, req.deadMask);
        end else begin
            fill_seen <= fill_seen + 1;
            $display("[%s] toL2 fill(read) tile_idx=%0d", label, req.addr.tile_idx);
        end
        // Echo the tag, exactly as the real L2 does. A stub that dropped it
        // would let the L1 match responses by order and hide the very bug the
        // tag exists to prevent.
        l2respQ.enq(CacheLineResp { data: replicate(defaultCacheTile()),
                                    txn: req.txn });
    endrule

    rule fake_l2_response;
        cache.toL2.response.put(l2respQ.first);
        l2respQ.deq;
    endrule

    // Read responses must be drained or the cache's read Server backs up.
    rule drain_reads;
        let t <- cache.read.response.get();
        resp_seen <= resp_seen + 1;
    endrule

    // ---- Stimulus -------------------------------------------------------
    Reg#(UInt#(8)) i <- mkReg(0);

    Stmt body = seq
        // 1. Fill and dirty every tile of line A. The first write misses and
        //    fills; the other seven hit the now-present line. Nothing is
        //    evicted here -- the victim is still invalid, so no writeback.
        for (i <= 0; i < fromInteger(tb_line_size); i <= i + 1) action
            cache.write.put(L1WriteReq {
                addr: tbAddrDyn(tb_tag_a, tb_set, i),
                data: tbTile(1)
            });
        endaction

        // 2. Read every tile of line A with the disposition under test. For
        //    DEALLOC this is what drives deadTiles to all-ones; for RETAIN it
        //    leaves the line fully live.
        for (i <= 0; i < fromInteger(tb_line_size); i <= i + 1) action
            cache.read.request.put(L1ReadReq {
                addr: tbAddrDyn(tb_tag_a, tb_set, i),
                markDead: markDead
            });
        endaction

        await(!cache.busy());

        // 3. Touch line B. Same set, different tag, direct-mapped: this evicts
        //    line A, which is the moment the dealloc bit either does or does
        //    not suppress a writeback.
        action
            cache.write.put(L1WriteReq {
                addr: tbAddrDyn(tb_tag_b, tb_set, 0),
                data: tbTile(99)
            });
        endaction

        await(!cache.busy());
        delay(50);

        // 4. Judge.
        action
            $display("[%s] markDead=%0d: writebacks=%0d fills=%0d read_resps=%0d",
                     label, markDead, wb_seen, fill_seen, resp_seen);
            if (expectWriteback && wb_seen == 0) begin
                $display("ERROR [%s]: a live (RETAIN) dirty line was evicted with NO writeback -- data loss", label);
                failed <= True;
            end else if (!expectWriteback && wb_seen != 0) begin
                $display("ERROR [%s]: an all-dead (DEALLOC) line still wrote back %0d time(s) -- dealloc bit ignored", label, wb_seen);
                failed <= True;
            end
        endaction
        action
            if (failed) test_failure_with_code(1);
            else        test_success();
        endaction
    endseq;

    mkAutoFSM(body);

    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick; cc <= cc + 1; endrule
    rule timeout (cc > 20000);
        $display("ERROR [%s]: Timeout. writebacks=%0d fills=%0d read_resps=%0d state=%0d",
                 label, wb_seen, fill_seen, resp_seen, cache.getState());
        test_failure_with_code(1);
    endrule
endmodule

// RETAIN: the dirty line still owes L2 its data, so eviction must write back.
(* synthesize *)
module mkL1RetainWritesBackTest(Test);
    let t <- mkL1DeallocBody(False, True, "L1Retain");
    return t;
endmodule

// DEALLOC: every tile was read with the dealloc bit set, so the line owes L2
// nothing and eviction must skip the writeback.
(* synthesize *)
module mkL1DeallocSkipsWritebackTest(Test);
    let t <- mkL1DeallocBody(True, False, "L1Dealloc");
    return t;
endmodule

endpackage
