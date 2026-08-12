import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import ConfigReg::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_DEPARALLELIZE `define DEBUG_DEPARALLELIZE_DISPLAY(args) $display args `else `define DEBUG_DEPARALLELIZE_DISPLAY(args) if (False) $display args `endif

// N-lane serializing merge (dfsim serialize.rs, node note "IR Deparallelize").
// Strict round-robin: one tile per lane per round, lanes 0..par_factor-1 in
// config order. All lanes carry aligned copies of the same loop structure, so
// only the LAST lane's stop/end tokens are forwarded; every other lane's tile
// is re-stamped st=0/et=0 (dfsim zeroes st on all but the last input).
interface Deparallelize_IFC;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkDeparallelize#(
    Bit#(4) stage_position
    ) (Deparallelize_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;

    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    // Current lane and the highest configured lane (par_factor - 1).
    Reg#(UInt#(TLog#(NUM_PORTS))) rg_lane      <- mkConfigReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) rg_last_lane <- mkConfigReg(1);

    Vector#(NUM_PORTS, Wire#(ChannelMessage)) input_messages <- replicateM(mkWire);
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Vector#(NUM_PORTS, Wire#(Bool)) lane_used <- replicateM(mkDWire(False));
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, False);

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule compute_lane if (!reconfiguring &&& configured == CONFIGURED
                              &&& rg_lane == fromInteger(i));
            if (input_messages[i].body matches tagged Tag_Inner .inner_tuple) begin
                let {inner_data, st, end_token, t_st} = inner_tuple;
                Bool is_last = (rg_lane == rg_last_lane);
                // Non-last lane: physical st/et zeroed, logical t_st forwarded
                // (dfsim serialize.rs: every lane keeps the tile's logical
                // identity, the row close rides on the last lane only).
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(inner_data,
                                                  is_last ? st : 0,
                                                  is_last ? end_token : 0,
                                                  t_st),
                    id: input_messages[i].id
                };
            end
        endrule
    end

    function RecvCommit#(ChannelMessageBits) mkRecv(Integer i);
        return (interface RecvCommit;
            method Action datain(ChannelMessageBits msg_bits);
                input_messages[i] <= unpack(msg_bits);
            endmethod
            method Bool accept();
                return lane_used[i];
            endmethod
        endinterface);
    endfunction

    interface recv = genWith(mkRecv);

    interface SendCommit send;
        method Action ack();
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
            end
            lane_used[rg_lane] <= True;
            rg_lane <= (rg_lane == rg_last_lane) ? 0 : rg_lane + 1;
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Deparallelize .x) begin
            next_configured = CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
            rg_lane <= 0;
            // par_factor = number of Valid lanes (a prefix of input_idx).
            UInt#(TLog#(NUM_PORTS)) last = 0;
            for (Integer i = 1; i < valueOf(NUM_PORTS); i = i + 1) begin
                if (isValid(x.input_idx[i])) last = fromInteger(i);
            end
            rg_last_lane <= last;
        end else begin
            rg_outputs_end_token_acked[0] <= True;
            next_configured = NOT_SELECTED;
        end
        configured <= next_configured;
    endmethod



    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod

endmodule
