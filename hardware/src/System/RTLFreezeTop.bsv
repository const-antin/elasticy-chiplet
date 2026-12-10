package RTLFreezeTop;
import Vector::*;
import GetPut::*;
import Types::*;
import Parameters::*;
import Configs::*;
import Reconfigurable_Any::*;
import ModernHeteroSystem::*;
import ModernHeteroSystemImports::*;
import FreezeHostEndpoint::*;
import FreezeHostProtocol::*;
import FreezeHostController::*;
import FreezeAddressMemory::*;
import FreezeAXI::*;
import HybridVCMesh::*;

interface RTLFreezeTop;
    interface Put#(ChannelMessageBits) host_in;
    interface Get#(ChannelMessageBits) host_out;
    interface Vector#(NUM_IO, FreezeAXIMaster) io_memory;
    interface Vector#(NUM_SPILL_ENDPOINTS, Vector#(4, FreezeAXIMaster)) pmu_memory;
endinterface

(* synthesize *)
module mkRTLFreezeTop(RTLFreezeTop);
    ModernHeteroSystem sys <- mkModernHeteroSystem(0,0);
    FreezeHostEndpoint host = sys.host;
    Vector#(NUM_IO, FreezeAddressMemory) iom = newVector;
    Vector#(NUM_IO, FreezeAXIMaster) ioaxi = newVector;
    for (Integer i=0;i<valueOf(NUM_IO);i=i+1) begin
        iom[i] <- mkFreezeAddressMemory(sys.memory_requests[i],sys.memory_responses[i]);
        ioaxi[i] = iom[i].axi;
    end
    Reg#(Bool) initialized <- mkReg(False);
    rule initialize (!initialized);
        sys.set_location(0,0);
        sys.set_spill_origin(0,0,0);
        initialized <= True;
    endrule
    Bool pending = sys.memory_pending;
    Bool memoryError = sys.memory_error;
    for (Integer i=0;i<valueOf(NUM_IO);i=i+1) begin
        pending = pending || iom[i].pending;
        memoryError = memoryError || iom[i].error;
    end
    mkFreezeHostController(host.commands, host.results, sys.write_config,
        sys.start, initialized, sys.is_finished, pending, memoryError);
    interface host_in = host.ingress;
    interface host_out = host.egress;
    interface io_memory = ioaxi;
    interface pmu_memory = sys.pmu_memory;
endmodule
endpackage
