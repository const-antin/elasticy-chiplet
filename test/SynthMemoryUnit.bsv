package SynthMemoryUnit;

import Vector::*;
import GetPut::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Types::*;
import Parameters::*;
import Configs::*;
import PMUTypes::*;
import BSV_PMU::*;
import ReconfigurableMemoryUnit::*;

interface SynthMemoryUnit_IFC;
    interface Vector#(NUM_INPUTS, Put#(ChannelMessageBits))  ch_in;
    interface Vector#(NUM_OUTPUTS, Get#(ChannelMessageBits)) ch_out;

    interface Put#(ChannelMessageBits) neighbor_in;
    interface Get#(ChannelMessageBits) neighbor_out;

    method Action set_new_config(Maybe#(ReconfigurableMemoryUnitConfig) cfg);
    (* always_ready *)
    method Bool all_outputs_end_token_dequeued();

    interface Vector#(NUM_DIRS, Get#(PMUReqSpaceBits)) pmu_out_req_space;
    interface Vector#(NUM_DIRS, Get#(PMURspSpaceBits)) pmu_out_rsp_space;
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits))  pmu_out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits))      pmu_out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits))  pmu_out_req_data;

    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits)) pmu_in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits)) pmu_in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits))  pmu_in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits))      pmu_in_upd;
    interface Vector#(NUM_DIRS, Put#(PMUReqDataBits))  pmu_in_req_data;

    interface Get#(PMUNocBits) pmu_noc_out;
    interface Put#(PMUNocBits) pmu_noc_in;

    interface Get#(OCWriteReqBits) pmu_oc_wr;
    interface Get#(OCReadReqBits)  pmu_oc_rd_req;
    interface Put#(OCReadRspBits)  pmu_oc_rd_rsp;
endinterface

(* synthesize *)
module mkSynthMemoryUnit(SynthMemoryUnit_IFC);

    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) fifos_in  <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) fifos_out <- replicateM(mkPipelineFIFOF);
    FIFOF#(ChannelMessageBits) nbr_in  <- mkPipelineFIFOF;
    FIFOF#(ChannelMessageBits) nbr_out <- mkPipelineFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    });

    MemoryUnit mu <- mkMemoryUnit(
        fifos_in, fifos_out, my_id,
        0, 0, 0,
        nbr_in, nbr_out,
        replicate(True)
    );

    interface ch_in  = map(toPut, fifos_in);
    interface ch_out = map(toGet, fifos_out);

    interface neighbor_in  = toPut(nbr_in);
    interface neighbor_out = toGet(nbr_out);

    method set_new_config = mu.set_new_config;
    method all_outputs_end_token_dequeued = mu.all_outputs_end_token_dequeued;

    interface pmu_out_req_space = mu.pmu_out_req_space;
    interface pmu_out_rsp_space = mu.pmu_out_rsp_space;
    interface pmu_out_dealloc   = mu.pmu_out_dealloc;
    interface pmu_out_upd       = mu.pmu_out_upd;
    interface pmu_out_req_data  = mu.pmu_out_req_data;

    interface pmu_in_req_space = mu.pmu_in_req_space;
    interface pmu_in_rsp_space = mu.pmu_in_rsp_space;
    interface pmu_in_dealloc   = mu.pmu_in_dealloc;
    interface pmu_in_upd       = mu.pmu_in_upd;
    interface pmu_in_req_data  = mu.pmu_in_req_data;

    interface pmu_noc_out = mu.pmu_noc_out;
    interface pmu_noc_in  = mu.pmu_noc_in;

    interface pmu_oc_wr     = mu.pmu_oc_wr;
    interface pmu_oc_rd_req = mu.pmu_oc_rd_req;
    interface pmu_oc_rd_rsp = mu.pmu_oc_rd_rsp;
endmodule

endpackage
