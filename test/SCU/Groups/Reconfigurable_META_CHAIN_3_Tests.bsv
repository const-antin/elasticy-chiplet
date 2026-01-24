package Reconfigurable_META_CHAIN_3_Tests;

import Types::*; import ActivityTypes::*; import Parameters::*; import Operation::*;
import Vector::*; import List::*;
import ReconfigurableMetaUnit::*;
import Configs::*; import OutputUnit::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Reconfigurable_Any::*;
import StmtFSM::*;
import HandshakeTypes::*;
import Connectable::*;
import GetPut::*;
import TestBase::*;

import Reconfigurable_META_CHAIN_3::*;

module mkReconfigurableMETA_CHAIN_3SmokeTest(Test);
    let g <- mkReconfigurableMETA_CHAIN_3(Location { x: 0, y: 0 });

    rule test;
        test_success();
    endrule
endmodule

module mkReconfigurableMETA_CHAIN_CounterTest(Test);
    let g <- mkReconfigurableMETA_CHAIN_3(Location { x: 0, y: 0 });

    mkAutoFSM(seq
        action
            let _ <- g.reconfigure_me(ReconfigurableMETA_CHAIN_3_Config {
                mu1: tagged Valid tagged Tag_Counter CounterConfig { output_idx: 2, max: 10 },
                mu2: tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 2 },
                mu3: tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 2 },
                id: StreamID { id: 0, compute_type: ComputeType_MU }
            }, 0);
        endaction
        action
            g.recvs[0].datain(ChannelMessage { body: tagged Tag_Divider
                                            , id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 } });
            g.recvs[1].datain(ChannelMessage { body: tagged Tag_Divider
                                            , id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 1 } });
            g.recvs[2].datain(ChannelMessage { body: tagged Tag_Divider
                                            , id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2 } });
            g.recvs[3].datain(ChannelMessage { body: tagged Tag_Divider
                                            , id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 3 } });
        endaction
        repeat(128) noAction;
    endseq);
endmodule
/*
module mkReconfigurableMETA_CHAIN_CounterReconfigurationTest(Test);
    let g <- mkReconfigurableMETA_CHAIN_3(Location { x: 0, y: 0 });

    Reg#(Bit#(8)) res_ctr <- mkReg(0);
    Reg#(Bool) suspended <- mkReg(False);
    FIFOF#(AnyGroupState) old_state <- mkFIFOF;
    FIFOF#(ChannelMessage) inner_data <- mkSizedFIFOF(10);
    Reg#(Bool) do_pipeback <- mkReg(False);

    Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) dut_data_in <- replicateM(mkFIFOFToSendCommitChannelMessage);

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        mkConnection(g.recvs[i], dut_data_in[i].send);
    end

    let counter_config = ReconfigurableMETA_CHAIN_3_Config {
                mu1: tagged Valid tagged Tag_Counter CounterConfig { output_idx: 0, max: 10 },
                mu2: tagged Invalid,
                mu3: tagged Invalid,
                id: StreamID { id: 0, compute_type: ComputeType_MU },
                targets: replicate(tagged Valid GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 })
            };

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule toss_unblock if (tpl_1(g.sends[i].dataout()).body matches tagged Tag_Unblock ._);
            $display("Tossing unblock token");
            g.sends[i].ack();
        endrule
    end

    rule get_state if (tpl_1(g.sends[0].dataout()).body matches tagged Tag_State .state);
        $display("Getting state from old configuration", fshow(state));
        old_state.enq(state);
        g.sends[0].ack();
    endrule

    rule get_inner if (tpl_1(g.sends[0].dataout()).body matches tagged Tag_Inner .data);
        $display("Getting inner data", fshow(data));
        inner_data.enq(tpl_1(g.sends[0].dataout()));
        g.sends[0].ack();
    endrule

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule get_divider if (tpl_1(g.sends[i].dataout()).body matches tagged Tag_Divider);
            $display("Getting divider");
            g.sends[i].ack();
        endrule
    end

    rule recv if (!suspended);
        let msg = g.sends[0].dataout();
        if (tpl_1(msg).body matches tagged Tag_Data .data
            &&& tpl_1(data) matches tagged Tag_Tile .val
            &&& val == extend(res_ctr)) begin
            res_ctr <= res_ctr + 1;
            $display("Received value: ", fshow(val));
        end else begin
            $display("Fatal: Output does not match expected value. Got output: ", fshow(msg));
            // $fatal(1);
        end
        g.sends[0].ack();
    endrule

    rule inner_pipeback if (do_pipeback);
        $display("Piped back message: ", fshow(inner_data.first));
        dut_data_in[0].fifof.enq(inner_data.first);
        inner_data.deq;
    endrule

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule drain_get_configuration;
            let x <- g.get_port_responses[i].get_port_response();
            $display("Drained configuration for port ", i, ": ", fshow(x));
        endrule
    end

    mkAutoFSM(seq
        action
            let _ <- g.reconfigure_me(counter_config);
            $display("Reconfigured to first configuration");
        endaction
        action
            dut_data_in[0].fifof.enq(ChannelMessage { body: tagged Tag_Divider
                                                   , id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 } });
            dut_data_in[1].fifof.enq(ChannelMessage { body: tagged Tag_Divider
                                                   , id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 } });
            dut_data_in[2].fifof.enq(ChannelMessage { body: tagged Tag_Divider
                                                   , id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 } });
            dut_data_in[3].fifof.enq(ChannelMessage { body: tagged Tag_Divider
                                                   , id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 } });
        endaction
        while (res_ctr < 3) noAction;
        $display("Reached end of first configuration");
        action
            suspended <= True;
            let _ <- g.reconfigure_me(ReconfigurableMETA_CHAIN_3_Config {
                mu1: tagged Invalid,
                mu2: tagged Invalid,
                mu3: tagged Invalid, 
                id: StreamID { id: 1, compute_type: ComputeType_MU }
            });
            $display("Reconfigured to suspended configuration");
        endaction
        action
            dut_data_in[0].fifof.enq(ChannelMessage { body: tagged Tag_Divider
                                                   , id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 } });
            dut_data_in[1].fifof.enq(ChannelMessage { body: tagged Tag_Divider
                                                   , id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 } });
            dut_data_in[2].fifof.enq(ChannelMessage { body: tagged Tag_Divider
                                                   , id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 } });
            dut_data_in[3].fifof.enq(ChannelMessage { body: tagged Tag_Divider
                                                   , id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 } });
            $display("Attached divider");
        endaction
        noAction;
        noAction;
        noAction;
        action
            let _ <- g.reconfigure_me(counter_config);
            $display("Reconfigured to second configuration");
        endaction
        repeat (10) noAction;

        action
            dut_data_in[0].fifof.enq(ChannelMessage { body: tagged Tag_State old_state.first
                                                   , id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 } });
        endaction

        noAction();
        noAction();
        do_pipeback <= True;
        suspended <= False;

        while (inner_data.notEmpty) noAction;

        action
            $display("Piped back everything; sending divider");
        endaction
        action
            dut_data_in[0].fifof.enq(ChannelMessage { body: tagged Tag_Divider
                                                   , id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 } });
            dut_data_in[1].fifof.enq(ChannelMessage { body: tagged Tag_Divider
                                                   , id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 } });
            dut_data_in[2].fifof.enq(ChannelMessage { body: tagged Tag_Divider
                                                   , id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 } });
            dut_data_in[3].fifof.enq(ChannelMessage { body: tagged Tag_Divider
                                                   , id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 } });
            $display("Attached divider");
        endaction
        action
            old_state.deq;
        endaction
        while (res_ctr < 10) noAction;
        $display("SUCCESS: Counter test with reconfiguration passed");
        test_success();
    endseq);
endmodule

// Counter -> Broadcast (outputs 0 and 1) and dequeue just the outputs.
module mkReconfigurableMETA_CHAIN_CounterBroadcastTest(Test);
    let g <- mkReconfigurableMETA_CHAIN_3(Location { x: 0, y: 0 });

    // Track what each broadcast leg produced.
    Reg#(Bit#(8)) res0 <- mkReg(0);
    Reg#(Bit#(8)) res1 <- mkReg(0);
    Reg#(Bool) done0 <- mkReg(False);
    Reg#(Bool) done1 <- mkReg(False);

    Integer max_value = 32;

    Reg#(UInt#(32)) cc <- mkReg(0);

    rule increment_cc;
        cc <= cc + 1;
    endrule

    // Drop unblock tokens so they don't clog send side.
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule drop_unblock if (tpl_1(g.sends[i].dataout()).body matches tagged Tag_Unblock ._);
            g.sends[i].ack();
        endrule
    end

    // Consume data from output 0.
    rule recv0 if (!done0 &&& cc % 3 == 0 &&& tpl_1(g.sends[0].dataout()).body matches tagged Tag_Data .d);
        if (tpl_1(d) matches tagged Tag_Tile .val &&& val == extend(res0)) begin
            res0 <= res0 + 1;
            if (res0 + 1 == fromInteger(max_value)) done0 <= True;
            $display("Received value0: ", fshow(val));
        end else begin
            $display("Fatal: output0 mismatch: ", fshow(d));
            test_failure_with_code(1);
        end
        g.sends[0].ack();
    endrule

    // Consume data from output 1.
    rule recv1 if (!done1 &&& cc % 4 == 0 &&& tpl_1(g.sends[1].dataout()).body matches tagged Tag_Data .d);
        if (tpl_1(d) matches tagged Tag_Tile .val &&& val == extend(res1)) begin
            res1 <= res1 + 1;
            if (res1 + 1 == fromInteger(max_value)) done1 <= True;
            $display("Received value: ", fshow(val));
        end else begin
            $display("Fatal: output1 mismatch: ", fshow(d));
            test_failure_with_code(1);
        end
        g.sends[1].ack();
    endrule

    mkAutoFSM(seq
        // Configure: Counter in stage 1, Broadcast in stage 2.
        action
            let _ <- g.reconfigure_me(ReconfigurableMETA_CHAIN_3_Config {
                mu1: tagged Valid tagged Tag_Counter CounterConfig { output_idx: 0, max: fromInteger(max_value) },
                mu2: tagged Valid tagged Tag_Broadcast BroadcastConfig {
                    input_idx: 0,
                    output_idx: cons(tagged Valid 0,
                              cons(tagged Valid 1,
                              cons(tagged Invalid,
                              cons(tagged Invalid, nil))))
                },
                mu3: tagged Invalid,
                id: StreamID { id: 0, compute_type: ComputeType_MU },
                targets: replicate(tagged Invalid),
                ready: False
            });
        endaction

        // Send divider to finalize configuration and allow counter to emit.
        action
            g.recvs[0].datain(ChannelMessage { body: tagged Tag_Divider
                                            , id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }
                                            , ctr: 0 });
        endaction
        while (!g.recvs[0].accept()) noAction;

        // Wait until both outputs observed expected sequence 0..3.
        while (!(done0 && done1)) noAction;

        action
            $display("SUCCESS: Counter->Broadcast produced mirrored outputs 0..3 on ports 0 and 1");
            test_success();
        endaction
    endseq);
endmodule
*/
endpackage


