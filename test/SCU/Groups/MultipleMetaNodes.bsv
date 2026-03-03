package MultipleMetaNodes_FSMs;

import Types::*;
import Parameters::*;
import Interconnect::*;
import HandshakeTypes::*;
import HandshakeInput::*;
import HandshakeOutput::*;
import Connectable::*;
import GetPut::*;
import Reconfigurable_META_CHAIN_3::*;
import InterconnectTypes::*;
import Vector::*;
import PreemptionTable::*;
import FIFOF::*;
import CommitToFIFO::*;
import CommitIfc::*;
import SpecialFIFOs::*;
import Configs::*;
import StmtFSM::*;
import Reconfigurable_Any::*;
import SchedulerToPreemptionTypes::*;
import TestBase::*;

import MultipleMetaNodes_Infrastructure::*;

module mkMultipleMetaNodesFSM_Setup (Test);
    MultipleMetaNodesSetupIfc setup <- mkMultipleMetaNodesSetup;

    ReconfigurableMETA_CHAIN_3_Config meta_node1_config = ReconfigurableMETA_CHAIN_3_Config {
        mu1: tagged Valid tagged Tag_Counter CounterConfig { output_idx: 0, max: 10 },
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        id: StreamID { id: 0, compute_type: ComputeType_MU },
        targets: replicate(tagged Valid GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 })
    };

    ReconfigurableMETA_CHAIN_3_Config meta_node2_config = ReconfigurableMETA_CHAIN_3_Config {
        mu1: tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 0 },
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        id: StreamID { id: 1, compute_type: ComputeType_MU },
        targets: replicate(tagged Invalid)
    };

    mkAutoFSM(
        seq
            while (!setup.preemption_table.is_initialized()) noAction();

            $display("Phase 1: Reconfigure meta nodes");
            action
                let _mn1 <- setup.meta_node1.reconfigure_me(meta_node1_config);
                let _mn2 <- setup.meta_node2.reconfigure_me(meta_node2_config);
                // TODO: Also reconfigure output routers
            endaction

            $display("Phase 2: Send dividers to meta node 1 to kick off counter");
            action
                setup.preempt_request_send[0].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }, x: 1, y: 0 });
                setup.preempt_request_send[1].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 1 }, x: 1, y: 0 });
                setup.preempt_request_send[2].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2 }, x: 1, y: 0 });
                setup.preempt_request_send[3].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 3 }, x: 1, y: 0 });
            endaction

            $display("Phase 3: Send dividers to meta node 2 to kick off printer");
            action
                setup.preempt_request_send[0].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 }, x: 2, y: 0 });
                setup.preempt_request_send[1].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 1 }, x: 2, y: 0 });
                setup.preempt_request_send[2].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 2 }, x: 2, y: 0 });
                setup.preempt_request_send[3].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 3 }, x: 2, y: 0 });
            endaction

            $display("Phase 4: Take address requests, and put them into the fitting preemption table entry");
            action
                let request <- setup.meta_node1.public_output_handshakes[0].get_next_request_to_scheduler();
                // interconnect.put is indexed as [y][x]; height is 1, so y is always 0.
                setup.preempt_request_fwd_send[0].fifof.enq(tagged Tag_Request request.Tag_Request);
            endaction

            $display("Phase 5: Take address responses, and put them into the fitting output router");
            action
                let response <- setup.meta_node2.get_port_responses[0].get_port_response();
                $display("Got response from meta node 2: ", fshow(response));
                setup.meta_node1.public_output_handshakes[0].put_response(response);
            endaction

            $display("Phase 6: The connection should now be established.");
            repeat (4096) noAction();
        endseq
    );
endmodule

// The original FSM logic extracted from `mkMultipleMetaNodesTest`.
module mkMultipleMetaNodesFSM_RestartInputTest (Test);
    MultipleMetaNodesSetupIfc setup <- mkMultipleMetaNodesSetup;

    ReconfigurableMETA_CHAIN_3_Config meta_node1_config = ReconfigurableMETA_CHAIN_3_Config {
        mu1: tagged Valid tagged Tag_Counter CounterConfig { output_idx: 0, max: 2048 },
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        id: StreamID { id: 0, compute_type: ComputeType_MU },
        targets: replicate(tagged Valid GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 })
    };

    ReconfigurableMETA_CHAIN_3_Config meta_node2_config = ReconfigurableMETA_CHAIN_3_Config {
        mu1: tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 0 },
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        id: StreamID { id: 1, compute_type: ComputeType_MU },
        targets: replicate(tagged Invalid)
    };

    ReconfigurableMETA_CHAIN_3_Config meta_node3_config = ReconfigurableMETA_CHAIN_3_Config {
        mu1: tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 0 },
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        id: StreamID { id: 2, compute_type: ComputeType_MU },
        targets: replicate(tagged Invalid)
    };

    mkAutoFSM(
        seq
            while (!setup.preemption_table.is_initialized()) noAction();

            $display("Phase 1: Reconfigure meta nodes");
            action
                let _mn1 <- setup.meta_node1.reconfigure_me(meta_node1_config);
                let _mn2 <- setup.meta_node2.reconfigure_me(meta_node2_config);
                // TODO: Also reconfigure output routers
            endaction

            $display("Phase 2: Send dividers to meta node 1 to kick off counter");
            action
                setup.preempt_request_send[0].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }, x: 1, y: 0 });
                setup.preempt_request_send[1].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 1 }, x: 1, y: 0 });
                setup.preempt_request_send[2].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2 }, x: 1, y: 0 });
                setup.preempt_request_send[3].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 3 }, x: 1, y: 0 });
            endaction

            $display("Phase 3: Send dividers to meta node 2 to kick off printer");
            action
                setup.preempt_request_send[0].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 }, x: 2, y: 0 });
                setup.preempt_request_send[1].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 1 }, x: 2, y: 0 });
                setup.preempt_request_send[2].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 2 }, x: 2, y: 0 });
                setup.preempt_request_send[3].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 3 }, x: 2, y: 0 });
            endaction

            $display("Phase 4: Take address requests, and put them into the fitting preemption table entry");
            action
                let request <- setup.meta_node1.public_output_handshakes[0].get_next_request_to_scheduler();
                // interconnect.put is indexed as [y][x]; height is 1, so y is always 0.

                // TODO: This should come from the scheduler into the preemption table scheduling port
                setup.preempt_request_fwd_send[0].fifof.enq(tagged Tag_Request request.Tag_Request);
            endaction

            $display("Phase 5: Take address responses, and put them into the fitting output router");
            action
                let response <- setup.meta_node2.get_port_responses[0].get_port_response();
                $display("Got response from meta node 2: ", fshow(response));
                setup.meta_node1.public_output_handshakes[0].put_response(response);
            endaction

            $display("Phase 6: The connection should now be established.");
            repeat(20) noAction();

            $display("Phase 7: Closing the connection on the side of the sender");
            action 
                let _mn3 <- setup.meta_node1.reconfigure_me(meta_node3_config);
                // We should not need any invalidate calls here, since the connection is already established.
            endaction 

            $display("Phase 8: Send fillers back to first configuration");
            action 
                setup.preempt_request_send[0].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_MU }, pid: 0 }, x: 1, y: 0 });
                setup.preempt_request_send[1].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_MU }, pid: 1 }, x: 1, y: 0 });
                setup.preempt_request_send[2].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_MU }, pid: 2 }, x: 1, y: 0 });
                setup.preempt_request_send[3].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_MU }, pid: 3 }, x: 1, y: 0 });
            endaction 

            repeat(100) noAction(); // TODO: Do not allow reconfigure while unit is still reconfiguring.
            
            $display("Phase 9: Re-apply the first configuration.");
            action 
                let _mn1 <- setup.meta_node1.reconfigure_me(meta_node1_config);
            endaction 


            action
                setup.preempt_request_send[0].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }, x: 1, y: 0 });
                setup.preempt_request_send[1].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 1 }, x: 1, y: 0 });
                setup.preempt_request_send[2].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2 }, x: 1, y: 0 });
                setup.preempt_request_send[3].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 3 }, x: 1, y: 0 });
            endaction 

            
            $display("Phase 10: Take address requests, and put them into the fitting preemption table entry");
            action
                let request <- setup.meta_node1.public_output_handshakes[0].get_next_request_to_scheduler();
                // interconnect.put is indexed as [y][x]; height is 1, so y is always 0.

                // TODO: This should come from the scheduler into the preemption table scheduling port
                setup.preempt_request_fwd_send[0].fifof.enq(tagged Tag_Request request.Tag_Request);
            endaction

            $display("Phase 11: Take address responses, and put them into the fitting output router");
            action
                let response <- setup.meta_node2.get_port_responses[0].get_port_response();
                $display("Got response from meta node 2: ", fshow(response));
                setup.meta_node1.public_output_handshakes[0].put_response(response);
            endaction

            $display("Phase 12: The connection should now be established.");
            repeat(4096) noAction();
            
        endseq
    );
endmodule


// The original FSM logic extracted from `mkMultipleMetaNodesTest`.
module mkMultipleMetaNodesFSM_RestartIOTest (Test);
    MultipleMetaNodesSetupIfc setup <- mkMultipleMetaNodesSetup;

    ReconfigurableMETA_CHAIN_3_Config meta_node1_config = ReconfigurableMETA_CHAIN_3_Config {
        mu1: tagged Valid tagged Tag_Counter CounterConfig { output_idx: 0, max: 2048 },
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        id: StreamID { id: 0, compute_type: ComputeType_MU },
        targets: replicate(tagged Valid GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 })
    };

    ReconfigurableMETA_CHAIN_3_Config meta_node2_config = ReconfigurableMETA_CHAIN_3_Config {
        mu1: tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 0 },
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        id: StreamID { id: 1, compute_type: ComputeType_MU },
        targets: replicate(tagged Invalid)
    };

    ReconfigurableMETA_CHAIN_3_Config meta_node3_config = ReconfigurableMETA_CHAIN_3_Config {
        mu1: tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 0 },
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        id: StreamID { id: 2, compute_type: ComputeType_MU },
        targets: replicate(tagged Invalid)
    };

    mkAutoFSM(
        seq
            while (!setup.preemption_table.is_initialized()) noAction();

            $display("Phase 1: Reconfigure meta nodes");
            action
                let _mn1 <- setup.meta_node1.reconfigure_me(meta_node1_config);
                let _mn2 <- setup.meta_node2.reconfigure_me(meta_node2_config);
                // TODO: Also reconfigure output routers
            endaction

            $display("Phase 2: Send dividers to meta node 1 to kick off counter");
            action
                setup.preempt_request_send[0].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }, x: 1, y: 0 });
                setup.preempt_request_send[1].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 1 }, x: 1, y: 0 });
                setup.preempt_request_send[2].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2 }, x: 1, y: 0 });
                setup.preempt_request_send[3].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 3 }, x: 1, y: 0 });
            endaction

            $display("Phase 3: Send dividers to meta node 2 to kick off printer");
            action
                setup.preempt_request_send[0].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 }, x: 2, y: 0 });
                setup.preempt_request_send[1].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 1 }, x: 2, y: 0 });
                setup.preempt_request_send[2].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 2 }, x: 2, y: 0 });
                setup.preempt_request_send[3].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 3 }, x: 2, y: 0 });
            endaction

            repeat(50) noAction();

            $display("Phase 4: Take address requests, and put them into the fitting preemption table entry");
            action
                let request <- setup.meta_node1.public_output_handshakes[0].get_next_request_to_scheduler();
                // interconnect.put is indexed as [y][x]; height is 1, so y is always 0.

                // TODO: This should come from the scheduler into the preemption table scheduling port
                setup.preempt_request_fwd_send[0].fifof.enq(tagged Tag_Request request.Tag_Request);
            endaction

            $display("Phase 5: Take address responses, and put them into the fitting output router");
            action
                let response <- setup.meta_node2.get_port_responses[0].get_port_response();
                $display("Got response from meta node 2: ", fshow(response));
                setup.meta_node1.public_output_handshakes[0].put_response(response);
            endaction

            $display("Phase 6: The connection should now be established.");
            repeat(20) noAction();

            $display("Phase 7: Tear down the connection by reconfiguring the endpoint");
            action 
                let _mn3 <- setup.meta_node2.reconfigure_me(meta_node3_config);
                // TODO: This here should come from the scheduler into the invalidate bus.
                setup.meta_node1.public_output_handshakes[0].put_response(tagged Tag_Reject GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 });
            endaction 

            repeat(50) noAction();

            action 
            // Make sure the next configuration can be applied
                setup.preempt_request_send[0].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_MU }, pid: 0 }, x: 2, y: 0 });
                setup.preempt_request_send[1].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_MU }, pid: 1 }, x: 2, y: 0 });
                setup.preempt_request_send[2].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_MU }, pid: 2 }, x: 2, y: 0 });
                setup.preempt_request_send[3].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_MU }, pid: 3 }, x: 2, y: 0 });
            endaction 
            repeat(20) noAction();

            $display("Phase 8: Reload the old configuration");
            action 
                let _mn4 <- setup.meta_node2.reconfigure_me(meta_node2_config);
                // Current test: Is the reconfigure_me the blocking method or is it something else?
                setup.preempt_request_send[0].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 }, x: 2, y: 0 });
                setup.preempt_request_send[1].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 1 }, x: 2, y: 0 });
                setup.preempt_request_send[2].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 2 }, x: 2, y: 0 });
                setup.preempt_request_send[3].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 3 }, x: 2, y: 0 });
            endaction 

            repeat(50) noAction();

            $display("Phase 9: Take re-issued address request, and put it into the fitting preemption table entry");
            action
                let request <- setup.meta_node1.public_output_handshakes[0].get_next_request_to_scheduler();
                // interconnect.put is indexed as [y][x]; height is 1, so y is always 0.
                setup.preempt_request_fwd_send[0].fifof.enq(tagged Tag_Request request.Tag_Request);
            endaction

            $display("Phase 10: Take address responses, and put them into the fitting output router");
            action
                let response <- setup.meta_node2.get_port_responses[0].get_port_response();
                $display("Got response from meta node 2: ", fshow(response));
                setup.meta_node1.public_output_handshakes[0].put_response(response);
            endaction
            
            $display("Phase 11: The connection should now be re-established.");
            repeat(128) noAction();

            $display("Phase 12: Closing the connection on the side of the sender");
            action 
                let _mn3 <- setup.meta_node1.reconfigure_me(meta_node3_config);
                // We should not need any invalidate calls here, since the connection is already established.
            endaction 

            repeat(50) noAction();

            $display("Phase 13: Send fillers back to first configuration");
            action 
                setup.preempt_request_send[0].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_MU }, pid: 0 }, x: 1, y: 0 });
                setup.preempt_request_send[1].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_MU }, pid: 1 }, x: 1, y: 0 });
                setup.preempt_request_send[2].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_MU }, pid: 2 }, x: 1, y: 0 });
                setup.preempt_request_send[3].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 2, compute_type: ComputeType_MU }, pid: 3 }, x: 1, y: 0 });
            endaction 

            repeat(50) noAction();

            $display("Phase 14: Re-apply the first configuration. Sending should continue");
            action 
                let _mn1 <- setup.meta_node1.reconfigure_me(meta_node1_config);

                setup.preempt_request_send[0].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }, x: 1, y: 0 });
                setup.preempt_request_send[1].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 1 }, x: 1, y: 0 });
                setup.preempt_request_send[2].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2 }, x: 1, y: 0 });
                setup.preempt_request_send[3].fifof.enq(tagged Tag_StartReading StartReading { request_id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 3 }, x: 1, y: 0 });
            endaction 

            
            $display("Phase 15: Take address requests, and put them into the fitting preemption table entry");
            action
                let request <- setup.meta_node1.public_output_handshakes[0].get_next_request_to_scheduler();
                // interconnect.put is indexed as [y][x]; height is 1, so y is always 0.

                // TODO: This should come from the scheduler into the preemption table scheduling port
                setup.preempt_request_fwd_send[0].fifof.enq(tagged Tag_Request request.Tag_Request);
            endaction

            $display("Phase 16: Take address responses, and put them into the fitting output router");
            action
                let response <- setup.meta_node2.get_port_responses[0].get_port_response();
                $display("Got response from meta node 2: ", fshow(response));
                setup.meta_node1.public_output_handshakes[0].put_response(response);
            endaction

            $display("Phase 17: The connection should now be established.");
            repeat(4096) noAction();
            
        endseq
    );
endmodule

module mkMultipleMetaNodesFSM_ReconfigureOnly (Test);
    MultipleMetaNodesSetupIfc setup <- mkMultipleMetaNodesSetup;

    ReconfigurableMETA_CHAIN_3_Config meta_node1_config = ReconfigurableMETA_CHAIN_3_Config {
        mu1: tagged Valid tagged Tag_Counter CounterConfig { output_idx: 0, max: 2 },
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        id: StreamID { id: 0, compute_type: ComputeType_MU },
        targets: replicate(tagged Valid GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 })
    };

    ReconfigurableMETA_CHAIN_3_Config meta_node2_config = ReconfigurableMETA_CHAIN_3_Config {
        mu1: tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 0 },
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        id: StreamID { id: 1, compute_type: ComputeType_MU },
        targets: replicate(tagged Invalid)
    };

    mkAutoFSM(
        seq
            while (!setup.preemption_table.is_initialized()) noAction();
            $display("ReconfigureOnly: reconfiguring both meta nodes, then finishing.");
            action
                let _mn1 <- setup.meta_node1.reconfigure_me(meta_node1_config);
                let _mn2 <- setup.meta_node2.reconfigure_me(meta_node2_config);
            endaction
            repeat (10) noAction;
            test_success();
        endseq
    );
endmodule



endpackage


