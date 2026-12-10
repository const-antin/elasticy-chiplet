package HybridVCMesh;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import RWire::*;
import CommitIfc::*;
import HybridVCTypes::*;
import HybridVCRouter::*;
import HybridVCControl::*;
import HybridVCNode::*;
`ifdef HYBRID_HIERARCHICAL
import HybridUpperVCNode::*;
import HybridUpperVCControl::*;
import HybridUpperVCRouter::*;
`endif

// A boundary exports exactly the same receiving bank and control queues as an
// internal link. Raw staging uses reserve/put_reserved. Registered split-worker
// staging instead uses the explicit credit-backed boundary adapter; there is
// no off-chip credit exemption in either case.
interface HybridMeshEdge;
    interface HybridDataIngress data_in;
    interface SendCommit#(HybridDataFlit) data_out;
    interface Put#(Bit#(HybridDataVCs)) data_permissions;
    interface Vector#(3,FIFOF#(HybridControlWord)) control_in;
    interface Vector#(3,SendCommit#(HybridControlWord)) control_out;
    interface Put#(Bit#(3)) control_permissions;
    method Bit#(3) control_returned;
endinterface

interface HybridMeshEdges#(numeric type width,numeric type height);
    interface Vector#(height,HybridMeshEdge) left;
    interface Vector#(height,HybridMeshEdge) right;
    interface Vector#(width,HybridMeshEdge) top;
    interface Vector#(width,HybridMeshEdge) bottom;
`ifdef HYBRID_HIERARCHICAL
    // Only the local origin connects to the chiplet-level router.
    interface HybridMeshEdge gateway;
`endif
endinterface

function HybridMeshEdge hybridMeshEdge(HybridVCNode#(slots) node,Integer d,Wire#(Bit#(3)) permissions);
    Vector#(3,FIFOF#(HybridControlWord)) incoming=newVector;
    Vector#(3,SendCommit#(HybridControlWord)) outgoing=newVector;
    for(Integer c=0;c<3;c=c+1) begin
        incoming[c]=node.control.planes[c].mesh_in[d];
        outgoing[c]=node.control.planes[c].mesh_out[d];
    end
    return interface HybridMeshEdge;
        interface data_in=node.data.mesh_in[d];
        interface data_out=node.data.mesh_out[d];
        interface data_permissions=node.data.downstream_permissions[d];
        interface control_in=incoming;
        interface control_out=outgoing;
        method Bit#(3) control_returned;
            Bit#(3) mask = 0;
            for (Integer c = 0; c < 3; c = c + 1)
                mask[c] = node.control.planes[c].mesh_returned[d];
            return mask;
        endmethod
        interface Put control_permissions;
            method Action put(Bit#(3) value); permissions<=value; endmethod
        endinterface
    endinterface;
endfunction

// Rows are y, columns are x. This wiring adds no queue or register: direct mesh
// readiness reads neighboring occupancy only, never a fabric-wide resource map.
// The caller retains each node's local endpoint ports. Only boundary edges may
// be wired externally; mesh permission methods are otherwise exclusively owned.
module mkHybridVCMeshConnections#(Vector#(height,Vector#(width,HybridVCNode#(slots))) nodes)
    (HybridMeshEdges#(width,height))
    provisos(Add#(1,spare_x,width),Add#(1,spare_y,height));
    Integer w=valueOf(width);
    Integer h=valueOf(height);
    Vector#(height,Vector#(width,Vector#(4,Wire#(Bit#(3))))) external_permissions <-
        replicateM(replicateM(replicateM(mkDWire(0))));
`ifdef HYBRID_HIERARCHICAL
    Wire#(Bit#(3)) gateway_permissions <- mkDWire(0);
`endif
    for(Integer y=0;y<h;y=y+1) begin
        for(Integer x=0;x<w;x=x+1) begin
            for(Integer c=0;c<3;c=c+1) begin
                rule control_permissions;
                    Bit#(HybridMeshPorts) mask=0;
                    for(Integer d=0;d<4;d=d+1) begin
                        Integer nx=x+(d==2 ? -1 : d==3 ? 1 : 0);
                        Integer ny=y+(d==0 ? -1 : d==1 ? 1 : 0);
                        Integer opposite=d%2==0 ? d+1 : d-1;
                        if(nx>=0 && nx<w && ny>=0 && ny<h)
                            mask[d]=pack(nodes[ny][nx].control.planes[c].mesh_in[opposite].notFull);
                        else mask[d]=external_permissions[y][x][d][c];
                    end
`ifdef HYBRID_HIERARCHICAL
                    if(x==0 && y==0) mask[4]=gateway_permissions[c];
`endif
                    nodes[y][x].control.planes[c].mesh_ready(mask);
                endrule
            end
            for(Integer d=0;d<4;d=d+1) begin
                Integer nx=x+(d==2 ? -1 : d==3 ? 1 : 0);
                Integer ny=y+(d==0 ? -1 : d==1 ? 1 : 0);
                Integer opposite=d%2==0 ? d+1 : d-1;
                if(nx>=0 && nx<w && ny>=0 && ny<h) begin
                    rule data_permissions;
                        nodes[y][x].data.downstream_permissions[d].put(nodes[ny][nx].data.mesh_in[opposite].ready);
                    endrule
                    rule transfer_data;
                        let f=nodes[y][x].data.mesh_out[d].dataout;
                        nodes[ny][nx].data.mesh_in[opposite].put(f);
                        nodes[y][x].data.mesh_out[d].ack;
                    endrule
                    for(Integer c=0;c<3;c=c+1) begin
                        rule transfer_control;
                            let f=nodes[y][x].control.planes[c].mesh_out[d].dataout;
                            nodes[ny][nx].control.planes[c].mesh_in[opposite].enq(f);
                            nodes[y][x].control.planes[c].mesh_out[d].ack;
                        endrule
                    end
                end
            end
        end
    end
    Vector#(height,HybridMeshEdge) l=newVector;
    Vector#(height,HybridMeshEdge) r=newVector;
    Vector#(width,HybridMeshEdge) t=newVector;
    Vector#(width,HybridMeshEdge) b=newVector;
    for(Integer y=0;y<h;y=y+1) begin
        l[y]=hybridMeshEdge(nodes[y][0],2,external_permissions[y][0][2]);
        r[y]=hybridMeshEdge(nodes[y][w-1],3,external_permissions[y][w-1][3]);
    end
    for(Integer x=0;x<w;x=x+1) begin
        t[x]=hybridMeshEdge(nodes[0][x],0,external_permissions[0][x][0]);
        b[x]=hybridMeshEdge(nodes[h-1][x],1,external_permissions[h-1][x][1]);
    end
    interface left=l;
    interface right=r;
    interface top=t;
    interface bottom=b;
`ifdef HYBRID_HIERARCHICAL
    interface gateway=hybridMeshEdge(nodes[0][0],4,gateway_permissions);
`endif
endmodule
`ifdef HYBRID_HIERARCHICAL
function HybridMeshEdge hybridUpperMeshEdge(HybridUpperVCNode#(slots) node,Integer d,Wire#(Bit#(3)) permissions);
    Vector#(3,FIFOF#(HybridControlWord)) incoming=newVector;
    Vector#(3,SendCommit#(HybridControlWord)) outgoing=newVector;
    for(Integer c=0;c<3;c=c+1) begin
        incoming[c]=node.control.planes[c].mesh_in[d];
        outgoing[c]=node.control.planes[c].mesh_out[d];
    end
    return interface HybridMeshEdge;
        interface data_in=node.data.mesh_in[d];
        interface data_out=node.data.mesh_out[d];
        interface data_permissions=node.data.downstream_permissions[d];
        interface control_in=incoming;
        interface control_out=outgoing;
        method Bit#(3) control_returned;
            Bit#(3) mask = 0;
            for (Integer c = 0; c < 3; c = c + 1)
                mask[c] = node.control.planes[c].mesh_returned[d];
            return mask;
        endmethod
        interface Put control_permissions;
            method Action put(Bit#(3) value); permissions<=value; endmethod
        endinterface
    endinterface;
endfunction
module mkHybridUpperMeshSingle#(HybridUpperVCNode#(slots) node)(HybridMeshEdges#(1,1));
    Vector#(5,Wire#(Bit#(3))) permissions <- replicateM(mkDWire(0));
    for(Integer c=0;c<3;c=c+1) begin
        rule control_permissions;
            Bit#(HybridMeshPorts) mask=0;
            for(Integer d=0;d<5;d=d+1) mask[d]=permissions[d][c];
            node.control.planes[c].mesh_ready(mask);
        endrule
    end
    interface left=cons(hybridUpperMeshEdge(node,2,permissions[2]),nil);
    interface right=cons(hybridUpperMeshEdge(node,3,permissions[3]),nil);
    interface top=cons(hybridUpperMeshEdge(node,0,permissions[0]),nil);
    interface bottom=cons(hybridUpperMeshEdge(node,1,permissions[1]),nil);
    interface gateway=hybridUpperMeshEdge(node,4,permissions[4]);
endmodule

interface HybridHierarchyEdges#(numeric type width,numeric type height);
    interface HybridMeshEdges#(width,height) local_edges;
    interface HybridMeshEdges#(1,1) upper_edges;
endinterface

// The upper router has one local endpoint bundle for its dedicated PSG and a
// separate gateway into the local mesh. Intermediate chiplets never enter that
// gateway. Its four external edges are the only package-facing data links.
module mkHybridHierarchyConnections#(
    Vector#(height,Vector#(width,HybridVCNode#(slots))) local_nodes,
    HybridVCNode#(slots) upper)(HybridHierarchyEdges#(width,height))
    provisos(Add#(1,spare_x,width),Add#(1,spare_y,height));
    let local_mesh <- mkHybridVCMeshConnections(local_nodes);
    Vector#(1,Vector#(1,HybridVCNode#(slots))) singleton = newVector;
    singleton[0] = newVector;
    singleton[0][0] = upper;
    let upper_mesh <- mkHybridVCMeshConnections(singleton);
    for(Integer direction=0;direction<2;direction=direction+1) begin
        let source = direction==0 ? local_mesh.gateway : upper_mesh.gateway;
        let receiver = direction==0 ? upper_mesh.gateway : local_mesh.gateway;
        rule gateway_permissions;
            source.data_permissions.put(receiver.data_in.ready);
            Bit#(3) ready=0;
            for(Integer c=0;c<3;c=c+1) ready[c]=pack(receiver.control_in[c].notFull);
            source.control_permissions.put(ready);
        endrule
        rule gateway_data;
            receiver.data_in.put(source.data_out.dataout);
            source.data_out.ack;
        endrule
        for(Integer c=0;c<3;c=c+1) begin
            rule gateway_control;
                receiver.control_in[c].enq(source.control_out[c].dataout);
                source.control_out[c].ack;
            endrule
        end
    end
    interface local_edges=local_mesh;
    interface upper_edges=upper_mesh;
endmodule
module mkHybridLargeHierarchyConnections#(
    Vector#(height,Vector#(width,HybridVCNode#(slots))) local_nodes,
    HybridUpperVCNode#(slots) upper)(HybridHierarchyEdges#(width,height))
    provisos(Add#(1,spare_x,width),Add#(1,spare_y,height));
    let local_mesh <- mkHybridVCMeshConnections(local_nodes);
    let upper_mesh <- mkHybridUpperMeshSingle(upper);
    for(Integer direction=0;direction<2;direction=direction+1) begin
        let source = direction==0 ? local_mesh.gateway : upper_mesh.gateway;
        let receiver = direction==0 ? upper_mesh.gateway : local_mesh.gateway;
        rule gateway_permissions;
            source.data_permissions.put(receiver.data_in.ready);
            Bit#(3) ready=0;
            for(Integer c=0;c<3;c=c+1) ready[c]=pack(receiver.control_in[c].notFull);
            source.control_permissions.put(ready);
        endrule
        rule gateway_data;
            receiver.data_in.put(source.data_out.dataout);
            source.data_out.ack;
        endrule
        for(Integer c=0;c<3;c=c+1) begin
            rule gateway_control;
                receiver.control_in[c].enq(source.control_out[c].dataout);
                source.control_out[c].ack;
            endrule
        end
    end
    interface local_edges=local_mesh;
    interface upper_edges=upper_mesh;
endmodule
`endif
endpackage
