package PMUShuffleWrapper;
import BSV_PMU::*;
import ReconfigurableMemoryUnit::*;
import CommitIfc::*;
import PMUTypes::*;
import Parameters::*;
import Configs::*;
import Types::*;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;

// Test adapter: exercise the production configuration and port-routing layer
// with the same independent fixtures as the direct PMU tests.
module mkShuffleWrapper#(Vector#(NUM_DIRS, Bool) neighbors)(BSV_PMU_IFC);
    // Match the production stage FIFOs, including their dequeue-before-enqueue
    // scheduling. The PMU commit handshake must retire the presented input
    // even when the upstream producer supplies another beat in the same cycle.
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Valid GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 });
    let unit <- mkMemoryUnit(inputs, outputs, id, 0, 0, 0, neighbors);
    Reg#(StopToken) rank <- mkReg(0);
    PulseWire data_accepted <- mkPulseWire;
    PulseWire index_accepted <- mkPulseWire;

    interface RecvCommit data_in;
        method Action datain(ChannelMessageBits bits) if (inputs[0].notFull);
            inputs[0].enq(bits);
            data_accepted.send();
        endmethod
        method Bool accept = data_accepted;
    endinterface
    interface RecvCommit token_in;
        method Action datain(ChannelMessageBits bits) if (inputs[1].notFull);
            inputs[1].enq(bits);
            index_accepted.send();
        endmethod
        method Bool accept = index_accepted;
    endinterface
    interface SendCommit data_out;
        method Maybe#(ChannelMessageBits) dataout;
            return outputs[0].notEmpty ? tagged Valid outputs[0].first : tagged Invalid;
        endmethod
        method Action ack;
            outputs[0].deq;
        endmethod
    endinterface
    interface SendCommit token_out;
        method Maybe#(ChannelMessageBits) dataout = outputs[1].notEmpty ? tagged Valid outputs[1].first : tagged Invalid;
        method Action ack = outputs[1].deq;
    endinterface
    method Action reconfigure(Maybe#(StopToken) new_rank, Maybe#(UInt#(8)) eviction_priority,
        Maybe#(StopToken) accum_rank, UInt#(16) repeat_count, StopToken repeat_rank,
        Bool repeat_promotes, Maybe#(ParallelConfig) parallel_cfg,
        Bool accum_t_st, Bool promote_t_st, Bool passthrough);
        rank <= fromMaybe(0, new_rank);
    endmethod
    method Action configure_shuffle(StopToken logical_rank, UInt#(8) num_buckets, ShuffleOffset index_offset);
        unit.set_new_config(tagged Valid tagged Tag_Shuffle ShuffleConfig {
            data_input_idx: 0, index_input_idx: 1, data_output_idx: 0, index_output_idx: 1, num_buckets: num_buckets,
            rank: rank, logical_rank: logical_rank, index_offset: index_offset, evict_priority: tagged Valid 1 });
    endmethod
    // Shuffle's production wrapper configures its backend with pooling disabled.
    method Action configure_small_chunk(Bool enabled, UInt#(32) slots, UInt#(16) repeats, UInt#(16) length);
        if (enabled) $fatal(1, "shuffle test adapter does not support small-chunk pooling");
    endmethod
    method Action set_default = noAction;
    // No storage_limit applies here, so the capacity observations the
    // synthesized PMU boundary would read stay idle.
    method UInt#(32) capacity_chunks_retired = 0;
    method Bool capacity_final_read = False;
    method UInt#(2) capacity_parallel_tiles_read = 0;
    method Bool capacity_pool_active = False;
    method Bool capacity_matrix_retired = False;
    method Bool capacity_parallel = False;
    method Bool has_remote_output = unit.has_remote_output;
    method Bool is_active = data_accepted || index_accepted;
    method Action print_stats = unit.print_stats;
    method Bool offchip_read_credit_wanted = unit.offchip_read_credit_wanted;
    method Bool offchip_write_credit_wanted = unit.offchip_write_credit_wanted;
    method Action offchip_read_credit_grant(Bool g) = unit.offchip_read_credit_grant(g);
    method Action offchip_write_credit_grant(Bool g) = unit.offchip_write_credit_grant(g);
    interface out_req_space = unit.pmu_out_req_space;
    interface out_rsp_space = unit.pmu_out_rsp_space;
    interface out_dealloc = unit.pmu_out_dealloc;
    interface out_upd = unit.pmu_out_upd;
    interface out_req_data = unit.pmu_out_req_data;
    interface in_req_space = unit.pmu_in_req_space;
    interface in_rsp_space = unit.pmu_in_rsp_space;
    interface in_dealloc = unit.pmu_in_dealloc;
    interface in_upd = unit.pmu_in_upd;
    interface in_req_data = unit.pmu_in_req_data;
    interface noc_out = unit.pmu_noc_out;
    interface noc_in = unit.pmu_noc_in;
    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs) = unit.set_spill_origin(x, y, cross_dirs);
endmodule
endpackage
