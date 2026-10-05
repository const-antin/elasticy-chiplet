package L1SectorMissTest;

// ============================================================================
// No-fetch write allocation: the sector-miss path.
//
// Under CACHE_NO_FETCH_WA a write miss installs a line from the store alone
// and never reads the old contents from L2, marking only the written tile
// valid (L1Cache.bsv, installNoFetch). That is only safe because a read of a
// tile the line never received still goes and gets it: the SECTOR MISS. It
// fetches the line and merges the fetched data UNDERNEATH the tiles already
// present, because those are newer than anything memory can supply.
//
// That path is what keeps write-validate a cache rather than a scratchpad,
// and in every full-system run measured so far it has never executed -- the
// workload writes each line in full before reading it, so L2 reads are zero.
// Zero coverage on the subtlest path in the change is the reason this file
// exists.
//
// THE CLAIM UNDER TEST is that no-fetch write allocation is semantically
// invisible. The same two reads must return the same two values whether or
// not CACHE_NO_FETCH_WA is defined:
//
//   with it     the partial line takes a sector miss, fetches, merges under
//   without it  the write miss fetched up front, so both reads simply hit
//
// so this test is run in BOTH modes and asserts the same outcome. A failure
// in the no-fetch build means the merge lost or reordered data; a failure in
// the plain build means the test itself is wrong.
//
// Unlike L1DeallocTest this one DOES assert on tile payloads, because the
// payload is the claim: did the fetched data actually come back, and did the
// locally written tile survive underneath it. The L2 model below therefore
// stores lines rather than returning defaults.
//
// Isolation note: imports L1Cache and CacheTypes only, deliberately not
// CacheImports -- see the same note in L1DeallocTest.bsv. That is also why
// the L2 model is local rather than mkL2Stub, which imports CacheImports.
// ============================================================================

import Vector::*;
import FIFOF::*;
import RegFile::*;
import GetPut::*;
import ClientServer::*;
import Connectable::*;
import StmtFSM::*;

import Types::*;
import Parameters::*;
import PMUTypes::*;
import CacheTypes::*;
import L1Cache::*;
import TestBase::*;

// Four-way organisation; partial lines use masked writeback.
typedef 8  TB_LINE_SIZE;
typedef 16 TB_NUM_SETS;
typedef 4  TB_NUM_WAYS;

Integer tb_line_size = valueOf(TB_LINE_SIZE);
Integer tb_num_sets  = valueOf(TB_NUM_SETS);

// Same address construction as L1DeallocTest: offset in the low bits, and
// tile_idx = off + lineSize*set + lineSize*numSets*tag puts every tag in the
// same set, because the upper half is congruent to `set` mod numSets.
function VirtualAddr tbAddr(Integer tag, Integer set, UInt#(8) off);
    return VirtualAddr {
        stream:   StreamID { id: 0, compute_type: ComputeType_IO },
        tile_idx: fromInteger(tb_line_size * set
                              + tb_line_size * tb_num_sets * tag) + extend(off)
    };
endfunction

Integer tb_set = 5;

function CacheTile tbTile(Integer v) = CacheTile { t: fromInteger(v), st: 0, t_st: 0, et: 0 };
function Bool tileIs(CacheTile got, Integer want) = (pack(got.t) == pack(tbTile(want).t));

// The two payloads the assertions turn on.
Integer val_old = 11;   // written to the whole line, then evicted to L2
Integer val_new = 22;   // written to one tile after the line came back empty

// ----------------------------------------------------------------------------
// A storing L2. Direct-mapped with tags so it needs no initialisation pass:
// a tag miss reads as default tiles, which is the same answer a never-written
// address gives. Large enough that this test cannot collide in it.
// ----------------------------------------------------------------------------
typedef 64 TB_L2_LINES;

interface TbL2;
    interface Server#(CacheLineReq#(TB_LINE_SIZE), CacheLineResp#(TB_LINE_SIZE)) srv;
    // Backdoor: seed a line without going through the L1. Getting data into
    // the L2 by evicting it from the L1 instead would make the test depend on
    // a particular replacement choice. This keeps the test about
    // the sector-miss path and nothing else.
    method Action preload(VirtualAddr a, Vector#(TB_LINE_SIZE, CacheTile) line);
    method UInt#(32) fills();
    method UInt#(32) writebacks();
endinterface

module mkTbL2(TbL2);
    RegFile#(Bit#(TLog#(TB_L2_LINES)), Vector#(TB_LINE_SIZE, CacheTile)) mem <- mkRegFileFull;
    RegFile#(Bit#(TLog#(TB_L2_LINES)), Bit#(VAddrWidth))                 tag <- mkRegFileFull;
    Reg#(Bit#(TB_L2_LINES)) present <- mkReg(0);

    FIFOF#(CacheLineResp#(TB_LINE_SIZE)) rspQ <- mkSizedFIFOF(8);
    Reg#(UInt#(32)) n_fill <- mkReg(0);
    Reg#(UInt#(32)) n_wb   <- mkReg(0);

    function Bit#(TLog#(TB_L2_LINES)) idxOf(VirtualAddr a) = truncate(pack(a) >> 3);

    interface Server srv;
        interface Put request;
            method Action put(CacheLineReq#(TB_LINE_SIZE) req);
                let i = idxOf(req.addr);
                if (req.reqType == CacheReq_Write) begin
                    Vector#(TB_LINE_SIZE, CacheTile) old = ((present[i] == 1) && tag.sub(i) == pack(req.addr))
                        ? mem.sub(i) : replicate(defaultCacheTile());
                    for (Integer j = 0; j < valueOf(TB_LINE_SIZE); j = j + 1)
                        if (req.writeMask[j] == 1) old[j] = req.data[j];
                    mem.upd(i, old);
                    tag.upd(i, pack(req.addr));
                    present[i] <= 1'b1;
                    n_wb <= n_wb + 1;
                    $display("[TbL2] writeback  tile_idx=%0d", req.addr.tile_idx);
                    rspQ.enq(CacheLineResp { data: replicate(defaultCacheTile()),
                                             txn: req.txn });
                end else begin
                    Bool hit = (present[i] == 1) && (tag.sub(i) == pack(req.addr));
                    n_fill <= n_fill + 1;
                    $display("[TbL2] fill       tile_idx=%0d hit=%0d",
                             req.addr.tile_idx, pack(hit));
                    // Echo the transaction tag: matching by arrival order
                    // instead would hide exactly the bug the tag prevents.
                    rspQ.enq(CacheLineResp {
                        data: hit ? mem.sub(i) : replicate(defaultCacheTile()),
                        txn:  req.txn });
                end
            endmethod
        endinterface
        interface Get response;
            method ActionValue#(CacheLineResp#(TB_LINE_SIZE)) get();
                rspQ.deq; return rspQ.first;
            endmethod
        endinterface
    endinterface
    method Action preload(VirtualAddr a, Vector#(TB_LINE_SIZE, CacheTile) line);
        let i = idxOf(a);
        mem.upd(i, line);
        tag.upd(i, pack(a));
        present[i] <= 1'b1;
    endmethod
    method UInt#(32) fills      = n_fill;
    method UInt#(32) writebacks = n_wb;
endmodule

// ----------------------------------------------------------------------------
(* synthesize *)
module mkL1SectorMissTest(Test);

    L1Cache#(TB_LINE_SIZE, TB_NUM_SETS, TB_NUM_WAYS) cache <- mkL1Cache;
    TbL2 l2 <- mkTbL2;

    mkConnection(cache.toL2, l2.srv);

    Reg#(Bool)      failed   <- mkReg(False);
    Reg#(CacheTile) got_far  <- mkReg(defaultCacheTile());  // tile never written here
    Reg#(CacheTile) got_own  <- mkReg(defaultCacheTile());  // tile written here
    Reg#(UInt#(8))  i        <- mkReg(0);
    Reg#(UInt#(8))  t        <- mkReg(0);
    Reg#(UInt#(32)) n_resp   <- mkReg(0);
    // Fills counted at the moment the probing read is issued, so the fill it
    // causes can be told apart from the write miss's, if any.
    Reg#(UInt#(32)) fills_before_probe <- mkReg(0);

    // Reads are answered in order, so the two probes are distinguished by
    // arrival: the first is the far tile, the second the locally written one.
    rule collect;
        let v <- cache.read.response.get();
        if (n_resp == 0) got_far <= v;
        else             got_own <= v;
        n_resp <= n_resp + 1;
    endrule

    Stmt body = seq
        // 1. Seed the L2 with line A, every tile val_old. This is the data a
        //    read of a never-written tile has to come back with.
        action
            l2.preload(tbAddr(0, tb_set, 0), replicate(tbTile(val_old)));
        endaction

        // 2. Write ONE tile of line A, offset 3, with val_new.
        //
        //    With no-fetch this installs a partially valid line: offset 3 is
        //    present, the other seven tiles were never received, and no fill
        //    is issued. Without it the write miss fetches line A first and
        //    merges the store into it, so the line is whole. Both are correct
        //    and the next two reads must not be able to tell them apart.
        action
            cache.write.put(L1WriteReq { addr: tbAddr(0, tb_set, 3), data: tbTile(val_new) });
        endaction
        await(!cache.busy());
        delay(20);
        action fills_before_probe <= l2.fills; endaction

        // 3. Read offset 5 -- a tile this line never received. Under no-fetch
        //    this is THE SECTOR MISS: it must fetch line A and return what
        //    the L2 holds, not zeros and not the store from step 2.
        action
            cache.read.request.put(L1ReadReq { addr: tbAddr(0, tb_set, 5), markDead: False });
        endaction
        await(!cache.busy());
        delay(20);

        // 4. Read offset 3 -- written locally in step 2. The fetched line
        //    must have merged UNDERNEATH it, so this is still val_new.
        action
            cache.read.request.put(L1ReadReq { addr: tbAddr(0, tb_set, 3), markDead: False });
        endaction
        await(!cache.busy());
        delay(50);

        // 6. Judge.
        action
            Bool bad = False;
            // fills_before_probe is the discriminator: 0 means the write
            // miss allocated without fetching and the probe had to fetch,
            // 1 means the write miss fetched up front. Printed so the two
            // builds are distinguishable in the log, not just in the exit
            // code -- they agree on every other number by design.
            $display("[L1SectorMiss] far(off5)=%0d own(off3)=%0d fills=%0d (before probe %0d) writebacks=%0d resps=%0d nofetch=%0d",
                     pack(got_far.t), pack(got_own.t), l2.fills, fills_before_probe,
                     l2.writebacks, n_resp,
`ifdef CACHE_NO_FETCH_WA
                     1);
`else
                     0);
`endif
            if (n_resp != 2) begin
                $display("ERROR [L1SectorMiss]: expected 2 read responses, saw %0d", n_resp);
                bad = True;
            end
            if (!tileIs(got_far, val_old)) begin
                $display("ERROR [L1SectorMiss]: offset 5 read %0d, expected %0d -- a tile the line never received did not come back from L2",
                         pack(got_far.t), val_old);
                bad = True;
            end
            if (!tileIs(got_own, val_new)) begin
                $display("ERROR [L1SectorMiss]: offset 3 read %0d, expected %0d -- the fetched line overwrote a newer local write",
                         pack(got_own.t), val_new);
                bad = True;
            end
            // Values alone cannot tell the two builds apart -- both must
            // return the same pair, which is the point -- so check that each
            // build reached them by the route it is supposed to.
`ifdef CACHE_NO_FETCH_WA
            if (fills_before_probe != 0) begin
                $display("ERROR [L1SectorMiss]: %0d fills before the probing read, expected 0 -- no-fetch write allocation is fetching",
                         fills_before_probe);
                bad = True;
            end
            if (l2.fills - fills_before_probe != 1) begin
                $display("ERROR [L1SectorMiss]: the probing read caused %0d fills, expected exactly 1 -- the sector-miss path did not run",
                         l2.fills - fills_before_probe);
                bad = True;
            end
`else
            if (fills_before_probe != 1) begin
                $display("ERROR [L1SectorMiss]: the write miss caused %0d fills, expected 1 -- without no-fetch it must fetch before writing",
                         fills_before_probe);
                bad = True;
            end
            if (l2.fills - fills_before_probe != 0) begin
                $display("ERROR [L1SectorMiss]: the probing read caused %0d fills, expected 0 -- without no-fetch the line was already whole",
                         l2.fills - fills_before_probe);
                bad = True;
            end
`endif
            // One write, not four: separate conditional writes to the same
            // register in a single rule are a parallel-composability
            // conflict (G0004).
            failed <= bad;
        endaction
        action
            if (failed) test_failure_with_code(1);
            else        test_success();
        endaction
    endseq;

    mkAutoFSM(body);

    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick; cc <= cc + 1; endrule
    rule timeout (cc > 40000);
        $display("ERROR [L1SectorMiss]: Timeout. resps=%0d fills=%0d writebacks=%0d state=%0d",
                 n_resp, l2.fills, l2.writebacks, cache.getState());
        test_failure_with_code(1);
    endrule
endmodule

endpackage
