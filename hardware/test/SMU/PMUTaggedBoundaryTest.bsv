import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import ConfigReg::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import Configs::*;
import PMUTypes::*;
import ReconfigurableMemoryUnit::*;
import CommitIfc::*;
import FShow::*;

// End-to-end hardware test of Tagged Boundary PMU (NUM_BOUNDARY_BUFS = 2):
//   Phase 0: Boundary_TaggedWrite(0) -- writes 10 tiles (100..109) + EndToken,
//            verifies 0 data_out emitted and all_outputs_end_token_dequeued() == True.
//   Phase 1: Boundary_TaggedWrite(1) -- writes 8 tiles (200..207) + EndToken into
//            slot 1 while slot 0 remains resident, verifies done with 0 data_out.
//   Phase 2: Intermediate normal Boundary_None (self-loop Bufferize, rank=1) --
//            runs completely normally on the SAME physical PMU (6 tiles 300..305),
//            verifies exact output + EndToken + done without clobbering slots 0/1.
//   Phase 3: Boundary_TaggedRead(0) -- no data_in, reads slot 0 with new StreamID,
//            verifies exact 10 tiles (100..109) + EndToken + done.
//   Phase 4: Boundary_TaggedRead(1) -- no data_in, reads slot 1 with new StreamID,
//            verifies exact 8 tiles (200..207) + EndToken + done.
(* synthesize *)
module mkPMUTaggedBoundaryTest(Empty);
    Vector#(4, FIFOF#(ChannelMessageBits)) in_fifos  <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    MemoryUnit rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, replicate(False));

    Reg#(UInt#(32)) cycle <- mkReg(0);
    rule tick;
        cycle <= cycle + 1;
    endrule
    rule timeout (cycle > 20000);
        $display("FAIL: PMUTaggedBoundaryTest timeout at cycle %0d (pending=%0d done=%0d)",
                 cycle, pack(rmu.configuration_pending()), pack(rmu.all_outputs_end_token_dequeued()));
        $finish(1);
    endrule

    Reg#(UInt#(32)) send_i <- mkConfigReg(0);
    Reg#(UInt#(32)) recv_i <- mkConfigReg(0);
    Reg#(Bool) recv_end <- mkConfigReg(False);
    Reg#(UInt#(32)) base_val <- mkConfigReg(0);
    Reg#(UInt#(32)) expect_cnt <- mkConfigReg(0);
    Reg#(UInt#(32)) expect_sid <- mkConfigReg(0);
    Reg#(Bool) checking_out <- mkConfigReg(False);
    Reg#(Bool) forbid_out <- mkConfigReg(False);

    function Tile makeTile(UInt#(32) v);
        Tile t = unpack(0);
        t = unpack(zeroExtend(pack(v)));
        return t;
    endfunction

    function BufferizeConfig makeBufCfg(StopToken rk, UInt#(16) rep, BoundaryMode bm);
        return BufferizeConfig {
            data_input_idx: 0,
            rank: rk,
            storage_limit: 8,
            size_hint: 0,
            token_output_idx: tagged Invalid,
            token_input_idx: tagged Invalid,
            data_output_idx: 1,
            evict_priority: tagged Valid 0,
            accum_rank: tagged Invalid,
            repeat_cfg: RepeatConfig { count: rep, rank: 0, promotes: False },
            parallel: tagged Invalid,
            accum_reduces_t_st_level: False,
            token_promotes_t_st_level: False,
            passthrough: False,
            boundary: bm
        };
    endfunction

    rule check_forbidden_output (forbid_out && out_fifos[1].notEmpty);
        $display("FAIL: unexpected data_out during TaggedWrite at cycle %0d", cycle);
        $finish(1);
    endrule

    rule check_output (checking_out && out_fifos[1].notEmpty);
        ChannelMessage cm = unpack(out_fifos[1].first);
        out_fifos[1].deq;
        if (cm.id.sid.id != truncate(expect_sid)) begin
            $display("FAIL: sid mismatch got=%0d expect=%0d at cycle %0d",
                     cm.id.sid.id, expect_sid, cycle);
            $finish(1);
        end
        case (cm.body) matches
            tagged Tag_EndToken: begin
                if (recv_i != expect_cnt) begin
                    $display("FAIL: early EndToken got=%0d expect=%0d at cycle %0d",
                             recv_i, expect_cnt, cycle);
                    $finish(1);
                end
                recv_end <= True;
            end
            tagged Tag_Data {.d, .st, .t_st}: begin
                if (d matches tagged Tag_Tile .t) begin
                    Tile exp = makeTile(base_val + recv_i);
                    if (t != exp) begin
                        $display("FAIL: tile[%0d] mismatch at cycle %0d (got=%h expect=%h)",
                                 recv_i, cycle, pack(t), pack(exp));
                        $finish(1);
                    end
                    recv_i <= recv_i + 1;
                end else begin
                    $display("FAIL: unexpected non-Tile data on data_out at cycle %0d", cycle);
                    $finish(1);
                end
            end
            default: begin
                $display("FAIL: unexpected body on data_out at cycle %0d", cycle);
                $finish(1);
            end
        endcase
    endrule

    mkAutoFSM(seq
        // ---- Phase 0: TaggedWrite(0), 10 tiles (100..109) ----
        action
            my_id <= tagged Valid GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_PMU }, pid: 0 };
            forbid_out <= True;
            checking_out <= False;
            rmu.set_new_config(tagged Valid tagged Tag_Bufferize makeBufCfg(15, 0, tagged Boundary_TaggedWrite 0));
        endaction
        await(!rmu.configuration_pending());
        for (send_i <= 0; send_i < 10; send_i <= send_i + 1) action
            in_fifos[0].enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile makeTile(100 + send_i), 0, 0),
                id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_PMU }, pid: 0 }
            }));
        endaction
        action
            in_fifos[0].enq(pack(ChannelMessage {
                body: tagged Tag_EndToken,
                id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_PMU }, pid: 0 }
            }));
        endaction
        await(rmu.all_outputs_end_token_dequeued());
        $display("PASS Phase 0: TaggedWrite(0) done at cycle %0d (0 output)", cycle);

        // ---- Phase 1: TaggedWrite(1), 8 tiles (200..207) ----
        action
            my_id <= tagged Valid GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_PMU }, pid: 0 };
            rmu.set_new_config(tagged Valid tagged Tag_Bufferize makeBufCfg(15, 0, tagged Boundary_TaggedWrite 1));
        endaction
        await(!rmu.configuration_pending());
        for (send_i <= 0; send_i < 8; send_i <= send_i + 1) action
            in_fifos[0].enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile makeTile(200 + send_i), 0, 0),
                id: GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_PMU }, pid: 0 }
            }));
        endaction
        action
            in_fifos[0].enq(pack(ChannelMessage {
                body: tagged Tag_EndToken,
                id: GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_PMU }, pid: 0 }
            }));
        endaction
        await(rmu.all_outputs_end_token_dequeued());
        $display("PASS Phase 1: TaggedWrite(1) done at cycle %0d (0 output)", cycle);

        // ---- Phase 2: Normal intermediate phase (Boundary_None), 6 tiles (300..305) ----
        action
            my_id <= tagged Valid GlobalPortID { sid: StreamID { id: 3, compute_type: ComputeType_PMU }, pid: 0 };
            forbid_out <= False;
            checking_out <= True;
            base_val <= 300;
            expect_cnt <= 6;
            expect_sid <= 3;
            recv_i <= 0;
            recv_end <= False;
            rmu.set_new_config(tagged Valid tagged Tag_Bufferize makeBufCfg(1, 1, tagged Boundary_None));
        endaction
        await(!rmu.configuration_pending());
        for (send_i <= 0; send_i < 6; send_i <= send_i + 1) action
            in_fifos[0].enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile makeTile(300 + send_i), 1, 0),
                id: GlobalPortID { sid: StreamID { id: 3, compute_type: ComputeType_PMU }, pid: 0 }
            }));
        endaction
        action
            in_fifos[0].enq(pack(ChannelMessage {
                body: tagged Tag_EndToken,
                id: GlobalPortID { sid: StreamID { id: 3, compute_type: ComputeType_PMU }, pid: 0 }
            }));
        endaction
        await(recv_end && rmu.all_outputs_end_token_dequeued());
        $display("PASS Phase 2: Normal intermediate Bufferize done at cycle %0d (6 tiles verified)", cycle);

        // ---- Phase 3: TaggedRead(0), no data_in, expect 10 tiles (100..109) with sid=4 ----
        action
            my_id <= tagged Valid GlobalPortID { sid: StreamID { id: 4, compute_type: ComputeType_PMU }, pid: 0 };
            base_val <= 100;
            expect_cnt <= 10;
            expect_sid <= 4;
            recv_i <= 0;
            recv_end <= False;
            rmu.set_new_config(tagged Valid tagged Tag_Bufferize makeBufCfg(15, 0, tagged Boundary_TaggedRead 0));
        endaction
        await(!rmu.configuration_pending());
        await(recv_end && rmu.all_outputs_end_token_dequeued());
        $display("PASS Phase 3: TaggedRead(0) done at cycle %0d (10 tiles verified)", cycle);

        // ---- Phase 4: TaggedRead(1), no data_in, expect 8 tiles (200..207) with sid=5 ----
        action
            my_id <= tagged Valid GlobalPortID { sid: StreamID { id: 5, compute_type: ComputeType_PMU }, pid: 0 };
            base_val <= 200;
            expect_cnt <= 8;
            expect_sid <= 5;
            recv_i <= 0;
            recv_end <= False;
            rmu.set_new_config(tagged Valid tagged Tag_Bufferize makeBufCfg(15, 0, tagged Boundary_TaggedRead 1));
        endaction
        await(!rmu.configuration_pending());
        await(recv_end && rmu.all_outputs_end_token_dequeued());
        $display("PASS Phase 4: TaggedRead(1) done at cycle %0d (8 tiles verified)", cycle);
        $display("PASS: PMUTaggedBoundaryTest all 5 phases verified!");
    endseq);
endmodule
