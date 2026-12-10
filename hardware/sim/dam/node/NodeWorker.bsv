package NodeWorker;
`ifdef RAMULATOR_IO
`ifndef DAM_SPLIT_LOWER
`define DAM_LOCAL_RAMULATOR
`endif
`endif
import Vector::*;
import RWire::*;
import ConfigReg::*;
import Parameters::*;
import Types::*;
import InterconnectTypes::*;
import VCInterconnect::*;
import CommitIfc::*;
import ModernHeteroSystem::*;
import ModernHeteroSystemImports::*;
import Reconfigurable_Any::*;
import DamNodeProtocol::*;
import PMUTypes::*;
`ifdef DAM_SPLIT_LOWER
import NodeLayout::*;
import DamValueLane::*;
import AddressStream::*;
import GetPut::*;
import Connectable::*;
`endif
`ifdef DAM_LOCAL_RAMULATOR
import IOReadMemory::*;
`endif
import NeighborInterconnect::*;
`ifdef USE_CACHE_MEMORY
`ifndef CACHE_LOCAL_L2
import ClientServer::*;
import CacheTypes::*;
import CacheImports::*;
import CacheSeam::*;
`endif
`endif
`ifdef HYBRID_VC
import HybridVCTypes::*;
import DamHybridEdge::*;
`endif

interface LaneReport;
    method Bool received;
    method Bool sent;
endinterface

module mkNodeExternalLane#(Integer index, SendCommit#(t) source,
    function ActionValue#(Bool) put(t flit), RWire#(Bit#(2112)) frame)(LaneReport)
    provisos (Bits#(t, fw), Add#(fw, pad, WireBits));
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
    RWire#(Bit#(2112)) frame <- mkRWire;
`ifdef DAM_SPLIT_LOWER
    ModernHeteroSystem sys <- mkModernHeteroSystemWithSeams(0,0,frame);
`else
    ModernHeteroSystem sys <- mkModernHeteroSystem(0, 0);
`endif
`ifdef DAM_LOCAL_RAMULATOR
    IOReadMemory ioMemory <- mkIOReadMemory(sys.memory_requests,sys.memory_responses);
    Reg#(Bool) memoryStarted <- mkReg(False);
`endif
    RWire#(Bit#(32)) status_snapshot <- mkRWire;
    Reg#(Bit#(64)) cycle <- mkReg(0);
    PulseWire configured <- mkPulseWire;
    PulseWire started <- mkPulseWire;
    PulseWire located <- mkPulseWire;
    PulseWire statistics_printed <- mkPulseWire;
`ifdef HYBRID_VC
    Vector#(DamEdgeCount,DamEdgeReport) edges = newVector;
`else
    Vector#(DamLaneCount,LaneReport) lanes = newVector;
`endif
    Vector#(DamSpillLaneCount,LaneReport) spill_lanes = newVector;

    Integer w = valueOf(HETERO_IC_WIDTH);
    Integer h = valueOf(HETERO_IC_HEIGHT);
    Integer count = valueOf(DamLaneCount);
    Integer credits = 2 * (w + h);
    Integer spill_count = valueOf(DamSpillLaneCount);
    if (w > 64 || h > 64 || count + spill_count + valueOf(DamExtraLanes) > 1024)
        error("DAM node geometry exceeds the 64x64 coordinate/1024-lane capacity");
    if (spill_count > 0 && valueOf(SizeOf#(PMUNocMsg)) > valueOf(WireBits))
        error("PMU NoC payload exceeds the DAM lane envelope: raise DAM_SPILL_WIRE");
    if (spill_count > 0 && (valueOf(DamSpillWidth) != valueOf(NEIGHBOR_WIDTH)
                            || valueOf(DamSpillHeight) != valueOf(NEIGHBOR_HEIGHT)))
        error("DAM spill lanes must cover this node's neighbor grid");
`ifdef OFFCHIP_EXTERNAL_POOL
    // Wants and grants ride 8 spare bits each way; a node with more off-chip
    // clients than that uses the wide-credit lane (DAM_WIDE_CREDIT).
`ifndef DAM_WIDE_CREDIT
    if (valueOf(OFFCHIP_CREDIT_CLIENTS) > 8)
        error("OFFCHIP_EXTERNAL_POOL carries at most 8 off-chip clients per node");
`else
    if(valueOf(OFFCHIP_CREDIT_CLIENTS)>256 || valueOf(WireBits)<512)
        error("wide-credit node exceeds wide-credit ABI");
`ifdef DAM_PHASED_READS
    if (544 + 8*valueOf(NUM_IO) > valueOf(WireBits)) error("phase tags exceed credit lane width");
`endif
`endif
`endif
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
`ifdef OFFCHIP_EXTERNAL_POOL
    // One chip has one off-chip interface, but every DAM node used to own a
    // whole token bucket, so aggregate bandwidth scaled with the node count
    // (GH #49). The driver now arbitrates a single chip-wide pool: grants ride
    // the begin frame's reserved word, wants ride spare status bits, so no
    // extra round trip and no new BDPI entry points.
    rule offchip_apply_grants (isValid(frame.wget));
        Bit#(2112) cmd = fromMaybe(0, frame.wget);
`ifdef DAM_WIDE_CREDIT
        if(cmd[64+valueOf(DamCreditLane)]==1) begin
            let grants <- node_input(fromInteger(valueOf(DamCreditLane)));
            sys.offchip_grants(truncate(grants),truncate(grants>>256));
`ifdef DAM_PHASED_READS
            Vector#(NUM_IO, Bit#(8)) phases = newVector;
            for (Integer i=0; i<valueOf(NUM_IO); i=i+1) phases[i] = truncate(grants >> (544+8*i));
            sys.offchip_grant_phases(phases);
`endif
        end
`else
        sys.offchip_grants(extend(damOffchipReadGrants(cmd)), extend(damOffchipWriteGrants(cmd)));
`endif
    endrule
`endif
    rule set_location (isValid(frame.wget) && opcode == 4);
        let xy <- node_location;
        let corner <- node_corner;
        sys.set_topology(unpack(xy[31:0]), unpack(xy[63:32]),
            unpack(corner[31:0]), unpack(corner[63:32]));
        if (spill_count > 0) begin
            let spill <- node_spill_origin;
            sys.set_spill_origin(unpack(truncate(spill[15:0])), unpack(truncate(spill[31:16])), spill[35:32]);
        end
        located.send;
    endrule
    rule write_config (isValid(frame.wget) && opcode == 1);
        let cfg <- node_config;
        sys.write_config(unpack(truncate(cfg)));
        configured.send;
    endrule
    rule start (isValid(frame.wget) && opcode == 2);
`ifdef DAM_LOCAL_RAMULATOR
        if(!memoryStarted)begin
            let loc=sys.location;
            Bit#(32) chiplet=(zeroExtend(pack(loc.y))/fromInteger(valueOf(HETERO_IC_HEIGHT)))*fromInteger(valueOf(CHIPS_X))+
                             zeroExtend(pack(loc.x))/fromInteger(valueOf(HETERO_IC_WIDTH));
            ioMemory.configure(chiplet,`RAMULATOR_FABRIC_PERIOD_FS);memoryStarted<=True;
        end
`endif
        sys.start;
        started.send;
    endrule
    // The driver asks once, after collective completion, so the counters are final.
    rule print_final_stats (isValid(frame.wget) && opcode == 5);
        sys.print_all_pmu_stats;
`ifdef DAM_LOCAL_RAMULATOR
        ioMemory.finish;
`endif
        statistics_printed.send;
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

    // Spill planes follow every fabric lane, in SpillEdge field order; each
    // plane lists left, right, top, bottom ports like the fabric planes.
    Integer sw = valueOf(DamSpillWidth);
    Integer sh = valueOf(DamSpillHeight);
    Integer plane = valueOf(DamSpillPlaneLanes);
    module mkSpillEdgeLanes#(Integer port, SpillEdge edge_ports)(Vector#(7, LaneReport));
        Vector#(7, LaneReport) planes = newVector;
        planes[0] <- mkNodeExternalLane(count + port, edge_ports.noc.out, edge_ports.noc.try_put, frame);
        planes[1] <- mkNodeExternalLane(count + plane + port, edge_ports.req_space.out, edge_ports.req_space.try_put, frame);
        planes[2] <- mkNodeExternalLane(count + 2*plane + port, edge_ports.rsp_space.out, edge_ports.rsp_space.try_put, frame);
        planes[3] <- mkNodeExternalLane(count + 3*plane + port, edge_ports.dealloc.out, edge_ports.dealloc.try_put, frame);
        planes[4] <- mkNodeExternalLane(count + 4*plane + port, edge_ports.upd.out, edge_ports.upd.try_put, frame);
        planes[5] <- mkNodeExternalLane(count + 5*plane + port, edge_ports.req_data.out, edge_ports.req_data.try_put, frame);
        planes[6] <- mkNodeExternalLane(count + 6*plane + port, edge_ports.accum_ack.out, edge_ports.accum_ack.try_put, frame);
        return planes;
    endmodule
    function Vector#(DamSpillLaneCount, LaneReport) placeLanes(Vector#(DamSpillLaneCount, LaneReport) all,
                                                               Integer port, Vector#(7, LaneReport) planes);
        for (Integer i = 0; i < 7; i = i + 1)
            all[i*plane + port] = planes[i];
        return all;
    endfunction
    for (Integer y=0; y<sh; y=y+1) begin
        let left <- mkSpillEdgeLanes(y, sys.spill_edge_left[y]);
        let right <- mkSpillEdgeLanes(sh+y, sys.spill_edge_right[y]);
        spill_lanes = placeLanes(placeLanes(spill_lanes, y, left), sh+y, right);
    end
    for (Integer x=0; x<sw; x=x+1) begin
        let top <- mkSpillEdgeLanes(2*sh+x, sys.spill_edge_top[x]);
        let bottom <- mkSpillEdgeLanes(2*sh+sw+x, sys.spill_edge_bottom[x]);
        spill_lanes = placeLanes(placeLanes(spill_lanes, 2*sh+x, top), 2*sh+sw+x, bottom);
    end

    // Cache seam lanes follow every plane, spill included (DamCacheLaneBase,
    // which Design.cache_lane_base in designs/design.py must match): this
    // node's memory endpoints reach the chip-wide L2 across the seam.
    Vector#(DamExtraLanes, LaneReport) cache_lanes = newVector;
`ifdef USE_CACHE_MEMORY
`ifndef CACHE_LOCAL_L2
    CacheSeamNode seam <- mkCacheSeamNode(
        sys.pmu_toL2, valueOf(DamCacheLaneBase),
        valueOf(DamCacheLaneBase) + 1, frame);
    cache_lanes[0] =
        (interface LaneReport;
             method Bool received = False;
             method Bool sent     = seam.req_sent;
         endinterface);
    cache_lanes[1] =
        (interface LaneReport;
             method Bool received = seam.rsp_received;
             method Bool sent     = False;
         endinterface);
`endif
`endif

`ifdef DAM_SPLIT_LOWER
    Vector#(NUM_IO,DamValueOutput#(AddressRequest)) memory_requests=newVector;
    Vector#(NUM_IO,DamValueInput#(Tile)) memory_responses=newVector;
    for(Integer r=0;r<valueOf(NUM_IO);r=r+1) begin
        memory_requests[r] <- mkDamValueOutput(valueOf(DamMemoryLaneBase)+2*r,frame);
        memory_responses[r] <- mkDamValueInput(valueOf(DamMemoryLaneBase)+2*r+1,frame);
        mkConnection(sys.memory_requests[r],memory_requests[r].value);
        mkConnection(memory_responses[r].value,sys.memory_responses[r]);
    end
`ifdef DAM_SPLIT_GATEWAY
    let gateway <- mkDamHybridEdgeAt(0,1,valueOf(DamCacheLaneBase),sys.upper_gateway,frame);
`endif
`endif
`ifdef DAM_PARTITION_GATEWAY
    let partition_gateway <- mkDamHybridEdgeAt(0,1,valueOf(DamGatewayLaneBase),sys.upper_gateway,frame);
`endif
    // Read pre-cycle status independently of command acceptance PulseWires.
    // Otherwise start/set_location -> pulse -> end -> old-state read creates
    // a scheduling cycle through the ordinary registers changed by the command.
    rule snapshot_status;
        Bit#(32) status = 0;
        status[0] = pack(sys.is_initialized);
        status[1] = pack(sys.is_finished);
        status[2] = pack(sys.is_any_active);
`ifdef DAM_LOCAL_RAMULATOR
        status[1] = status[1] & pack(ioMemory.idle);
        status[2] = status[2] | pack(!ioMemory.idle);
`endif
`ifdef HYBRID_VC
        for (Integer i=0; i<credits; i=i+1)
            status[2] = status[2] | pack(edges[i].active);
`ifdef DAM_PARTITION_GATEWAY
        status[2] = status[2] | pack(partition_gateway.active);
`endif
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
        for (Integer i=0; i<spill_count; i=i+1) begin
            rx[count+i] = pack(spill_lanes[i].received);
            tx[count+i] = pack(spill_lanes[i].sent);
        end
`ifndef DAM_SPLIT_LOWER
        for (Integer i=0; i<valueOf(DamCacheLanes); i=i+1) begin
            rx[valueOf(DamCacheLaneBase)+i] = pack(cache_lanes[i].received);
            tx[valueOf(DamCacheLaneBase)+i] = pack(cache_lanes[i].sent);
        end
`ifdef DAM_PARTITION_GATEWAY
        for (Integer p=0; p<5; p=p+1) begin
            rx[valueOf(DamGatewayLaneBase)+p] = partition_gateway.received[p];
            tx[valueOf(DamGatewayLaneBase)+p] = partition_gateway.sent[p];
        end
`endif
`else
        rx=rx | sys.seam_received;tx=tx | sys.seam_sent;
        for(Integer r=0;r<valueOf(NUM_IO);r=r+1) begin
            tx[valueOf(DamMemoryLaneBase)+2*r]=pack(memory_requests[r].sent);
            rx[valueOf(DamMemoryLaneBase)+2*r+1]=pack(memory_responses[r].accepted);
        end
`ifdef DAM_SPLIT_GATEWAY
        for(Integer p=0;p<5;p=p+1) begin
            rx[valueOf(DamCacheLaneBase)+p]=gateway.received[p];
            tx[valueOf(DamCacheLaneBase)+p]=gateway.sent[p];
        end
`endif
`endif
        Bit#(32) status = fromMaybe(0, status_snapshot.wget);
        if (rx != 0 || tx != 0) status[2] = 1;
`ifdef OFFCHIP_EXTERNAL_POOL
        // Same want registers the local hub sampled, so the driver arbitrates
        // on exactly the signal the in-node arbiter used to see.
`ifdef DAM_WIDE_CREDIT
        Bit#(2112) cmd=fromMaybe(0,frame.wget);
        rx[valueOf(DamCreditLane)]=cmd[64+valueOf(DamCreditLane)];
        if(cmd[1088+valueOf(DamCreditLane)]==1) begin
            Bit#(256) readWants = zeroExtend(sys.offchip_read_wants);
            Bit#(256) writeWants = zeroExtend(sys.offchip_write_wants);
            Bit#(512) wants = {writeWants, readWants};
            Bit#(WireBits) packet = zeroExtend(wants);
`ifdef DAM_PHASED_READS
            Bit#(32) header = 32'h52500000 | fromInteger(valueOf(NUM_IO));
            packet = packet | (zeroExtend(header) << 512);
            let phases = sys.offchip_read_phases;
            for (Integer i=0; i<valueOf(NUM_IO); i=i+1)
                packet = packet | (zeroExtend(phases[i]) << (544+8*i));
`endif
            node_output(fromInteger(valueOf(DamCreditLane)),packet);
            tx[valueOf(DamCreditLane)]=1;
        end
`else
        status[15:8]  = truncate(sys.offchip_read_wants);
        status[23:16] = truncate(sys.offchip_write_wants);
`endif
`endif
        status[3] = pack(configured);
        status[4] = pack(started);
        status[5] = pack(located);
        status[6] = pack(statistics_printed);
        node_end(cycle, status, rx, tx);
        cycle <= cycle + 1;
    endrule
endmodule
endpackage
