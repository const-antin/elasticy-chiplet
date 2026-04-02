package SynthStaticPMU;

import Vector::*;
import GetPut::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import BSV_PMU_Static::*;

interface SynthStaticPMU_IFC;
    interface Put#(ChannelMessageBits)  data_in;
    interface Put#(ChannelMessageBits)  token_in;
    interface Get#(ChannelMessageBits) data_out;
    interface Get#(ChannelMessageBits) token_out;

    interface Get#(OCWriteReqBits) oc_wr;
    interface Get#(OCReadReqBits)  oc_rd_req;
    interface Put#(OCReadRspBits)  oc_rd_rsp;

    method Action reconfigure(Maybe#(StopToken) new_rank, Maybe#(UInt#(8)) new_evict_priority);
    (* always_ready *)
    method Bool is_active();
    method Action print_stats();
endinterface

(* synthesize *)
module mkSynthStaticPMU(SynthStaticPMU_IFC);

    BSV_PMU_Static_IFC pmu <- mkBSV_PMU_Static(0, 0, 0);

    FIFOF#(ChannelMessageBits) data_in_fifo  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) token_in_fifo <- mkFIFOF;
    FIFOF#(ChannelMessageBits) data_out_fifo  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) token_out_fifo <- mkFIFOF;

    rule present_data_in (data_in_fifo.notEmpty);
        pmu.data_in.datain(data_in_fifo.first);
    endrule

    rule present_token_in (token_in_fifo.notEmpty);
        pmu.token_in.datain(token_in_fifo.first);
    endrule

    rule deq_data_in (pmu.data_in.accept);
        data_in_fifo.deq;
    endrule

    rule deq_token_in (pmu.token_in.accept);
        token_in_fifo.deq;
    endrule

    rule bridge_data_out (pmu.data_out.dataout matches tagged Valid .d &&& data_out_fifo.notFull);
        pmu.data_out.ack;
        data_out_fifo.enq(d);
    endrule

    rule bridge_token_out (pmu.token_out.dataout matches tagged Valid .d &&& token_out_fifo.notFull);
        pmu.token_out.ack;
        token_out_fifo.enq(d);
    endrule

    interface data_in  = toPut(data_in_fifo);
    interface token_in = toPut(token_in_fifo);
    interface data_out = toGet(data_out_fifo);
    interface token_out = toGet(token_out_fifo);

    interface oc_wr     = pmu.oc_wr;
    interface oc_rd_req = pmu.oc_rd_req;
    interface oc_rd_rsp = pmu.oc_rd_rsp;

    method reconfigure  = pmu.reconfigure;
    method is_active    = pmu.is_active;
    method print_stats  = pmu.print_stats;
endmodule

endpackage
