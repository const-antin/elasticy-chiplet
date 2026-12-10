import AddressStream::*;
import Configs::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import Vector::*;
import GetPut::*;
import StmtFSM::*;

// Llama input-norm gamma: 128 physical tiles; the declared Stream has
// one outer invocation axis beyond the address walk. Addresses stay equal.
(* synthesize *)
module mkAddressStreamDeclaredRankTest(Empty);
    let dut <- mkAddressStream;
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(16)) n <- mkReg(0);
    Reg#(UInt#(2)) invocation <- mkReg(0);
    StreamID sid = StreamID {id: 0, compute_type: ComputeType_IO};
    rule tick;
        cycle <= cycle + 1;
        if (cycle == 10000) $fatal(1,"FAIL declared rank timeout");
    endrule
    mkAutoFSM(seq
        while (invocation < 2) seq
            action
                AddressStreamCfg cfg = defaultAddressStreamCfg();
                cfg.shape[5]=1; cfg.shape[6]=1; cfg.shape[7]=128;
                if(invocation==1) cfg.shape[4]=1;
                cfg.stride[6]=128*512; cfg.stride[7]=512;
                cfg.bits_per_beat=fromInteger(valueOf(SizeOf#(Tile)));
                cfg.file_path_id=28;
                dut.set_config(tagged Valid cfg,sid);
                n<=0;
            endaction
            while(n<128) seq
                action
                    let req <- dut.request.get;
                    if(req.address!=zeroExtend(n)*512 || req.write)
                        $fatal(1,"FAIL declared rank request ",fshow(req));
                endaction
                dut.response.put(zeroExtend(pack(n)));
                await(isValid(dut.send_data.dataout));
                delay(2);
                action
                    ChannelMessage m=unpack(fromMaybe(?,dut.send_data.dataout));
                    StopToken expected=n==127 ? (invocation==0 ? 3 : 4) : 0;
                    if(m.body!=tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(n)),expected,(invocation==0 ? 1 : 2))) begin
                        $display("DECLARED_RANK_MISMATCH n=%0d invocation=%0d expected_st=%0d actual=",n,invocation,expected,fshow(m));
                        $fatal(1,"FAIL declared rank payload or boundary");
                    end
                    dut.send_data.ack;
                    n<=n+1;
                endaction
            endseq
            await(isValid(dut.send_data.dataout));
            action
                ChannelMessage m=unpack(fromMaybe(?,dut.send_data.dataout));
                if(m.body!=tagged Tag_EndToken) $fatal(1,"FAIL declared rank End");
                dut.send_data.ack;
            endaction
            await(dut.done);
            invocation<=invocation+1;
        endseq
        $display("PASS declared invocation rank: two configs, 256 exact addresses/data, stops 3 then 4, two Ends");
    endseq);
endmodule
