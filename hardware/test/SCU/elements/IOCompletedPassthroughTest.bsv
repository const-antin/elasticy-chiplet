import ReconfigurableIOUnit::*;
import ReconfigurableMetaUnit::*;
import AddressStream::*;
import Configs::*;
import Types::*;
import Parameters::*;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import StmtFSM::*;
import FShow::*;

(* synthesize *)
module mkIOCompletedPassthroughTest(Empty);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) mid <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkPipelineFIFOF);
    StreamID sid = StreamID {id: 0, compute_type: ComputeType_IO};
    Reg#(Maybe#(GlobalPortID)) owner <- mkReg(tagged Valid GlobalPortID {sid: sid, pid: 0});
    let dut <- mkReconfigurableIOUnitRDA(ins, mid, owner, 0);
    let meta <- mkReconfigurableMetaUnit(mid, outs, owner, 1);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    rule timeout;
        cycles <= cycles + 1;
        if (cycles == 500) $fatal(1, "completed IO blocked metadata passthrough");
    endrule
    rule grant;
        dut.control.offchip_read_credit_grant(True);
        dut.control.offchip_write_credit_grant(True);
    endrule
    AddressStreamCfg cfg = defaultAddressStreamCfg();
    cfg.direction = tagged Read {output_idx: 1};
    cfg.shape[7] = 1; cfg.bits_per_beat = 256;
    ChannelMessage refmsg = ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Ref tuple2(0,True),3,3), id: GlobalPortID {sid:sid,pid:0}};
    mkAutoFSM(seq
        action
            dut.control.set_new_config(tagged Valid tagged Tag_AddressStream cfg,sid);
            meta.set_new_config(tagged Valid tagged Tag_RepeatStatic RepeatStaticConfig {input_idx:0,output_idx:0,num_repeats:1},sid);
        endaction
        action let req <- dut.request.get; endaction
        dut.response.put(42);
        action let m=outs[1].first; outs[1].deq; endaction
        action
            ChannelMessage m=unpack(outs[1].first); outs[1].deq;
            if(m.body != tagged Tag_EndToken) $fatal(1,"missing read end");
        endaction
        await(dut.control.all_outputs_end_token_dequeued);
        delay(8);
        ins[0].enq(pack(refmsg));
        ins[0].enq(pack(ChannelMessage {body:tagged Tag_EndToken,id:refmsg.id}));
        action
            ChannelMessage m=unpack(outs[0].first); outs[0].deq;
            if(m.body != tagged Tag_Data tuple3(tagged Tag_Ref tuple2(0,True),4,3)) $fatal(1,"wrong repeat metadata");
        endaction
        action
            ChannelMessage m=unpack(outs[0].first); outs[0].deq;
            if(m.body != tagged Tag_EndToken) begin $display("unexpected ",fshow(m)); $fatal(1,"missing metadata end"); end
        endaction
        await(meta.all_outputs_end_token_dequeued);
        $display("PASS completed IO metadata passthrough");
        $finish(0);
    endseq);
endmodule
