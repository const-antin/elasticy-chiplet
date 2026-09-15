import AddressStream::*;
import Configs::*;
import Parameters::*;
import Types::*;
import Vector::*;
import GetPut::*;
import StmtFSM::*;
import CommitIfc::*;
import FIFOF::*;

function ChannelMessageBits indexedPulseData(UInt#(64) value, StopToken st, TileSt lt);
    return pack(ChannelMessage {
        id: GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_IO}, pid: 0},
        body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)), st, lt)});
endfunction

function ChannelMessageBits indexedPulseEOF();
    return pack(ChannelMessage {
        id: GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_IO}, pid: 0},
        body: tagged Tag_EndToken});
endfunction

// Scenario 0 reproduces the IO731 shape [0,8,8] case: rank-2 control plus two
// physical walk axes must produce terminal st=4. Scenario 1 checks a nonzero
// trigger, ignored low-rank controls, and different stop ranks/indices across
// walks. Scenario 2 proves that ordinary Address retains its original stops.
module mkAddressStreamIndexedPulseScenario#(Integer scenario)(Empty);
    AddressStream dut <- mkAddressStream;
    FIFOF#(ChannelMessageBits) controls <- mkFIFOF;
    Reg#(UInt#(16)) cycles <- mkReg(0);
    Reg#(UInt#(9)) beat <- mkReg(0);
    Reg#(Bool) secondSent <- mkReg(False);
    Reg#(Maybe#(ChannelMessageBits)) held <- mkReg(tagged Invalid);

    rule watchdog;
        cycles <= cycles + 1;
        if (cycles == 2000) $fatal(1, "FAIL IndexedPulse timeout");
    endrule
    rule drive_control;
        dut.recv_control0.datain(controls.first);
    endrule
    rule pop_control (dut.recv_control0.accept);
        controls.deq;
    endrule
    rule feed_second_index (scenario == 1 && beat == 64 && !secondSent);
        controls.enq(indexedPulseData(3, 4, 3));
        secondSent <= True;
    endrule

    AddressStreamCfg c = defaultAddressStreamCfg();
    c.shape[6] = 8; c.shape[7] = 8;
    c.stride[6] = 64; c.stride[7] = 8;
    c.base = 32; c.bits_per_beat = 64;
    if (scenario == 2)
        c.start = tagged Address {input_idx: 0, scale: 4096};
    else
        c.start = tagged IndexedPulse {input_idx: 0, scale: 4096, trigger_rank: scenario == 1 ? 2 : 0};

    mkAutoFSM(seq
        dut.set_config(tagged Valid c, StreamID {id: 7, compute_type: ComputeType_IO});
        if (scenario == 1) seq
            // This control is consumed, but its rank is below trigger_rank.
            controls.enq(indexedPulseData(9, 1, 7));
            await(!controls.notEmpty);
            delay(5);
            action if (dut.request_ready) $fatal(1, "FAIL IndexedPulse launched below trigger rank"); endaction
            controls.enq(indexedPulseData(1, 2, 1));
        endseq
        else controls.enq(indexedPulseData(3, 2, 1));
        while (beat < (scenario == 1 ? 128 : 64)) seq
            action
                let req <- dut.request.get;
                UInt#(9) walkBeat = beat%64;
                UInt#(64) index = scenario == 1 && beat < 64 ? 1 : 3;
                UInt#(64) expected = 32 + index*4096 + zeroExtend(walkBeat/8)*64 + zeroExtend(walkBeat%8)*8;
                if (req.address != expected || req.write || req.bits != 64)
                    $fatal(1, "FAIL IndexedPulse address beat=%0d got ", beat, fshow(req));
            endaction
            dut.response.put(zeroExtend(pack(beat)));
            action held <= dut.send_data.dataout; endaction
            delay(3);
            action
                // Buffered output stays stable while later reads may issue.
                if (dut.send_data.dataout != held)
                    $fatal(1, "FAIL IndexedPulse output changed under backpressure");
                ChannelMessage m = unpack(fromMaybe(?, dut.send_data.dataout));
                UInt#(9) walkBeat = beat%64;
                StopToken terminalSt = scenario == 0 ? 4 : (scenario == 1 && beat >= 64 ? 4 : 2);
                StopToken expectedSt = walkBeat == 63 ? terminalSt : (walkBeat%8 == 7 ? 1 : 0);
                TileSt expectedLt = scenario == 2 ? 0 : (scenario == 1 && beat >= 64 ? 3 : 1);
                if (m.body != tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(beat)), expectedSt, expectedLt))
                    $fatal(1, "FAIL IndexedPulse boundary scenario=%0d beat=%0d expected st=%0d lt=%0d got ",
                        scenario, beat, expectedSt, expectedLt, fshow(m));
                dut.send_data.ack;
                beat <= beat + 1;
            endaction
        endseq
        controls.enq(indexedPulseEOF());
        await(isValid(dut.send_data.dataout));
        action
            if (dut.send_data.dataout != tagged Valid indexedPulseEOF() || dut.done)
                $fatal(1, "FAIL IndexedPulse EOF/ack");
            dut.send_data.ack;
        endaction
        await(dut.done);
        $display("PASS AddressStream IndexedPulse scenario %0d", scenario);
    endseq);
endmodule

(* synthesize *)
module mkAddressStreamIndexedPulseTest(Empty);
    let m <- mkAddressStreamIndexedPulseScenario(0);
endmodule

(* synthesize *)
module mkAddressStreamIndexedPulseTriggerTest(Empty);
    let m <- mkAddressStreamIndexedPulseScenario(1);
endmodule

(* synthesize *)
module mkAddressStreamAddressIsolationTest(Empty);
    let m <- mkAddressStreamIndexedPulseScenario(2);
endmodule

(* synthesize *)
module mkAddressStreamIndexedPulseConfigTest(Empty);
    rule check;
        AddressStreamCfg c = defaultAddressStreamCfg();
        c.direction = tagged Read {output_idx: 2};
        c.start = tagged IndexedPulse {input_idx: 1, scale: 4096, trigger_rank: 2};
        match {.ins, .outs} = decodeIOUnitIndices(tagged Tag_AddressStream c);
        if (ins[0] != tagged Valid 1 || isValid(ins[1]) || isValid(ins[2]) || outs[0] != tagged Valid 2)
            $fatal(1, "FAIL IndexedPulse port decode");
        $display("PASS AddressStream IndexedPulse port decode");
        $finish(0);
    endrule
endmodule
