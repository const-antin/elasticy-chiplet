package DamHybridEdge;
import Vector::*;
import RWire::*;
import GetPut::*;
import CommitIfc::*;
import HybridVCTypes::*;
import HybridVCMesh::*;
import HybridVCRegisteredEdge::*;
import DamNodeProtocol::*;

interface DamEdgeReport;
    method Bit#(5) received;
    method Bit#(5) sent;
    method Bool active;
endinterface

module mkDamHybridEdgeAt#(Integer port, Integer ports, Integer base,
    HybridMeshEdge physical, RWire#(Bit#(2112)) frame)(DamEdgeReport);
    HybridRegisteredEdge link <- mkHybridRegisteredEdge(physical);
    Vector#(5,PulseWire) did_receive <- replicateM(mkPulseWire);
    Vector#(5,PulseWire) did_send <- replicateM(mkPulseWire);
    // The delayed local-active observation is conservative at drain; current
    // transfers are also reported separately in the node's status/ACK masks.
    Reg#(Bool) pending_rx <- mkReg(False);
    Reg#(Bool) pending_tx <- mkReg(False);

    Bit#(2112) command = fromMaybe(0,frame.wget);
    // Keep RX and TX idle observation in separate rules so RX ingress
    // (`queues.notEmpty < deliver.deq`) is not transitively ordered after
    // TX (`send_data < tx.idle`), which conflicts with bypass routers where
    // `mesh_in.put < mesh_out.dataout`.
    rule observe_rx_activity;
        pending_rx <= !link.rx_idle;
    endrule
    rule observe_tx_activity;
        pending_tx <= !link.tx_idle;
    endrule
    rule permissions(isValid(frame.wget));
        Bit#(4) mask = 0;
        for (Integer p=0; p<4; p=p+1) mask[p] = command[1088+base+p*ports+port];
        link.permissions(mask);
    endrule
    rule receive_data(isValid(frame.wget) && command[64+base+port] == 1);
        let bits <- node_input(fromInteger(base+port));
        link.data_in.put(unpack(truncate(bits)));
        did_receive[0].send;
    endrule
    rule send_data(isValid(frame.wget) && command[1088+base+port] == 1);
        let value = link.data_out.dataout;
        link.data_out.ack;
        node_output(fromInteger(base+port),zeroExtend(pack(value)));
        did_send[0].send;
    endrule
    for (Integer c=0; c<3; c=c+1) begin
        Integer lane = base+(c+1)*ports+port;
        rule receive_control(isValid(frame.wget) && command[64+lane] == 1);
            let bits <- node_input(fromInteger(lane));
            link.control_in[c].put(unpack(truncate(bits)));
            did_receive[c+1].send;
        endrule
        rule send_control(isValid(frame.wget) && command[1088+lane] == 1);
            let value = link.control_out[c].dataout;
            link.control_out[c].ack;
            node_output(fromInteger(lane),zeroExtend(pack(value)));
            did_send[c+1].send;
        endrule
    end
    Integer feedback_lane = base+4*ports+port;
    rule receive_feedback(isValid(frame.wget) && command[64+feedback_lane] == 1);
        let bits <- node_input(fromInteger(feedback_lane));
        link.feedback_in(truncate(bits));
        did_receive[4].send;
    endrule
    rule send_feedback(isValid(frame.wget) && link.feedback_out != 0);
        if (command[1088+feedback_lane] != 1) begin
            $display("FATAL DAM feedback lane unavailable port=%0d",port); $finish(1);
        end else begin
            node_output(fromInteger(feedback_lane),zeroExtend(link.feedback_out));
            did_send[4].send;
        end
    endrule
    method Bit#(5) received;
        Bit#(5) mask = 0;
        for (Integer p=0; p<5; p=p+1) mask[p] = pack(did_receive[p]);
        return mask;
    endmethod
    method Bit#(5) sent;
        Bit#(5) mask = 0;
        for (Integer p=0; p<5; p=p+1) mask[p] = pack(did_send[p]);
        return mask;
    endmethod
    method Bool active = pending_rx || pending_tx;
endmodule
module mkDamHybridEdge#(Integer port, HybridMeshEdge physical,
    RWire#(Bit#(2112)) frame)(DamEdgeReport);
    let adapter <- mkDamHybridEdgeAt(port,valueOf(DamEdgeCount),0,physical,frame);
    return adapter;
endmodule
endpackage
