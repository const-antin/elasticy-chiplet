package MemoryBackendIfc;
import Vector::*;
import GetPut::*;
import CommitIfc::*;
import Parameters::*;
import Types::*;
import PMUTypes::*;
import Configs::*;

// Control only: FIFO contexts use the ordinary data_in/data_out methods.
// Reserve a physical frame before launching an external read. No payload
// storage is added by this interface.
typedef 16 MAX_FIFO_CONTEXTS;

interface PMUFifoContextIfc;
    method Action enable_reservations();
    method Action reservation_demand(Bool needed);
    method UInt#(32) available();
    method Action reserve();
    method Action configure_input(GlobalPortID owner);
    method Bool can_configure_input(StreamID sid);
    method Action configure_output(GlobalPortID owner, Bool replay);
    method Bool input_closed();
    method Bool output_closed();
    method Maybe#(StreamID) input_owner();
    method UInt#(32) occupied_and_reserved();
    method UInt#(32) output_released();
    method Action set_ooo_tail_drop(Bool en);
    method Action in_order_demand(Bool needed);
    method Action set_can_rewind(Bool ok);
    method Action ooo_victim(Maybe#(StreamID) victim_sid);
    method ActionValue#(Tuple2#(StreamID, UInt#(16))) drop_ooo_tail_page();
    method UInt#(32) pages_allocated();
    method Bool ooo_drop_pending();
endinterface

interface MemoryBackendIfc;
    // Private control-only replay admission. Payload remains inside the same
    // SRAM and normal linked store pipeline; the wrapper accounts its limit.
    method Bool fifo_replay_active();
    method Maybe#(Tuple2#(Bool, StopToken)) fifo_replay_meta();
    method Action fifo_replay_allow(Bool allowed);
    method Bool fifo_replay_accepted();
    method Maybe#(Tuple2#(Bool,StopToken)) fifo_replay_commit();
    interface PMUFifoContextIfc fifo_context;
    interface RecvCommit#(ChannelMessageBits) data_in;
    interface RecvCommit#(ChannelMessageBits) fifo_data_in;
    interface RecvCommit#(ChannelMessageBits) token_in;
    interface SendCommit#(Maybe#(ChannelMessageBits)) data_out;
    interface SendCommit#(Maybe#(ChannelMessageBits)) fifo_data_out;
    interface SendCommit#(Maybe#(ChannelMessageBits)) token_out;

    interface Vector#(NUM_DIRS, Get#(PMUReqSpaceBits)) out_req_space;
    interface Vector#(NUM_DIRS, Get#(PMURspSpaceBits)) out_rsp_space;
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits))  out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits))      out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUAccumCompletionBits))      out_accum_ack;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits))  out_req_data;

    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits)) in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits)) in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits))  in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits))      in_upd;
    interface Vector#(NUM_DIRS, Put#(PMUAccumCompletionBits))      in_accum_ack;
    interface Vector#(NUM_DIRS, Put#(PMUReqDataBits))  in_req_data;

    interface Get#(PMUNocBits) noc_out;
    interface Put#(PMUNocBits) noc_in;

    method Action reconfigure(Maybe#(StopToken) new_rank, Maybe#(UInt#(8)) new_evict_priority, Maybe#(StopToken) new_accum_rank, UInt#(16) internal_repeat, StopToken repeat_rank_in, Bool repeat_promotes_in, Maybe#(ParallelConfig) parallel_cfg, Bool accum_reduces_t_st_level, Bool token_promotes_t_st_level, Bool passthrough_in);
    method Action configure_small_chunk(Bool enabled, UInt#(32) slots, UInt#(16) repeats, UInt#(16) length);
    method Action configure_retile_transpose(Maybe#(RetileTransposeConfig) cfg);
    method Action set_default();
    // Select shuffle after ordinary reconfigure has installed the physical rank.
    // token_in carries global multihot masks; token_out emits local one-hot
    // bucket masks. Local bucket b represents global index index_offset + b.
    method Action configure_shuffle(StopToken logical_rank, UInt#(8) num_buckets, ShuffleOffset index_offset);
    // Ordinary ownership ends at the final deallocating storage read, and
    // parallel accumulation at matrix retirement. Passthrough holds none. Page
    // frees may still be queued or in transit to a neighbour afterwards.
    method UInt#(32) capacity_chunks_retired();
    // Same-cycle view of an ordinary stream's final local storage read.
    method Bool capacity_final_read();
    // Parallel (retile) tiles leaving storage on their final read this cycle.
    method UInt#(2) capacity_parallel_tiles_read();
    method Bool capacity_pool_active();
    method Bool capacity_matrix_retired();
    method Bool capacity_parallel();
    method Bool config_busy();
    method Bool is_active();
    method Action print_stats();
    // Non-consuming status for local-only integrations.
    method Bool has_remote_output();
    // Chip-wide spill coordinates: one model per DAM node class, so the node's
    // neighbor-grid origin and cross-node neighbours arrive at relocation.
    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs);
    method Bool offchip_read_credit_wanted();
    method Bool offchip_write_credit_wanted();
    (* always_ready, always_enabled *)
    method Action offchip_read_credit_grant(Bool g);
    (* always_ready, always_enabled *)
    method Action offchip_write_credit_grant(Bool g);

endinterface
endpackage
