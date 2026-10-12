package PMUTokenDescriptorTest;
import Parameters::*;
import Types::*;
import PMUTokenDescriptor::*;

(* synthesize *)
module mkPMUTokenDescriptorTest(Empty);
    Reg#(UInt#(8)) count <- mkReg(0);
    function Action check(ChannelMessage cm);
        action
            case (compactPMUToken(pack(cm))) matches
                tagged Valid .token: begin
                    ChannelMessage expanded = unpack(expandPMUToken(token));
                    if (expanded != cm) $fatal(1, "Descriptor roundtrip failed");
                end
                tagged Invalid: $fatal(1, "Valid token rejected");
            endcase
        endaction
    endfunction
    rule test (count < 128);
        // Exercise every bucket and varying stop levels, IDs, deallocation flags,
        // and high reference bits. Compare typed messages, not union padding.
        GlobalPortID id = GlobalPortID {
            sid: StreamID { id: 16'hfe00 + zeroExtend(count), compute_type: ComputeType_PMU },
            pid: truncate(count) };
        StopToken st = truncate(count);
        TileSt tst = truncate(count >> 3);
        Tile mask = 1 << count;
        check(ChannelMessage { body: tagged Tag_Data tuple3(tagged Tag_Tile mask, st, tst), id: id });
        Ref ref_value = tuple2(64'hfedcba9876543200 + zeroExtend(pack(count)), unpack(pack(count)[0]));
        check(ChannelMessage { body: tagged Tag_Data tuple3(tagged Tag_Ref ref_value, st, tst), id: id });
        check(ChannelMessage { body: tagged Tag_EndToken, id: id });
        // Zero/multiple-bit masks, data-End, scalar, and high tile bits cannot
        // be silently interpreted as valid token descriptors.
        if (isValid(compactPMUToken(pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile 0, st, tst), id: id})))
            || isValid(compactPMUToken(pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile 3, st, tst), id: id})))
            || isValid(compactPMUToken(pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile (1 << 128), st, tst), id: id})))
            || isValid(compactPMUToken(pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Scalar 1, st, tst), id: id})))
            || isValid(compactPMUToken(pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_EndToken, st, tst), id: id}))))
            $fatal(1, "Unsupported token accepted");
        count <= count + 1;
    endrule
    rule done (count == 128);
        $display("DESCRIPTOR_PASS buckets=128 descriptor_bits=%0d channel_bits=%0d", valueOf(SizeOf#(PMUTokenDescriptor)), valueOf(SizeOf#(ChannelMessageBits)));
        $finish(0);
    endrule
endmodule
endpackage
