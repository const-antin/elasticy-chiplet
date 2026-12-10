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

import "BDPI" function Action test_failure();

// Pausing after one output allows future row-group store tokens to queue.
// They must not replace the current group's read-continuation tokens.
// One PMU, 32 input tiles, 64 expected output tiles; no fabric or GEMM.
module mkPMUParallelTokenOrderTest(Empty);
    Integer repeatRank = 4;
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) myId <- mkReg(tagged Invalid);
    let mem <- mkMemoryUnit(ins, outs, myId, 0, 0, 0, replicate(False));
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(Bool) ended <- mkReg(False);

    rule tick;
        cycles <= cycles + 1;
    endrule
    rule timeout_check (cycles > 4000);
        $display("FAIL weight pause timeout received=%0d sent=%0d", received,sent);
        test_failure();
    endrule
    rule receive (received < 1 || cycles > 2000);
        ChannelMessage cm = unpack(outs[1].first);
        outs[1].deq;
        if (cm.body matches tagged Tag_Data {.d, .st, .*}
            &&& d matches tagged Tag_Tile .tile) begin
            UInt#(32) p = received % 32;
            UInt#(32) expected = (p / 8)*8 + (p % 2)*4 + (p % 8)/2;
            StopToken natural = p == 31 ? 6 : (p%8 == 7 ? 3 : (p%2 == 1 ? 2 : 1));
            Bool lastRepeat = received >= 32;
            StopToken expectedStop = natural >= fromInteger(repeatRank)
                ? (lastRepeat ? natural+1 : fromInteger(repeatRank)) : natural;
            UInt#(32) actual = unpack(truncate(tile));
            if (received >= 64 || tile != extend(pack(expected)) || st != expectedStop || ended) begin
                $display("FAIL rank=%0d output=%0d actual=%0d expected=%0d st=%0d expected_st=%0d", repeatRank, received, actual, expected, st, expectedStop);
                test_failure();
            end
            received <= received + 1;
        end else if (cm.body matches tagged Tag_EndToken) begin
            if (received != 64 || ended) begin
                $display("FAIL rank=%0d premature/duplicate end received=%0d", repeatRank, received);
                test_failure();
            end
            ended <= True;
        end else begin
            $display("FAIL rank=%0d unexpected output message", repeatRank);
            test_failure();
        end
    endrule
    rule discard_refs;
        outs[0].deq;
    endrule
    for (Integer d=0; d<valueOf(NUM_DIRS); d=d+1) begin
        rule reqSpace; let x <- mem.pmu_out_req_space[d].get(); endrule
        rule rspSpace; let x <- mem.pmu_out_rsp_space[d].get(); endrule
        rule dealloc; let x <- mem.pmu_out_dealloc[d].get(); endrule
        rule upd; let x <- mem.pmu_out_upd[d].get(); endrule
        rule reqData; let x <- mem.pmu_out_req_data[d].get(); endrule
    end

    mkAutoFSM(seq
        action
            myId <= tagged Valid gid;
            mem.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
                size_hint: 0, passthrough: False, rank: 4,
                data_input_idx: 0, token_input_idx: 1, token_output_idx: 0, data_output_idx: 1,
                storage_limit: 16384, evict_priority: tagged Invalid, accum_rank: tagged Invalid,
                repeat_cfg: RepeatConfig {count: 2, rank: fromInteger(repeatRank), promotes: True},
                parallel: tagged Valid ParallelConfig {n: 4, m: 4, rows_per_mgroup: 2,
                    cols_per_chunk: 1, mode: Linear_To_Blocked},
                accum_reduces_t_st_level: False, token_promotes_t_st_level: False
            });
        endaction
        for (sent <= 0; sent < 32; sent <= sent+1) seq
            action
                StopToken st = sent == 31 ? 4 : (sent%4 == 3 ? 1 : 0);
                ins[0].enq(pack(ChannelMessage {id: gid,
                    body: tagged Tag_Data tuple3(tagged Tag_Tile extend(pack(sent)), st, 2)}));
            endaction
        endseq
        ins[0].enq(pack(ChannelMessage {id: gid, body: tagged Tag_EndToken}));
        await(ended);
        delay(32);
        $display("PASS parallel token order rank=%0d tiles=%0d cycles=%0d", repeatRank, received, cycles);
    endseq);
endmodule

