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
import Parallelize::*;
import Deparallelize::*;
import EagerMerge::*;
import FilterLastTile::*;
import StepParallelize::*;
import StepDeparallelize::*;
import RowWiseAppend::*;
import ColWiseAppend::*;
import Select::*;
import Filter::*;
import TakeLast::*;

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
    // let parallel_helper <- mkParallelHelper(id); // TEMPORARILY COMMENTED OUT
    let parallel_sync <- mkParallelSync(id);
    let parallelize <- mkParallelize(id);
    let deparallelize <- mkDeparallelize(id);
    let eager_merge <- mkEagerMerge(id);
    let filter_last_tile <- mkFilterLastTile(id);
    let step_parallelize <- mkStepParallelize(id);
    let step_deparallelize <- mkStepDeparallelize(id);
    let row_wise_append <- mkRowWiseAppend(id);
    let col_wise_append <- mkColWiseAppend(id);
    let select_node <- mkSelect(id);
    let filter_node <- mkFilter(id);
    let take_last_node <- mkTakeLast(id);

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
            // `Tag_Counter` is a pure source ("Counter has no input, only
            // output"), so the counter's recv was never wired here. But
            // `Tag_FlatMapCounter` IS triggered -- it reads its per-invocation
            // count from each trigger tile -- so without this line the unit
            // received nothing, its trigger branch never fired, `max_to_use`
            // stayed 0, and it silently emitted NOTHING. That dried out the
            // ragged-padding mask path and deadlocked the decode layer ~4000
            // cycles in, with no error anywhere. Declaring the port in
            // `decodeMetaUnitIndices` is necessary but NOT sufficient:
            // forwarding a config is not wiring a data path.
            counter.recv.datain(v);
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
            // parallel_helper.recv.datain(v);
            parallel_sync.recv_a.datain(v);
            parallelize.recv.datain(v);
            deparallelize.recv[0].datain(v);
            eager_merge.recv_data_inputs[0].datain(v);
            filter_last_tile.recv.datain(v);
            step_parallelize.recv.datain(v);
            step_deparallelize.recv[0].datain(v);
            row_wise_append.recv_tensor.datain(v);
            col_wise_append.recv_tensor.datain(v);
            select_node.recv_trigger.datain(v);
            filter_node.recv[0].datain(v);
            take_last_node.recv.datain(v);
        end
        if (demuxed_inputs[1] matches tagged Valid .v) begin
            expand_ref.recv_ref.datain(v);
            partition.recv_inputs.datain(v);
            promote_outer.recv_2.datain(v);
            reassemble.recv_inputs[0].datain(v);
            repeat_ref.recv_ref.datain(v);
            parallel_sync.recv_b.datain(v);
            deparallelize.recv[1].datain(v);
            eager_merge.recv_data_inputs[1].datain(v);
            step_deparallelize.recv[1].datain(v);
            row_wise_append.recv_vector.datain(v);
            col_wise_append.recv_vector.datain(v);
            select_node.recv_feedback.datain(v);
            filter_node.recv[1].datain(v);
        end
        if (demuxed_inputs[2] matches tagged Valid .v) begin
            reassemble.recv_inputs[1].datain(v);
            deparallelize.recv[2].datain(v);
            eager_merge.recv_selector_inputs[0].datain(v);
            step_deparallelize.recv[2].datain(v);
            row_wise_append.recv_index.datain(v);
            col_wise_append.recv_index.datain(v);
            select_node.recv_ctr_max.datain(v);
        end
        if (demuxed_inputs[3] matches tagged Valid .v) begin
            reassemble.recv_inputs[2].datain(v);
            deparallelize.recv[3].datain(v);
            eager_merge.recv_selector_inputs[1].datain(v);
            step_deparallelize.recv[3].datain(v);
        end
        // $display("Attached inputs");
    endrule 

    function findOutput(Integer i);
        Maybe#(Tuple2#(ChannelMessageBits, Action)) r = tagged Invalid;
        if (i == 0) begin 
            if (broadcast.send[0].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, broadcast.send[0].ack);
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
            // end else if (parallel_helper.send()[0].dataout() matches tagged Valid .v) begin
            //     r = tagged Valid tuple2(v, parallel_helper.send()[0].ack);
            end else if (parallel_sync.send[0].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, parallel_sync.send[0].ack);
            end else if (parallelize.send[0].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, parallelize.send[0].ack);
            end else if (deparallelize.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, deparallelize.send.ack);
            end else if (eager_merge.send_data.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, eager_merge.send_data.ack);
            end else if (filter_last_tile.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, filter_last_tile.send.ack);
            end else if (step_parallelize.send[0].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, step_parallelize.send[0].ack);
            end else if (step_deparallelize.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, step_deparallelize.send.ack);
            end else if (row_wise_append.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, row_wise_append.send.ack);
            end else if (col_wise_append.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, col_wise_append.send.ack);
            end else if (select_node.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, select_node.send.ack);
            end else if (filter_node.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, filter_node.send.ack);
            end else if (take_last_node.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, take_last_node.send.ack);
            end
        end else if (i == 1) begin
            if (broadcast.send[1].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, broadcast.send[1].ack);
            end else if (partition.send_outputs[1].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, partition.send_outputs[1].ack);
            end else if (rotate.send_2.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, rotate.send_2.ack);
            // end else if (parallel_helper.send()[1].dataout() matches tagged Valid .v) begin
            //     r = tagged Valid tuple2(v, parallel_helper.send()[1].ack);
            end else if (parallel_sync.send[1].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, parallel_sync.send[1].ack);
            end else if (parallelize.send[1].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, parallelize.send[1].ack);
            end else if (eager_merge.send_index.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, eager_merge.send_index.ack);
            end else if (step_parallelize.send[1].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, step_parallelize.send[1].ack);
            // GH#3 [T5]: Select's optional per-step index port lands on
            // output slot 1 (`decodeMetaUnitIndices` routes
            // `SelectConfig.index_output_idx` there). Inert unless a config
            // supplies that lane -- Select never stages anything on this
            // port otherwise, so the `dataout` below stays Invalid and the
            // chain falls through exactly as before.
            end else if (select_node.send_index.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, select_node.send_index.ack);
            end
        end else if (i == 2) begin
            if (broadcast.send[2].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, broadcast.send[2].ack);
            end else if (partition.send_outputs[2].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, partition.send_outputs[2].ack);
            end else if (parallelize.send[2].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, parallelize.send[2].ack);
            end else if (step_parallelize.send[2].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, step_parallelize.send[2].ack);
            end
        end else if (i == 3) begin
            if (broadcast.send[3].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, broadcast.send[3].ack);
            end else if (partition.send_outputs[3].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, partition.send_outputs[3].ack);
            end else if (parallelize.send[3].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, parallelize.send[3].ack);
            end else if (step_parallelize.send[3].dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, step_parallelize.send[3].ack);
            end
        end
        return r;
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

        // 1. Collect all dequeue signals
        deq_from[0] = 
            counter.recv.accept ||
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
            // parallel_helper.recv.accept ||
            parallel_sync.recv_a.accept ||
            parallelize.recv.accept ||
            deparallelize.recv[0].accept ||
            eager_merge.recv_data_inputs[0].accept ||
            filter_last_tile.recv.accept ||
            step_parallelize.recv.accept ||
            step_deparallelize.recv[0].accept ||
            row_wise_append.recv_tensor.accept ||
            col_wise_append.recv_tensor.accept ||
            select_node.recv_trigger.accept ||
            filter_node.recv[0].accept ||
            take_last_node.recv.accept;

        deq_from[1] =
            expand_ref.recv_ref.accept ||
            partition.recv_inputs.accept ||
            promote_outer.recv_2.accept ||
            reassemble.recv_inputs[0].accept ||
            repeat_ref.recv_ref.accept ||
            parallel_sync.recv_b.accept ||
            deparallelize.recv[1].accept ||
            eager_merge.recv_data_inputs[1].accept ||
            step_deparallelize.recv[1].accept ||
            row_wise_append.recv_vector.accept ||
            col_wise_append.recv_vector.accept ||
            select_node.recv_feedback.accept ||
            filter_node.recv[1].accept;

        deq_from[2] =
            reassemble.recv_inputs[1].accept ||
            eager_merge.recv_selector_inputs[0].accept ||
            step_deparallelize.recv[2].accept ||
            deparallelize.recv[2].accept ||
            row_wise_append.recv_index.accept ||
            col_wise_append.recv_index.accept ||
            select_node.recv_ctr_max.accept;

        deq_from[3] =
            reassemble.recv_inputs[2].accept ||
            eager_merge.recv_selector_inputs[1].accept ||
            step_deparallelize.recv[3].accept ||
            deparallelize.recv[3].accept;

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
        
        broadcast.set_new_config(new_config);
        counter.set_new_config(new_config, sid);
        expand_ref.set_new_config(new_config);
        flatten.set_new_config(new_config);
        partition.set_new_config(new_config);
        printer.set_new_config(new_config);
        promote.set_new_config(new_config);
        promote_outer.set_new_config(new_config);
        reassemble.set_new_config(new_config);
        repeat_static.set_new_config(new_config);
        repeat_ref.set_new_config(new_config);
        reshape.set_new_config(new_config);
        retile.set_new_config(new_config);
        rotate.set_new_config(new_config);
        tiledretilestreamify.set_new_config(new_config);
        tiledreshape.set_new_config(new_config);
        // parallel_helper.set_new_config(new_config);
        parallel_sync.set_new_config(new_config);
        parallelize.set_new_config(new_config);
        deparallelize.set_new_config(new_config);
        eager_merge.set_new_config(new_config);
        filter_last_tile.set_new_config(new_config);
        step_parallelize.set_new_config(new_config);
        step_deparallelize.set_new_config(new_config);
        row_wise_append.set_new_config(new_config);
        col_wise_append.set_new_config(new_config);
        select_node.set_new_config(new_config, sid);
        filter_node.set_new_config(new_config);
        take_last_node.set_new_config(new_config);
    endmethod

    method Bool all_outputs_end_token_dequeued();
        return
        broadcast.all_outputs_end_token_dequeued() &&
        counter.all_outputs_end_token_dequeued() &&
        expand_ref.all_outputs_end_token_dequeued() &&
        flatten.all_outputs_end_token_dequeued() &&
        partition.all_outputs_end_token_dequeued() &&
        printer.all_outputs_end_token_dequeued() &&
        promote.all_outputs_end_token_dequeued() &&
        promote_outer.all_outputs_end_token_dequeued() &&
        reassemble.all_outputs_end_token_dequeued() &&
        repeat_static.all_outputs_end_token_dequeued() &&
        repeat_ref.all_outputs_end_token_dequeued() &&
        reshape.all_outputs_end_token_dequeued() &&
        retile.all_outputs_end_token_dequeued() &&
        rotate.all_outputs_end_token_dequeued() &&
        tiledreshape.all_outputs_end_token_dequeued() &&
        tiledretilestreamify.all_outputs_end_token_dequeued() &&
        // parallel_helper.all_outputs_end_token_dequeued() &&
        parallel_sync.all_outputs_end_token_dequeued() &&
        parallelize.all_outputs_end_token_dequeued() &&
        deparallelize.all_outputs_end_token_dequeued() &&
        eager_merge.all_outputs_end_token_dequeued() &&
        filter_last_tile.all_outputs_end_token_dequeued() &&
        step_parallelize.all_outputs_end_token_dequeued() &&
        step_deparallelize.all_outputs_end_token_dequeued() &&
        row_wise_append.all_outputs_end_token_dequeued() &&
        col_wise_append.all_outputs_end_token_dequeued() &&
        select_node.all_outputs_end_token_dequeued() &&
        filter_node.all_outputs_end_token_dequeued() &&
        take_last_node.all_outputs_end_token_dequeued();
    endmethod
endmodule 