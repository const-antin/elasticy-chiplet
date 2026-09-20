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

// A boundary exports exactly the same receiving bank and control queues as an
// internal link. Raw staging uses reserve/put_reserved. Registered split-worker
// staging instead uses the explicit credit-backed boundary adapter; there is
// no off-chip credit exemption in either case.
interface HybridMeshEdge;
    interface HybridDataIngress data_in;
    interface SendCommit#(HybridDataFlit) data_out;
    interface Put#(Bit#(HybridDataVCs)) data_permissions;
    interface Vector#(3,FIFOF#(HybridControl)) control_in;
    interface Vector#(3,SendCommit#(HybridControl)) control_out;
    interface Put#(Bit#(3)) control_permissions;
    method Bit#(3) control_returned;
endinterface

interface HybridMeshEdges#(numeric type width,numeric type height);
    interface Vector#(height,HybridMeshEdge) left;
    interface Vector#(height,HybridMeshEdge) right;
    interface Vector#(width,HybridMeshEdge) top;
    interface Vector#(width,HybridMeshEdge) bottom;
endinterface

function HybridMeshEdge hybridMeshEdge(HybridVCNode#(slots) node,Integer d,Wire#(Bit#(3)) permissions);
    Vector#(3,FIFOF#(HybridControl)) incoming=newVector;
    Vector#(3,SendCommit#(HybridControl)) outgoing=newVector;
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
    for(Integer y=0;y<h;y=y+1) begin
        for(Integer x=0;x<w;x=x+1) begin
            for(Integer c=0;c<3;c=c+1) begin
                rule control_permissions;
                    Bit#(4) mask=0;
                    for(Integer d=0;d<4;d=d+1) begin
                        Integer nx=x+(d==2 ? -1 : d==3 ? 1 : 0);
                        Integer ny=y+(d==0 ? -1 : d==1 ? 1 : 0);
                        Integer opposite=d%2==0 ? d+1 : d-1;
                        if(nx>=0 && nx<w && ny>=0 && ny<h)
                            mask[d]=pack(nodes[ny][nx].control.planes[c].mesh_in[opposite].notFull);
                        else mask[d]=external_permissions[y][x][d][c];
                    end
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
endmodule
endpackage
