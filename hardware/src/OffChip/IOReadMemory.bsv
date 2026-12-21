package IOReadMemory;
import Vector::*;
import GetPut::*;
import Parameters::*;
import AddressStream::*;
import ChipletReadFabric::*;
import RamulatorEndpoint::*;
import "BDPI" function ActionValue#(Bit#(64)) ramio_address(Bit#(32) handle,Bit#(32) file,Bit#(64) address,Bit#(32) bits,Bool metadata);
import "BDPI" function ActionValue#(Tile) ramio_payload(Bit#(32) handle,Bit#(32) file,Bit#(64) address,Bit#(32) bits);
import "BDPI" function ActionValue#(Bit#(8)) ramio_read_phase(Bit#(32) handle,Bit#(32) file);
interface IOReadMemory;
    method Action configure(Bit#(32) chiplet,Bit#(64) periodFs);
    method Bool idle;
    method Action finish;
endinterface
module mkIOReadMemory#(Vector#(n,Get#(AddressRequest)) requests,Vector#(n,Put#(Tile)) responses)(IOReadMemory);
    ChipletReadFabric#(n) fabric<-mkChipletReadFabric;
    RamulatorEndpoint endpoint<-mkRamulatorEndpoint(fabric.lanes);
    for(Integer r=0;r<valueOf(n);r=r+1)begin
        rule issue(endpoint.ready);
            let req<-requests[r].get;
            if(req.write)$fatal(1,"Ramulator IO read fabric received a write");
            let physical<-ramio_address(endpoint.instance_handle,pack(req.file_id),pack(req.address),pack(req.bits),req.scalar_metadata);
            UInt#(32) bytes=req.scalar_metadata ? (req.bits+7)/8 : (req.bits/fromInteger(valueOf(SizeOf#(Scalar))))*2;
            if(bytes==0 || bytes>512)$fatal(1,"unsupported IO read size");
            let phase<-ramio_read_phase(endpoint.instance_handle,pack(req.file_id));
            let rd=ChipletRead{address:physical,bytes:truncate(bytes),cookie:{pack(req.file_id),pack(req.address),pack(req.bits)}};
            fabric.phasedRequests[r].put(PhasedRead{phase:phase,occ_tier:req.occ_tier,request:rd});
        endrule
        rule respond(endpoint.ready);
            let doneRead<-fabric.responses[r].get;
            let tile<-ramio_payload(endpoint.instance_handle,doneRead.cookie[127:96],doneRead.cookie[95:32],doneRead.cookie[31:0]);
            responses[r].put(tile);
        endrule
    end
    method Action configure(Bit#(32) chiplet,Bit#(64) periodFs);endpoint.configure(chiplet,periodFs);endmethod
    method idle=fabric.idle;
    method Action finish if(fabric.idle);
        $display("RAMIO_PHASE_PRIORITY overrides=%0d", fabric.priorityOverrides);
        endpoint.finish;
    endmethod
endmodule
endpackage
