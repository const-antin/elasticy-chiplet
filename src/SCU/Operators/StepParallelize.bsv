import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import ConfigReg::*;

// StepParallelize preserves st/t_st and advances lanes after the configured
// number of qualifying (st >= rank) messages on the current lane.
//
// Direct forwarding: payload and source ID remain at the upstream owner
// until the selected output acknowledges. Only routing counters and End
// acknowledgement bits are retained locally. End reaches every active
// lane, including lanes which received no data.
interface StepParallelize_IFC;
    interface RecvCommit#(ChannelMessageBits) recv;
    interface Vector#(NUM_PORTS, SendCommit#(Maybe#(ChannelMessageBits))) send;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkStepParallelize#(Bit#(4) stage_position) (StepParallelize_IFC);
    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    Reg#(UInt#(8)) rg_par_factor <- mkConfigReg(2);
    Reg#(UInt#(TLog#(NUM_PORTS))) rg_lane <- mkConfigReg(0);
    Reg#(StopToken) rg_rank <- mkConfigReg(0);
    Reg#(Vector#(NUM_PORTS, UInt#(8))) rg_switch_cycles <- mkConfigReg(replicate(1));
    Reg#(UInt#(8)) rg_hits <- mkConfigReg(0);

    Reg#(Vector#(NUM_PORTS, Bool)) active_local_outputs <- mkConfigReg(replicate(False));
    Vector#(NUM_PORTS, Reg#(Bool)) end_dequeued <- replicateM(mkConfigReg(False));
    Reg#(Bool) rg_outputs_end_token_acked[2] <- mkCReg(2, True);
    Wire#(ChannelMessage) input_message <- mkWire;
    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessage))) output_messages <- replicateM(mkDWire(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) new_dequeued <- replicateM(mkDWire(False));
    Wire#(Bool) accept_wire <- mkDWire(False);

    rule forward_data if (!reconfiguring &&& configured == CONFIGURED &&&
                          input_message.body matches tagged Tag_Data .inner_tuple);
        output_messages[rg_lane] <= tagged Valid input_message;
    endrule

    rule accept_data if (!reconfiguring &&& configured == CONFIGURED &&&
                         input_message.body matches tagged Tag_Data .inner_tuple);
        accept_wire <= new_dequeued[rg_lane];
        if (new_dequeued[rg_lane]) begin
            Bool qualifies = tpl_2(inner_tuple) >= rg_rank;
            UInt#(8) hits = qualifies ? rg_hits + 1 : rg_hits;
            Bool switch_now = qualifies && (hits >= rg_switch_cycles[rg_lane]);
            if (switch_now) begin
                rg_lane <= (extend(rg_lane) + 1 >= rg_par_factor) ? 0 : rg_lane + 1;
                rg_hits <= 0;
            end else rg_hits <= hits;
        end
    endrule

    rule forward_end if (!reconfiguring &&& configured == CONFIGURED &&&
                         input_message.body matches tagged Tag_EndToken);
        for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1)
            if (active_local_outputs[k] && !end_dequeued[k])
                output_messages[k] <= tagged Valid input_message;
    endrule

    rule accept_end if (!reconfiguring &&& configured == CONFIGURED &&&
                        input_message.body matches tagged Tag_EndToken);
        Bool done = True;
        for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
            if (active_local_outputs[k]) begin
                done = done && (end_dequeued[k] || new_dequeued[k]);
                end_dequeued[k] <= end_dequeued[k] || new_dequeued[k];
            end
        end
        accept_wire <= done;
        if (done) rg_outputs_end_token_acked[1] <= True;
    endrule

    function SendCommit#(Maybe#(ChannelMessageBits)) mkSendInterface(Integer k);
        return (interface SendCommit;
            method Action ack();
                new_dequeued[k] <= True;
            endmethod
            method Maybe#(ChannelMessageBits) dataout();
                return fmap(pack, output_messages[k]);
            endmethod
        endinterface);
    endfunction
    interface RecvCommit recv;
        method Action datain(ChannelMessageBits msg_bits);
            input_message <= unpack(msg_bits);
        endmethod
        method Bool accept();
            return accept_wire;
        endmethod
    endinterface
    interface send = genWith(mkSendInterface);

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1)
            end_dequeued[k] <= False;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_StepParallelize .x) begin
            rg_par_factor <= x.par_factor;
            rg_lane <= 0;
            rg_rank <= x.rank;
            rg_switch_cycles <= x.switch_cycles;
            rg_hits <= 0;
            Vector#(NUM_PORTS, Bool) local_active = replicate(False);
            for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1)
                local_active[k] = fromInteger(k) < x.par_factor;
            active_local_outputs <= local_active;
            configured <= CONFIGURED;
            rg_outputs_end_token_acked[0] <= False;
        end else begin
            configured <= NOT_SELECTED;
            active_local_outputs <= replicate(False);
            rg_outputs_end_token_acked[0] <= True;
        end
    endmethod
    method Bool all_outputs_end_token_dequeued();
        return rg_outputs_end_token_acked[1];
    endmethod
endmodule
