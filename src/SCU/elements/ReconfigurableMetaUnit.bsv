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

typedef enum {
    AccumRetile_Selected,
    Broadcast_Selected,
    Flatten_Selected,
    Partition_Selected,
    Promote_Selected,
    Reassemble_Selected,
    RepeatStatic_Selected,
    TiledReshape_Selected,
    TiledRetileStreamify_Selected,
    Counter_Selected,
    Printer_Selected,
    None_Selected
} SelectedMU deriving (Bits, Eq, FShow);

function SelectedMU get_selected_mu(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    if (new_config matches tagged Valid .v) begin 
        case (v) matches
            tagged Tag_AccumRetile .x: return AccumRetile_Selected;
            tagged Tag_Broadcast .x: return Broadcast_Selected;
            tagged Tag_Flatten .x: return Flatten_Selected;
            tagged Tag_Partition .x: return Partition_Selected;
            tagged Tag_Promote .x: return Promote_Selected;
            tagged Tag_Reassemble .x: return Reassemble_Selected;
            tagged Tag_RepeatStatic .x: return RepeatStatic_Selected;
            tagged Tag_TiledReshape .x: return TiledReshape_Selected;
            tagged Tag_RetileStreamify .x: return TiledRetileStreamify_Selected;
            tagged Tag_Counter .x: return Counter_Selected;
            tagged Tag_Printer .x: return Printer_Selected;
        endcase
    end else begin 
        return None_Selected;
    end
endfunction 

// Definition of encompassing unit 
interface ReconfigurableMetaUnit_IFC;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessage)) recv_inputs;
    interface Vector#(NUM_PORTS, SendCommit#(ChannelMessage)) send_outputs;

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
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

    // let retile <- mkAccumRetile(inputs, outputs, , my_id, id);
    let broadcast <- mkBroadcast(id);
    // let flatten <- mkFlatten(inputs, outputs, , my_id, id);
    // let partition <- mkPartition(inputs, outputs, , my_id, id);
    let promote <- mkPromote(id);
    let reassemble <- mkReassemble(id);
    let repeat_static <- mkRepeatStatic(id);
    // let tiledretilestreamify <- mkTiledRetileStreamify(id);
    let printer <- mkPrinter(id);
    let counter <- mkCounter(id);

    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) input_selector <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) output_selector <- mkReg(replicate(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) passed_through <- replicateM(mkDWire(False));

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
            promote.recv.datain(v);
            // reassemble.recv.datain(v);
            repeat_static.recv.datain(v);
            printer.recv.datain(v);
            // counter.recv.datain(v);
        end 
        // $display("Attached inputs");
    endrule 

    function findOutput(Integer i);
        Maybe#(Tuple2#(ChannelMessage, Action)) r = tagged Invalid;
        if (i == 0) begin 
            if (promote.send.dataout() matches tagged Valid .v) begin
                // let x = $display("Found output from promote");
                r = tagged Valid tuple2(v, promote.send.ack);
            // end else if (reassemble.send.dataout() matches tagged Valid .v) begin
                // r = tagged Valid tuple2(v, reassemble.send.ack);
            end else if (repeat_static.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, repeat_static.send.ack);
            // end else if (printer.send.dataout() matches tagged Valid .v) begin
            //     r = tagged Valid tuple2(v, printer.send.ack);
            end else if (counter.send.dataout() matches tagged Valid .v) begin
                r = tagged Valid tuple2(v, counter.send.ack);
            end else if (broadcast.send()[0].dataout() matches tagged Valid .v) begin 
                r = tagged Valid tuple2(v, broadcast.send()[0].ack);
            end else begin
                r = tagged Invalid;
            end
        end else if (i == 1) begin
            if (broadcast.send()[1].dataout() matches tagged Valid .v) begin
                // let x = $display("Found output from broadcast[1]");
                r = tagged Valid tuple2(v, broadcast.send()[1].ack);
            end else begin
                r = tagged Invalid;
            end
        end else if (i == 2) begin
            if (broadcast.send()[2].dataout() matches tagged Valid .v) begin
                // let x = $display("Found output from broadcast[2]");
                r = tagged Valid tuple2(v, broadcast.send()[2].ack);
            end else begin
                r = tagged Invalid;
            end
        end else if (i == 3) begin
            if (broadcast.send()[3].dataout() matches tagged Valid .v) begin
                // let x = $display("Found output from broadcast[3]");
                r = tagged Valid tuple2(v, broadcast.send()[3].ack);
            end else begin
                r = tagged Invalid;
            end
        end
        //.. todo: Add this for the other outputs too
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
        // r = False; // TODO: Remove this
        return r;
    endfunction 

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

    rule dequeue_inputs if (!reconfiguring);
        Vector#(NUM_PORTS, Bool) deq_from = replicate(False);

        // 1. Collect all dequeue signals
        deq_from[0] = 
            promote.recv.accept || 
            reassemble.recv_inputs[0].accept || // TODO: Reassemble is not connected correctly yet. The selector is missing. Solution: Put the selector on port 0, the rest on the remaining ports.
            repeat_static.recv.accept || 
            printer.recv.accept || 
            broadcast.recv.accept
            ;

        deq_from[1] =
            reassemble.recv_inputs[1].accept;

        deq_from[2] =
            reassemble.recv_inputs[2].accept;

        deq_from[3] =
            reassemble.recv_inputs[3].accept;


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

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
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
        
        Vector#(10, Maybe#(ReconfigurableMetaUnitState)) c_old = replicate(tagged Invalid);

        // c_old[0] <- retile.set_new_config(new_config);
        c_old[1] <- broadcast.set_new_config(new_config);
        // c_old[2] <- flatten.set_new_config(new_config);
        // c_old[3] <- partition.allocate(tuple2(new_config, tagged Invalid));
        c_old[4] <- promote.set_new_config(new_config);
        c_old[5] <- reassemble.allocate(tuple2(new_config, tagged Invalid));
        c_old[6] <- repeat_static.set_new_config(new_config);
        // c_old[7] <- tiledretilestreamify.set_new_config(new_config);
        c_old[8] <- printer.set_new_config(new_config);
        c_old[9] <- counter.set_new_config(new_config);

        Maybe#(ReconfigurableMetaUnitState) c_to_store = tagged Invalid;
        for (UInt#(32) i = 0; i < 10; i = i + 1) begin 
            if (c_old[i] matches tagged Valid .c) begin 
                c_to_store = c_old[i];
            end 
        end

        return c_to_store;
    endmethod 
    
    method Action set_state(Maybe#(ReconfigurableMetaUnitState) state);
        reconfiguring.send();
        // Don't fire reconfiguring wire during state restoration - only during actual reconfiguration
        if (state matches tagged Valid .v) begin
            // retile.set_state(v);
            broadcast.set_state(v);
            // flatten.set_state(v);
            promote.set_state(v);
            repeat_static.set_state(v);
            // tiledretilestreamify.set_state(v);
            printer.set_state(v);
            counter.set_state(v);
        end
    endmethod 

    method Action set_default_config();
        reconfiguring.send();
        // retile.set_default_config();
        broadcast.set_default_config();
        // flatten.set_default_config();
        // partition and reassemble use allocate pattern, skip them
        promote.set_default_config();
        repeat_static.set_default_config();
        // tiledretilestreamify.set_default_config();
        printer.set_default_config();
        counter.set_default_config();
    endmethod
    
    method Bool active();
        return 
        // retile.active() || 
        broadcast.active() || 
        // flatten.active() || 
        // partition.active() || 
        promote.active() || 
        reassemble.active() || 
        repeat_static.active() || 
        // tiledretilestreamify.active() || 
        printer.active() || 
        counter.active();
    endmethod
endmodule 

module mkReconfigurableMetaUnitSmokeTest (Empty);
    let inputs <- replicateM(mkPipelineFIFOF());
    let outputs <- replicateM(mkPipelineFIFOF());
    Reg#(Maybe#(GlobalPortID)) test_my_id <- mkReg(tagged Invalid);

    ReconfigurableMetaUnit_IFC meta_unit <- mkReconfigurableMetaUnit(
        inputs, 
        outputs, 
        test_my_id,
        0
    );

    mkAutoFSM(
        seq 
            inputs[0].enq(
                ChannelMessage {
                    body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0), 
                    id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0},
                    ctr: 0
                }
            );
            $display("Put input");
            action 
                $display("Output: ", fshow(outputs[0].first));
                outputs[0].deq;
            endaction 
            action 
                let x <- meta_unit.set_new_config(tagged Valid tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0 });
                test_my_id <= tagged Valid GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0};
                $display("Set config: ", fshow(x));
            endaction 
            action 
                inputs[0].enq(
                    ChannelMessage {
                        body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0), 
                        id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0},
                        ctr: 0
                    }
                );
            endaction 
            action 
                $display("Output: ", fshow(outputs[0].first));
                outputs[0].deq;
            endaction 
        endseq 
    );
endmodule

module mkReconfigurableMetaUnitCounterTest (Empty);
    let inputs <- replicateM(mkPipelineFIFOF());
    let outputs <- replicateM(mkPipelineFIFOF());
    
    Reg#(Maybe#(GlobalPortID)) test_my_id <- mkReg(tagged Invalid);
    Reg#(Maybe#(ReconfigurableMetaUnitState)) old_state <- mkRegU;
    Reg#(Bit#(8)) res_ctr <- mkReg(0);

    ReconfigurableMetaUnit_IFC meta_unit <- mkReconfigurableMetaUnit(
        inputs, 
        outputs, 
        test_my_id,
        0
    );

    mkAutoFSM(
        seq 
            action 
                let x <- meta_unit.set_new_config(tagged Valid tagged Tag_Counter CounterConfig { output_idx: 3, max: 10 });
                test_my_id <= tagged Valid GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2};
                $display("Set config: ", fshow(x));
            endaction 
            meta_unit.set_default_config();
            repeat (8)
                action 
                    $display("Output: ", fshow(outputs[3].first));
                    if (outputs[3].first.body matches tagged Tag_Inner .inner_tuple &&& tpl_1(inner_tuple) matches tagged Tag_Tile .val &&& val == extend(res_ctr)) begin
                        res_ctr <= res_ctr + 1;
                    end else begin
                        $display("Fatal: Output does not match expected value");
                        $fatal(1);
                    end
                    outputs[3].deq;
                endaction 
            action 
                let x <- meta_unit.set_new_config(tagged Invalid);
                old_state <= x;
                $display("Set invalid config: ", fshow(x));
                $display("Got old state: ", fshow(x));
                $display("Latest output: ", fshow(outputs[3].first));
                outputs[3].deq;
                if (outputs[3].first.body matches tagged Tag_Inner .inner_tuple &&& tpl_1(inner_tuple) matches tagged Tag_Tile .val &&& val == extend(res_ctr)) begin
                        res_ctr <= res_ctr + 1;
                end else begin
                    $display("Fatal: Output does not match expected value");
                    $fatal(1);
                end
            endaction 
            action 
                let _ <- meta_unit.set_new_config(tagged Valid tagged Tag_Counter CounterConfig { output_idx: 3, max: 10 });
            endaction 
            action
                let x <- meta_unit.set_state(old_state);
            endaction 
            repeat (1) 
                action 
                    $display("Output after reconfiguring: ", fshow(outputs[3].first));
                    outputs[3].deq;
                    if (outputs[3].first.body matches tagged Tag_Inner .inner_tuple &&& tpl_1(inner_tuple) matches tagged Tag_Tile .val &&& val == extend(res_ctr)) begin
                        res_ctr <= res_ctr + 1;
                    end else begin
                        $display("Fatal: Output does not match expected value");
                        $fatal(1);
                    end
                endaction 
            repeat (10) action 
                if (outputs[3].notEmpty) begin
                    $display("Fatal: Output should be empty");
                    $fatal(1);
                end
            endaction 
            action 
                $display("SUCCESS: Counter test passed");
                $finish(0);
            endaction 
        endseq 
    );
endmodule

module mkReconfigurableMetaUnitPassthroughTest (Empty);
    let inputs <- replicateM(mkPipelineFIFOF());
    let outputs <- replicateM(mkPipelineFIFOF());
    
    Reg#(Maybe#(GlobalPortID)) test_my_id <- mkReg(tagged Invalid);

    ReconfigurableMetaUnit_IFC meta_unit <- mkReconfigurableMetaUnit(
        inputs, 
        outputs, 
        test_my_id,
        0
    );

    mkAutoFSM(
        seq 
            action 
                let x <- meta_unit.set_new_config(tagged Invalid);
                test_my_id <= tagged Valid GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2};
                $display("Set config: ", fshow(x));
            endaction 
            meta_unit.set_default_config();
            action 
                inputs[2].enq(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2}, ctr: 0 });
            endaction 
            action 
                $display("Output: ", fshow(outputs[2].first));
                if (outputs[2].first.body matches tagged Tag_Inner .inner_tuple &&& tpl_3(inner_tuple) == 1) begin
                    $display("Output matches expected value");
                end else begin 
                    $display("Fatal: Output does not match expected value");
                    $display("Expected: ", fshow(tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 1, 0)));
                    $display("Got: ", fshow(outputs[2].first));
                    $fatal(1);
                end 
                outputs[2].deq;
            endaction 
            action 
                $display("SUCCESS: Passthrough test passed");
                $finish(0);
            endaction 
        endseq 
    );
endmodule

module mkReconfigurableMetaUnitBroadcastTest (Empty);
    let inputs <- replicateM(mkPipelineFIFOF());
    let outputs <- replicateM(mkPipelineFIFOF());
    
    Reg#(Maybe#(GlobalPortID)) test_my_id <- mkReg(tagged Invalid);
    Reg#(UInt#(64)) cc <- mkReg(0);

    rule cc_rule;
        cc <= cc + 1;
    endrule
    
    Reg#(Bit#(8)) broadcast_recv_ctr_a <- mkConfigReg(0);
    Reg#(Bit#(8)) broadcast_recv_ctr_b <- mkConfigReg(0);

    rule recv_broadcast_a if (cc % 7 == 0);
        if (outputs[0].notEmpty) begin
            outputs[0].deq;
            broadcast_recv_ctr_a <= broadcast_recv_ctr_a + 1;
            $display("Received broadcast on port 0: ", fshow(broadcast_recv_ctr_a));
        end
    endrule 

    rule recv_broadcast_b if (cc % 11 == 0); 
        if (outputs[1].notEmpty) begin
            outputs[1].deq;
            broadcast_recv_ctr_b <= broadcast_recv_ctr_b + 1;
            $display("Received broadcast on port 1: ", fshow(broadcast_recv_ctr_b));
        end
    endrule 

    ReconfigurableMetaUnit_IFC meta_unit <- mkReconfigurableMetaUnit(
        inputs, 
        outputs, 
        test_my_id,
        0
    );

    mkAutoFSM(
        seq 
            action 
                let x <- meta_unit.set_new_config(tagged Valid tagged Tag_Broadcast BroadcastConfig { 
                    input_idx: 0, 
                    output_idx: cons(tagged Valid 0,
                        cons(tagged Valid 1,
                        cons(tagged Invalid,
                        cons(tagged Invalid, nil))))
                });
                test_my_id <= tagged Valid GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2};
                $display("Set config (old config is): ", fshow(x));
            endaction 
            action 
                meta_unit.set_default_config();
            endaction 
            par 
            seq 
                action 
                    inputs[0].enq(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2}, ctr: 0 });
                endaction 
                action 
                    inputs[0].enq(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 1, 0, 0, 0), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2}, ctr: 0 });
                endaction 
                action 
                    inputs[0].enq(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 2, 0, 0, 0), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2}, ctr: 0 });
                endaction 
                action 
                    inputs[0].enq(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 3, 0, 0, 0), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2}, ctr: 0 });
                endaction 
            endseq 
            seq
                while (broadcast_recv_ctr_a < 4 || broadcast_recv_ctr_b < 4) noAction;
            endseq 
            endpar 
        endseq 
    );
endmodule