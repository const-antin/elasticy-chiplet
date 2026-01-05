package MultipleMetaNodes_Imports;
import Parameters::*;
import InterconnectTypes::*;
import PreemptionTable::*;
import Interconnect::*;
import Vector::*;

typedef 3 IC_WIDTH;

interface MultipleMetaNodesInterconnectsIfc;
    interface Vector#(NUM_PORTS, InterconnectIfc#(TAdd#(IC_WIDTH, 1), 1)) interconnect;
endinterface

    /////// Preemption table and its functions ///////
    function UInt#(TLog#(TMul#(2, NUM_PORTS))) idToStorageLocation(GlobalPortID id);
        // Map to SID * PORTID
        // id.sid.id is 0 or 1 (the meta node index), id.pid is local port number
        return truncate(id.sid.id);
    endfunction

    function GlobalPortID storageLocationToId(UInt#(TLog#(TMul#(2, NUM_PORTS))) i);
        // Map i to META node of sid: i/NUM_PORTS, pid: i % NUM_PORTS
        return GlobalPortID {
            sid: StreamID { id: extend(i), compute_type: ComputeType_MU },
            pid: 0 // TODO: This is dependent on the preemption table instance.
        };
    endfunction

    function UInt#(32) locationToLinear(XLoc x, YLoc y);
        // Just take X coord
        return unpack(zeroExtend(pack(x-1)));
    endfunction

typedef MultiPortPreemptionTable_IFC#(
    5,  // num_entries
    10, // depth 
    2,  // num_resources
    NUM_PORTS) TestMultiPortPreemptionTable_IFC;

(* synthesize *)
module mkMultipleMetaNodesPreemptionTable(TestMultiPortPreemptionTable_IFC);
    let p <- mkMultiPortPreemptionTable(idToStorageLocation, storageLocationToId, locationToLinear);
    return p;
endmodule

(* synthesize *)
module mkMultipleMetaNodesInterconnects(
    MultipleMetaNodesInterconnectsIfc
);
    function Module#(InterconnectIfc#(TAdd#(IC_WIDTH, 1), 1)) do_mkInterconnect(Integer i);
        return mkInterconnect(1, fromInteger(i));
    endfunction

    Vector#(NUM_PORTS, InterconnectIfc#(TAdd#(IC_WIDTH, 1), 1)) interconnect_vec <- genWithM(do_mkInterconnect);
    interface interconnect = interconnect_vec;
endmodule

endpackage