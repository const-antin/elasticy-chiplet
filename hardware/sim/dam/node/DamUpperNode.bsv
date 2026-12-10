package DamUpperNode;
import Vector::*;
import RWire::*;
import Parameters::*;
import Types::*;
import Reconfigurable_Any::*;
import PackedTileSupport::*;
import DamNodeProtocol::*;
import DamHybridEdge::*;

// The physical upper router and COMM PSG, reused once per logical chiplet.
// Package links occupy the four ordinary sides; gateway is a separate port.
(* synthesize *)
module mkDamUpperNode(Empty);
    let upper <- mkCollectiveTile(Location{x:0,y:0});
    RWire#(Bit#(2112)) frame <- mkRWire;
    RWire#(Bit#(32)) snapshot <- mkRWire;
    Reg#(Bool) located <- mkReg(False);
    Reg#(Bit#(64)) cycle <- mkReg(0);
    PulseWire cfg_ack <- mkPulseWire;PulseWire start_ack <- mkPulseWire;
    PulseWire loc_ack <- mkPulseWire;PulseWire stats_ack <- mkPulseWire;
    Vector#(4,DamEdgeReport) edges=newVector;
    edges[0] <- mkDamHybridEdgeAt(0,4,0,upper.links.west,frame);
    edges[1] <- mkDamHybridEdgeAt(1,4,0,upper.links.east,frame);
    edges[2] <- mkDamHybridEdgeAt(2,4,0,upper.links.north,frame);
    edges[3] <- mkDamHybridEdgeAt(3,4,0,upper.links.south,frame);
    let gateway <- mkDamHybridEdgeAt(0,1,20,upper.local_mesh,frame);
    rule begin_cycle;
        let command <- damComposedBegin(1,1,0,0,5);frame.wset(command);
    endrule
    Bit#(8) opcode=truncate(fromMaybe(0,frame.wget));
    rule location(isValid(frame.wget) && opcode==4 && !located);
        let xy <- node_location;
        upper.set_location(Location{x:truncate(unpack(xy[31:0])),y:truncate(unpack(xy[63:32]))});
        located<=True;loc_ack.send;
    endrule
    rule configure(isValid(frame.wget) && opcode==1 && located);
        let bits <- node_config;AnyGroupConfig cfg=unpack(truncate(bits));
        case(cfg) matches
            tagged Tag_COMM .c: upper.write_config(c,c.ready);
            default: noAction;
        endcase
        cfg_ack.send;
    endrule
    rule start(isValid(frame.wget) && opcode==2 && located);
        upper.start;start_ack.send;
    endrule
    rule stats(isValid(frame.wget) && opcode==5);stats_ack.send;endrule
    rule status_snapshot;
        Bit#(32) status=0;status[0]=pack(located);status[1]=pack(upper.is_finished);
        Bool active=upper.traffic_active || gateway.active;
        for(Integer p=0;p<4;p=p+1) active=active || edges[p].active;
        status[2]=pack(active);snapshot.wset(status);
    endrule
    rule end_cycle(isValid(frame.wget) && isValid(snapshot.wget));
        Bit#(1024) rx=0;Bit#(1024) tx=0;
        for(Integer p=0;p<5;p=p+1) begin
            for(Integer e=0;e<4;e=e+1) begin
                rx[4*p+e]=edges[e].received[p];tx[4*p+e]=edges[e].sent[p];
            end
            rx[20+p]=gateway.received[p];tx[20+p]=gateway.sent[p];
        end
        Bit#(32) status=fromMaybe(0,snapshot.wget);
        status[3]=pack(cfg_ack);status[4]=pack(start_ack);
        status[5]=pack(loc_ack);status[6]=pack(stats_ack);
        if(rx!=0 || tx!=0)status[2]=1;
        node_end(cycle,status,rx,tx);cycle<=cycle+1;
    endrule
endmodule
endpackage
