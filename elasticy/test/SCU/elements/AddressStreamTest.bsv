import AddressStream::*;
import Configs::*;
import Parameters::*;
import Types::*;
import Vector::*;
import GetPut::*;
import StmtFSM::*;
import CommitIfc::*;
import FIFOF::*;

function ChannelMessageBits testData(UInt#(64) value, StopToken st, TileSt lt);
    return pack(ChannelMessage {id: GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_IO}, pid: 0},
        body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)), st, lt)});
endfunction

function ChannelMessageBits testEOF();
    return pack(ChannelMessage {id: GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_IO}, pid: 0}, body: tagged Tag_EndToken});
endfunction

`ifndef ADDRESS_STREAM_CONFIG_ONLY
(* synthesize *)
module mkAddressStreamTest(Empty);
    AddressStream dut <- mkAddressStream;
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) n <- mkReg(0);
    Reg#(Maybe#(ChannelMessageBits)) held <- mkReg(tagged Invalid);
    rule watchdog;
        cycles <= cycles + 1;
        if (cycles == 2000) $fatal(1, "AddressStream timeout");
    endrule
    AddressStreamCfg cfg = defaultAddressStreamCfg();
    cfg.shape[6] = 2; cfg.shape[7] = 3;
    cfg.stride[6] = 100; cfg.stride[7] = 8; cfg.base = 40;
    cfg.bits_per_beat = 64;
    mkAutoFSM(seq
        dut.set_config(tagged Valid cfg, StreamID {id: 7, compute_type: ComputeType_IO});
        while (n < 6) seq
            action
                let req <- dut.request.get;
                if (!dut.request_ready) $fatal(1,"ready disagrees with request guard");
                UInt#(64) expected = n < 3 ? 40 + zeroExtend(n)*8 : 140 + zeroExtend(n-3)*8;
                if (req.address != expected || req.write || req.bits != 64)
                    $fatal(1, "wrong request ", fshow(req));
            endaction
            delay(3);
            action if(dut.request_ready) $fatal(1,"credit requested with read outstanding"); endaction
            dut.response.put(zeroExtend(pack(n + 11)));
            action held <= dut.send_data.dataout; endaction
            delay(4);
            action
                if (dut.send_data.dataout != held || dut.done || dut.request_ready) $fatal(1, "backpressure lost output or requested credit");
                ChannelMessage m = unpack(fromMaybe(?, dut.send_data.dataout));
                case (m.body) matches
                    tagged Tag_Data {.d, .st, .lt}: begin
                        if (d != tagged Tag_Tile zeroExtend(pack(n+11)) || st != (n == 5 ? 2 : (n == 2 ? 1 : 0)))
                            $fatal(1, "wrong read data/stop ", fshow(m));
                    end
                    default: $fatal(1, "expected data");
                endcase
                dut.send_data.ack;
                n <= n + 1;
            endaction
        endseq
        await(isValid(dut.send_data.dataout));
        action
            ChannelMessage m = unpack(fromMaybe(?, dut.send_data.dataout));
            if (m.body != tagged Tag_EndToken || dut.done) $fatal(1, "EOF must await ack");
            dut.send_data.ack;
        endaction
        await(dut.done);
        $display("PASS AddressStream static read/backpressure/EOF");
    endseq);
endmodule

module mkAddressStreamFailure#(Integer scenario)(Empty);
    AddressStream dut <- mkAddressStream;
    Reg#(UInt#(16)) cycles <- mkReg(0);
    rule watchdog;
        cycles<=cycles+1;
        if(cycles==100) $fatal(1,"FAIL missing protocol rejection");
    endrule
    AddressStreamCfg c = defaultAddressStreamCfg();
    if(scenario==0) c.bits_per_beat = 0;
    if(scenario==1 || scenario==2) c.start = tagged KV {idx_in_idx:0,seq_len_in_idx:1,row_stride:0,position_stride:0,last_only:False,trigger_rank:2};
    if(scenario==3) begin c.direction=tagged Write {input_idx:0}; c.shape[7]=2; end
    if(scenario==4) begin c.base=maxBound; c.shape[7]=2; c.stride[7]=8; end
    if(scenario==5) begin c.direction=tagged Write {input_idx:0}; c.shape[7]=1; end
    if(scenario==6) begin c.bits_per_beat=8; c.transposed=True; end
    Reg#(Bool) drive <- mkReg(False);
    rule controls(drive && (scenario==1 || scenario==2));
        dut.recv_control0.datain(scenario==1 ? testEOF() : testData(0,0,0));
        dut.recv_control1.datain(testData(2,0,0));
    endrule
    rule premature(drive && scenario==3); dut.recv_data.datain(testEOF()); endrule
    rule excess(drive && scenario==5); dut.recv_data.datain(testData(0,0,0)); endrule
    mkAutoFSM(seq
        dut.set_config(tagged Valid c, StreamID {id:7,compute_type:ComputeType_IO});
        drive<=True;
        if(scenario==2) seq
            action let r <- dut.request.get; endaction
            dut.response.put(0);
        endseq
        if(scenario==4) seq
            action let r <- dut.request.get; endaction
            dut.response.put(0);
            dut.send_data.ack;
            action let r <- dut.request.get; endaction
        endseq
        if(scenario==5) action let r <- dut.request.get; endaction
        delay(150);
    endseq);
endmodule
(* synthesize *) module mkAddressStreamInvalidBitsTest(Empty); let m <- mkAddressStreamFailure(0); endmodule
(* synthesize *) module mkAddressStreamControlEOFTest(Empty); let m <- mkAddressStreamFailure(1); endmodule
(* synthesize *) module mkAddressStreamStopUnderflowTest(Empty); let m <- mkAddressStreamFailure(2); endmodule
(* synthesize *) module mkAddressStreamPrematureEOFTest(Empty); let m <- mkAddressStreamFailure(3); endmodule
(* synthesize *) module mkAddressStreamAddressOverflowTest(Empty); let m <- mkAddressStreamFailure(4); endmodule
(* synthesize *) module mkAddressStreamExcessWriteTest(Empty); let m <- mkAddressStreamFailure(5); endmodule
(* synthesize *) module mkAddressStreamNarrowTransposeTest(Empty); let m <- mkAddressStreamFailure(6); endmodule
`endif

(* synthesize *)
module mkAddressStreamConfigTest(Empty);
    rule check;
        AddressStreamCfg c = defaultAddressStreamCfg();
        c.direction = tagged Write {input_idx:3};
        c.start = tagged KV {idx_in_idx:2,seq_len_in_idx:1,row_stride:0,position_stride:0,last_only:True,trigger_rank:0};
        match {.ins,.outs} = decodeIOUnitIndices(tagged Tag_AddressStream c);
        if(ins[0] != tagged Valid 2 || ins[1] != tagged Valid 1 || ins[2] != tagged Valid 3 || isValid(outs[0]))
            $fatal(1,"FAIL unified port decode");
        AR_RandCfg old = AR_RandCfg {output_idx:2,addr_in_idx:1,transposed:True,base_addr:3,file_path_id:5,scale_row:2,scale_col:3};
        let normalized = normalizeAddressStreamCfg(tagged Tag_AR_Random old);
        c = fromMaybe(?,normalized);
        UInt#(64) bytes = fromInteger(valueOf(SizeOf#(Tile))/8);
        if(!isValid(normalized) || c.transposed || c.base != 3 || c.stride[6] != bytes || c.stride[7] != 3*bytes)
            $fatal(1,"FAIL random transpose normalization");
        AR_LinearCfg linear = AR_LinearCfg {output_idx:0,tensor_shape:replicate(0),out_shape:replicate(0),stride:replicate(0),transposed:False,file_path_id:0,ragged:replicate(True),ragged_file_path_id:1};
        if(!isValid(normalizeAddressStreamCfg(tagged Tag_AR_Linear linear))) $fatal(1,"FAIL ragged normalization");
        Vector#(8, UInt#(32)) shape = replicate(0); shape[6]=2; shape[7]=3;
        MetaDataGenCfg metadata = MetaDataGenCfg {output_idx:0,tensor_shape:shape,file_path_id:0};
        c = fromMaybe(?,normalizeAddressStreamCfg(tagged Tag_MetaDataGen metadata));
        if(c.bits_per_beat != 32 || c.shape[5] != 6 || c.shape[6] != 1 || c.shape[7] != 1 || c.stride[5] != 4 || !c.scalar_metadata)
            $fatal(1,"FAIL metadata width normalization");
        KVReadCfg kvread = KVReadCfg {output_idx:0,idx_in_idx:1,seq_len_in_idx:2,tensor_shape:shape,out_shape:shape,
            stride:replicate(0),transposed:False,file_path_id:0,trigger_rank:2,row_offset:10};
        c = fromMaybe(?,normalizeAddressStreamCfg(tagged Tag_KVRead kvread));
        if(c.start matches tagged KV .k) begin
            if(k.row_stride != 60*bytes || k.position_stride != 6*bytes) $fatal(1,"FAIL KV logical tile byte normalization");
        end else $fatal(1,"FAIL KV start normalization");
        KVWriteCfg kvwrite = KVWriteCfg {idx_in_idx:0,seq_len_in_idx:1,wdata_in_idx:2,row_offset:10,repeat_count:2,
            file_path_id:0,base_addr_byte:32,per_head_stride_byte:4096};
        c = fromMaybe(?,normalizeAddressStreamCfg(tagged Tag_KVWrite kvwrite));
        if(c.start matches tagged KV .k) begin
            if(k.row_stride != 10*bytes || k.position_stride != bytes || c.base != 32 || c.stride[7] != 4096)
                $fatal(1,"FAIL legacy KV write byte normalization");
        end else $fatal(1,"FAIL KV write start normalization");
        kvread.row_offset = 64'h8000000000000000;
        if(isValid(normalizeAddressStreamCfg(tagged Tag_KVRead kvread)))
            $fatal(1,"FAIL overflowing KV read row stride accepted");
        kvwrite.row_offset = 64'h8000000000000000;
        if(isValid(normalizeAddressStreamCfg(tagged Tag_KVWrite kvwrite)))
            $fatal(1,"FAIL overflowing KV write row stride accepted");
        kvread.row_offset = 0; kvread.out_shape[6]=maxBound; kvread.out_shape[7]=maxBound;
        if(isValid(normalizeAddressStreamCfg(tagged Tag_KVRead kvread)))
            $fatal(1,"FAIL overflowing logical tile size accepted");
        old.scale_row=maxBound; old.scale_col=maxBound;
        if(bytes>4 && isValid(normalizeAddressStreamCfg(tagged Tag_AR_Random old)))
            $fatal(1,"FAIL overflowing random read block accepted");
        AW_RandCfg randomWrite = AW_RandCfg {input_data_idx:0,input_addr_idx:1,tensor_shape:shape,
            base_addr:0,file_path_id:0,scale_row:maxBound,scale_col:maxBound};
        if(bytes>4 && isValid(normalizeAddressStreamCfg(tagged Tag_AW_Random randomWrite)))
            $fatal(1,"FAIL overflowing random write block accepted");
        shape[5]=1; shape[6]=maxBound; shape[7]=maxBound;
        AW_LinearCfg denseWrite = AW_LinearCfg {input_idx:0,tensor_shape:shape,file_path_id:0};
        if(isValid(normalizeAddressStreamCfg(tagged Tag_AW_Linear denseWrite)))
            $fatal(1,"FAIL overflowing dense writer stride accepted");
        SelectGenCfg denseSelect = SelectGenCfg {output_idx:0,tensor_shape:shape,file_path_id:0};
        if(isValid(normalizeAddressStreamCfg(tagged Tag_SelectGen denseSelect)))
            $fatal(1,"FAIL overflowing selector stride accepted");
        metadata.tensor_shape=shape;
        if(isValid(normalizeAddressStreamCfg(tagged Tag_MetaDataGen metadata)))
            $fatal(1,"FAIL overflowing metadata stride accepted");
        $display("PASS AddressStream decode/legacy normalization");
        $finish(0);
    endrule
endmodule

`ifndef ADDRESS_STREAM_CONFIG_ONLY
// Hand-enumerated leaves: [2,2,1] / [1,0] has just [0,0,0].
// Nested [3,2,2] / [0,2,1] has only [1,1,0] and [1,1,1].
// The empty outer suffix must close on the final real leaf, including lt.
module mkAddressStreamRaggedBoundary#(Integer scenario)(Empty);
    AddressStream dut <- mkAddressStream;
    ChannelMessageBits eof = pack(ChannelMessage {id: GlobalPortID {sid: StreamID {id:7,compute_type:ComputeType_IO},pid:0},body:tagged Tag_EndToken});
    FIFOF#(ChannelMessageBits) q0 <- mkFIFOF;
    FIFOF#(ChannelMessageBits) q1 <- mkFIFOF;
    FIFOF#(ChannelMessageBits) qd <- mkFIFOF;
    Reg#(UInt#(16)) cycles <- mkReg(0);
    Reg#(UInt#(32)) n <- mkReg(0);
    rule watchdog; cycles<=cycles+1; if(cycles==400) $fatal(1,"FAIL ragged boundary timeout"); endrule
    rule drive0; dut.recv_control0.datain(q0.first); endrule
    rule drive1; dut.recv_control1.datain(q1.first); endrule
    rule driveData; dut.recv_data.datain(qd.first); endrule
    rule pop0(dut.recv_control0.accept); q0.deq; endrule
    rule pop1(dut.recv_control1.accept); q1.deq; endrule
    rule popData(dut.recv_data.accept); qd.deq; endrule
    rule no_phantom(scenario >= 4 && dut.request_ready); $fatal(1,"FAIL empty subtree requested memory"); endrule
    AddressStreamCfg c = defaultAddressStreamCfg();
    c.shape[5]=2; c.shape[6]=2; c.shape[7]=1;
    c.stride[5]=100; c.stride[6]=10; c.stride[7]=1;
    c.ragged[5]=True; c.ragged_extents=replicate(0); c.ragged_extents[0]=1;
    if(scenario==1) c.start=tagged Pulse {input_idx:0,trigger_rank:2};
    if(scenario==2) c.start=tagged KV {idx_in_idx:0,seq_len_in_idx:1,row_stride:0,position_stride:0,last_only:False,trigger_rank:2};
    if(scenario>=3) begin
        c.shape[5]=3; c.shape[7]=2; c.ragged[6]=True;
        c.ragged_extents[0]=0; c.ragged_extents[1]=scenario>=4 ? 1 : 2; c.ragged_extents[2]=1;
    end
    if(scenario==5) c.direction=tagged Write {input_idx:0};
    mkAutoFSM(seq
        dut.set_config(tagged Valid c, StreamID {id:7,compute_type:ComputeType_IO});
        if(scenario==1 || scenario==2) q0.enq(testData(0,4,2));
        if(scenario==2) q1.enq(testData(1,0,0));
        if(scenario==5) qd.enq(eof);
        while(n < (scenario>=4 ? 0 : (scenario==3 ? 2 : 1))) seq
            action let r <- dut.request.get;
                if(r.address != (scenario==3 ? 110+zeroExtend(n) : 0)) $fatal(1,"FAIL ragged leaf address");
            endaction
            dut.response.put(1);
            delay(3);
            action
                StopToken st = scenario==1 ? 5 : (scenario==2 ? 6 : (scenario==3 && n==0 ? 0 : 3));
                TileSt lt = scenario==1 ? 3 : (scenario==2 ? 4 : 1);
                if(dut.send_data.dataout != tagged Valid testData(1,st,lt))
                    $fatal(1,"FAIL ragged boundary scenario=%0d beat=%0d expected st=%0d lt=%0d",scenario,n,st,lt);
                dut.send_data.ack; n<=n+1;
            endaction
        endseq
        if(scenario==1 || scenario==2) q0.enq(eof);
        if(scenario==2) q1.enq(eof);
        if(scenario!=5) seq
            await(isValid(dut.send_data.dataout));
            action
                if(dut.send_data.dataout != tagged Valid eof) $fatal(1,"FAIL extra ragged leaf");
                dut.send_data.ack;
            endaction
        endseq
        await(dut.done);
        $display("PASS AddressStream ragged boundary scenario %0d",scenario);
    endseq);
endmodule
(* synthesize *) module mkAddressStreamRaggedLogicalTest(Empty); let m <- mkAddressStreamRaggedBoundary(0); endmodule
(* synthesize *) module mkAddressStreamRaggedPulseTest(Empty); let m <- mkAddressStreamRaggedBoundary(1); endmodule
(* synthesize *) module mkAddressStreamRaggedKVTest(Empty); let m <- mkAddressStreamRaggedBoundary(2); endmodule
(* synthesize *) module mkAddressStreamNestedRaggedTest(Empty); let m <- mkAddressStreamRaggedBoundary(3); endmodule
(* synthesize *) module mkAddressStreamEmptyRaggedReadTest(Empty); let m <- mkAddressStreamRaggedBoundary(4); endmodule
(* synthesize *) module mkAddressStreamEmptyRaggedWriteTest(Empty); let m <- mkAddressStreamRaggedBoundary(5); endmodule

// Catches dropped control handshakes, read requests coupled to unused ports,
// wrong address scaling, premature write completion and KV repeat truncation.
(* synthesize *)
module mkAddressStreamModesTest(Empty);
    AddressStream dut <- mkAddressStream;
    FIFOF#(ChannelMessageBits) q0 <- mkFIFOF;
    FIFOF#(ChannelMessageBits) q1 <- mkFIFOF;
    FIFOF#(ChannelMessageBits) qd <- mkFIFOF;
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) n <- mkReg(0);
    rule watchdog;
        cycles <= cycles+1;
        if (cycles == 3000) $fatal(1,"AddressStream modes timeout");
    endrule
    rule drive0; dut.recv_control0.datain(q0.first); endrule
    rule drive1; dut.recv_control1.datain(q1.first); endrule
    rule driveData; dut.recv_data.datain(qd.first); endrule
    rule pop0(dut.recv_control0.accept); q0.deq; endrule
    rule pop1(dut.recv_control1.accept); q1.deq; endrule
    rule popData(dut.recv_data.accept); qd.deq; endrule

    function Action checkOutput(UInt#(64) value, StopToken st, TileSt lt);
        action
            if (dut.send_data.dataout != tagged Valid testData(value,st,lt))
                $fatal(1,"wrong output got ",fshow(dut.send_data.dataout)," expected ",fshow(testData(value,st,lt)));
            dut.send_data.ack;
        endaction
    endfunction
    function Action checkEOF();
        action
            if (dut.send_data.dataout != tagged Valid testEOF() || dut.done)
                $fatal(1,"bad EOF/done");
            dut.send_data.ack;
        endaction
    endfunction
    AddressStreamCfg pulse = defaultAddressStreamCfg();
    pulse.shape[7] = 2; pulse.stride[7] = 16; pulse.base = 80;
    pulse.start = tagged Pulse {input_idx: 2, trigger_rank: 1};
    AddressStreamCfg addr = pulse;
    addr.start = tagged Address {input_idx: 1, scale: 32};
    AddressStreamCfg kv = pulse;
    kv.start = tagged KV {idx_in_idx: 0, seq_len_in_idx: 1, row_stride: 1000, position_stride: 100, last_only: False, trigger_rank: 0};
    AddressStreamCfg writer = kv;
    writer.direction = tagged Write {input_idx: 3};
    writer.shape[7] = 2; writer.stride[7] = 500;
    writer.bits_per_beat = 64; writer.write_advance_rank = tagged Valid 2;
    writer.start = tagged KV {idx_in_idx: 0, seq_len_in_idx: 1, row_stride: 1000, position_stride: 100, last_only: True, trigger_rank: 0};
    AddressStreamCfg ragged = defaultAddressStreamCfg();
    ragged.shape[6] = 3; ragged.shape[7] = 3;
    ragged.stride[6] = 100; ragged.stride[7] = 8;
    ragged.ragged[6] = True;
    ragged.ragged_extents[0] = 1; ragged.ragged_extents[1] = 0; ragged.ragged_extents[2] = 2;
    AddressStreamCfg trailing = ragged;
    trailing.ragged_extents[2] = 0;
    AddressStreamCfg selector = defaultAddressStreamCfg();
    selector.bits_per_beat = 128;
    StreamID sid = StreamID {id: 7, compute_type: ComputeType_IO};
    mkAutoFSM(seq
        dut.set_config(tagged Valid pulse,sid);
        // These ports must not be consumed by a reader/pulse configuration.
        q1.enq(testEOF()); qd.enq(testEOF());
        q0.enq(testData(0,0,0));
        q0.enq(testData(0,3,2));
        while(n<2) seq
            action let r <- dut.request.get;
                if(r.address != 80+zeroExtend(n)*16) $fatal(1,"pulse address");
            endaction
            dut.response.put(42);
            action checkOutput(42,n == 1 ? 3 : 0,2); n<=n+1; endaction
        endseq
        q0.enq(testEOF());
        await(isValid(dut.send_data.dataout)); checkEOF(); await(dut.done);
        action
            if(!q1.notEmpty || !qd.notEmpty) $fatal(1,"unused inputs consumed");
            q1.deq; qd.deq; n<=0;
        endaction
        dut.set_config(tagged Valid addr,sid);
        q0.enq(testData(4,1,0));
        while(n<2) seq
            action let r <- dut.request.get;
                if(r.address != 208+zeroExtend(n)*16) $fatal(1,"scaled address");
            endaction
            dut.response.put(43);
            action checkOutput(43,n==1 ? 1 : 0,0); n<=n+1; endaction
        endseq
        q0.enq(testEOF()); await(isValid(dut.send_data.dataout)); checkEOF(); await(dut.done);
        n<=0;
        dut.set_config(tagged Valid kv,sid);
        // Zero count consumes the request without issuing a phantom read.
        q0.enq(testData(9,0,0)); q1.enq(testData(0,0,0));
        q0.enq(testData(2,2,1)); q1.enq(testData(2,0,0));
        while(n<4) seq
            action let r <- dut.request.get;
                UInt#(64) expected = case(n) 0:2080; 1:2096; 2:2180; default:2196; endcase;
                if(r.address != expected) $fatal(1,"KV address ",fshow(r));
            endaction
            dut.response.put(44);
            action checkOutput(44,n==3 ? 4 : (n==1 ? 1 : 0),n>=2 ? 2 : 0); n<=n+1; endaction
        endseq
        q0.enq(testEOF()); q1.enq(testEOF());
        await(isValid(dut.send_data.dataout)); checkEOF(); await(dut.done);
        n<=0;
        dut.set_config(tagged Valid writer,sid);
        q0.enq(testData(2,2,1)); q1.enq(testData(3,0,0));
        while(n<4) seq
            action
                ChannelMessage m = unpack(testData(70+zeroExtend(n),n==1 || n==3 ? 2 : 0,0));
                m.body = tagged Tag_Data tuple3(tagged Tag_Tile ((1 << 80) | zeroExtend(pack(70+n))), n==1 || n==3 ? 2 : 0,0);
                qd.enq(pack(m));
            endaction
            delay(3);
            action let r <- dut.request.get;
                UInt#(64) expected = case(n) 0:2280; 1:2288; 2:2780; default:2788; endcase;
                if(!r.write || r.address != expected || r.data != zeroExtend(pack(70+n)) || r.bits != 64)
                    $fatal(1,"KV write request ",fshow(r));
                n<=n+1;
            endaction
        endseq
        qd.enq(testEOF()); delay(3);
        action if(dut.done) $fatal(1,"write done before controls end"); endaction
        q0.enq(testEOF()); q1.enq(testEOF()); await(dut.done);
        action if(isValid(dut.send_data.dataout)) $fatal(1,"writer produced output"); n<=0; endaction
        dut.set_config(tagged Valid ragged,sid);
        while(n<3) seq
            action let r <- dut.request.get;
                UInt#(64) expected = case(n) 0:0; 1:200; default:208; endcase;
                if(r.address != expected) $fatal(1,"ragged address ",fshow(r));
            endaction
            dut.response.put(45);
            action checkOutput(45,n==0 ? 1 : (n==2 ? 2 : 0),0); n<=n+1; endaction
        endseq
        await(isValid(dut.send_data.dataout)); checkEOF(); await(dut.done);
        dut.set_config(tagged Valid trailing,sid);
        action let r <- dut.request.get; if(r.address != 0) $fatal(1,"trailing empty address"); endaction
        dut.response.put(46);
        checkOutput(46,2,0);
        await(isValid(dut.send_data.dataout)); checkEOF(); await(dut.done);
        dut.set_config(tagged Valid selector,sid);
        action let r <- dut.request.get; if(r.bits != 128 || r.address != 0) $fatal(1,"selector request"); endaction
        dut.response.put('1);
        action
            ChannelMessage m = unpack(fromMaybe(?,dut.send_data.dataout));
            if(m.body != tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(128'hffffffffffffffffffffffffffffffff),0,0))
                $fatal(1,"selector raw tile/mask");
            dut.send_data.ack;
        endaction
        await(isValid(dut.send_data.dataout)); checkEOF(); await(dut.done);
        dut.set_config(tagged Invalid,sid);
        action if(!dut.done || isValid(dut.send_data.dataout)) $fatal(1,"deallocation"); endaction
        $display("PASS AddressStream pulse/address/KV/write/ragged/unused ports");
    endseq);
endmodule
`endif
