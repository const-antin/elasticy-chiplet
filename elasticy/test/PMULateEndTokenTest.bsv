package PMULateEndTokenTest;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;
(* synthesize *)
module mkPMULateEndTokenTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let pmu <- mkMemoryUnit(ins, outs, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));
    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) count <- mkReg(0);
    Reg#(UInt#(32)) ends <- mkReg(0);
    Reg#(UInt#(32)) i <- mkReg(0);
    Reg#(Bool) early_end <- mkReg(False);
    Reg#(Bool) backpressure <- mkReg(False);
    rule clock_tick;
        cycles <= cycles + 1;
        if (cycles == 20000) begin
            $display("FAIL: PMU watchdog expired");
            $finish(1);
        end
    endrule
    rule feedback (!backpressure || cycles % 64 == 0);
        ins[1].enq(outs[0].first);
        outs[0].deq;
    endrule
    rule consume (!backpressure || cycles % 128 == 0);
        ChannelMessage m = unpack(outs[1].first);
        outs[1].deq;
        case (m.body) matches
            tagged Tag_Data {.data, .st, .tst}: begin
                if (ends != 0 || count >= 32 || st != (count == 31 ? 4 : 2)) begin
                    $display("FAIL: unexpected output data count=%0d ends=%0d st=%0d", count, ends, st);
                    $finish(1);
                end
                count <= count + 1;
            end
            tagged Tag_EndToken: begin
                if (count != 32 || ends != 0) begin
                    $display("FAIL: early or duplicate End count=%0d ends=%0d", count, ends);
                    $finish(1);
                end
                ends <= ends + 1;
            end
        endcase
    endrule
    mkAutoFSM(seq
        action
            let early <- $test$plusargs("early_end");
            let pressure <- $test$plusargs("backpressure");
            early_end <= early;
            backpressure <= pressure;
        endaction
        action
            my_id <= tagged Valid gid;
            pmu.set_new_config(tagged Valid (tagged Tag_Bufferize BufferizeConfig {
                rank: 2, data_input_idx: 0, token_output_idx: 0,
                token_input_idx: 1, data_output_idx: 1, storage_limit: 5,
                evict_priority: tagged Valid 2, accum_rank: tagged Valid 4,
                repeat_cfg: RepeatConfig {count: 0, rank: 2, promotes: False},
                parallel: tagged Invalid, accum_reduces_t_st_level: True,
                token_promotes_t_st_level: False, passthrough: False
            }));
        endaction
        for (i <= 0; i < 256; i <= i + 1) action
            StopToken st = i == 255 ? 5 : ((i % 8 == 7) ? 3 : 2);
            ins[0].enq(pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile 0, st, 0), id: gid}));
        endaction
        if (!early_end) seq
            await(count == 32);
            delay(20);
        endseq
        ins[0].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid}));
        await(count == 32);
        delay(512);
        action
            if (count != 32 || ends != 1) begin
                $display("FAIL: wrong completion state count=%0d ends=%0d", count, ends);
                $finish(1);
            end else $display("PASS: End forwarded once after 32 data tiles (early=%0d backpressure=%0d)", early_end, backpressure);
        endaction
    endseq);
endmodule
endpackage
