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
import ExpandRef::*;
import PromoteOuter::*;
import RepeatRef::*;
import Reshape::*;
import Rotate::*;
import TiledRetileStreamify::*;
import TiledReshape::*;
import ParallelHelper::*;
import ParallelSync::*;
import Deparallelize::*;
import Threshold::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLEMETAUNIT `define DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(args) $display args `else `define DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(args) if (False) $display args `endif

// Definition of encompassing unit 
interface ReconfigurableMetaUnit_IFC;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recv_inputs;
    interface Vector#(NUM_PORTS, SendCommit#(ChannelMessageBits)) send_outputs;

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config, StreamID sid);
    method Action set_state(Maybe#(ReconfigurableMetaUnitState) st);
    method Action set_default_config();
    (* always_ready *)
    method Bool active();
endinterface 

module mkReconfigurableMetaUnit#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outputs, 
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) id
) (ReconfigurableMetaUnit_IFC);

    PulseWire reconfiguring <- mkPulseWire;

    let broadcast <- mkBroadcast(id);
    let counter <- mkCounter(id);
    let expand_ref <- mkExpandRef(id);
    let flatten <- mkFlatten(id);
    let partition <- mkPartition(id);
    let printer <- mkPrinter(id);
    let promote <- mkPromote(id);
    let promote_outer <- mkPromoteOuter(id);
    let reassemble <- mkReassemble(id);
    let repeat_static <- mkRepeatStatic(id);
    let repeat_ref <- mkRepeatRef(id);
    let reshape <- mkReshape(id);
    let retile <- mkAccumRetile(id);
    let rotate <- mkRotate(id);
    let tiledreshape <- mkTiledReshape(id);
    let tiledretilestreamify <- mkTiledRetileStreamify(id);
    let parallel_helper <- mkParallelHelper(id);
    let parallel_sync <- mkParallelSync(id);
    let deparallelize <- mkDeparallelize(id);
    let threshold_node <- mkThreshold(id);

    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) input_selector <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) output_selector <- mkReg(replicate(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) passed_through <- replicateM(mkDWire(False));

    // (* no_implicit_conditions *)
    rule attach_inputs if (!reconfiguring);
        // 1. Demux the inputs (as bits — only unpack when handing to operators)
        Vector#(NUM_PORTS, Maybe#(ChannelMessageBits)) demuxed_inputs = replicate(tagged Invalid);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (input_selector[i] matches tagged Valid .v) begin
                if (inputs[v].notEmpty) begin
                    demuxed_inputs[i] = tagged Valid inputs[v].first;
                end
            end
        end

        // 2. Attach the demuxed inputs to the appropriate operators (bits passed directly)
        if (demuxed_inputs[0] matches tagged Valid .v) begin
            broadcast.recv.datain(v);
            expand_ref.recv_data.datain(v);
            flatten.recv.datain(v);
            partition.recv_selector.datain(v);
            printer.recv.datain(v);
            promote.recv.datain(v);
            promote_outer.recv_1.datain(v);
            reassemble.recv_selector.datain(v);
            repeat_static.recv.datain(v);
            repeat_ref.recv_data.datain(v);
            reshape.recv.datain(v);
            retile.recv.datain(v);
            rotate.recv.datain(v);
            tiledretilestreamify.recv.datain(v);
            tiledreshape.recv.datain(v);
            parallel_helper.recv.datain(v);
            parallel_sync.recv_a.datain(v);
            deparallelize.recv_a.datain(v);
            threshold_node.recv.datain(v);
        end 
        if (demuxed_inputs[1] matches tagged Valid .v) begin
            expand_ref.recv_ref.datain(v);
            partition.recv_inputs.datain(v);
            promote_outer.recv_2.datain(v);
            reassemble.recv_inputs[0].datain(v);
            repeat_ref.recv_ref.datain(v);
            parallel_sync.recv_b.datain(v);
            deparallelize.recv_b.datain(v);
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
        Maybe#(Tuple2#(ChannelMessageBits, Action)) r = tagged Invalid;
        if (i == 0) begin 
            if (broadcast.send()[0].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, broadcast.send()[0].ack);
            end else if (counter.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, counter.send.ack);
            end else if (expand_ref.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, expand_ref.send.ack);
            end else if (flatten.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, flatten.send.ack);
            end else if (partition.send_outputs[0].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, partition.send_outputs[0].ack);
            end else if (promote.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, promote.send.ack);
            end else if (promote_outer.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, promote_outer.send.ack);
            end else if (reassemble.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, reassemble.send.ack);
            end else if (repeat_static.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, repeat_static.send.ack);
            end else if (repeat_ref.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, repeat_ref.send.ack);
            end else if (reshape.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, reshape.send.ack);
            end else if (rotate.send_1.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, rotate.send_1.ack);
            end else if (tiledretilestreamify.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, tiledretilestreamify.send.ack);
            end else if (tiledreshape.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, tiledreshape.send.ack);
            end else if (parallel_helper.send()[0].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, parallel_helper.send()[0].ack);
            end else if (parallel_sync.send()[0].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, parallel_sync.send()[0].ack);
            end else if (deparallelize.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, deparallelize.send.ack);
            end else if (threshold_node.send_data.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, threshold_node.send_data.ack);
            end
        end else if (i == 1) begin
            if (broadcast.send()[1].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, broadcast.send()[1].ack);
            end else if (partition.send_outputs[1].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, partition.send_outputs[1].ack);
            end else if (rotate.send_2.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, rotate.send_2.ack);
            end else if (parallel_helper.send()[1].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, parallel_helper.send()[1].ack);
            end else if (parallel_sync.send()[1].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, parallel_sync.send()[1].ack);
            end else if (threshold_node.send_pred.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, threshold_node.send_pred.ack);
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
        ChannelMessage cm_idx = unpack(inputs[idx].first);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (
                input_selector[i] matches tagged Valid .v &&& 
                v == fromInteger(idx) 
                &&& inputs[idx].notEmpty 
                &&& cm_idx.body matches tagged Tag_Inner .inner_tuple 
                &&& isValid(my_id) 
                &&& cm_idx.id.sid == my_id.Valid.sid 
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
        Vector#(NUM_PORTS, Maybe#(Tuple2#(ChannelMessageBits, Action))) unit_outputs_standard_order = genWith(findOutput);

        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) sel_inverse = replicate(tagged Invalid);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (output_selector[i] matches tagged Valid .v) begin
                sel_inverse[v] = tagged Valid fromInteger(i);
            end
        end

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
            Bool not_for_unit_i = notForUnit(i);
            ChannelMessage cm_i = unpack(inputs[i].first);
            if (inputs[i].notEmpty &&& not_for_unit_i &&& outputs[i].notFull &&&
                cm_i.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& cm_i.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(id))) begin
                let {inner_data, st, inner_count, end_token} = inner_tuple;
                let next_tuple = tuple4(inner_data, st, inner_count + 1, end_token);
                let to_enq = pack(ChannelMessage {
                    body: tagged Tag_Inner next_tuple,
                    id: cm_i.id
                });
                outputs[i].enq(to_enq);
                passed_through[i] <= True;
            end else if (sel_inverse[i] matches tagged Valid .v &&& outputs[i].notFull &&& unit_outputs_standard_order[v] matches tagged Valid {.out, .ack}) begin
                ack();
                outputs[i].enq(out);
            end else if (inputs[i].notEmpty &&& not_for_unit_i &&& outputs[i].notFull) begin
                outputs[i].enq(inputs[i].first);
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
            expand_ref.recv_data.accept ||
            flatten.recv.accept ||
            partition.recv_selector.accept ||
            printer.recv.accept ||
            promote.recv.accept ||
            promote_outer.recv_1.accept ||
            reassemble.recv_selector.accept ||
            repeat_static.recv.accept ||
            repeat_ref.recv_data.accept ||
            reshape.recv.accept ||
            retile.recv.accept ||
            rotate.recv.accept ||
            tiledretilestreamify.recv.accept ||
            tiledreshape.recv.accept ||
            parallel_helper.recv.accept ||
            parallel_sync.recv_a.accept ||
            deparallelize.recv_a.accept ||
            threshold_node.recv.accept;

        deq_from[1] =
            expand_ref.recv_ref.accept ||
            partition.recv_inputs.accept ||
            promote_outer.recv_2.accept ||
            reassemble.recv_inputs[0].accept ||
            repeat_ref.recv_ref.accept ||
            parallel_sync.recv_b.accept ||
            deparallelize.recv_b.accept;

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
        
        Vector#(20, Maybe#(ReconfigurableMetaUnitState)) c_old = replicate(tagged Invalid);

        c_old[0] <- broadcast.set_new_config(new_config);
        c_old[1] <- counter.set_new_config(new_config, sid);
        c_old[2] <- expand_ref.set_new_config(new_config);
        c_old[3] <- flatten.set_new_config(new_config);
        c_old[4] <- partition.set_new_config(new_config);
        c_old[5] <- printer.set_new_config(new_config);
        c_old[6] <- promote.set_new_config(new_config);
        c_old[7] <- promote_outer.set_new_config(new_config);
        c_old[8] <- reassemble.set_new_config(new_config);
        c_old[9] <- repeat_static.set_new_config(new_config);
        c_old[10] <- repeat_ref.set_new_config(new_config);
        c_old[11] <- reshape.set_new_config(new_config);
        c_old[12] <- retile.set_new_config(new_config);
        c_old[13] <- rotate.set_new_config(new_config);
        c_old[14] <- tiledretilestreamify.set_new_config(new_config);
        c_old[15] <- tiledreshape.set_new_config(new_config);
        c_old[16] <- parallel_helper.set_new_config(new_config);
        c_old[17] <- parallel_sync.set_new_config(new_config);
        c_old[18] <- deparallelize.set_new_config(new_config);
        c_old[19] <- threshold_node.set_new_config(new_config);

        Maybe#(ReconfigurableMetaUnitState) c_to_store = tagged Invalid;
        for (UInt#(32) i = 0; i < 20; i = i + 1) begin 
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
            expand_ref.set_state(v);
            flatten.set_state(v);
            partition.set_state(v);
            printer.set_state(v);
            promote.set_state(v);
            promote_outer.set_state(v);
            reassemble.set_state(v);
            repeat_static.set_state(v);
            repeat_ref.set_state(v);
            reshape.set_state(v);
            retile.set_state(v);
            rotate.set_state(v);
            tiledreshape.set_state(v);
            tiledretilestreamify.set_state(v);
            parallel_helper.set_state(v);
            parallel_sync.set_state(v);
            deparallelize.set_state(v);
            threshold_node.set_state(v);
        end
    endmethod 

    method Action set_default_config();
        // Block datapath rules while applying defaults.
        reconfiguring.send();
        broadcast.set_default_config();
        counter.set_default_config();
        expand_ref.set_default_config();
        flatten.set_default_config();
        partition.set_default_config();
        printer.set_default_config();
        promote.set_default_config();
        promote_outer.set_default_config();
        reassemble.set_default_config();
        repeat_static.set_default_config();
        repeat_ref.set_default_config();
        reshape.set_default_config();
        retile.set_default_config();
        rotate.set_default_config();
        tiledreshape.set_default_config();
        tiledretilestreamify.set_default_config();
        parallel_helper.set_default_config();
        parallel_sync.set_default_config();
        deparallelize.set_default_config();
        threshold_node.set_default_config();
    endmethod
    
    method Bool active();
        return 
        broadcast.active() ||
        counter.active() ||
        expand_ref.active() ||
        flatten.active() ||
        partition.active() ||
        printer.active() ||
        promote.active() ||
        promote_outer.active() ||
        reassemble.active() ||
        repeat_static.active() ||
        repeat_ref.active() ||
        reshape.active() ||
        retile.active() ||
        rotate.active() ||
        tiledreshape.active() ||
        tiledretilestreamify.active() ||
        parallel_helper.active() ||
        parallel_sync.active() ||
        deparallelize.active() ||
        threshold_node.active();
    endmethod
endmodule 