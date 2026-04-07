package SynthStaticPMU;

import Vector::*;
import GetPut::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import ConfigReg::*;
import Types::*;
import Parameters::*;
import Configs::*;
import PMUTypes::*;
import BSV_PMU_Static::*;

interface SynthStaticPMU_IFC;
    interface Vector#(NUM_PORTS, Put#(ChannelMessageBits))  ch_in;
    interface Vector#(NUM_PORTS, Get#(ChannelMessageBits)) ch_out;

    method Action set_new_config(Maybe#(ReconfigurableMemoryUnitConfig) cfg);
    method Action set_id(Maybe#(GlobalPortID) new_id);
    (* always_ready *)
    method Bool all_outputs_end_token_dequeued();

    interface Get#(OCWriteReqBits) oc_wr;
    interface Get#(OCReadReqBits)  oc_rd_req;
    interface Put#(OCReadRspBits)  oc_rd_rsp;

    method Action print_stats();
endinterface

(* synthesize *)
module mkSynthStaticPMU(SynthStaticPMU_IFC);

    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) input_fifos  <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    Reg#(UInt#(TLog#(NUM_PORTS))) rg_data_in_idx   <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) rg_token_in_idx  <- mkReg(1);
    Reg#(UInt#(TLog#(NUM_PORTS))) rg_token_out_idx <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) rg_data_out_idx  <- mkReg(1);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Int#(32)) rank_count[3] <- mkCReg(3, 0);
    Reg#(UInt#(32)) storage_limit <- mkConfigReg(0);
    Reg#(StopToken) rank <- mkReg(0);
    Reg#(Bool) rg_data_end_token_acked[2] <- mkCReg(2, True);
    Reg#(Bool) rg_ref_end_token_acked[2] <- mkCReg(2, True);

    Bit#(4) stage_position = 0;
    BSV_PMU_Static_IFC pmu <- mkBSV_PMU_Static(0, 0, stage_position);

    InnerPosition my_stage = unpack(zeroExtend(stage_position));

    function Bool isMyTile(ChannelMessage cm);
        if (cm.body matches tagged Tag_Inner {.d, .st, .ic, .et}
            &&& isValid(my_id)
            &&& cm.id.sid == fromMaybe(?, my_id).sid
            &&& ic == my_stage
            &&& d matches tagged Tag_Tile .t)
            return True;
        else
            return False;
    endfunction

    function Bool isMyRef(ChannelMessage cm);
        if (cm.body matches tagged Tag_Inner {.d, .st, .ic, .et}
            &&& isValid(my_id)
            &&& cm.id.sid == fromMaybe(?, my_id).sid
            &&& ic == my_stage
            &&& d matches tagged Tag_Ref .r)
            return True;
        else
            return False;
    endfunction

    rule attach_inputs if (!reconfiguring);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            let is_for_ref_in = (fromInteger(i) == rg_token_in_idx &&& input_fifos[i].notEmpty &&& isMyRef(unpack(input_fifos[i].first)));
            let is_for_tile_in = (fromInteger(i) == rg_data_in_idx &&& input_fifos[i].notEmpty &&& isMyTile(unpack(input_fifos[i].first)));

            if (is_for_ref_in) begin
                pmu.token_in.datain(input_fifos[i].first);
            end else if (is_for_tile_in && rank_count[1] <= unpack(zeroExtend(pack(storage_limit)))) begin
                pmu.data_in.datain(input_fifos[i].first);
            end
        end
    endrule

    rule dequeue_and_pass if (!reconfiguring);
        Int#(32) new_rank_count = rank_count[2];

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            let is_for_ref_in = (fromInteger(i) == rg_token_in_idx &&& input_fifos[i].notEmpty &&& isMyRef(unpack(input_fifos[i].first)));
            let is_for_tile_in = (fromInteger(i) == rg_data_in_idx &&& input_fifos[i].notEmpty &&& isMyTile(unpack(input_fifos[i].first)));

            let has_ref_out = (fromInteger(i) == rg_token_out_idx &&& output_fifos[i].notFull &&& isValid(pmu.token_out.dataout));
            let has_tile_out = (fromInteger(i) == rg_data_out_idx &&& output_fifos[i].notFull &&& isValid(pmu.data_out.dataout));

            if (is_for_ref_in || is_for_tile_in || has_ref_out || has_tile_out) begin

                if (is_for_tile_in && pmu.data_in.accept) begin
                    ChannelMessage cm = unpack(input_fifos[i].first);
                    if (cm.body matches tagged Tag_Inner {.inner_data, .st, .sp, .end_token} &&& st >= rank) begin
                        new_rank_count = new_rank_count + 1;
                    end
                    input_fifos[i].deq;
                end else if (is_for_ref_in && pmu.token_in.accept) begin
                    ChannelMessage cm = unpack(input_fifos[i].first);
                    if (cm.body matches tagged Tag_Inner {.inner_data, .st, .sp, .end_token} &&& inner_data matches tagged Tag_Ref {.r, .deallocate} &&& deallocate) begin
                        new_rank_count = new_rank_count - 1;
                    end
                    input_fifos[i].deq;
                end

                if (has_ref_out) begin
                    pmu.token_out.ack;
                    ChannelMessage ref_cm = unpack(pmu.token_out.dataout.Valid);
                    ref_cm.id = fromMaybe(ref_cm.id, my_id);
                    if (channel_message_inner_stream_end(ref_cm)) rg_ref_end_token_acked[1] <= True;
                    output_fifos[i].enq(pack(ref_cm));
                end else if (has_tile_out) begin
                    pmu.data_out.ack;
                    ChannelMessage tile_cm = unpack(pmu.data_out.dataout.Valid);
                    tile_cm.id = fromMaybe(tile_cm.id, my_id);
                    if (channel_message_inner_stream_end(tile_cm)) rg_data_end_token_acked[1] <= True;
                    output_fifos[i].enq(pack(tile_cm));
                end

            end else if (input_fifos[i].notEmpty && output_fifos[i].notFull) begin
                input_fifos[i].deq;
                ChannelMessage cm_i = unpack(input_fifos[i].first);
                if (cm_i.body matches tagged Tag_Inner {.inner_data, .st, .sp, .end_token}
                &&& isValid(my_id) &&& cm_i.id.sid == my_id.Valid.sid &&& sp == my_stage) begin
                    let next_tuple = tuple4(inner_data, st, my_stage + 1, end_token);
                    output_fifos[i].enq(pack(ChannelMessage {
                        body: tagged Tag_Inner next_tuple,
                        id: my_id.Valid
                    }));
                end else begin
                    output_fifos[i].enq(input_fifos[i].first);
                end
            end
        end

        rank_count[2] <= new_rank_count;
    endrule

    interface ch_in  = map(toPut, input_fifos);
    interface ch_out = map(toGet, output_fifos);

    method Action set_new_config(Maybe#(ReconfigurableMemoryUnitConfig) new_cfg);
        reconfiguring.send();

        Maybe#(StopToken) new_rank = tagged Invalid;
        Maybe#(UInt#(8)) new_evict_priority = tagged Invalid;
        if (new_cfg matches tagged Valid .cfg) begin
            case (cfg) matches
                tagged Tag_Bufferize .buff: begin
                    rg_data_in_idx   <= buff.data_input_idx;
                    rg_token_in_idx  <= buff.token_input_idx;
                    rg_token_out_idx <= buff.token_output_idx;
                    rg_data_out_idx  <= buff.data_output_idx;
                    storage_limit    <= buff.storage_limit;
                    rank             <= buff.rank;
                    new_evict_priority = buff.evict_priority;
                    new_rank          = tagged Valid buff.rank;

                    rank_count[0] <= 0;
                    configured <= CONFIGURED;
                    rg_data_end_token_acked[0] <= False;
                    rg_ref_end_token_acked[0] <= False;
                end
            endcase
        end else begin
            configured <= NOT_SELECTED;
            rg_data_end_token_acked[0] <= True;
            rg_ref_end_token_acked[0] <= True;
        end

        pmu.reconfigure(new_rank, new_evict_priority);
    endmethod

    method Action set_id(Maybe#(GlobalPortID) new_id);
        my_id <= new_id;
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return rg_data_end_token_acked[1] && rg_ref_end_token_acked[1];
    endmethod

    interface oc_wr     = pmu.oc_wr;
    interface oc_rd_req = pmu.oc_rd_req;
    interface oc_rd_rsp = pmu.oc_rd_rsp;

    method print_stats = pmu.print_stats;
endmodule

endpackage
