package HybridSystemIntegrationProbe;
import HybridSystemFabric::*;
import ModernHeteroSystem::*;
import HybridVCMesh::*;
import GetPut::*;
import StmtFSM::*;

// Instantiating the actual wrapper catches missing hybrid exports and runtime
// relocation support; the coordinate is deliberately different from construction.
module mkHybridSystemIntegrationProbe(Empty);
    ModernHeteroSystem sys <- mkModernHeteroSystem(0,0);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    rule tick;
        cycle <= cycle + 1;
        if(cycle == 100) begin $display("FAIL relocation timeout"); $finish(1); end
    endrule
    rule boundary_permissions;
        sys.hybrid_edge_left[0].data_permissions.put(0);
    endrule
    mkAutoFSM(seq
        sys.set_location(8,12);
        action
            if(sys.location.x != 8 || sys.location.y != 12 || !sys.is_initialized)
                begin $display("FAIL relocation"); $finish(1); end
            $display("PASS mkHybridSystemIntegrationProbe");
            $finish(0);
        endaction
    endseq);
endmodule
endpackage
