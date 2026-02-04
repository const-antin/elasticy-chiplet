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
import Broadcast::*;
import Promote::*;
import Reassemble::*;
import RepeatStatic::*;
import HwSimCounter::*;
import Printer::*;
import SpecialFIFOs::*;
import AccumRetile::*;
import Flatten::*;
import Partition::*;
import TiledRetileStreamify::*;
import TiledReshape::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLEMETAUNIT `define DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(args) $display args `else `define DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(args) if (False) $display args `endif

// Definition of encompassing unit 
interface ReconfigurableMetaUnit_IFC;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessage)) recv_inputs;
    interface Vector#(NUM_PORTS, SendCommit#(ChannelMessage)) send_outputs;

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config, StreamID sid);
    method Action set_state(Maybe#(ReconfigurableMetaUnitState) st);
    method Action set_default_config();
    (* always_ready *)
    method Bool active();
endinterface 

module mkReconfigurableMetaUnit#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs, 
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) id
) (ReconfigurableMetaUnit_IFC);

    PulseWire reconfiguring <- mkPulseWire;

    let broadcast <- mkBroadcast(id);
    let counter <- mkCounter(id);
    let flatten <- mkFlatten(id);
    let partition <- mkPartition(id);
    let printer <- mkPrinter(id);
    let promote <- mkPromote(id);
    let reassemble <- mkReassemble(id);
    let repeat_static <- mkRepeatStatic(id);
    let retile <- mkAccumRetile(id);
    let tiledreshape <- mkTiledReshape(id);
    let tiledretilestreamify <- mkTiledRetileStreamify(id);

    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) input_selector <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) output_selector <- mkReg(replicate(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) passed_through <- replicateM(mkDWire(False));

    // (* no_implicit_conditions *)
    rule attach_inputs if (!reconfiguring);
        // 1. Demux the inputs
        Vector#(NUM_PORTS, Maybe#(ChannelMessage)) demuxed_inputs = replicate(tagged Invalid);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (input_selector[i] matches tagged Valid .v) begin
                if (inputs[v].notEmpty) begin
                    demuxed_inputs[i] = tagged Valid inputs[v].first;
                end
            end
        end

        // 2. Attach the demuxed inputs to the appropriate operators
        if (demuxed_inputs[0] matches tagged Valid .v) begin
            broadcast.recv.datain(v);
            flatten.recv.datain(v);
            partition.recv_selector.datain(v);
            printer.recv.datain(v);
            promote.recv.datain(v);
            reassemble.recv_selector.datain(v);
            repeat_static.recv.datain(v);
            retile.recv.datain(v);
            tiledretilestreamify.recv.datain(v);
            tiledreshape.recv.datain(v);
        end 
        if (demuxed_inputs[1] matches tagged Valid .v) begin
            partition.recv_inputs.datain(v);
            reassemble.recv_inputs[0].datain(v);
        end 
        if (demuxed_inputs[2] matches tagged Valid .v) begin
            reassemble.recv_inputs[1].datain(v);
        end 
        if (demuxed_inputs[3] matches tagged Valid .v) begin
            reassemble.recv_inputs[2].datain(v);
        end
        // $display("Attached inputs");
    endrule 

    function findOutput(Integer i);
        Maybe#(Tuple2#(ChannelMessage, Action)) r = tagged Invalid;
        // Extended: Add all relevant multi-output units where appropriate per output i.
        // i==0: promote, reassemble, repeat_static, printer, counter, flatten, broadcast[0], tiledretilestreamify, tiledreshape
        // i==1: partition[1], broadcast[1]
        // i==2: partition[2], broadcast[2]
        // i==3: partition[3], broadcast[3]
        if (i == 0) begin 
            if (broadcast.send()[0].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, broadcast.send()[0].ack);
            end else if (counter.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, counter.send.ack);
            end else if (flatten.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, flatten.send.ack);
            end else if (partition.send_outputs[0].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, partition.send_outputs[0].ack);
            end else if (promote.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, promote.send.ack);
            end else if (reassemble.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, reassemble.send.ack);
            end else if (repeat_static.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, repeat_static.send.ack);
            end else if (tiledretilestreamify.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, tiledretilestreamify.send.ack);
            end
            else if (tiledreshape.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, tiledreshape.send.ack);
            end
        end else if (i == 1) begin
            if (broadcast.send()[1].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, broadcast.send()[1].ack);
            end else if (partition.send_outputs[1].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, partition.send_outputs[1].ack);
            end
        end else if (i == 2) begin
            if (broadcast.send()[2].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, broadcast.send()[2].ack);
            end else if (partition.send_outputs[2].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, partition.send_outputs[2].ack);
            end
        end else if (i == 3) begin
            if (broadcast.send()[3].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, broadcast.send()[3].ack);
            end else if (partition.send_outputs[3].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, partition.send_outputs[3].ack);
            end 
        end
        return r;
    endfunction

    function Bool notForUnit(Integer idx);
        // TODO: Do this for both inputs and outputs
        Bool r = True;
        // Check if idx appears as a value in input_selector
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (
                input_selector[i] matches tagged Valid .v &&& 
                v == fromInteger(idx) 
                &&& inputs[idx].notEmpty 
                &&& inputs[idx].first.body matches tagged Tag_Inner .inner_tuple 
                &&& isValid(my_id) 
                &&& inputs[idx].first.id.sid == my_id.Valid.sid 
                &&& tpl_3(inner_tuple) == unpack(zeroExtend(id))
                ) 
                begin
                r = False;
            end
        end
        return r;
    endfunction 

    // (* no_implicit_conditions *)
    rule enqueue_outputs if (!reconfiguring);
        // $display("Running enqueue_outputs");
        Vector#(NUM_PORTS, Maybe#(Tuple2#(ChannelMessage, Action))) unit_outputs_standard_order = genWith(findOutput);

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (output_selector[i] matches tagged Valid .s &&& outputs[s].notFull &&& unit_outputs_standard_order[i] matches tagged Valid {.out, .ack}) begin
                ack();
            end
        end

        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) sel_inverse = replicate(tagged Invalid);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (output_selector[i] matches tagged Valid .v) begin
                sel_inverse[v] = tagged Valid fromInteger(i);
            end
        end

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
            if (sel_inverse[i] matches tagged Valid .v &&& outputs[i].notFull &&& unit_outputs_standard_order[v] matches tagged Valid {.out, .ack}) begin
                outputs[i].enq(out);
            end else if (inputs[i].notEmpty &&& notForUnit(i) &&& outputs[i].notFull) begin
                if (inputs[i].first.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& inputs[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(id))) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    let next_tuple = tuple4(inner_data, st, inner_count + 1, end_token);
                    let to_enq = ChannelMessage {
                        body: tagged Tag_Inner next_tuple,
                        id: inputs[i].first.id
                    };
                    outputs[i].enq(to_enq);
                end else begin
                    outputs[i].enq(inputs[i].first);
                end
                passed_through[i] <= True;
            end
        end 
    endrule 

    // (* no_implicit_conditions *)
    rule dequeue_inputs if (!reconfiguring);
        Vector#(NUM_PORTS, Bool) deq_from = replicate(False);

        // 1. Collect all dequeue signals
        deq_from[0] = 
            broadcast.recv.accept ||
            flatten.recv.accept ||
            partition.recv_selector.accept ||
            printer.recv.accept ||
            promote.recv.accept ||
            reassemble.recv_selector.accept || // TODO: Reassemble is not connected correctly yet. The selector is missing. Solution: Put the selector on port 0, the rest on the remaining ports.
            repeat_static.recv.accept ||
            retile.recv.accept ||
            tiledretilestreamify.recv.accept ||
            tiledreshape.recv.accept;

        deq_from[1] =
            partition.recv_inputs.accept ||
            reassemble.recv_inputs[0].accept;

        deq_from[2] =
            reassemble.recv_inputs[1].accept;

        deq_from[3] =
            reassemble.recv_inputs[2].accept;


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

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config, StreamID sid);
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
        
        Vector#(11, Maybe#(ReconfigurableMetaUnitState)) c_old = replicate(tagged Invalid);

        c_old[0] <- broadcast.set_new_config(new_config);
        c_old[1] <- counter.set_new_config(new_config, sid);
        c_old[2] <- flatten.set_new_config(new_config);
        c_old[3] <- partition.set_new_config(new_config);
        c_old[4] <- printer.set_new_config(new_config);
        c_old[5] <- promote.set_new_config(new_config);
        c_old[6] <- reassemble.set_new_config(new_config);
        c_old[7] <- repeat_static.set_new_config(new_config);
        c_old[8] <- retile.set_new_config(new_config);
        c_old[9] <- tiledretilestreamify.set_new_config(new_config);
        c_old[10] <- tiledreshape.set_new_config(new_config);

        Maybe#(ReconfigurableMetaUnitState) c_to_store = tagged Invalid;
        for (UInt#(32) i = 0; i < 11; i = i + 1) begin 
            if (c_old[i] matches tagged Valid .c) begin 
                c_to_store = c_old[i];
            end 
        end

        return c_to_store;
    endmethod 
    
    method Action set_state(Maybe#(ReconfigurableMetaUnitState) state);
        // Block datapath rules while restoring state.
        reconfiguring.send();
        if (state matches tagged Valid .v) begin
            broadcast.set_state(v);
            counter.set_state(v);
            flatten.set_state(v);
            partition.set_state(v);
            printer.set_state(v);
            promote.set_state(v);
            reassemble.set_state(v);
            repeat_static.set_state(v);
            retile.set_state(v);
            tiledreshape.set_state(v);
            tiledretilestreamify.set_state(v);
        end
    endmethod 

    method Action set_default_config();
        // Block datapath rules while applying defaults.
        reconfiguring.send();
        broadcast.set_default_config();
        counter.set_default_config();
        flatten.set_default_config();
        partition.set_default_config();
        printer.set_default_config();
        promote.set_default_config();
        reassemble.set_default_config();
        repeat_static.set_default_config();
        retile.set_default_config();
        tiledreshape.set_default_config();
        tiledretilestreamify.set_default_config();
    endmethod
    
    method Bool active();
        return 
        broadcast.active() ||
        counter.active() ||
        flatten.active() ||
        partition.active() ||
        printer.active() ||
        promote.active() ||
        reassemble.active() ||
        repeat_static.active() ||
        retile.active() ||
        tiledreshape.active() ||
        tiledretilestreamify.active();
    endmethod
endmodule 