import AddressStream::*;
import Configs::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import Vector::*;
import GetPut::*;
import StmtFSM::*;

// Removing IndexedPulse boundary merging loses st=4 and lt=2 on the
// last indexed read. Removing scalar_metadata restores an unwanted lt=1.
(* synthesize *)
module mkAddressStreamVerifiedBoundaryTest(Empty);
    let dut <- mkAddressStream;
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(3)) control <- mkReg(0);
    Reg#(Bool) drive <- mkReg(False);
    StreamID sid = StreamID {id: 7, compute_type: ComputeType_IO};
    rule tick;
        cycle <= cycle+1;
        if (cycle == 300) $fatal(1,"FAIL verified boundary timeout");
    endrule
    rule feed(drive);
        ChannelMessage m = ChannelMessage {id: GlobalPortID {sid:sid,pid:0},body:tagged Tag_EndToken};
        if (control == 0) m.body = tagged Tag_Data tuple3(tagged Tag_Tile 3, 1, 0);
        if (control == 1) m.body = tagged Tag_Data tuple3(tagged Tag_Tile 5, 4, 2);
        dut.recv_control0.datain(pack(m));
    endrule
    rule retire_control(drive && dut.recv_control0.accept);
        control <= control+1;
    endrule
    AddressStreamCfg indexed = defaultAddressStreamCfg();
    indexed.start = tagged IndexedPulse {input_idx:0,scale:32,trigger_rank:2};
    indexed.shape[6]=1; indexed.shape[7]=2;
    indexed.stride[7]=8; indexed.base=16;
    AddressStreamCfg metadata = defaultAddressStreamCfg();
    metadata.shape[5]=2; metadata.shape[6]=1; metadata.shape[7]=1;
    metadata.stride[5]=4; metadata.bits_per_beat=32; metadata.scalar_metadata=True;
    Vector#(8, UInt#(32)) legacyShape = replicate(0);
    legacyShape[0] = 2;
    let legacyMetadata = normalizeAddressStreamCfg(tagged Tag_MetaDataGen MetaDataGenCfg {
        output_idx:0,tensor_shape:legacyShape,file_path_id:0});
    metadata = fromMaybe(?, legacyMetadata);
    mkAutoFSM(seq
        dut.set_config(tagged Valid indexed,sid);
        drive<=True;
        action
            let r <- dut.request.get;
            if(r.address != 176) $fatal(1,"FAIL indexed pulse did not skip low rank or scale index");
        endaction
        dut.response.put(10);
        await(isValid(dut.send_data.dataout));
        delay(3);
        action
            ChannelMessage m=unpack(fromMaybe(?,dut.send_data.dataout));
            if(m.body != tagged Tag_Data tuple3(tagged Tag_Tile 10,0,2)) $fatal(1,"FAIL indexed first boundary ",fshow(m));
            dut.send_data.ack;
        endaction
        action let r <- dut.request.get; if(r.address != 184) $fatal(1,"FAIL indexed address stride"); endaction
        dut.response.put(11);
        await(isValid(dut.send_data.dataout));
        action
            ChannelMessage m=unpack(fromMaybe(?,dut.send_data.dataout));
            if(m.body != tagged Tag_Data tuple3(tagged Tag_Tile 11,4,2)) $fatal(1,"FAIL indexed final boundary ",fshow(m));
            dut.send_data.ack;
        endaction
        await(isValid(dut.send_data.dataout));
        action
            ChannelMessage m=unpack(fromMaybe(?,dut.send_data.dataout));
            if(m.body != tagged Tag_EndToken) $fatal(1,"FAIL indexed EOF");
            dut.send_data.ack;
        endaction
        drive<=False;
        await(dut.done);
        dut.set_config(tagged Valid metadata,sid);
        action let r <- dut.request.get; if(r.address != 0) $fatal(1,"FAIL metadata address"); endaction
        dut.response.put(20);
        await(isValid(dut.send_data.dataout));
        action
            ChannelMessage m=unpack(fromMaybe(?,dut.send_data.dataout));
            if(m.body != tagged Tag_Data tuple3(tagged Tag_Tile 20,2,0)) $fatal(1,"FAIL metadata first boundary");
            dut.send_data.ack;
        endaction
        action let r <- dut.request.get; if(r.address != 4) $fatal(1,"FAIL metadata stride"); endaction
        dut.response.put(21);
        await(isValid(dut.send_data.dataout));
        delay(3);
        action
            ChannelMessage m=unpack(fromMaybe(?,dut.send_data.dataout));
            if(m.body != tagged Tag_Data tuple3(tagged Tag_Tile 21,3,0)) $fatal(1,"FAIL metadata logical boundary ",fshow(m));
            dut.send_data.ack;
        endaction
        await(isValid(dut.send_data.dataout));
        action
            ChannelMessage m=unpack(fromMaybe(?,dut.send_data.dataout));
            if(m.body != tagged Tag_EndToken) $fatal(1,"FAIL metadata EOF");
            dut.send_data.ack;
        endaction
        await(dut.done);
        $display("PASS AddressStream verified indexed pulse and scalar metadata boundaries");
    endseq);
endmodule
