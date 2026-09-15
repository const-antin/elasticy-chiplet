import ReconfigurableIOUnit::*;
import AddressStream::*;
import Configs::*;
import Types::*;
import Parameters::*;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import StmtFSM::*;

(* synthesize *)
module mkUnifiedIOWrapperTest(Empty);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);
    StreamID sid = StreamID {id: 7, compute_type: ComputeType_IO};
    Reg#(Maybe#(GlobalPortID)) owner <- mkReg(tagged Valid GlobalPortID {sid: sid, pid: 0});
    let dut <- mkReconfigurableIOUnitRDA(ins, outs, owner, 0);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(Bool) grantRead <- mkReg(True);
    Reg#(Bool) grantWrite <- mkReg(True);
    rule timeout;
        cycles <= cycles + 1;
        if (cycles == 500) $fatal(1, "wrapper timeout");
    endrule
    rule grant;
        dut.control.offchip_read_credit_grant(grantRead);
        dut.control.offchip_write_credit_grant(grantWrite);
    endrule
    AddressStreamCfg cfg = defaultAddressStreamCfg();
    cfg.direction = tagged Read {output_idx: 3};
    cfg.shape[7] = 1; cfg.base = 24; cfg.bits_per_beat = 64;
    ChannelMessageBits unrelated = pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile 99, 1, 0), id: GlobalPortID {sid: sid, pid: 1}});
    mkAutoFSM(seq
        dut.control.set_new_config(tagged Valid tagged Tag_AddressStream cfg, sid);
        ins[1].enq(unrelated);
        delay(3);
        action
            grantRead <= False;
            if (dut.control.offchip_read_credit_wanted) $fatal(1, "reserved read credit requested twice");
        endaction
        delay(3);
        action
            let req <- dut.request.get;
            $display("wrapper read request");
            if (req.address != 24 || req.write) $fatal(1, "bad request");
        endaction
        action
            if (outs[1].first != unrelated) $fatal(1, "unused input corrupted");
            outs[1].deq;
            $display("wrapper passthrough");
        endaction
        dut.response.put(42);
        action
            ChannelMessage m = unpack(outs[3].first); outs[3].deq;
            $display("wrapper read data");
            if (m.body != tagged Tag_Data tuple3(tagged Tag_Tile 42, 1, 0)) $fatal(1, "wrong read");
        endaction
        action
            ChannelMessage m = unpack(outs[3].first); outs[3].deq;
            if (m.body != tagged Tag_EndToken) $fatal(1, "missing end");
        endaction
        await(dut.control.all_outputs_end_token_dequeued);
        $display("wrapper reader done");
        action
            AddressStreamCfg c = cfg;
            c.direction = tagged Write {input_idx: 1};
            c.start = tagged Address {input_idx: 2, scale: 8};
            c.base = 100;
            dut.control.set_new_config(tagged Valid tagged Tag_AddressStream c, sid);
        endaction
        ins[2].enq(pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile 3, 1, 0), id: GlobalPortID {sid: sid, pid: 2}}));
        delay(5);
        ins[1].enq(pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile 55, 1, 0), id: GlobalPortID {sid: sid, pid: 1}}));
        delay(3);
        action
            grantWrite <= False;
            if (dut.control.offchip_write_credit_wanted) $fatal(1, "reserved write credit requested twice");
        endaction
        delay(3);
        action
            let req <- dut.request.get;
            $display("wrapper write request");
            if (!req.write || req.address != 124) $fatal(1, "incorrect remapped write");
        endaction
        ins[2].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: GlobalPortID {sid: sid, pid: 2}}));
        delay(5);
        ins[1].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: GlobalPortID {sid: sid, pid: 1}}));
        await(dut.control.all_outputs_end_token_dequeued);
        action
            if (outs[1].notEmpty || outs[2].notEmpty) $fatal(1, "claimed input leaked to passthrough");
            $display("PASS UnifiedIOWrapper optional ports/remapping/independent write streams");
        endaction
    endseq);
endmodule

(* synthesize *)
module mkUnifiedIOCreditTest(Empty);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);
    StreamID sid = StreamID {id: 1, compute_type: ComputeType_IO};
    Reg#(Maybe#(GlobalPortID)) owner <- mkReg(tagged Valid GlobalPortID {sid: sid, pid: 0});
    let dut <- mkReconfigurableIOUnitRDA(ins, outs, owner, 0);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) count <- mkReg(0);
    rule timeout;
        cycles <= cycles + 1;
        if (cycles == 500) $fatal(1, "credit accounting timeout");
    endrule
    AddressStreamCfg cfg = defaultAddressStreamCfg();
    cfg.shape[7] = 3; cfg.stride[7] = 8; cfg.bits_per_beat = 64;
    mkAutoFSM(seq
        dut.control.set_new_config(tagged Valid tagged Tag_AddressStream cfg, sid);
        dut.control.offchip_read_credit_grant(True);
        dut.control.offchip_read_credit_grant(True);
        delay(5);
        // Demand refills below the watermark even while reserved credits
        // still permit these requests without additional grants.
        action
            let r <- dut.request.get;
            dut.control.offchip_read_credit_grant(True);
            if (r.address != 0 || !dut.control.offchip_read_credit_wanted) $fatal(1, "lost reserved grants");
        endaction
        dut.response.put(11);
        outs[0].deq;
        while (count < 2) seq
            action
                let r <- dut.request.get;
                if (r.address != zeroExtend(count+1)*8 || !dut.control.offchip_read_credit_wanted)
                    $fatal(1, "lost simultaneous grant/consumption");
            endaction
            dut.response.put(12);
            outs[0].deq;
            count <= count+1;
        endseq
        action
            ChannelMessage m = unpack(outs[0].first); outs[0].deq;
            if (m.body != tagged Tag_EndToken) $fatal(1, "missing credit test end");
        endaction
        await(dut.control.all_outputs_end_token_dequeued);
        $display("PASS UnifiedIOCredit delayed grants/simultaneous consumption");
    endseq);
endmodule
