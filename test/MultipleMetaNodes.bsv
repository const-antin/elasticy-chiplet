import Types::*;
import Parameters::*;
import Interconnect::*;
import FIFONto1::*;
import SerDesInstruction::*;
import Reconfigurable_Any::*;
import StmtFSM::*;
import NewHandshake::*;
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
import NewHandshake::*;
import MultipleMetaNodes_Imports::*;

// This test verifies that using two meta
// nodes and reconfiguring them correctly opens and closes 
// the channels between them. 

// That is: 
// - A node closes its output channels when it is reconfigured
// - A node waits for its input channels to be closed before it sends its divider for preemption
// - A node whos source is closed, also sets its input to the waiting state
// - ... and afterwards, the connection can be reopened.

// Setup: 
// 1. META NODE <-> Interconnect Emulation <-> META NODE

module mkMultipleMetaNodesTest(Empty);
    let preemption_table <- mkMultipleMetaNodesPreemptionTable;

    ////// Meta Nodes //////
    let meta_node1 <- mkReconfigurableMETA_CHAIN_3(Location { x: 1, y: 0 });
    let meta_node2 <- mkReconfigurableMETA_CHAIN_3(Location { x: 2, y: 0 });

    ////// Interconnects //////
    let interconnects <- mkMultipleMetaNodesInterconnects;
    Vector#(NUM_PORTS, InterconnectIfc#(TAdd#(IC_WIDTH, 1), 1)) interconnect = interconnects.interconnect;

    
    ////// Output routers //////
    Vector#(TSub#(IC_WIDTH, 1), Vector#(NUM_PORTS, OutputHandshake_IFC)) output_routers <- replicateM(replicateM(mkOutputHandshake(Location { x: 0, y: 0 })));
    for (Integer i = 0; i < valueOf(IC_WIDTH)-1; i = i + 1) begin
        for (Integer j = 0; j < valueOf(NUM_PORTS); j = j + 1) begin
            output_routers[i][j] <- mkOutputHandshake(Location { x: fromInteger(i+1), y: fromInteger(0) });
        end
    end

    ////// Connections of Router/Unit to Interconnect //////
    // Preemption Table, Meta Nodes <-> Output Routers
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
       mkConnection(meta_node1.sends[i], output_routers[0][i].rcv);
       mkConnection(meta_node2.sends[i], output_routers[1][i].rcv);
    end

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        mkConnection(preemption_table.from_preempt[i], interconnect[i].put[0][0]);
    end

    // Output Routers -> Interconnect
    for (Integer i = 1; i < valueOf(IC_WIDTH); i = i + 1) begin
        for (Integer j = 0; j < valueOf(NUM_PORTS); j = j + 1) begin
            // interconnect.put is indexed as [y][x]; height is 1, so y is always 0.
            // x=0 is reserved for the preemption table, so output routers start at x=1.
            mkConnection(output_routers[i-1][j].snd, interconnect[j].put[0][i]);
        end
    end

    // Interconnect -> Preemption Table
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        mkConnection(interconnect[i].get[0][0], preemption_table.into_preempt[i]);
    end

    // Interconnect -> Meta Nodes 
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        // interconnect.get is indexed as [y][x]; height is 1, so y is always 0.
        mkConnection(interconnect[i].get[0][1], meta_node1.recvs[i]);
        mkConnection(interconnect[i].get[0][2], meta_node2.recvs[i]);
    end

    // Still missing: 
    // - Call on reconfigure on output unit, and on meta nodes
    // - drain on unblock_token_out for meta nodes
    // - get_port_responses for meta nodes
    // - put_port_responses for output routers
    // - preempt_request for preemption table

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

    // Preemption Table Input FIFO adapter
    Vector#(NUM_PORTS, FIFOFToSendCommit#(Tuple3#(XLoc, YLoc, GlobalPortID))) preempt_request_send <- replicateM(mkFIFOFToSendCommit);
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        mkConnection(preempt_request_send[i].send, preemption_table.preempt_request[i]);
    end

    mkAutoFSM (
        seq 
            while (!preemption_table.is_initialized()) noAction();
            
            $display("Phase 1: Reconfigure meta nodes");
            action 
                let x <- meta_node1.reconfigure_me(meta_node1_config);
                let y <- meta_node2.reconfigure_me(meta_node2_config);
                // TODO: Also reconfigure output routers
            endaction 

            $display("Phase 2: Send dividers to meta node 1 to kick off counter");
            action 
                preempt_request_send[0].fifof.enq(tuple3(1, 0, GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }));
                preempt_request_send[1].fifof.enq(tuple3(1, 0, GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 1 }));
                preempt_request_send[2].fifof.enq(tuple3(1, 0, GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2 }));
                preempt_request_send[3].fifof.enq(tuple3(1, 0, GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 3 }));
            endaction 

            $display("Phase 3: Send dividers to meta node 2 to kick off printer");
            action 
                preempt_request_send[0].fifof.enq(tuple3(2, 0, GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 }));
                preempt_request_send[1].fifof.enq(tuple3(2, 0, GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 1 }));
                preempt_request_send[2].fifof.enq(tuple3(2, 0, GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 2 }));
                preempt_request_send[3].fifof.enq(tuple3(2, 0, GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 3 }));
            endaction 

            $display("Phase 4: Take address requests, and put them into the fitting preemption table entry");
            action 
                let request <- output_routers[0][0].get_next_request_to_scheduler();
                // interconnect.put is indexed as [y][x]; height is 1, so y is always 0.
                interconnect[0].put[0][3].put(DataWithTarget { data: ChannelMessage { body: tagged Tag_Request, id: request.Tag_Request }, x: 0, y: 0 });
            endaction 

            $display("Phase 5: Take address responses, and put them into the fitting output router");
            action 
                let response <- meta_node2.get_port_responses[0].get_port_response();
                $display("Got response from meta node 2: ", fshow(response));
                output_routers[0][0].put_response(response);
            endaction 
            
            $display("Phase 6: The connection should now be established.");
            while (True) noAction();
        endseq 
    );

endmodule 