import TestBase::*;
import ReconfigurableMemoryUnit::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import FIFO::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Vector::*;
import ConfigReg::*;
import RegFile::*;

// The stop token a tile carries must not depend on WHEN its read token arrived.
//
// This is the invariant every downstream two-operand node relies on. BinaryMap
// pairs the Nth tile of one operand with the Nth tile of the other and requires
// their stop tokens to agree; if a PMU's output st depends on token timing, two
// operands that took different paths through the fabric disagree and BinaryMap
// aborts with
//
//   ERROR: BinaryMap received inputs with different stop tokens
//
// which is exactly how abeeb3f ("cut II from 2.5 to 2.0") broke the linear layer
// end to end, at cycle 6459, while every isolated PMU test stayed green. Nothing
// in the suite fed two streams into a BinaryMap, and no single-PMU test checked
// st against anything -- PMUIssue17IITest prints st per tile but never asserts on
// it. So the whole class was invisible.
//
// Rather than build a CU and a real BinaryMap, this tests the underlying property
// directly, and does it without needing an oracle: run N identical bufferize PMUs
// over identical data, vary ONLY the timing around them, and require all N to
// emit the same (st, t_st) sequence. Instance 0 is the unjittered reference;
// instances 1 and 2 jitter both the token loop-back latency and the data-output
// backpressure from an LFSR.
//
// The jitter is the whole point, and FIXED per-instance delays do not work: they
// hold a constant phase between token arrival and set drain, so a given instance
// either always collides or never does. The fabric jitters because of
// interconnect backpressure, which is why it hit a case three fixed delays could
// not. In the failing linear layer the two BinaryMap operands agreed for 108
// tiles of a clean 0 2 0 2 ... 0 3 pattern and then one stream emitted 2 0 where
// the other emitted 0 2 -- two adjacent tiles with their stop tokens transposed,
// the set-closing st moved one tile earlier.
//
// Why token timing is the axis: abeeb3f made rg_token_lookahead_{loc,st,dealloc}
// a CReg(2) with capture on port 0 and every consumer on port 1. Port 1 sees
// port 0's write, so a lookahead can now be consumed in the cycle it is captured
// -- pre-abeeb3f these were plain registers, which made capture and consume
// mutually exclusive, so that could never happen. do_ack reads
// rg_token_lookahead_st[1] and stamps it straight into rg_next_to_dequeue.st, so
// if the fold-in moves a cycle, an st can land on a different tile.
//
// Reproduce: make lightning TOPFILE=test/PMUTokenTimingStTest.bsv \
//                           TOPMODULE=mkPMUTokenTimingStTest
//
// [timeout_minutes=15]
module mkPMUTokenTimingStTest(Test);

    // Same shape as PMUIssue17IITest / PMUPerformance.bsv: a rank=1 bufferize
    // closes a set every 2 tiles, so set boundaries -- where the lookahead is
    // folded in -- come around constantly.
    UInt#(32) d0 = 2;
    UInt#(32) d1 = 8;
    UInt#(32) d2 = 12;
    UInt#(32) d3 = 1;
    UInt#(32) d4 = 2;
    UInt#(32) num_tiles = d0 * d1 * d2 * d3 * d4;

    // Internal repeat MUST be > 1: do_ack's lookahead fold-in only stores the
    // lookahead's st into rg_repeat_st under `if (rg_internal_repeat_max > 1)`,
    // and rg_repeat_st is what stamps st onto a repeated load
    // (load_st = is_last_repeat_load ? rg_repeat_st : 0). With count 0 that whole
    // branch is dead and the interesting path is never exercised.
    UInt#(8) repeat_count = 2;

    Integer n_inst = 3;   // token loop-back delays 0, 1, 2

    Vector#(3, Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits))) fin  <- replicateM(replicateM(mkFIFOF));
    Vector#(3, Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits))) fout <- replicateM(replicateM(mkBypassFIFOF));
    Vector#(3, FIFOF#(ChannelMessageBits)) nbr_in  <- replicateM(mkFIFOF);
    Vector#(3, FIFOF#(ChannelMessageBits)) nbr_out <- replicateM(mkFIFOF);
    Vector#(3, Reg#(Maybe#(GlobalPortID))) ids <- replicateM(mkReg(tagged Valid GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }));

    Vector#(3, MemoryUnit) mu;
    for (Integer i = 0; i < 3; i = i + 1)
        mu[i] <- mkMemoryUnit(fin[i], fout[i], ids[i], 0, 0, 0,
                              nbr_in[i], nbr_out[i], replicate(False));

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };

    Reg#(UInt#(32)) cycle <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle <= cycle + 1; endrule

    Reg#(Bool) running <- mkReg(False);

    // st / t_st exactly as mkAR_Linear's stopOf / logicalTileStop compute them
    // for out_shape [d0,d1,d2,d3,d4] (dim 0 outermost). Copied from
    // PMUIssue17IITest so both harnesses drive byte-identical streams.
    function StopToken st_of(UInt#(32) n);
        UInt#(32) i4 = n % d4;
        UInt#(32) i2 = (n / (d4 * d3)) % d2;
        UInt#(32) i1 = (n / (d4 * d3 * d2)) % d1;
        UInt#(32) i0 = (n / (d4 * d3 * d2 * d1)) % d0;
        StopToken st = 0;
        if (i4 + 1 == d4) begin
            st = 2;
            if (i2 + 1 == d2) begin
                st = 3;
                if (i1 + 1 == d1) begin
                    st = 4;
                    if (i0 + 1 == d0) st = 5;
                end
            end
        end
        return st;
    endfunction

    function TileSt tst_of(UInt#(32) n);
        UInt#(32) i2 = (n / (d4 * d3)) % d2;
        UInt#(32) i1 = (n / (d4 * d3 * d2)) % d1;
        UInt#(32) i0 = (n / (d4 * d3 * d2 * d1)) % d0;
        TileSt t = 0;
        if (i2 + 1 == d2) begin
            t = 1;
            if (i1 + 1 == d1) begin
                t = 2;
                if (i0 + 1 == d0) t = 3;
            end
        end
        return t;
    endfunction

    // Per-instance state. Each producer runs off its OWN counter so the three
    // PMUs may accept at different rates while still seeing identical data --
    // the point is to vary token timing, not the input stream.
    Vector#(3, Reg#(UInt#(32))) gen  <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) recv <- replicateM(mkReg(0));
    Vector#(3, Reg#(Bool))  saw_end  <- replicateM(mkReg(False));
    Vector#(3, Reg#(UInt#(8))) hold  <- replicateM(mkReg(0));
    Vector#(3, FIFOF#(ChannelMessageBits)) tq <- replicateM(mkSizedFIFOF(8));
    // Per-instance LFSR. Instance 0 is left unjittered as the reference; 1 and 2
    // get different seeds so they explore different phase relationships.
    Vector#(3, Reg#(Bit#(16))) lfsr <- replicateM(mkReg(16'hACE1));
    // Observed (st, t_st) per tile index, one table per instance.
    Vector#(3, RegFile#(Bit#(13), Bit#(8))) obs <- replicateM(mkRegFileFull);

    for (Integer i = 0; i < 3; i = i + 1) begin

        rule produce (running && gen[i] < num_tiles);
            Tile data = extend(pack(gen[i]));
            fin[i][0].enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile data,
                                             st_of(gen[i]), tst_of(gen[i])),
                id: gid }));
            gen[i] <= gen[i] + 1;
        endrule

        rule produce_end (running && gen[i] == num_tiles);
            fin[i][0].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
            gen[i] <= gen[i] + 1;
        endrule

        rule spin_lfsr;
            Bit#(16) v = lfsr[i];
            Bit#(1) fb = v[15] ^ v[13] ^ v[12] ^ v[10];
            lfsr[i] <= {v[14:0], fb};
        endrule

        rule token_out;
            tq[i].enq(fout[i][0].first);
            fout[i][0].deq;
        endrule

        // Token loop-back. Instance 0 forwards immediately; 1 and 2 hold the token
        // for an LFSR-derived 0..7 extra cycles, so the arrival lands on a
        // different phase of the set drain each time.
        rule token_in (tq[i].notEmpty);
            UInt#(8) want = (i == 0) ? 0 : extend(unpack(lfsr[i][2:0]));
            if (hold[i] >= want) begin
                fin[i][1].enq(tq[i].first);
                tq[i].deq;
                hold[i] <= 0;
            end else begin
                hold[i] <= hold[i] + 1;
            end
        endrule

        // Output backpressure, also jittered: this moves when do_ack fires, which
        // is what changes its phase against the lookahead capture.
        rule consume (fout[i][1].notEmpty && !saw_end[i]
                      && (i == 0 || lfsr[i][5] == 1));
            ChannelMessage m = unpack(fout[i][1].first);
            fout[i][1].deq;
            if (m.body matches tagged Tag_Data {.d, .st, .tst}) begin
                obs[i].upd(truncate(pack(recv[i])), {pack(st), pack(tst)});
                recv[i] <= recv[i] + 1;
            end else begin
                saw_end[i] <= True;
            end
        endrule
    end

    Reg#(UInt#(32)) watchdog <- mkReg(0);
    rule tick;
        watchdog <= watchdog + 1;
        if (watchdog > 3000000) begin
            $display("FAIL: TIMEOUT recv = %0d / %0d / %0d (expected %0d each)",
                     recv[0], recv[1], recv[2], num_tiles);
            $finish(1);
        end
    endrule

    Reg#(UInt#(32)) k         <- mkReg(0);
    Reg#(UInt#(32)) mismatch  <- mkReg(0);
    Reg#(UInt#(32)) first_bad <- mkReg(0);
    Reg#(Bool)      bad_count <- mkReg(False);

    function Action cfg(Integer i) =
        action
            let x <- mu[i].set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
                rank: 1,
                data_input_idx: 0,
                token_output_idx: 0,
                token_input_idx: 1,
                data_output_idx: 1,
                storage_limit: 64,
                evict_priority: tagged Valid 3,
                accum_rank: tagged Invalid,
                repeat_cfg: RepeatConfig { count: repeat_count, rank: 1, promotes: True },
                parallel: tagged Invalid,
                accum_reduces_t_st_level: False,
                token_promotes_t_st_level: False,
                passthrough: False
            });
            $display("instance %0d config: ", i, fshow(x));
        endaction;

    mkAutoFSM(seq
        cfg(0); cfg(1); cfg(2);
        action running <= True; endaction
        await(saw_end[0] && saw_end[1] && saw_end[2]);

        action
            if (recv[0] != recv[1] || recv[0] != recv[2]) begin
                bad_count <= True;
                $display("FAIL: tile counts differ across token delays: %0d / %0d / %0d",
                         recv[0], recv[1], recv[2]);
            end
        endaction

        // Compare the three st sequences tile by tile.
        while (k < recv[0]) seq
            action
                Bit#(8) a = obs[0].sub(truncate(pack(k)));
                Bit#(8) b = obs[1].sub(truncate(pack(k)));
                Bit#(8) c = obs[2].sub(truncate(pack(k)));
                if (a != b || a != c) begin
                    if (mismatch == 0) first_bad <= k;
                    mismatch <= mismatch + 1;
                    if (mismatch < 12)
                        $display("  MISMATCH tile %0d: delay0 st=%0d t_st=%0d | delay1 st=%0d t_st=%0d | delay2 st=%0d t_st=%0d",
                                 k, a[7:4], a[3:0], b[7:4], b[3:0], c[7:4], c[3:0]);
                end
                k <= k + 1;
            endaction
        endseq

        action
            $display("========================================================");
            $display("Token-timing st invariance: shape [%0d,%0d,%0d,%0d,%0d] rank=1",
                     d0, d1, d2, d3, d4);
            $display("  tiles out      : %0d / %0d / %0d (delay 0 / 1 / 2)",
                     recv[0], recv[1], recv[2]);
            $display("  st mismatches  : %0d of %0d tiles", mismatch, recv[0]);
            if (mismatch > 0)
                $display("  first mismatch : tile %0d", first_bad);
            $display("========================================================");
            if (mismatch != 0 || bad_count) begin
                $display("FAILED: a tile's stop token depends on token arrival timing.");
                $display("        Two operands of a BinaryMap that took different fabric");
                $display("        paths will disagree, which aborts the node.");
                $finish(1);
            end else begin
                $display("PASSED: st sequence identical across all token delays");
            end
        endaction
        $finish(0);
    endseq);
endmodule
