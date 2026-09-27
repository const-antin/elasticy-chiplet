package PMUSpillPort;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import Vector::*;
import GetPut::*;
import CommitIfc::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
interface PMUSpillEndpoint;
    interface RecvCommit#(ChannelMessageBits) neighbor_in;
    interface SendCommit#(DataWithPTarget) neighbor_out;
    interface Vector#(NUM_DIRS, Get#(PMUReqSpaceBits)) bfs_out_req_space;
    interface Vector#(NUM_DIRS, Get#(PMURspSpaceBits)) bfs_out_rsp_space;
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits))  bfs_out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits))      bfs_out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits))  bfs_out_req_data;
    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits)) bfs_in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits)) bfs_in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits))  bfs_in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits))      bfs_in_upd;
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
    method Bool all_outputs_end_token_dequeued();
endinterface
endpackage
