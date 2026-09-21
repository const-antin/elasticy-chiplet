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

// BSC 2025.07 requires literal widths in wide BDPI declarations. Check these
// against the actual types below so a hardware ABI change fails at build time.
typedef 1086 WireBits;
`ifndef DAM_CONFIG_BITS
`define DAM_CONFIG_BITS 8192
`endif
typedef `DAM_CONFIG_BITS ConfigBits;

import "BDPI" function ActionValue#(Bit#(64)) node_location();
import "BDPI" function ActionValue#(Bit#(64)) node_corner();
import "BDPI" function ActionValue#(Bit#(2112)) node_begin(
    Bit#(32) dataWords, Bit#(32) configWords, Bit#(32) width, Bit#(32) height);
import "BDPI" function ActionValue#(Bit#(WireBits)) node_input(Bit#(32) lane);
import "BDPI" function Action node_output(Bit#(32) lane, Bit#(WireBits) data);
import "BDPI" function ActionValue#(Bit#(ConfigBits)) node_config();
import "BDPI" function Action node_end(Bit#(64) cycle, Bit#(32) status,
    Bit#(1024) received, Bit#(1024) sent);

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
    Vector#(TMul#(4, TAdd#(HETERO_IC_WIDTH, HETERO_IC_HEIGHT)), LaneReport) lanes = newVector;

    Integer w = valueOf(HETERO_IC_WIDTH);
    Integer h = valueOf(HETERO_IC_HEIGHT);
    Integer count = 4 * (w + h);
    Integer credits = 2 * (w + h);
    if (w > 64 || h > 64 || count > 1024)
        error("DAM node geometry exceeds the 64x64 coordinate/1024-lane capacity");
`ifdef OFFCHIP_EXTERNAL_POOL
    // Wants and grants ride 8 spare bits each way; a node with more off-chip
    // clients than that would silently lose them.
    if (valueOf(OFFCHIP_CREDIT_CLIENTS) > 8)
        error("OFFCHIP_EXTERNAL_POOL carries at most 8 off-chip clients per node");
`endif
    if (valueOf(SizeOf#(VCDataFlit)) > valueOf(WireBits) ||
        valueOf(SizeOf#(AnyGroupConfig)) > valueOf(ConfigBits))
        error("Hardware payload widths changed: update the checked BDPI ABI widths");

    rule begin_cycle;
        let command <- node_begin(fromInteger((valueOf(WireBits)+31)/32),
            fromInteger((valueOf(ConfigBits)+31)/32),
            fromInteger(valueOf(HETERO_IC_WIDTH)), fromInteger(valueOf(HETERO_IC_HEIGHT)));
        frame.wset(command);
    endrule
    Bit#(8) opcode = truncate(fromMaybe(0, frame.wget));
`ifdef OFFCHIP_EXTERNAL_POOL
    // One chip has one off-chip interface, but every DAM node used to own a
    // whole token bucket, so aggregate bandwidth scaled with the node count
    // (GH #49). The driver now arbitrates a single chip-wide pool: grants ride
    // the begin frame's reserved word, wants ride spare status bits, so no
    // extra round trip and no new BDPI entry points.
    rule offchip_apply_grants (isValid(frame.wget));
        Bit#(2112) cmd = fromMaybe(0, frame.wget);
        sys.offchip_grants(extend(cmd[39:32]), extend(cmd[47:40]));
    endrule
`endif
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
        lanes[y] <- mkNodeExternalLane(y, sys.data_edge_left[y].out_0, sys.data_edge_left[y].try_put_a, frame);
        lanes[h+y] <- mkNodeExternalLane(h+y, sys.data_edge_right[y].out_0, sys.data_edge_right[y].try_put_a, frame);
        lanes[credits+y] <- mkNodeExternalLane(credits+y, sys.credit_edge_left[y].out_0, sys.credit_edge_left[y].try_put_a, frame);
        lanes[credits+h+y] <- mkNodeExternalLane(credits+h+y, sys.credit_edge_right[y].out_0, sys.credit_edge_right[y].try_put_a, frame);
    end

    for (Integer x=0; x<w; x=x+1) begin
        lanes[2*h+x] <- mkNodeExternalLane(2*h+x, sys.data_edge_top[x].out_0, sys.data_edge_top[x].try_put_a, frame);
        lanes[2*h+w+x] <- mkNodeExternalLane(2*h+w+x, sys.data_edge_bottom[x].out_0, sys.data_edge_bottom[x].try_put_a, frame);
        lanes[credits+2*h+x] <- mkNodeExternalLane(credits+2*h+x, sys.credit_edge_top[x].out_0, sys.credit_edge_top[x].try_put_a, frame);
        lanes[credits+2*h+w+x] <- mkNodeExternalLane(credits+2*h+w+x, sys.credit_edge_bottom[x].out_0, sys.credit_edge_bottom[x].try_put_a, frame);
    end

    // Read pre-cycle status independently of command acceptance PulseWires.
    // Otherwise start/set_location -> pulse -> end -> old-state read creates
    // a scheduling cycle through the ordinary registers changed by the command.
    rule snapshot_status;
        Bit#(32) status = 0;
        status[0] = pack(sys.is_initialized);
        status[1] = pack(sys.is_finished);
        status[2] = pack(sys.is_any_active);
        status_snapshot.wset(status);
    endrule

    rule end_cycle (isValid(frame.wget) && isValid(status_snapshot.wget));
        Bit#(1024) rx=0; Bit#(1024) tx=0;
        for (Integer i=0; i<count; i=i+1) begin
            rx[i] = pack(lanes[i].received);
            tx[i] = pack(lanes[i].sent);
        end
        Bit#(32) status = fromMaybe(0, status_snapshot.wget);
`ifdef OFFCHIP_EXTERNAL_POOL
        // Same want registers the local hub sampled, so the driver arbitrates
        // on exactly the signal the in-node arbiter used to see.
        status[15:8]  = truncate(sys.offchip_read_wants);
        status[23:16] = truncate(sys.offchip_write_wants);
`endif
        status[3] = pack(configured);
        status[4] = pack(started);
        status[5] = pack(located);
        node_end(cycle, status, rx, tx);
        cycle <= cycle + 1;
    endrule
endmodule
endpackage
