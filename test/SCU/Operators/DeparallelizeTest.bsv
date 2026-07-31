import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import DebugFlags::*;
import ConfigReg::*;
import TestBase::*;
import StmtFSM::*;

`include "src/SCU/Operators/Deparallelize.bsv"

module mkDeparallalizeSmokeTest (Test);
    Bit#(4) stage_position = 0;
    let dp <- mkDeparallelize(stage_position);

    rule fin;
        test_success();
    endrule
endmodule

module mkDeparallelizeTest (Test);
    Bit#(4) stage_position = 0;
    let dp <- mkDeparallelize(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    function ChannelMessageBits mkMsg(Data d, StopToken st, EndToken et);
        return pack(ChannelMessage {body: tagged Tag_Inner tuple4(d, st, et, 0), id: default_id});
    endfunction

    FIFOF#(ChannelMessageBits) input_a_fifo <- mkSizedFIFOF(8);
    FIFOF#(ChannelMessageBits) input_b_fifo <- mkSizedFIFOF(8);
    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(8);

    rule send_a if (input_a_fifo.notEmpty);
        dp.recv[0].datain(input_a_fifo.first);
    endrule
    rule ack_a if (dp.recv[0].accept());
        input_a_fifo.deq();
    endrule

    rule send_b if (input_b_fifo.notEmpty);
        dp.recv[1].datain(input_b_fifo.first);
    endrule
    rule ack_b if (dp.recv[1].accept());
        input_b_fifo.deq();
    endrule

    rule drain_output if (dp.send.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        dp.send.ack();
    endrule

    function Tuple3#(Data, StopToken, EndToken) extractDSE(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .et, .*}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
        endcase
    endfunction

    mkAutoFSM(seq
        action
            let x <- dp.set_new_config(tagged Valid tagged Tag_Deparallelize DeparallelizeConfig {
                input_idx: cons(tagged Valid 0, cons(tagged Valid 1,
                           cons(tagged Invalid, cons(tagged Invalid, nil)))),
                output_idx: 0
            });
        endaction

        // do_a=True: take from A first, output (a_data, st=0)
        // do_a=False: take from B, output (b_data, b_st)
        // Enqueue both so the operator can round-robin
        action input_a_fifo.enq(mkMsg(tagged Tag_Tile 10, 3, 0)); endaction
        action input_b_fifo.enq(mkMsg(tagged Tag_Tile 20, 7, 1)); endaction
        action input_a_fifo.enq(mkMsg(tagged Tag_Tile 30, 5, 0)); endaction

        delay(20);

        action
            let {d, st, et} = extractDSE(output_fifo.first);
            $display("Deparallelize out 1: data=%s st=%d", fshow(d), st);
            if (d != tagged Tag_Tile 10) begin
                $display("ERROR: expected data=10"); test_failure();
            end
            if (st != 0) begin
                $display("ERROR: for input A, expected st=0, got %d", st); test_failure();
            end
            output_fifo.deq();
        endaction
        action
            let {d, st, et} = extractDSE(output_fifo.first);
            $display("Deparallelize out 2: data=%s st=%d et=%d", fshow(d), st, et);
            if (d != tagged Tag_Tile 20) begin
                $display("ERROR: expected data=20"); test_failure();
            end
            if (st != 7) begin
                $display("ERROR: for input B, expected st=7, got %d", st); test_failure();
            end
            output_fifo.deq();
        endaction
        action
            let {d, st, et} = extractDSE(output_fifo.first);
            if (d != tagged Tag_Tile 30 || st != 0) begin
                $display("ERROR: third output mismatch"); test_failure();
            end
            output_fifo.deq();
        endaction

        test_success();
    endseq);
endmodule

// 4-lane merge, mirroring dfsim serialize.rs and the tiny_linear par_factor=4
// gather (GH issue #7 follow-up: the old 2-lane Deparallelize silently dropped
// lanes 2/3). Each lane sends 16 tiles with st=[0,1] repeating and a final
// st=5; only lane 3 carries et=1. Expected output: 64 tiles in strict
// round-robin lane order, st=0 everywhere except every 4th tile (lane 3's st),
// final tile st=5 et=1.
module mkDeparallelize4LaneTest (Test);
    Bit#(4) stage_position = 0;
    let dp <- mkDeparallelize(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    function ChannelMessageBits mkMsg(Data d, StopToken st, EndToken et);
        return pack(ChannelMessage {body: tagged Tag_Inner tuple4(d, st, et, 0), id: default_id});
    endfunction

    Vector#(4, FIFOF#(ChannelMessageBits)) lane_fifos <- replicateM(mkSizedFIFOF(20));
    Reg#(UInt#(8))  fill_idx   <- mkReg(0);
    Reg#(Bool)      configured <- mkReg(False);
    Reg#(UInt#(8))  out_count  <- mkReg(0);
    Reg#(UInt#(8))  fail_count <- mkReg(0);
    Reg#(Bool)      saw_et     <- mkReg(False);
    Reg#(UInt#(16)) timeout    <- mkReg(0);

    rule do_config (!configured);
        dp.set_new_config(tagged Valid tagged Tag_Deparallelize DeparallelizeConfig {
            input_idx: cons(tagged Valid 0, cons(tagged Valid 1,
                       cons(tagged Valid 2, cons(tagged Valid 3, nil)))),
            output_idx: 0
        });
        configured <= True;
    endrule

    // 16 tiles per lane: data = lane*100 + i, st = (i == 15) ? 5 : (i % 2),
    // et = 1 only on lane 3's final tile.
    rule fill (configured && fill_idx < 16);
        for (Integer l = 0; l < 4; l = l + 1) begin
            StopToken st = (fill_idx == 15) ? 5 : ((fill_idx % 2 == 1) ? 1 : 0);
            EndToken  et = (fill_idx == 15 && l == 3) ? 1 : 0;
            Bit#(256) d = zeroExtend(pack(fill_idx)) + fromInteger(l * 100);
            lane_fifos[l].enq(mkMsg(tagged Tag_Tile unpack(d), st, et));
        end
        fill_idx <= fill_idx + 1;
    endrule

    for (Integer l = 0; l < 4; l = l + 1) begin
        rule send_lane (lane_fifos[l].notEmpty);
            dp.recv[l].datain(lane_fifos[l].first);
        endrule
        rule ack_lane (dp.recv[l].accept());
            lane_fifos[l].deq();
        endrule
    end

    rule drain (dp.send.dataout() matches tagged Valid .bits &&& out_count < 64);
        dp.send.ack();
        ChannelMessage cm = unpack(bits);
        if (cm.body matches tagged Tag_Inner {.d, .st, .et, .*}
            &&& d matches tagged Tag_Tile .tile) begin
            UInt#(8) round = out_count >> 2;
            UInt#(8) lane  = out_count & 3;
            Bit#(256) exp_d = zeroExtend(pack(round)) + zeroExtend(pack(lane)) * 100;
            // Only lane 3 (the last lane) carries the row's st/et.
            StopToken exp_st = (lane != 3) ? 0
                             : ((round == 15) ? 5 : ((round % 2 == 1) ? 1 : 0));
            EndToken  exp_et = (lane == 3 && round == 15) ? 1 : 0;
            Bool bad = (pack(tile) != exp_d) || (st != exp_st) || (et != exp_et);
            if (bad) begin
                $display("MISMATCH tile %0d: data=%0d (exp %0d) st=%0d (exp %0d) et=%0d (exp %0d)",
                         out_count, pack(tile)[31:0], exp_d[31:0], st, exp_st, et, exp_et);
                fail_count <= fail_count + 1;
            end
            if (et == 1) saw_et <= True;
            out_count <= out_count + 1;
        end
    endrule

    rule check (out_count == 64);
        if (fail_count == 0 && saw_et) begin
            $display("PASS: 4-lane deparallelize merged 64 tiles round-robin");
            test_success();
        end else begin
            $display("FAIL: fail_count=%0d saw_et=%0d", fail_count, saw_et);
            test_failure();
        end
    endrule

    rule tick (out_count < 64);
        timeout <= timeout + 1;
        if (timeout > 2000) begin
            $display("FAIL: timeout with %0d/64 tiles", out_count);
            test_failure();
        end
    endrule
endmodule
