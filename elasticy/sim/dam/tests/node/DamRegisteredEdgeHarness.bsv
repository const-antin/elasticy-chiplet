package DamRegisteredEdgeHarness;
import Vector::*;
import RWire::*;
import FIFOF::*;
import GetPut::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;
import HybridVCRouter::*;
import HybridVCControl::*;
import HybridVCRegisteredEdgeProbe::*;
import DamNodeProtocol::*;
import DamHybridEdge::*;

// Focused two-process edge test, not a whole GRID_N chiplet. Production lane
// layout and adapter feed actual data/control routers at runtime locations.
`ifndef EDGE_TARGET_X
`define EDGE_TARGET_X 5
`endif
`ifndef EDGE_DATA_COUNT
`define EDGE_DATA_COUNT 256
`endif
`ifndef EDGE_STALL_START
`define EDGE_STALL_START 80
`endif
`ifndef EDGE_STALL_END
`define EDGE_STALL_END 120
`endif
(* synthesize *)
module mkDamRegisteredEdgeHarness(Empty);
    HybridVCRouter router <- mkHybridVCRouter(Location{x:0,y:0});
    HybridControlRouter control <- mkHybridControlRouter(Location{x:0,y:0});
    RWire#(Bit#(2112)) frame <- mkRWire;
    Wire#(Bit#(3)) west_permissions <- mkDWire(0);
    Wire#(Bit#(3)) east_permissions <- mkDWire(0);
    DamEdgeReport west <- mkDamHybridEdge(0,probeEdge(router,control,2,west_permissions),frame);
    DamEdgeReport east <- mkDamHybridEdge(6,probeEdge(router,control,3,east_permissions),frame);
    Reg#(Bit#(64)) cycle <- mkReg(0);
    Reg#(Bool) source <- mkReg(False);
    Reg#(Bool) sink <- mkReg(False);
    Reg#(Bool) started <- mkReg(False);
    PulseWire located <- mkPulseWire;
    PulseWire start_ack <- mkPulseWire;
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) got <- mkReg(0);
    Reg#(Bit#(64)) first <- mkReg(0);
    Reg#(Bit#(64)) last <- mkReg(0);
    Vector#(3,Reg#(UInt#(32))) cs <- replicateM(mkReg(0));
    Vector#(3,Reg#(UInt#(32))) cg <- replicateM(mkReg(0));
    RWire#(Bit#(32)) status_snapshot <- mkRWire;
    rule begin_cycle;
        let command <- damBegin;
        frame.wset(command);
    endrule
    Bit#(2112) command = fromMaybe(0,frame.wget);
    rule locate(isValid(frame.wget) && command[31:0] == 4);
        let xy <- node_location;
        Location here = Location{x:unpack(truncate(xy[31:0])),y:unpack(truncate(xy[63:32]))};
        router.set_location(here); control.set_location(here);
        source <= xy[31:0] == 0;
        sink <= xy[31:0] == `EDGE_TARGET_X;
        located.send;
    endrule
    rule start(isValid(frame.wget) && command[31:0] == 2);
        started <= True; start_ack.send;
    endrule
    Bool paused = False;
`ifdef EDGE_STALL_DATA
    paused = cycle >= `EDGE_STALL_START && cycle < `EDGE_STALL_END;
`endif
    rule permissions;
        router.destination_ready(paused ? 0 : 4'b0001);
    endrule
    rule inject(started && source && sent < `EDGE_DATA_COUNT);
        HybridDataFlit f = unpack(0);
        f.key.source = Location{x:0,y:0}; f.key.target = Location{x:`EDGE_TARGET_X,y:0};
        f.vc = fromInteger(valueOf(HybridPrivateVCs));
        f.sequence_number = zeroExtend(sent); f.payload = zeroExtend(pack(sent));
        router.local_in[0].enq(f); sent <= sent+1;
    endrule
    rule receive_data(!paused);
        let f = router.local_out[0].dataout;
        if (f.sequence_number != zeroExtend(got) || f.payload != zeroExtend(pack(got))) begin
            $display("FATAL DAM edge data order"); $finish(1);
        end
        if (got == 0) first <= cycle;
        last <= cycle; got <= got+1; router.local_out[0].ack;
        $display("EDGE_DATA sequence=%0d cycle=%0d",got,cycle);
    endrule
    for (Integer c=0; c<3; c=c+1) begin
        rule control_permissions;
            control.planes[c].mesh_ready({east_permissions[c],west_permissions[c],2'b00});
            control.planes[c].local_ready(c != 0 || cycle >= 160 ? 5'b00001 : 0);
        endrule
        rule inject_control(started && source && cs[c] < 128);
            HybridControl f = unpack(0);
            f.tag = HGrant; f.key.source = Location{x:0,y:0};
            f.key.target = Location{x:`EDGE_TARGET_X,y:0}; f.target = Location{x:`EDGE_TARGET_X,y:0};
            f.count = zeroExtend(cs[c]);
            control.planes[c].local_in[0].enq(f); cs[c] <= cs[c]+1;
        endrule
        rule receive_control;
            let f = control.planes[c].local_out[0].dataout;
            if (f.count != zeroExtend(cg[c])) begin $display("FATAL DAM edge control order"); $finish(1); end
            control.planes[c].local_out[0].ack; cg[c] <= cg[c]+1;
            $display("EDGE_CONTROL class=%0d sequence=%0d cycle=%0d",c,cg[c],cycle);
        endrule
    end
    rule snapshot;
        Bool complete = source ? sent == `EDGE_DATA_COUNT : (!sink || got == `EDGE_DATA_COUNT);
        for (Integer c=0; c<3; c=c+1)
            complete = complete && (source ? cs[c] == 128 : (!sink || cg[c] == 128));
        Bit#(32) status = 1;
        status[1] = pack(started && complete);
        status[2] = pack(west.active || east.active);
        status_snapshot.wset(status);
    endrule
    rule end_cycle(isValid(frame.wget) && isValid(status_snapshot.wget));
        Bit#(1024) rx = 0; Bit#(1024) tx = 0;
        for (Integer p=0; p<5; p=p+1) begin
            rx[p*22] = west.received[p]; tx[p*22] = west.sent[p];
            rx[p*22+6] = east.received[p]; tx[p*22+6] = east.sent[p];
        end
        Bit#(32) status = fromMaybe(0,status_snapshot.wget);
        if (rx != 0 || tx != 0) status[2] = 1;
        if (located) status = 32;
        if (start_ack) status[4] = 1;
        status[6] = pack(command[31:0] == 5);
        node_end(cycle,status,rx,tx);
        cycle <= cycle+1;
    endrule
endmodule
endpackage
