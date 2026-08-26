import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import FIFOF::*;
import Connectable::*;
import GetPut::*;
import ConfigReg::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_BROADCAST 0
`define DEBUG_BROADCAST_DISPLAY(args) (`DEBUG_BROADCAST != 0 ? $display args : noAction)

// Broadcast
interface Broadcast_IFC;

    interface RecvCommit#(ChannelMessageBits) recv;
    interface Vector#(NUM_PORTS, SendCommit#(Maybe#(ChannelMessageBits))) send;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Bool all_outputs_end_token_dequeued();
endinterface

(* synthesize *)
module mkBroadcast#(
    Bit#(4) stage_position
    ) (Broadcast_IFC);

    PulseWire setting_config <- mkPulseWireOR;
    
    // Track which local outputs are active (from config)
    // Maps local output index (0 to NUM_BROADCAST_OUTPUTS-1) to whether it's active
    Reg#(Vector#(NUM_PORTS, Bool)) active_local_outputs <- mkReg(replicate(False));
    Vector#(NUM_PORTS, Reg#(Bool)) rg_output_end_acked <- replicateM(mkConfigReg(True));
    
    Wire#(ChannelMessage) input_message <- mkWire;
    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessage))) output_messages <- replicateM(mkDWire(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) new_dequeued <- replicateM(mkDWire(False));
    Vector#(NUM_PORTS, Reg#(Bool)) dequeued <- replicateM(mkConfigReg(False));
    Wire#(Bool) accept_wire <- mkDWire(False);
    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);

    // Debug-only: per-port lifetime ack counters and last-seen input id, so a
    // real fabric run can show exactly which ids/end-tokens reached which
    // physical output port instead of just the existing "stuck" snapshot.
    Vector#(NUM_PORTS, Reg#(UInt#(32))) rg_port_ack_count <- replicateM(mkConfigReg(0));
    Reg#(GlobalPortID) rg_last_compute_id <- mkConfigReg(unpack(0));
    Reg#(Bool) rg_last_compute_id_valid <- mkConfigReg(False);

    function Bool is_inner_or_endtoken(ChannelMessage msg) =
        case (msg.body) matches
            tagged Tag_Data .*  : True;
            tagged Tag_EndToken : True;
            default             : False;
        endcase;


    rule compute if (!setting_config &&& configured == CONFIGURED);
        if (is_inner_or_endtoken(input_message) ) begin
            if (!rg_last_compute_id_valid || rg_last_compute_id != input_message.id) begin
                // `DEBUG_BROADCAST_DISPLAY(("[BCAST_TRACE t=%0d stage=%0d] compute NEW id=", $time, stage_position, fshow(input_message.id)));
                rg_last_compute_id <= input_message.id;
                rg_last_compute_id_valid <= True;
            end
            // Broadcast to all active local outputs
            for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                if (active_local_outputs[i]) begin
                    output_messages[i] <= tagged Valid ChannelMessage {
                        body: input_message.body,
                        id: input_message.id
                    };
                end
            end
        end
    endrule

    (* no_implicit_conditions *)
    rule accept if (!setting_config &&& configured == CONFIGURED);
        Bool all_dequeued = True;
        // Only check accept for the active local outputs
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (active_local_outputs[i]) begin
                all_dequeued = all_dequeued && (new_dequeued[i] || dequeued[i]);
            end
        end

        accept_wire <= all_dequeued;
        if (all_dequeued) begin
            // `DEBUG_BROADCAST_DISPLAY(("All dequeued. Resetting dequeued flags"));
            function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
            mapM_(set_false, dequeued);
        end else begin
            Bool any_done = False;
            Bool any_not_done = False;
            for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                if (active_local_outputs[i]) begin
                    if (new_dequeued[i] || dequeued[i]) any_done = True;
                    else any_not_done = True;
                end
            end
            if (any_done && any_not_done) begin
                // Genuinely anomalous: at least one active port has already
                // dequeued its copy while another hasn't -- distinct from the
                // normal one-cycle "nothing dequeued yet" state every
                // transaction briefly passes through.
                // `DEBUG_BROADCAST_DISPLAY(("[BCAST_TRACE t=%0d] STUCK partial dequeue: active=", $time, fshow(active_local_outputs), " new_dequeued=", fshow(readVReg(new_dequeued)), " dequeued=", fshow(readVReg(dequeued))));
            end
            for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                if (active_local_outputs[i]) begin
                    dequeued[i] <= new_dequeued[i] || dequeued[i];
                end
            end
        end 

        // $display("BC_DBG accept: all_deq=%d nd[0]=%d nd[1]=%d d[0]=%d d[1]=%d act[0]=%d act[1]=%d",
        //     all_dequeued, new_dequeued[0], new_dequeued[1], dequeued[0], dequeued[1],
        //     active_local_outputs[0], active_local_outputs[1]);
    endrule

    function SendCommit#(Maybe#(ChannelMessageBits)) mkSendInterface(Integer i);
        return (interface SendCommit;
            method Action ack();
                Bool is_end = maybe_channel_inner_stream_end(output_messages[i]);
                if (is_end) rg_output_end_acked[i] <= True;
                rg_port_ack_count[i] <= rg_port_ack_count[i] + 1;
                if (output_messages[i] matches tagged Valid .m) begin
                    // `DEBUG_BROADCAST_DISPLAY(("[BCAST_TRACE t=%0d stage=%0d] port=%0d ACK #%0d id=", $time, stage_position, i, rg_port_ack_count[i] + 1, fshow(m.id), " end_token=%0d", is_end ? 1 : 0));
                end
                new_dequeued[i] <= True;
            endmethod

            method Maybe#(ChannelMessageBits) dataout();
                Maybe#(ChannelMessage) r = tagged Invalid;
                if (!dequeued[i]) begin
                    r = output_messages[i];
                end
                return fmap(pack, r);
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
        setting_config.send();
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Broadcast .x) begin 
            // Map the first NUM_BROADCAST_OUTPUTS active outputs from config to local outputs
            Vector#(NUM_PORTS, Bool) local_active = replicate(False);
            UInt#(TAdd#(1, TLog#(NUM_PORTS))) count = 0;
            for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                if (x.output_idx[i] matches tagged Valid .v2 &&& count < fromInteger(valueOf(NUM_PORTS))) begin
                    local_active[count] = True;
                    count = count + 1;
                end
            end
            active_local_outputs <= local_active;
            function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
            mapM_(set_false, dequeued);
            for (Integer j = 0; j < valueOf(NUM_PORTS); j = j + 1)
                rg_output_end_acked[j] <= !local_active[j];
            next_configured = CONFIGURED;
            // `DEBUG_BROADCAST_DISPLAY(("[BCAST_TRACE t=%0d stage=%0d] set_new_config CONFIGURED output_idx=", $time, stage_position, fshow(x.output_idx), " local_active=", fshow(local_active), " ack_counts=", fshow(readVReg(rg_port_ack_count))));
            rg_last_compute_id_valid <= False;
        end else begin
            function Action set_true(Reg#(Bool) x) = action x <= True; endaction;
            mapM_(set_true, rg_output_end_acked);
            // `DEBUG_BROADCAST_DISPLAY(("[BCAST_TRACE t=%0d stage=%0d] set_new_config UNSELECTED ack_counts=", $time, stage_position, fshow(readVReg(rg_port_ack_count))));
        end
        configured <= next_configured;
    endmethod
    method Bool all_outputs_end_token_dequeued();
        Bool all_done = True;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            all_done = all_done && rg_output_end_acked[i];
        return all_done;
    endmethod
endmodule
