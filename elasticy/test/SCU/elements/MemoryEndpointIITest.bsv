import AddressStream::*;
import AddressStreamFile::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import GetPut::*;
import StmtFSM::*;
(* synthesize *)
module mkMemoryEndpointIITest(Empty);
    FIFOF#(AddressRequest) requests <- mkFIFOF;
    FIFOF#(Tile) responses <- mkFIFOF;
    let dut <- mkAddressStreamFileImpl(True,toGet(requests),toPut(responses));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) lastResponse <- mkReg(0);
    Reg#(UInt#(32)) firstResponse <- mkReg(0);
    Reg#(UInt#(8)) sent <- mkReg(0);
    Reg#(UInt#(8)) seen <- mkReg(0);
    Reg#(Bool) started <- mkReg(False);
    rule tick;
        cycle<=cycle+1;
        if(cycle>1000) $fatal(1,"TIMEOUT memory endpoint II");
    endrule
    rule issue(started && sent<64);
        requests.enq(AddressRequest{address:zeroExtend(sent)*32,bits:256,data:0,
            write:False,file_id:0,scalar_metadata:False});
        sent<=sent+1;
    endrule
    rule consume(started && seen<64);
        let value=responses.first;responses.deq;
        if(value!=mockReadTile(True,zeroExtend(seen)*32)) $fatal(1,"FAIL memory response payload/order");
        if(seen!=0 && cycle!=lastResponse+1) $fatal(1,"FAIL memory endpoint is not II1: index=%0d previous=%0d now=%0d",seen,lastResponse,cycle);
        if(seen==0) firstResponse<=cycle;
        lastResponse<=cycle;seen<=seen+1;
    endrule
    mkAutoFSM(seq
        dut.configure(tagged Invalid);
        action started<=True;endaction
        await(seen==64 && sent==64 && dut.idle && !requests.notEmpty && !responses.notEmpty);
        action
            if(lastResponse-firstResponse!=63) $fatal(1,"FAIL response interval");
            $display("PASS MEMORY_ENDPOINT_II requests=64 responses=64 first=%0d last=%0d II=1 exact_addresses_and_payload_order=1",firstResponse,lastResponse);
        endaction
        $finish(0);
    endseq);
endmodule
