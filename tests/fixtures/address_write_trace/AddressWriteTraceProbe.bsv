package AddressWriteTraceProbe;
import AddressStream::*;
import Configs::*;
import Types::*;
import Parameters::*;
import Vector::*;
import GetPut::*;
import CommitIfc::*;
import StmtFSM::*;
import FIFOF::*;
function ChannelMessageBits message(Bool eof, UInt#(32) value, StopToken st);
    return pack(ChannelMessage {id: GlobalPortID {sid: StreamID {id:0,compute_type:ComputeType_IO},pid:0},
        body: eof ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)), st, 0)});
endfunction
(* synthesize *) module mkAddressWriteTraceProbe(Empty);
    let dut <- mkAddressStream;
    FIFOF#(ChannelMessageBits) dataQ <- mkFIFOF;
    FIFOF#(ChannelMessageBits) controlQ <- mkFIFOF;
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(2)) phase <- mkReg(0);
    Reg#(UInt#(32)) count <- mkReg(0);
    rule tick;
        cycle <= cycle+1;
        if(cycle == 500) begin $display("FAIL watchdog"); $finish(1); end
    endrule
    rule drive_data; dut.recv_data.datain(dataQ.first); endrule
    rule pop_data(dut.recv_data.accept); dataQ.deq; endrule
    rule drive_control; dut.recv_control0.datain(controlQ.first); endrule
    rule pop_control(dut.recv_control0.accept); controlQ.deq; endrule
    mkAutoFSM(seq
        while(phase < 2) seq
            action
                AddressStreamCfg c = defaultAddressStreamCfg();
                c.direction = tagged Write {input_idx:0};
                c.shape[7]=2; c.stride[7]=4; c.bits_per_beat=32;
                c.file_path_id = phase == 0 ? 160 : 161;
                if(phase == 1) c.start = tagged Address {input_idx:1,scale:4};
                dut.set_config(tagged Valid c, StreamID {id:0,compute_type:ComputeType_IO});
                count<=0;
            endaction
            if(phase == 1) controlQ.enq(message(False,3,0));
            while(count < 2) seq
                dataQ.enq(message(False,count+10,count == 1 ? 1 : 0));
                delay(5);
                action
                    let req <- dut.request.get;
                    if(!req.write || req.bits != 32 || req.address != (phase == 0 ? 0 : 12)+zeroExtend(count)*4)
                        begin $display("FAIL write request"); $finish(1); end
                    $display("ACCEPT phase=%0d count=%0d",phase,count);
                    count <= count+1;
                endaction
            endseq
            dataQ.enq(message(True,0,0));
            await(!dataQ.notEmpty);
            delay(8);
            if(phase == 1) seq
                action
                    if(dut.done) begin $display("FAIL ended before control EOF"); $finish(1); end
                    $display("CONTROL_EOF_RELEASE");
                endaction
                controlQ.enq(message(True,0,0));
            endseq
            await(dut.done);
            delay(8);
            phase <= phase+1;
        endseq
        $display("PASS write trace backpressure, control EOF, reconfiguration");
    endseq);
endmodule
endpackage
