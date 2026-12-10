import Types::*;
import Vector::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_FILTER 0
`define DEBUG_FILTER_DISPLAY(args) (`DEBUG_FILTER != 0 ? $display args : noAction)

interface Filter_IFC;
    interface Vector#(2, RecvCommit#(ChannelMessageBits)) recv;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

// Scan-loop keep/drop gate. Consumes `recv[0]` (data) and `recv[1]` (ctr)
// pairwise, keeping a data tile iff its paired ctr value satisfies
// (!inclusive && ctr > 0) || (inclusive && ctr < tc - 1) -- evaluated
// against ctr's real per-tile value, not any token carried by data itself.
// end_token is standard multi-input propagation: this pair is the real
// end iff BOTH data and ctr have themselves ended (data_et && ctr_et),
// not a per-invocation boundary derived from ctr position -- invocation
// boundaries are `rank`'s job (see Select.bsv), same split as everywhere
// else in this scan-loop redesign. A pair can carry the real end while
// being dropped (keep=False) -- e.g. inclusive mode always drops the
// pair that naturally carries data's own end_token -- so completion must
// still be recorded even when no output is produced that cycle.
(* synthesize *)
module mkFilter#(
    Bit#(4) stage_position
    ) (Filter_IFC);

    Vector#(2, Wire#(ChannelMessage)) input_messages <- replicateM(mkWire);

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(Bool) inclusive_reg <- mkReg(False);
    Reg#(UInt#(16)) tc_reg <- mkReg(0);

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    PulseWire output_enqueued <- mkPulseWire;
    PulseWire dropped_this_cycle <- mkPulseWire;
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);

    rule compute if (!reconfiguring &&& configured == CONFIGURED);
        if (input_messages[0].body matches tagged Tag_Data .data_tuple &&& input_messages[1].body matches tagged Tag_Data .ctr_tuple) begin
            let data = tpl_1(data_tuple);
            let st = tpl_2(data_tuple);
            let t_st = tpl_3(data_tuple);
            let ctr_data = tpl_1(ctr_tuple);
            let ctr_st = tpl_2(ctr_tuple);

            if (ctr_data matches tagged Tag_Tile .ctr_tile) begin
                UInt#(16) ctr_value = unpack(truncate(ctr_tile));
                Bool keep = (!inclusive_reg && ctr_value > 0) ||
                            (inclusive_reg && ctr_value < tc_reg - 1);

                if (keep) begin
                    output_message <= tagged Valid ChannelMessage {
                        body: tagged Tag_Data tuple3(data, st, t_st),
                        id: input_messages[0].id
                    };
                end else begin
                    dropped_this_cycle.send();
                end
            end
        end else if (input_messages[0].body matches tagged Tag_EndToken &&& input_messages[1].body matches tagged Tag_EndToken) begin
            output_message <= tagged Valid ChannelMessage {
                body: tagged Tag_EndToken,
                id: input_messages[0].id
            };
        end 
    endrule

    function generate_recv_commit(chan_idx);
        return (interface RecvCommit#(ChannelMessageBits)
            method Action datain(ChannelMessageBits msg_bits);
                input_messages[chan_idx] <= unpack(msg_bits);
            endmethod
            method Bool accept();
                return output_enqueued || dropped_this_cycle;
            endmethod
        endinterface);
    endfunction

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();

        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Filter .x) begin
            inclusive_reg <= x.inclusive;
            tc_reg <= x.tc;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod

    interface SendCommit send;
        method Action ack();
            `DEBUG_FILTER_DISPLAY(("Filter: ack"));
            if (maybe_channel_inner_stream_end(output_message)) begin
                rg_outputs_end_token_acked[1] <= True;
            end
            output_enqueued.send();
        endmethod

        method Maybe#(ChannelMessageBits) dataout();
            return fmap(pack, output_message);
        endmethod
    endinterface

    interface recv = genWith(generate_recv_commit);

    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
