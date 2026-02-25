import ReconfigurableMetaUnit::*;
import Vector::*;
import FIFOF::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import TestBase::*;
import Configs::*;
import GetPut::*;
import SpecialFIFOs::*;
import ConfigReg::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLEMETAUNIT `define DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(args) $display args `else `define DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(args) if (False) $display args `endif

module mkReconfigurableMetaUnitSmokeTest (Test);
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
            `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Put input"));
            action 
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Output: ", fshow(outputs[0].first)));
                outputs[0].deq;
            endaction 
            action 
                let x <- meta_unit.set_new_config(tagged Valid tagged Tag_Promote PromoteConfig { input_idx: 0, output_idx: 0, rank: 0 }, StreamID{ id: 0, compute_type: ComputeType_MU });
                test_my_id <= tagged Valid GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0};
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Set config: ", fshow(x)));
            endaction 
            meta_unit.set_default_config();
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
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Output: ", fshow(outputs[0].first)));
                outputs[0].deq;
            endaction 
        endseq 
    );
endmodule

module mkReconfigurableMetaUnitCounterTest (Test);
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
                let x <- meta_unit.set_new_config(tagged Valid tagged Tag_Counter CounterConfig { output_idx: 3, max: 10 }, StreamID{ id: 0, compute_type: ComputeType_MU });
                test_my_id <= tagged Valid GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2};
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Set config: ", fshow(x)));
            endaction 
            meta_unit.set_default_config();
            repeat (8)
                action 
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Output: ", fshow(outputs[3].first)));
                    if (outputs[3].first.body matches tagged Tag_Inner .inner_tuple &&& tpl_1(inner_tuple) matches tagged Tag_Tile .val &&& val == extend(res_ctr)) begin
                        res_ctr <= res_ctr + 1;
                    end else begin
                        `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: Output does not match expected value"));
                        test_failure();
                    end
                    outputs[3].deq;
                endaction 
            action 
                let x <- meta_unit.set_new_config(tagged Invalid, StreamID{ id: 0, compute_type: ComputeType_MU });
                old_state <= x;
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Set invalid config: ", fshow(x)));
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Got old state: ", fshow(x)));
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Latest output: ", fshow(outputs[3].first)));
                outputs[3].deq;
                if (outputs[3].first.body matches tagged Tag_Inner .inner_tuple &&& tpl_1(inner_tuple) matches tagged Tag_Tile .val &&& val == extend(res_ctr)) begin
                        res_ctr <= res_ctr + 1;
                end else begin
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: Output does not match expected value"));
                    test_failure();
                end
            endaction 
            action 
                let _ <- meta_unit.set_new_config(tagged Valid tagged Tag_Counter CounterConfig { output_idx: 3, max: 10 }, StreamID{ id: 0, compute_type: ComputeType_MU });
            endaction 
            action
                let x <- meta_unit.set_state(old_state);
            endaction 
            repeat (1) 
                action 
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Output after reconfiguring: ", fshow(outputs[3].first)));
                    outputs[3].deq;
                    if (outputs[3].first.body matches tagged Tag_Inner .inner_tuple &&& tpl_1(inner_tuple) matches tagged Tag_Tile .val &&& val == extend(res_ctr)) begin
                        res_ctr <= res_ctr + 1;
                    end else begin
                        `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: Output does not match expected value"));
                        test_failure();
                    end
                endaction 
            repeat (10) action 
                if (outputs[3].notEmpty) begin
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: Output should be empty"));
                    test_failure();
                end
            endaction 
            action 
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("SUCCESS: Counter test passed"));
                test_success();
            endaction 
        endseq 
    );
endmodule

module mkReconfigurableMetaUnitPassthroughTest (Test);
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
                let x <- meta_unit.set_new_config(tagged Invalid, StreamID{ id: 0, compute_type: ComputeType_MU });
                test_my_id <= tagged Valid GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2};
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Set config: ", fshow(x)));
            endaction 
            meta_unit.set_default_config();
            action 
                inputs[2].enq(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2}, ctr: 0 });
            endaction 
            action 
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Output: ", fshow(outputs[2].first)));
                if (outputs[2].first.body matches tagged Tag_Inner .inner_tuple &&& tpl_3(inner_tuple) == 1) begin
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Output matches expected value"));
                end else begin 
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Fatal: Output does not match expected value"));
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Expected: ", fshow(tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 1, 0))));
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Got: ", fshow(outputs[2].first)));
                    test_failure();
                end 
                outputs[2].deq;
            endaction 
            action 
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("SUCCESS: Passthrough test passed"));
                test_success();
            endaction 
        endseq 
    );
endmodule

module mkReconfigurableMetaUnitBroadcastTest (Test);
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
            `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Received broadcast on port 0: ", fshow(broadcast_recv_ctr_a)));
        end
    endrule 

    rule recv_broadcast_b if (cc % 11 == 0); 
        if (outputs[1].notEmpty) begin
            outputs[1].deq;
            broadcast_recv_ctr_b <= broadcast_recv_ctr_b + 1;
            `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Received broadcast on port 1: ", fshow(broadcast_recv_ctr_b)));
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
                }, StreamID{ id: 0, compute_type: ComputeType_MU });
                test_my_id <= tagged Valid GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2};
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Set config (old config is): ", fshow(x)));
            endaction 
            action 
                meta_unit.set_default_config();
            endaction 
            par 
            seq 
                action 
                    inputs[0].enq(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2}, ctr: 0 });
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Sent input 0"));
                endaction 
                action 
                    inputs[0].enq(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 1, 0, 0, 0), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2}, ctr: 0 });
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Sent input 1"));
                endaction 
                action 
                    inputs[0].enq(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 2, 0, 0, 0), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2}, ctr: 0 });
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Sent input 2"));
                endaction 
                action 
                    inputs[0].enq(ChannelMessage { body: tagged Tag_Inner tuple4(tagged Tag_Tile 3, 0, 0, 0), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2}, ctr: 0 });
                    `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Sent input 3"));
                endaction 
            endseq 
            seq
                while (broadcast_recv_ctr_a < 4 || broadcast_recv_ctr_b < 4) noAction;
            endseq 
            endpar 
        endseq 
    );
endmodule