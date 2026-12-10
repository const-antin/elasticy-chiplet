package PMUSpillPort;
import Parameters::*;
`ifdef RTL_FREEZE
import FreezeAXI::*;
`endif
import PMUTypes::*;
import Vector::*;
import GetPut::*;
`ifdef USE_CACHE_MEMORY
import ClientServer::*;
import CacheTypes::*;
import CacheImports::*;
`endif
interface PMUSpillEndpoint;
`ifdef RTL_FREEZE
    interface Vector#(4, FreezeAXIMaster) memory_masters;
    method Bool memory_pending();
    method Bool memory_error();
`endif
    interface Vector#(NUM_DIRS, Get#(PMUReqSpaceBits)) bfs_out_req_space;
    interface Vector#(NUM_DIRS, Get#(PMURspSpaceBits)) bfs_out_rsp_space;
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits))  bfs_out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits))      bfs_out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUAccumCompletionBits))      bfs_out_accum_ack;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits))  bfs_out_req_data;
    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits)) bfs_in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits)) bfs_in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits))  bfs_in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits))      bfs_in_upd;
    interface Vector#(NUM_DIRS, Put#(PMUAccumCompletionBits))      bfs_in_accum_ack;
    interface Vector#(NUM_DIRS, Put#(PMUReqDataBits))  bfs_in_req_data;
    interface Get#(PMUNocBits) bfs_noc_out;
    interface Put#(PMUNocBits) bfs_noc_in;

    method Action print_pmu_stats();
    (* always_ready *)
    method Bool offchip_read_credit_wanted();
    (* always_ready *)
    method Bool offchip_write_credit_wanted();
    (* always_ready *)
    method Action offchip_read_credit_grant(Bool g);
    (* always_ready *)
    method Action offchip_write_credit_grant(Bool g);
    method Bool has_remote_output();
    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs);
    method Bool all_outputs_end_token_dequeued();
`ifdef USE_CACHE_MEMORY
    // Every memory endpoint, standalone or embedded in an MMU, reaches the
    // chip-wide L2 through this port on the cache backend.
    interface Client#(CacheLineReq#(L1_LINE_SIZE), CacheLineResp#(L1_LINE_SIZE)) toL2;
`endif
endinterface
endpackage
