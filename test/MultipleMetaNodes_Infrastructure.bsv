package MultipleMetaNodes_Infrastructure;

import Types::*;
import Parameters::*;
import Interconnect::*;
import SerDesInstruction::*;
import Reconfigurable_Any::*;
import HandshakeTypes::*;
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

import MultipleMetaNodes_Imports::*;

// Infrastructure-only setup for the MultipleMetaNodes tests:
// META NODE <-> Interconnect Emulation <-> META NODE

interface MultipleMetaNodesSetupIfc;
    interface ReconfigurableMETA_CHAIN_3 meta_node1;
    interface ReconfigurableMETA_CHAIN_3 meta_node2;
    interface Vector#(NUM_PORTS, InterconnectIfc#(TAdd#(IC_WIDTH, 1), 1)) interconnect;
    interface Vector#(TSub#(IC_WIDTH, 1), Vector#(NUM_PORTS, OutputHandshake_IFC)) output_routers;
    interface TestMultiPortPreemptionTable_IFC preemption_table;
    interface Vector#(NUM_PORTS, FIFOFToSendCommit#(Tuple3#(XLoc, YLoc, GlobalPortID))) preempt_request_send;
endinterface

module mkMultipleMetaNodesSetup(MultipleMetaNodesSetupIfc);
    let preemption_table_inst <- mkMultipleMetaNodesPreemptionTable;

    ////// Meta Nodes //////
    let meta_node1_inst <- mkReconfigurableMETA_CHAIN_3(Location { x: 1, y: 0 });
    let meta_node2_inst <- mkReconfigurableMETA_CHAIN_3(Location { x: 2, y: 0 });

    ////// Interconnects //////
    let interconnects <- mkMultipleMetaNodesInterconnects;
    Vector#(NUM_PORTS, InterconnectIfc#(TAdd#(IC_WIDTH, 1), 1)) interconnect_inst = interconnects.interconnect;

    ////// Output routers //////
    Vector#(TSub#(IC_WIDTH, 1), Vector#(NUM_PORTS, OutputHandshake_IFC)) output_routers_inst <- replicateM(replicateM(mkOutputHandshake(Location { x: 0, y: 0 })));
    for (Integer i = 0; i < valueOf(IC_WIDTH) - 1; i = i + 1) begin
        for (Integer j = 0; j < valueOf(NUM_PORTS); j = j + 1) begin
            output_routers_inst[i][j] <- mkOutputHandshake(Location { x: fromInteger(i + 1), y: fromInteger(0) });
        end
    end

    ////// Connections of Router/Unit to Interconnect //////
    // Meta Nodes <-> Output Routers
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        mkConnection(meta_node1_inst.sends[i], output_routers_inst[0][i].rcv);
        mkConnection(meta_node2_inst.sends[i], output_routers_inst[1][i].rcv);
    end

    // Preemption Table <-> Interconnect
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        mkConnection(preemption_table_inst.from_preempt[i], interconnect_inst[i].put[0][0]);
        mkConnection(interconnect_inst[i].get[0][0], preemption_table_inst.into_preempt[i]);
    end

    // Output Routers -> Interconnect
    for (Integer i = 1; i < valueOf(IC_WIDTH); i = i + 1) begin
        for (Integer j = 0; j < valueOf(NUM_PORTS); j = j + 1) begin
            // interconnect.put is indexed as [y][x]; height is 1, so y is always 0.
            // x=0 is reserved for the preemption table, so output routers start at x=1.
            mkConnection(output_routers_inst[i - 1][j].snd, interconnect_inst[j].put[0][i]);
        end
    end

    // Interconnect -> Meta Nodes
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        // interconnect.get is indexed as [y][x]; height is 1, so y is always 0.
        mkConnection(interconnect_inst[i].get[0][1], meta_node1_inst.recvs[i]);
        mkConnection(interconnect_inst[i].get[0][2], meta_node2_inst.recvs[i]);
    end

    // Preemption Table Input FIFO adapter
    Vector#(NUM_PORTS, FIFOFToSendCommit#(Tuple3#(XLoc, YLoc, GlobalPortID))) preempt_request_send_inst <- replicateM(mkFIFOFToSendCommit);
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        mkConnection(preempt_request_send_inst[i].send, preemption_table_inst.preempt_request[i]);
    end

    interface meta_node1 = meta_node1_inst;
    interface meta_node2 = meta_node2_inst;
    interface interconnect = interconnect_inst;
    interface output_routers = output_routers_inst;
    interface preemption_table = preemption_table_inst;
    interface preempt_request_send = preempt_request_send_inst;
endmodule

endpackage


