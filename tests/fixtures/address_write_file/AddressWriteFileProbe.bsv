package AddressWriteFileProbe;
import AddressStream::*;
import AddressStreamFile::*;
import Configs::*;
import Types::*;
import Parameters::*;
import Vector::*;
import GetPut::*;
import CommitIfc::*;
import FIFOF::*;
import StmtFSM::*;

(* synthesize *) module mkAddressWriteFileProbe(Empty);
    let dut <- mkAddressStream;
    let memory <- mkAddressStreamFile(dut.request, dut.response);
    FIFOF#(ChannelMessageBits) dataQ <- mkFIFOF;
    Reg#(UInt#(32)) cycle <- mkReg(0);
    rule tick;
        cycle <= cycle + 1;
        if (cycle == 500) $fatal(1, "FAIL writer memory starvation");
    endrule
    rule drive; dut.recv_data.datain(dataQ.first); endrule
    rule pop (dut.recv_data.accept); dataQ.deq; endrule
    StreamID sid = StreamID {id: 0, compute_type: ComputeType_IO};
    mkAutoFSM(seq
        action
            Bool mocked <- $test$plusargs("mock-tensor-writes");
            AddressStreamCfg c = defaultAddressStreamCfg();
            c.direction = tagged Write {input_idx: 0};
            c.shape[7] = 2; c.stride[7] = 4; c.bits_per_beat = 32;
            c.file_path_id = 123;
            if (mocked) begin c.base = 1; c.stride[7] = 1; end
            dut.set_config(tagged Valid c, sid);
            memory.configure(tagged Valid c);
        endaction
        dataQ.enq(pack(ChannelMessage {id: GlobalPortID {sid: sid, pid: 0},
            body: tagged Tag_Data tuple3(tagged Tag_Tile 'h11, 0, 0)}));
        dataQ.enq(pack(ChannelMessage {id: GlobalPortID {sid: sid, pid: 0},
            body: tagged Tag_Data tuple3(tagged Tag_Tile 'h22, 1, 0)}));
        dataQ.enq(pack(ChannelMessage {id: GlobalPortID {sid: sid, pid: 0}, body: tagged Tag_EndToken}));
        await(dut.done && memory.idle && !dataQ.notEmpty);
        action
            AddressStreamCfg c = defaultAddressStreamCfg();
            c.direction = tagged Read {output_idx: 0};
            c.shape[7] = 1; c.stride[7] = 4; c.bits_per_beat = 32;
            c.file_path_id = 122;
            dut.set_config(tagged Valid c, sid);
            memory.configure(tagged Valid c);
        endaction
        await(isValid(dut.send_data.dataout));
        action
            ChannelMessage m = unpack(fromMaybe(?, dut.send_data.dataout));
            if (m.body matches tagged Tag_Data {.d, .st, .lt} &&& d matches tagged Tag_Tile .t) begin
                if (t != 'h89abcdef) $fatal(1, "FAIL real metadata read changed");
            end else $fatal(1, "FAIL missing metadata data");
            dut.send_data.ack;
        endaction
        await(isValid(dut.send_data.dataout));
        action
            ChannelMessage m = unpack(fromMaybe(?, dut.send_data.dataout));
            if (m.body != tagged Tag_EndToken) $fatal(1, "FAIL metadata EOF");
            dut.send_data.ack;
        endaction
        await(dut.done);
        $display("PASS writer memory progress");
    endseq);
endmodule
endpackage
