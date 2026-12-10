import AddressStream::*;
import AddressStreamFile::*;
import Configs::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import GetPut::*;
import StmtFSM::*;
(* synthesize *)
module mkMemoryEndpointTest(Empty);
    FIFOF#(AddressRequest) requests <- mkFIFOF;
    FIFOF#(Tile) responses <- mkFIFOF;
    let dut <- mkAddressStreamFileImpl(True, toGet(requests), toPut(responses));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(4)) sent <- mkReg(0);
    Reg#(UInt#(4)) seen <- mkReg(0);
    Reg#(Bool) started <- mkReg(False);
    Reg#(Bool) mock <- mkReg(False);
    rule tick;
        cycle <= cycle+1;
        if(cycle==10000) $fatal(1,"memory endpoint timeout");
    endrule
    rule send_request(started && sent<8);
        UInt#(64) address=zeroExtend(sent%2)*8;
        AddressRequest q=AddressRequest{address:address,bits:64,data:zeroExtend(pack(sent))+'habc0,
            write:sent>=6,file_id:sent>=6 ? 2 : (sent>=2 && sent<4 ? 1 : 0),scalar_metadata:sent>=2};
        requests.enq(q);sent<=sent+1;
    endrule
    rule check_response(cycle>=300);
        Tile got=responses.first;responses.deq;
        Tile expected=seen<2 ? 'h11+zeroExtend(pack(seen)) :
            (seen<4 ? 'h21+zeroExtend(pack(seen-2)) : 'h11+zeroExtend(pack(seen-4)));
        if(mock && seen<2) expected=mockReadTile(True,zeroExtend(seen)*8);
        if(got!=expected) $fatal(1,"response file/metadata/ordering corruption index=%0d got=%h expected=%h",seen,got,expected);
        seen<=seen+1;
    endrule
    mkAutoFSM(seq
        action let m<-$test$plusargs("mock-tensor-reads");mock<=m;endaction
        dut.configure(tagged Invalid);
        action started<=True;endaction
        await(sent==8 && seen==6 && !requests.notEmpty && dut.idle && !responses.notEmpty);
        action $display("PASS MEMORY_ENDPOINT reads=6 writes=2 request_id_changes=3 metadata_real=4 mock=%0d",pack(mock));endaction
        $finish(0);
    endseq);
endmodule
