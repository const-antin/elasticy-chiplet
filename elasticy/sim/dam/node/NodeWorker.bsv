package NodeWorker;
import Vector::*;
import RWire::*;
import Parameters::*;
import Types::*;
import InterconnectTypes::*;
import VCInterconnect::*;
import CommitIfc::*;
import ModernHeteroSystem::*;
import ModernHeteroSystemImports::*;
import Reconfigurable_Any::*;
import DamNodeProtocol::*;
`ifdef HYBRID_VC
import HybridVCTypes::*;
import DamHybridEdge::*;
`endif

interface LaneReport;
    method Bool received;
    method Bool sent;
endinterface

module mkNodeExternalLane#(Integer index, SendCommit#(VCFlit#(t)) source,
    function ActionValue#(Bool) put(VCFlit#(t) flit), RWire#(Bit#(2112)) frame)(LaneReport)
    provisos (Bits#(t, tw), Bits#(VCFlit#(t), fw), Add#(fw, pad, WireBits));
    PulseWire didReceive <- mkPulseWire;
    PulseWire didSend <- mkPulseWire;
    Bit#(2112) command = fromMaybe(0, frame.wget);

    // Each lane has its own rule/implicit method guards. One blocked lane must
    // not suppress either the socket exchange or another lane's transfer.
    rule receive (isValid(frame.wget) && command[64 + index] == 1);
        let bits <- node_input(fromInteger(index));
        let accepted <- put(unpack(truncate(bits)));
        if (accepted) didReceive.send;
    endrule
    rule send (isValid(frame.wget) && command[1088 + index] == 1);
        let value = source.dataout;
        source.ack;
        node_output(fromInteger(index), zeroExtend(pack(value)));
        didSend.send;
    endrule
    method Bool received = didReceive;
    method Bool sent = didSend;
endmodule

(* synthesize *)
module mkDamNode(Empty);
    // Every instance uses the same static constructor. Runtime location is an
    // explicit hardware transaction before instruction loading and start.
    ModernHeteroSystem sys <- mkModernHeteroSystem(0, 0);
    RWire#(Bit#(2112)) frame <- mkRWire;
    RWire#(Bit#(32)) status_snapshot <- mkRWire;
    Reg#(Bit#(64)) cycle <- mkReg(0);
    PulseWire configured <- mkPulseWire;
    PulseWire started <- mkPulseWire;
    PulseWire located <- mkPulseWire;
`ifdef HYBRID_VC
    Vector#(DamEdgeCount,DamEdgeReport) edges = newVector;
`else
    Vector#(DamLaneCount,LaneReport) lanes = newVector;
`endif

    Integer w = valueOf(HETERO_IC_WIDTH);
    Integer h = valueOf(HETERO_IC_HEIGHT);
    Integer count = valueOf(DamLaneCount);
    Integer credits = 2 * (w + h);
    if (w > 64 || h > 64 || count > 1024)
        error("DAM node geometry exceeds the 64x64 coordinate/1024-lane capacity");
    if (valueOf(SizeOf#(VCDataFlit)) > valueOf(WireBits) ||
        valueOf(SizeOf#(AnyGroupConfig)) > valueOf(ConfigBits))
        error("Hardware payload widths changed: update the checked BDPI ABI widths");
`ifdef HYBRID_VC
    if (valueOf(SizeOf#(HybridDataFlit)) > valueOf(WireBits) ||
        valueOf(SizeOf#(HybridControl)) > valueOf(WireBits))
        error("Hybrid payload exceeds checked BDPI envelope");
`endif

    rule begin_cycle;
        let command <- damBegin;
        frame.wset(command);
    endrule
    Bit#(8) opcode = truncate(fromMaybe(0, frame.wget));
    rule set_location (isValid(frame.wget) && opcode == 4);
        let xy <- node_location;
        let corner <- node_corner;
        sys.set_topology(unpack(xy[31:0]), unpack(xy[63:32]),
            unpack(corner[31:0]), unpack(corner[63:32]));
        located.send;
    endrule
    rule write_config (isValid(frame.wget) && opcode == 1);
        let cfg <- node_config;
        sys.write_config(unpack(truncate(cfg)));
        configured.send;
    endrule
    rule start (isValid(frame.wget) && opcode == 2);
        sys.start;
        started.send;
    endrule

    for (Integer y=0; y<h; y=y+1) begin
`ifdef HYBRID_VC
        edges[y] <- mkDamHybridEdge(y,sys.hybrid_edge_left[y],frame);
        edges[h+y] <- mkDamHybridEdge(h+y,sys.hybrid_edge_right[y],frame);
`else
        lanes[y] <- mkNodeExternalLane(y, sys.data_edge_left[y].out_0, sys.data_edge_left[y].try_put_a, frame);
        lanes[h+y] <- mkNodeExternalLane(h+y, sys.data_edge_right[y].out_0, sys.data_edge_right[y].try_put_a, frame);
        lanes[credits+y] <- mkNodeExternalLane(credits+y, sys.credit_edge_left[y].out_0, sys.credit_edge_left[y].try_put_a, frame);
        lanes[credits+h+y] <- mkNodeExternalLane(credits+h+y, sys.credit_edge_right[y].out_0, sys.credit_edge_right[y].try_put_a, frame);
`endif
    end

    for (Integer x=0; x<w; x=x+1) begin
`ifdef HYBRID_VC
        edges[2*h+x] <- mkDamHybridEdge(2*h+x,sys.hybrid_edge_top[x],frame);
        edges[2*h+w+x] <- mkDamHybridEdge(2*h+w+x,sys.hybrid_edge_bottom[x],frame);
`else
        lanes[2*h+x] <- mkNodeExternalLane(2*h+x, sys.data_edge_top[x].out_0, sys.data_edge_top[x].try_put_a, frame);
        lanes[2*h+w+x] <- mkNodeExternalLane(2*h+w+x, sys.data_edge_bottom[x].out_0, sys.data_edge_bottom[x].try_put_a, frame);
        lanes[credits+2*h+x] <- mkNodeExternalLane(credits+2*h+x, sys.credit_edge_top[x].out_0, sys.credit_edge_top[x].try_put_a, frame);
        lanes[credits+2*h+w+x] <- mkNodeExternalLane(credits+2*h+w+x, sys.credit_edge_bottom[x].out_0, sys.credit_edge_bottom[x].try_put_a, frame);
`endif
    end

    // Read pre-cycle status independently of command acceptance PulseWires.
    // Otherwise start/set_location -> pulse -> end -> old-state read creates
    // a scheduling cycle through the ordinary registers changed by the command.
    rule snapshot_status;
        Bit#(32) status = 0;
        status[0] = pack(sys.is_initialized);
        status[1] = pack(sys.is_finished);
        status[2] = pack(sys.is_any_active);
`ifdef HYBRID_VC
        for (Integer i=0; i<credits; i=i+1)
            status[2] = status[2] | pack(edges[i].active);
`endif
        status_snapshot.wset(status);
    endrule

    rule end_cycle (isValid(frame.wget) && isValid(status_snapshot.wget));
        Bit#(1024) rx=0; Bit#(1024) tx=0;
`ifdef HYBRID_VC
        for (Integer i=0; i<credits; i=i+1)
            for (Integer p=0; p<5; p=p+1) begin
                rx[p*credits+i] = edges[i].received[p];
                tx[p*credits+i] = edges[i].sent[p];
            end
`else
        for (Integer i=0; i<count; i=i+1) begin
            rx[i] = pack(lanes[i].received);
            tx[i] = pack(lanes[i].sent);
        end
`endif
        Bit#(32) status = fromMaybe(0, status_snapshot.wget);
        if (rx != 0 || tx != 0) status[2] = 1;
        status[3] = pack(configured);
        status[4] = pack(started);
        status[5] = pack(located);
        node_end(cycle, status, rx, tx);
        cycle <= cycle + 1;
    endrule
endmodule
endpackage
