import Vector::*;
import GetPut::*;
import FIFOF::*;
import FIFO::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import ConfigReg::*;
import Configs::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import UnifiedMeta::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_RECONFIGURABLEMETAUNIT 0
`define DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(args) (`DEBUG_RECONFIGURABLEMETAUNIT != 0 ? $display args : noAction)

// Definition of encompassing unit 
interface ReconfigurableMetaUnit_IFC;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recv_inputs;
    interface Vector#(NUM_PORTS, SendCommit#(ChannelMessageBits)) send_outputs;

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config, StreamID sid);

    (* always_ready *)
    method Bool all_outputs_end_token_dequeued();
endinterface 

module mkReconfigurableMetaUnit#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outputs, 
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) id
) (ReconfigurableMetaUnit_IFC);

    PulseWire reconfiguring <- mkPulseWire;

    let datapath <- mkUnifiedMeta(id);

    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) input_selector <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) output_selector <- mkReg(replicate(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) passed_through <- replicateM(mkDWire(False));

    // (* no_implicit_conditions *)
    rule attach_inputs if (!reconfiguring);
        for (Integer logical = 0; logical < valueOf(NUM_PORTS); logical = logical + 1)
            if (input_selector[logical] matches tagged Valid .physical)
                if (inputs[physical].notEmpty) begin
                    ChannelMessage head = unpack(inputs[physical].first);
                    if (my_id matches tagged Valid .own &&& head.id.sid == own.sid)
                        datapath.recv[logical].datain(inputs[physical].first);
                end
    endrule

    function findOutput(Integer i);
        Maybe#(Tuple2#(ChannelMessageBits, Action)) result = tagged Invalid;
        if (datapath.send[i].dataout matches tagged Valid .bits)
            result = tagged Valid tuple2(bits, datapath.send[i].ack);
        return result;
    endfunction

    function Bool notForUnit(Integer idx);
        Bool r = True;
        if (inputs[idx].notEmpty) begin
            ChannelMessage cm_idx = unpack(inputs[idx].first);
            // A message claimable by a configured operator is either Tag_Data
            // or Tag_EndToken -- both must be excluded from generic passthrough
            // when some operator's input_selector claims this physical port,
            // otherwise a lane's own end token (which has no data tuple to
            // match against) falls through to the passthrough branch below and
            // gets duplicated onward in addition to being consumed here.
            Bool claimable_tag = case (cm_idx.body) matches
                tagged Tag_Data .*: True;
                tagged Tag_EndToken: True;
                default: False;
            endcase;
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
                if (
                    input_selector[i] matches tagged Valid .v &&&
                    v == fromInteger(idx)
                    &&& claimable_tag
                    &&& isValid(my_id)
                    &&& cm_idx.id.sid == my_id.Valid.sid
                    )
                    begin
                    r = False;
                end
            end
        end
        return r;
    endfunction

    // Debug-only: change-detected snapshot of the mu2->mu3 (or any mu)
    // output handoff, scoped to id==2 (Select's usual slot in this
    // config) to keep volume down -- reveals whether a stalled operator
    // output is blocked on a full downstream FIFO vs. never becoming
    // Valid in the first place.
    Reg#(Bit#(TAdd#(NUM_PORTS,NUM_PORTS))) rg_last_logged_outputs_state <- mkReg(-1);

    // (* no_implicit_conditions *)
    rule enqueue_outputs if (!reconfiguring);
        // $display("Running enqueue_outputs");
        Vector#(NUM_PORTS, Maybe#(Tuple2#(ChannelMessageBits, Action))) unit_outputs_standard_order = genWith(findOutput);

        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) sel_inverse = replicate(tagged Invalid);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (output_selector[i] matches tagged Valid .v) begin
                sel_inverse[v] = tagged Valid fromInteger(i);
            end
        end

        if (id == 2) begin
            Bit#(NUM_PORTS) has_out = 0;
            Bit#(NUM_PORTS) notfull = 0;
            for (Integer v = 0; v < valueOf(NUM_PORTS); v = v + 1) begin
                if (unit_outputs_standard_order[v] matches tagged Valid .*) has_out[v] = 1;
            end
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
                if (outputs[i].notFull) notfull[i] = 1;
            end
            Bit#(TAdd#(NUM_PORTS,NUM_PORTS)) state = {has_out, notfull};
            if (state != rg_last_logged_outputs_state) begin
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("[RMU_TRACE t=%0d id=2] has_out=%b outputs_notFull=%b output_selector=", $time, has_out, notfull, fshow(output_selector)));
                rg_last_logged_outputs_state <= state;
            end
        end

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
            if (inputs[i].notEmpty) begin
                Bool not_for_unit_i = notForUnit(i);
                ChannelMessage cm_i = unpack(inputs[i].first);
                if (not_for_unit_i &&& outputs[i].notFull &&&
                    cm_i.body matches tagged Tag_Data .inner_tuple &&& isValid(my_id) &&& cm_i.id.sid == my_id.Valid.sid) begin
                    // Passthrough: nothing about the message actually
                    // changes here (same body, same id), so just forward
                    // the already-packed bits rather than destructure and
                    // rebuild -- the old destructure assumed Tag_Data's
                    // pre-migration Tuple4#(Data,StopToken,EndToken,TileSt)
                    // shape, which no longer exists (Tag_Data is now
                    // Tuple3#(Data,StopToken,TileSt); End is a separate
                    // out-of-band Tag_EndToken message).
                    outputs[i].enq(inputs[i].first);
                    passed_through[i] <= True;
                end else if (sel_inverse[i] matches tagged Valid .v &&& outputs[i].notFull &&& unit_outputs_standard_order[v] matches tagged Valid {.out, .ack}) begin
                    ack();
                    outputs[i].enq(out);
                end else if (not_for_unit_i &&& outputs[i].notFull) begin
                    outputs[i].enq(inputs[i].first);
                    passed_through[i] <= True;
                end
            end else if (sel_inverse[i] matches tagged Valid .v &&& outputs[i].notFull &&& unit_outputs_standard_order[v] matches tagged Valid {.out, .ack}) begin
                ack();
                outputs[i].enq(out);
            end
        end 
    endrule 

    // (* no_implicit_conditions *)
    rule dequeue_inputs if (!reconfiguring);
        Vector#(NUM_PORTS, Bool) deq_from = replicate(False);

        for (Integer logical = 0; logical < valueOf(NUM_PORTS); logical = logical + 1)
            deq_from[logical] = datapath.recv[logical].accept;

        // Combine passthrough dequeues with logical dequeue requests remapped
        // through input_selector so physical FIFOs are popped correctly.
        Vector#(NUM_PORTS, Bool) to_deq = replicate(False);

        // 2) operator dequeues mapped to physical inputs
        for (Integer logical = 0; logical < valueOf(NUM_PORTS); logical = logical + 1) begin
            if (input_selector[logical] matches tagged Valid .phys &&& deq_from[logical]) begin
                to_deq[phys] = True;
            end
        end

        // Execute dequeues
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if ((to_deq[i] || passed_through[i]) &&& inputs[i].notEmpty) begin
                inputs[i].deq;
            end
        end
        // $display("Dequeued inputs rule ran");
    endrule 

    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config, StreamID sid);
        reconfiguring.send();  // Prevent pass_none and other rules from firing
        
        // Decode input and output indices from config
        if (new_config matches tagged Valid .cfg) begin
            let {input_indices, output_indices} = decodeMetaUnitIndices(cfg);
            input_selector <= input_indices;
            output_selector <= output_indices;
        end else begin
            // Clear selectors when config is invalid
            input_selector <= replicate(tagged Invalid);
            output_selector <= replicate(tagged Invalid);
        end
        
        datapath.set_new_config(new_config, sid);
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return datapath.all_outputs_end_token_dequeued;
    endmethod
endmodule
