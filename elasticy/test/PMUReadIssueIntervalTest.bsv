import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;
import PMUTypes::*;
import GetPut::*;
import ConfigReg::*;

// Minimal reproduction of the PMU read-side initiation interval (GH #18).
//
// The full-fabric membench sweep measures a read throughput that never exceeds
// ~0.42 flits/cycle at any chunk size or storage limit, and whose minimum
// inter-flit gap is exactly 2 cycles at all 22 sweep points. This test
// reproduces that II=2 with no fabric, no interconnect and no encoder.
//
// The point of the test is to remove every external explanation:
//
//   * out_fifos are mkBypassFIFOF and drain_data has no condition beyond
//     notEmpty, so the consumer accepts a beat on the same cycle the PMU
//     presents it. Downstream backpressure is zero by construction. (Contrast
//     PMUBackpressureGapTest, which deliberately uses a depth-2 mkFIFOF and a
//     stalling consumer to *create* gap=2 events.)
//   * storage_limit is 100 for 64 tiles, so the store-side credit stall that
//     costs the save port ~12 cycles per chunk at storage_limit=2 cannot bind.
//   * repeat_cfg.count is 0, so the internal/self-loop repeat path is not used
//     -- the same as the fabric configuration under measurement.
//
// What remains is the PMU's own read path. If it can issue back-to-back, gap==1
// events appear here; the hypothesis under test is that it cannot, because
// output beats are presented by `attach` and retired a cycle later by `do_ack`,
// with `attach` guarded on !rg_pending_ack_data[0]. That allows only one
// un-acked beat in flight, which is a throughput limit rather than a latency
// that amortizes over the stream.
//
// With the unpaced producer below, all 512 reads should be consecutive,
// including the three chunk handoffs. This locks in that measured improvement
// for this fixture; it is not a universal II=1 requirement for other shapes.

// 128 tiles/chunk = 16 pages per chunk (FRAMES_PER_SET=8), so page crossings
// outnumber chunk boundaries ~20:1 -- the ratio the real sweep has at N>=128.
// At 16 tiles/chunk there are only 4 crossings against 3 chunk boundaries, and
// the token round-trip at each boundary swamps the page-crossing cost.
typedef 128 TILES_PER_CHUNK;
typedef 4   NUM_CHUNKS;

module mkPMUReadIssueIntervalTest(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    // The Bufferize configuration from test/Programs/Compiled/PMUMaxPerformance.bsv,
    // with storage_limit raised so only the read path can bind.
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 1,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 1,
        data_output_idx: 0,
        storage_limit: 100,
        evict_priority: tagged Valid 4,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile data, st, 0),
            id: gid
        };
    endfunction

    UInt#(32) expected = fromInteger(valueOf(TILES_PER_CHUNK))
                       * fromInteger(valueOf(NUM_CHUNKS));

    Reg#(UInt#(32)) tiles_out   <- mkReg(0);
    Reg#(UInt#(32)) prev_cycle  <- mkConfigReg(0);
    Reg#(UInt#(32)) first_cycle <- mkReg(0);
    Reg#(UInt#(32)) last_cycle  <- mkReg(0);
    Reg#(UInt#(32)) gap1        <- mkReg(0);
    Reg#(UInt#(32)) gap2        <- mkReg(0);
    Reg#(UInt#(32)) gap3plus    <- mkReg(0);
    Reg#(Bool) feeding <- mkReg(False);
    Reg#(UInt#(32)) gen_idx     <- mkReg(0);

    // Maximally fast consumer: no backpressure, no periodic stall, no condition
    // other than data being present.
    rule drain_data (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        ChannelMessage m = unpack(out_fifos[0].first);
        if (m.body matches tagged Tag_Data {.inner, .st, .t_st}
            &&& inner matches tagged Tag_Tile .tv) begin
            tiles_out  <= tiles_out + 1;
            last_cycle <= cycle_ctr;
            prev_cycle <= cycle_ctr;
            if (tiles_out == 0) begin
                first_cycle <= cycle_ctr;
            end else begin
                UInt#(32) gap = cycle_ctr - prev_cycle;
                if (gap == 1)      gap1     <= gap1 + 1;
                else if (gap == 2) gap2     <= gap2 + 1;
                else               gap3plus <= gap3plus + 1;
            end
        end
    endrule

    // The token self-loop the fabric wires for this stream: token_out (port 1)
    // straight back into token_in (port 1).
    rule token_self_loop (out_fifos[1].notEmpty);
        out_fifos[1].deq;
        ChannelMessage m = unpack(out_fifos[1].first);
        if (m.body matches tagged Tag_Data {.inner, .st, .t_st}
            &&& inner matches tagged Tag_Ref .r) begin
            Ref_Inner ref_val = tpl_1(r);
            in_fifos[1].enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Ref tuple2(ref_val, True), 0, t_st),
                id: gid
            }));
        end
    endrule

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space; let _ <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space; let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;   let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;       let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;  let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    // The StmtFSM nested for-loop used a separate cycle for its increment,
    // feeding about one tile every two cycles. Reads drained each 128-tile
    // chunk at II=1, then waited 131 cycles for the next chunk to finish
    // filling. Drive one tile per accepted cycle so this test can measure
    // the PMU's inter-chunk handoff rather than its producer's pacing.
    rule feed_data (feeding && gen_idx < expected);
        Bool last_in_chunk = (gen_idx % fromInteger(valueOf(TILES_PER_CHUNK)))
                             == fromInteger(valueOf(TILES_PER_CHUNK) - 1);
        StopToken st = last_in_chunk ? (gen_idx + 1 == expected ? 2 : 1) : 0;
        in_fifos[0].enq(pack(make_tile(gen_idx, st)));
        gen_idx <= gen_idx + 1;
    endrule

    mkAutoFSM(seq
        $display("\n===== PMU Read Initiation Interval Test (GH #18) =====");
        $display("%0d chunks x %0d tiles, storage_limit=100, zero-backpressure consumer",
                 valueOf(NUM_CHUNKS), valueOf(TILES_PER_CHUNK));

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction

        feeding <= True;

        while (tiles_out < expected && cycle_ctr < 200000)
            noAction;

        action
            UInt#(32) span = last_cycle - first_cycle;
            $display("\n===== RESULTS =====");
            $display("tiles read back:   %0d (expected %0d)", tiles_out, expected);
            $display("first..last cycle: %0d .. %0d  (span %0d)", first_cycle, last_cycle, span);
            $display("gap == 1 (back-to-back): %0d", gap1);
            $display("gap == 2:                %0d", gap2);
            $display("gap >= 3:                %0d", gap3plus);
            if (span > 0) begin
                UInt#(32) scaled_rate = (tiles_out * 1000) / span;
                $display("read throughput:   %0d.%03d flits/cycle", scaled_rate / 1000, scaled_rate % 1000);
            end
            $display("");
            if (tiles_out < expected) begin
                $display("FAILED: only %0d of %0d tiles came back (timeout)", tiles_out, expected);
            end else if (gap1 != expected - 1) begin
                $display("FAILED: expected consecutive reads across all chunk handoffs; gap2=%0d gap3plus=%0d", gap2, gap3plus);
            end else begin
                $display("PASSED: %0d back-to-back beats; read II reaches 1.", gap1);
            end
            $finish(0);
        endaction
    endseq);
endmodule
