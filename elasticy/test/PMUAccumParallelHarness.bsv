package PMUAccumParallelHarness;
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
import Connectable::*;
import RegFile::*;
import CommitIfc::*;
import Deparallelize::*;

// Parallel accumulation under the existing BSV rank convention. Expected
// values come from matrix coordinates, independently of virtual storage.
module mkPMUAccumParallelHarness#(Bool available_neighbor)(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, available_neighbor ? unpack(4'b1000) : replicate(False));

    Reg#(UInt#(32)) remote_requests <- mkReg(0);
    if (available_neighbor) begin
        Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) peer_in <- replicateM(mkFIFOF);
        Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) peer_out <- replicateM(mkFIFOF);
        FIFOF#(ChannelMessageBits) peer_nb_in <- mkFIFOF;
        FIFOF#(ChannelMessageBits) peer_nb_out <- mkFIFOF;
        Reg#(Maybe#(GlobalPortID)) peer_id <- mkReg(tagged Invalid);
        let peer <- mkMemoryUnit(peer_in, peer_out, peer_id, 1, 0, 0,
                                peer_nb_in, peer_nb_out, unpack(4'b0100));
        mkConnection(rmu.pmu_out_req_space[3], peer.pmu_in_req_space[2]);
        mkConnection(peer.pmu_out_req_space[2], rmu.pmu_in_req_space[3]);
        mkConnection(rmu.pmu_out_rsp_space[3], peer.pmu_in_rsp_space[2]);
        mkConnection(peer.pmu_out_rsp_space[2], rmu.pmu_in_rsp_space[3]);
        mkConnection(rmu.pmu_out_dealloc[3], peer.pmu_in_dealloc[2]);
        mkConnection(peer.pmu_out_dealloc[2], rmu.pmu_in_dealloc[3]);
        mkConnection(rmu.pmu_out_upd[3], peer.pmu_in_upd[2]);
        mkConnection(peer.pmu_out_upd[2], rmu.pmu_in_upd[3]);
        mkConnection(rmu.pmu_out_req_data[3], peer.pmu_in_req_data[2]);
        mkConnection(peer.pmu_out_req_data[2], rmu.pmu_in_req_data[3]);
        rule to_peer;
            let raw <- rmu.pmu_noc_out.get;
            peer.pmu_noc_in.put(raw);
            PMUNocMsg message = unpack(raw);
            if (message.operation != NocData && message.operation != NocAccumAck)
                remote_requests <= remote_requests + 1;
        endrule
        rule from_peer;
            let raw <- peer.pmu_noc_out.get;
            rmu.pmu_noc_in.put(raw);
        endrule
        rule peer_credits;
            peer.offchip_read_credit_grant(peer.offchip_read_credit_wanted);
            peer.offchip_write_credit_grant(peer.offchip_write_credit_wanted);
        endrule
        for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
            if (d != 2) begin
                rule peer_req_space; let x <- peer.pmu_out_req_space[d].get; endrule
                rule peer_rsp_space; let x <- peer.pmu_out_rsp_space[d].get; endrule
                rule peer_dealloc; let x <- peer.pmu_out_dealloc[d].get; endrule
                rule peer_upd; let x <- peer.pmu_out_upd[d].get; endrule
                rule peer_req_data; let x <- peer.pmu_out_req_data[d].get; endrule
            end
        end
        rule peer_drain_noc; peer_nb_out.deq; endrule
    end

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cycle_ctr <= cycle_ctr + 1; endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    Reg#(UInt#(32)) width <- mkReg(2);
    Reg#(Bool) throttle <- mkReg(False);
    Reg#(Bool) subblocks <- mkReg(False);
    Reg#(Bool) force_close <- mkReg(False);
    Reg#(Bool) hold_output <- mkReg(False);
    Reg#(UInt#(32)) repeats <- mkReg(1);
    Reg#(UInt#(32)) matrices <- mkReg(1);
    Reg#(UInt#(32)) mgroups <- mkReg(2);
    Reg#(UInt#(32)) matrix_idx <- mkReg(0);
    function UInt#(32) matrixTiles() = 4 * mgroups * width;
    function UInt#(32) expectedCount() = matrixTiles() * repeats * matrices;
    Reg#(UInt#(32)) oc_reads <- mkReg(0);
    Reg#(UInt#(32)) oc_writes <- mkReg(0);
    rule credits;
        Bool grant = !throttle || cycle_ctr % 16 == 0;
        rmu.offchip_read_credit_grant(grant && rmu.offchip_read_credit_wanted);
        rmu.offchip_write_credit_grant(grant && rmu.offchip_write_credit_wanted);
        if (grant && rmu.offchip_read_credit_wanted) oc_reads <= oc_reads + 1;
        if (grant && rmu.offchip_write_credit_wanted) oc_writes <= oc_writes + 1;
    endrule

    // rank=2 : B2L sub-block store rank (drives parallel head capture, eff_rank=2)
    // accum_rank=5 : reduce axis sits one level above the matrix close (st=4)
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 4096,
        evict_priority: tagged Invalid,
        accum_rank: tagged Valid (subblocks ? 3 : 5),
        repeat_cfg: RepeatConfig { count: truncate(repeats), rank: 2, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 2,
            m: truncate(mgroups),
            rows_per_mgroup: 2,
            cols_per_chunk: truncate(width),
            mode: Blocked_To_Linear
        }, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function Tile valueAt(UInt#(32) i);
        return scalar_to_tile(unpack(truncate(pack(i + 1))));
    endfunction
    // Four blocks, each two rows by width columns, representing a 4 x (2*width)
    // matrix. Compute expected row-major values independently of stored order.
    function UInt#(32) logicalIndex(UInt#(32) i);
        UInt#(32) block = i / (2 * width);
        UInt#(32) block_offset = i % (2 * width);
        return ((block / 2) * 2 + block_offset / width) * (2 * width)
               + (block % 2) * width + block_offset % width;
    endfunction
    function StopToken inputStop(UInt#(32) i);
        if (i + 1 == matrixTiles()) return 4;
        else if ((i + 1) % (4 * width) == 0) return 3;
        else if ((i + 1) % (2 * width) == 0) return 2;
        else if ((i + 1) % width == 0) return 1;
        else return 0;
    endfunction

    function ChannelMessage make_tile(Tile d, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile d, st, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    // Expected B2L output structure for a single 4x4 matrix.
    function StopToken expected_st(UInt#(32) i);
        return (i + 1 == matrixTiles()) ? 2 : (((i + 1) % (2 * width) == 0) ? 1 : 0);
    endfunction
    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) fail_count <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);
    Reg#(UInt#(32)) copies <- mkReg(2);


    rule drain_data (out_fifos[1].notEmpty && !done && (!hold_output || cycle_ctr % 8 == 0));
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .tst}
            &&& d matches tagged Tag_Tile .tile_data) begin
            UInt#(32) expected_index = (tile_count % matrixTiles())
                + 3 * (tile_count / (matrixTiles() * repeats));
            Tile exp_d = valueAt(expected_index);
            if (copies >= 2) exp_d = add_tile(exp_d, valueAt(expected_index));
            if (copies >= 3) exp_d = add_tile(exp_d, valueAt(expected_index));
            if (copies >= 4) exp_d = add_tile(exp_d, valueAt(expected_index));
            StopToken exp_st = expected_st(tile_count % matrixTiles());
            Bool d_bad  = (tile_data != exp_d);
            Bool st_bad = (st != exp_st);

            $display("[cc %0d] OUT[%0d]: data=%h st=%0d  (expect data=%h st=%0d)%s%s",
                     cycle_ctr, tile_count, tile_data, st, exp_d, exp_st,
                     d_bad  ? " DATA_MISMATCH" : "",
                     st_bad ? " ST_MISMATCH"   : "");

            if (d_bad || st_bad) fail_count <= fail_count + 1;
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            // The stream end is its own message now, so its placement is checked
            // by end_after_tile_count rather than by a per-tile field.
            saw_end <= True;
            end_after_tile_count <= tile_count;
            $display("[cc %0d] OUT: standalone end token after %0d tiles",
                     cycle_ctr, tile_count);
        end
    endrule

    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        $display("[cc %0d] TOKEN_OUT captured", cycle_ctr);
    endrule

    for (Integer dd = 0; dd < valueOf(NUM_DIRS); dd = dd + 1) begin
        if (!available_neighbor || dd != 3) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[dd].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[dd].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[dd].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[dd].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[dd].get();  endrule
        end
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== PMU Accum + B2L Test (storage and completion modes) =====");

        action
            let one <- $test$plusargs("copies1");
            let sb <- $test$plusargs("subblocks");
            let forced <- $test$plusargs("force");
            let rpt <- $test$plusargs("repeat");
            let reuse <- $test$plusargs("reuse");
            let m3 <- $test$plusargs("m3");
            let hold <- $test$plusargs("hold");
            subblocks <= sb;
            force_close <= forced;
            repeats <= rpt ? 2 : 1;
            matrices <= reuse ? 3 : 1;
            mgroups <= m3 ? 3 : 2;
            hold_output <= hold;
            let three <- $test$plusargs("copies3");
            let four <- $test$plusargs("copies4");
            let crossing <- $test$plusargs("crossing");
            let spill <- $test$plusargs("spill");
            let credits <- $test$plusargs("credits");
            width <= spill ? 130 : (crossing ? 10 : 2);
            throttle <= credits;
            copies <= one ? 1 : (four ? 4 : (three ? 3 : 2));
        endaction
        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] Configured parallel accumulation", cycle_ctr);

        for (matrix_idx <= 0; matrix_idx < matrices; matrix_idx <= matrix_idx + 1) seq
            for (gen_idx <= 0; gen_idx < matrixTiles() * copies; gen_idx <= gen_idx + 1) action
                UInt#(32) block_len = 2 * width;
                UInt#(32) copy_idx = subblocks ? (gen_idx / block_len) % copies
                                                : gen_idx / matrixTiles();
                UInt#(32) i = subblocks ? (gen_idx / (block_len * copies)) * block_len
                                           + gen_idx % block_len
                                         : gen_idx % matrixTiles();
                StopToken st = inputStop(i);
                if (subblocks && (i + 1) % block_len == 0)
                    st = copy_idx + 1 == copies ? st + 1 : 2;
                else if (!subblocks && i + 1 == matrixTiles() && copy_idx + 1 == copies)
                    st = 5;
                if (force_close && matrix_idx + 1 == matrices
                    && copy_idx + 1 == copies && i + 1 == matrixTiles())
                    st = subblocks ? 2 : 4;
                in_fifos[0].enq(pack(make_tile(valueAt(logicalIndex(i) + 3 * matrix_idx), st)));
            endaction
        endseq

        action in_fifos[0].enq(pack(end_msg)); endaction
        $display("[cc %0d] Sent standalone end token", cycle_ctr);

        while (!(tile_count >= expectedCount() && saw_end) && cycle_ctr < 200000) noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("width=%0d oc_reads=%0d oc_writes=%0d", width, oc_reads, oc_writes);
            if (!available_neighbor && width == 130 && (oc_reads == 0 || oc_writes == 0)) $fatal(1, "spill did not exercise off-chip reads and writes");
            $display("Tiles received: %0d / %0d", tile_count, expectedCount());
            if (available_neighbor && width == 130 && copies > 1 && remote_requests == 0) $fatal(1, "neighbor test issued no remote updates");
            $display("remote updates=%0d", remote_requests);
            $display("Failures:       %0d", fail_count);
            $display("End token:      saw=%0d after %0d tiles",
                     saw_end, end_after_tile_count);
            if (tile_count == expectedCount() && fail_count == 0
                && saw_end && end_after_tile_count == expectedCount())
                $display("PASSED");
            else if (!saw_end || tile_count < expectedCount())
                $display("FAILED: timeout (got %0d tiles, saw_end=%0d)", tile_count, saw_end);
            else
                $display("FAILED: %0d mismatches", fail_count);
        endaction
    endseq);

    rule timeout if (cycle_ctr > 200000);
        $display("HARD TIMEOUT at cycle %0d, tiles=%0d", cycle_ctr, tile_count);
        $finish(1);
    endrule
endmodule


endpackage
