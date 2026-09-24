// Empty parallel accumulation must forward exactly one standalone End.
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Parameters::*;
import Types::*;
import Configs::*;
import PMUTypes::*;
import ReconfigurableMemoryUnit::*;
import GetPut::*;

module mkPMUAccumParallelEmptyTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 8, compute_type: ComputeType_PMU}, pid: 1};
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid gid);
    let rmu <- mkMemoryUnit(ins, outs, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) errors <- mkReg(0);
    Reg#(Bool) ended <- mkReg(False);
    rule tick; cycle <= cycle + 1; endrule
    rule credits;
        rmu.offchip_read_credit_grant(rmu.offchip_read_credit_wanted);
        rmu.offchip_write_credit_grant(rmu.offchip_write_credit_wanted);
    endrule
    rule loop_token;
        ins[0].enq(outs[0].first);
        outs[0].deq;
    endrule
    rule output_check;
        ChannelMessage cm = unpack(outs[1].first);
        outs[1].deq;
        if (cm.body matches tagged Tag_Data {.d, .st, .tst}
            &&& d matches tagged Tag_Tile .tile) begin
            $display("MISMATCH unexpected payload tile=%h st=%0d tst=%0d", tile, st, tst);
            errors <= errors + 1;
            received <= received + 1;
        end else if (cm.body matches tagged Tag_EndToken) begin
            ended <= True;
            if (received != 0 || ended) errors <= errors + 1;
        end else begin
            $display("MISMATCH unexpected output message");
            errors <= errors + 1;
        end
    endrule
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule req; let x <- rmu.pmu_out_req_space[d].get; endrule
        rule rsp; let x <- rmu.pmu_out_rsp_space[d].get; endrule
        rule dealloc; let x <- rmu.pmu_out_dealloc[d].get; endrule
        rule link; let x <- rmu.pmu_out_upd[d].get; endrule
        rule load; let x <- rmu.pmu_out_req_data[d].get; endrule
    end
    rule drain_noc; nb_out.deq; endrule
    rule timeout (cycle == 4000); $fatal(1, "FAIL empty parallel timeout received=%0d", received); endrule
    mkAutoFSM(seq
        rmu.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
            size_hint: 0, passthrough: False, rank: 2,
            data_input_idx: 1, token_input_idx: 0, token_output_idx: 0, data_output_idx: 1,
            storage_limit: 10, evict_priority: tagged Valid 5, accum_rank: tagged Valid 3,
            repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
            parallel: tagged Valid ParallelConfig {n: 1, m: 4, rows_per_mgroup: 2,
                                                   cols_per_chunk: 2, mode: Blocked_To_Linear},
            accum_reduces_t_st_level: False, token_promotes_t_st_level: False });
        ins[1].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid}));
        await(ended);
        delay(16);
        if (errors == 0 && received == 0) $display("PASSED");
        else $fatal(1, "FAIL empty parallel errors=%0d received=%0d", errors, received);
    endseq);
endmodule
