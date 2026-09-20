package HybridVCRegisteredEdgeProbe;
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
import HybridVCMesh::*;
import HybridVCRegisteredEdge::*;

// Real routers and control queues; only the physical one-cycle transport is
// modeled by registers. Lost/misclassified feedback or missing credit gating
// causes an ordering, overflow, rate, or completion failure here.
function HybridMeshEdge probeEdge(HybridVCRouter data, HybridControlRouter control,
    Integer direction, Wire#(Bit#(3)) permissions);
    Vector#(3,FIFOF#(HybridControl)) ci = newVector;
    Vector#(3,SendCommit#(HybridControl)) co = newVector;
    for (Integer c=0; c<3; c=c+1) begin
        ci[c] = control.planes[c].mesh_in[direction];
        co[c] = control.planes[c].mesh_out[direction];
    end
    return interface HybridMeshEdge;
        interface data_in = data.mesh_in[direction];
        interface data_out = data.mesh_out[direction];
        interface Put data_permissions;
            method Action put(Bit#(HybridDataVCs) value);
                data.downstream_ready(direction == 3 ? HEast : HWest, value);
            endmethod
        endinterface
        interface control_in = ci;
        interface control_out = co;
        interface Put control_permissions;
            method Action put(Bit#(3) value); permissions <= value; endmethod
        endinterface
        method Bit#(3) control_returned;
            Bit#(3) mask = 0;
            for (Integer c=0; c<3; c=c+1) mask[c] = control.planes[c].mesh_returned[direction];
            return mask;
        endmethod
    endinterface;
endfunction

module mkHybridVCRegisteredEdgeProbe(Empty);
    Location a = Location{x:1,y:1};
    Location b = Location{x:2,y:1};
    HybridVCRouter ar <- mkHybridVCRouter(a);
    HybridVCRouter br <- mkHybridVCRouter(b);
    HybridControlRouter ac <- mkHybridControlRouter(a);
    HybridControlRouter bc <- mkHybridControlRouter(b);
    Wire#(Bit#(3)) ap <- mkDWire(0);
    Wire#(Bit#(3)) bp <- mkDWire(0);
    HybridRegisteredEdge ae <- mkHybridRegisteredEdge(probeEdge(ar,ac,3,ap));
    HybridRegisteredEdge be <- mkHybridRegisteredEdge(probeEdge(br,bc,2,bp));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) got <- mkReg(0);
    Reg#(UInt#(32)) first <- mkReg(0);
    Reg#(UInt#(32)) last <- mkReg(0);
    Vector#(3,Reg#(UInt#(32))) cs <- replicateM(mkReg(0));
    Vector#(3,Reg#(UInt#(32))) cg <- replicateM(mkReg(0));
    Reg#(Maybe#(HybridDataFlit)) fd <- mkReg(tagged Invalid);
    Wire#(Maybe#(HybridDataFlit)) nd <- mkDWire(tagged Invalid);
    Vector#(3,Reg#(Maybe#(HybridControl))) fc <- replicateM(mkReg(tagged Invalid));
    Vector#(3,Wire#(Maybe#(HybridControl))) nc <- replicateM(mkDWire(tagged Invalid));
    Reg#(Bit#(TAdd#(HybridDataVCs,3))) af <- mkReg(0);
    Reg#(Bit#(TAdd#(HybridDataVCs,3))) bf <- mkReg(0);
    Reg#(Bool) adapters_idle <- mkReg(False);
    rule observe_idle;
        adapters_idle <= ae.idle && be.idle;
    endrule
    rule tick;
        cycle <= cycle + 1;
        if (cycle > 700) begin $display("FAIL registered edge timeout"); $finish(1); end
    endrule
    rule permissions;
        ae.permissions(4'b1111);
        be.permissions(4'b1111);
        br.destination_ready(4'b0001);
    endrule
    rule receive_feedback;
        ae.feedback_in(bf); be.feedback_in(af);
    endrule
    rule register_feedback;
        af <= ae.feedback_out; bf <= be.feedback_out;
    endrule
    rule inject (sent < 128);
        HybridDataFlit f = unpack(0);
        f.key.source = a; f.key.target = b;
        f.key.target_port.pid = 0;
        f.vc = fromInteger(valueOf(HybridPrivateVCs));
        f.sequence_number = zeroExtend(sent); f.payload = zeroExtend(pack(sent));
        ar.local_in[0].enq(f); sent <= sent + 1;
    endrule
    rule send_data;
        let f = ae.data_out.dataout;
        ae.data_out.ack; nd <= tagged Valid f;
    endrule
    rule deliver_data;
        fd <= nd;
        if (fd matches tagged Valid .f) be.data_in.put(f);
    endrule
    rule receive_data;
        let f = br.local_out[0].dataout;
        if (f.sequence_number != zeroExtend(got) || f.payload != zeroExtend(pack(got))) begin
            $display("FAIL registered edge data order"); $finish(1);
        end
        if (got == 0) first <= cycle;
        last <= cycle; got <= got + 1; br.local_out[0].ack;
    endrule
    for (Integer c=0; c<3; c=c+1) begin
        rule control_permissions;
            ac.planes[c].mesh_ready({ap[c],3'b000});
            bc.planes[c].mesh_ready({1'b0,bp[c],2'b00});
            // One class is stalled while the other classes and data run.
            bc.planes[c].local_ready(c != 0 || cycle >= 45 ? 5'b00001 : 0);
        endrule
        rule inject_control (cs[c] < 32);
            HybridControl f = unpack(0);
            f.tag = HGrant; f.key.source = a; f.key.target = b;
            f.target = b; f.count = zeroExtend(cs[c]);
            ac.planes[c].local_in[0].enq(f); cs[c] <= cs[c] + 1;
        endrule
        rule send_control;
            let f = ae.control_out[c].dataout;
            ae.control_out[c].ack; nc[c] <= tagged Valid f;
        endrule
        rule deliver_control;
            fc[c] <= nc[c];
            if (fc[c] matches tagged Valid .f) be.control_in[c].put(f);
        endrule
        rule receive_control;
            let f = bc.planes[c].local_out[0].dataout;
            if (f.count != zeroExtend(cg[c])) begin
                $display("FAIL registered edge control order class=%0d",c); $finish(1);
            end
            bc.planes[c].local_out[0].ack; cg[c] <= cg[c]+1;
        endrule
    end
    rule independent (cycle == 44);
        if (cg[0] != 0 || cg[1] < 20 || cg[2] < 20 || got < 35) begin
            $display("FAIL registered edge class head-of-line blocking"); $finish(1);
        end
    endrule
    rule finish (got == 128 && cg[0] == 32 && cg[1] == 32 && cg[2] == 32 && adapters_idle && af == 0 && bf == 0);
        if (last-first != 127) begin $display("FAIL registered edge data bubbles span=%0d",last-first); $finish(1); end
        $display("PASS mkHybridVCRegisteredEdgeProbe data128/span127 control3x32 ordered and drained");
        $finish(0);
    endrule
endmodule
endpackage
