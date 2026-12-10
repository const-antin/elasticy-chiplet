import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import UnifiedMeta::*;
import CommitIfc::*;
import TestBase::*;

// Exercise the public legacy config decoder and the shared datapath together.
// Ranks 2 and 4 with held selectors at bit shifts 0, 31 and 124.
// Phase 2 independently stalls recipients; phases 0/1 require II=1.
module mkUnifiedMetaPartitionBoundaryTest(Test);
    let dut <- mkUnifiedMeta(0);
    Reg#(UInt#(12)) cycle <- mkReg(0);
    Reg#(UInt#(2)) phase <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(UInt#(7)) sent <- mkReg(0);
    Reg#(UInt#(7)) selector_sent <- mkReg(0);
    Reg#(Bit#(NUM_PORTS)) taken <- mkReg(0);
    Reg#(UInt#(12)) first_cycle <- mkReg(0);
    Reg#(UInt#(3)) finished_cycles <- mkReg(0);
    Vector#(NUM_PORTS, Wire#(Bool)) acked <- replicateM(mkDWire(False));
    Vector#(NUM_PORTS, Reg#(UInt#(2))) end_count <- replicateM(mkReg(0));
    StreamID config_sid = StreamID {id: 7, compute_type: ComputeType_MU};

    function Bit#(NUM_PORTS) maskFor(UInt#(7) n);
        Bit#(NUM_PORTS) mask = 0;
        case (n % 4)
            0: mask = 0;
            1: mask = '1;
            2: mask = 1;
            3: begin
                for (Integer lane = 0; lane < valueOf(NUM_PORTS); lane = lane + 1)
                    if (lane % 2 == 1) mask[lane] = 1;
            end
        endcase
        return mask;
    endfunction
    function GlobalPortID dataID(UInt#(7) n);
        return GlobalPortID {sid: StreamID {id: zeroExtend(n), compute_type: ComputeType_MU}, pid: truncate(n)};
    endfunction
    function StopToken inputST(UInt#(7) n);
        return n % 4 == 3 ? (n % 16 == 15 ? (phase == 0 ? 3 : 5) : (phase == 0 ? 2 : 4)) : 0;
    endfunction
    function ChannelMessageBits dataBits(UInt#(7) n, Bool output_token);
        StopToken st = inputST(n);
        if (output_token) st = min(st, phase == 0 ? 2 : 4);
        // Distinct full-width payload bits expose incorrect source selection.
        Tile tile = zeroExtend(pack(n + 1)) | (zeroExtend(pack(n + 3)) << (valueOf(SizeOf#(Tile)) - 8));
        ChannelMessage msg = ChannelMessage {id: dataID(n), body: n == 64 ? tagged Tag_EndToken :
            tagged Tag_Data tuple3(tagged Tag_Tile tile, st, unpack(truncate(pack(n))))};
        return pack(msg);
    endfunction

    rule tick;
        cycle <= cycle + 1;
        if (cycle > 1200) begin $display("FAIL Partition timeout"); test_failure(); end
    endrule
    rule configure (!configured);
        Vector#(NUM_PORTS, Maybe#(PortID)) outputs = replicate(tagged Invalid);
        for (Integer lane = 0; lane < valueOf(NUM_PORTS); lane = lane + 1)
            outputs[lane] = tagged Valid fromInteger(lane);
        dut.set_new_config(tagged Valid tagged Tag_Partition PartitionConfig {
            sel_idx: 0, input_idx: 1, output_idx: outputs, min_sel_idx: phase == 0 ? 0 : (phase == 1 ? 31 : 124), hold_rank: phase == 0 ? 2 : 4}, config_sid);
        configured <= True;
        sent <= 0; selector_sent <= 0; taken <= 0;
        finished_cycles <= 0;
        first_cycle <= cycle + 1;
        for (Integer lane = 0; lane < valueOf(NUM_PORTS); lane = lane + 1) end_count[lane] <= 0;
    endrule
    rule feed (configured && sent <= 64);
        Bool selector_end = selector_sent == 16;
        // Selectors cross the low word and reach the highest four selector bits.
        Tile selector = (zeroExtend(maskFor(selector_sent)) << (phase == 0 ? 0 : (phase == 1 ? 31 : 124)));
        dut.recv[0].datain(pack(ChannelMessage {id: dataID(selector_sent + 1), body: selector_end ? tagged Tag_EndToken :
            tagged Tag_Data tuple3(tagged Tag_Tile selector, 3, 1)}));
        dut.recv[1].datain(dataBits(sent, False));
    endrule
    for (Integer lane = 0; lane < valueOf(NUM_PORTS); lane = lane + 1) begin
        rule drain (configured && sent <= 64);
            Bit#(NUM_PORTS) recipients = sent == 64 ? '1 : maskFor(sent / 4);
            Bool expect_valid = recipients[lane] == 1 && taken[lane] == 0;
            let offered = dut.send[lane].dataout;
            if (isValid(offered) != expect_valid) begin
                $display("FAIL Partition offer phase=%0d token=%0d lane=%0d expected=%b", phase, sent, lane, expect_valid);
                test_failure();
            end
            if (offered matches tagged Valid .bits) begin
                ChannelMessage actual = unpack(bits);
                ChannelMessage expected = unpack(dataBits(sent, True));
                if (actual != expected) begin
                    $display("FAIL Partition payload/metadata phase=%0d token=%0d lane=%0d", phase, sent, lane);
                    test_failure();
                end
                Bool ready = phase != 2 || ((cycle + fromInteger(lane * 2)) % 8 >= 3);
                if (ready) begin
                    dut.send[lane].ack;
                    acked[lane] <= True;
                    if (sent == 64) end_count[lane] <= end_count[lane] + 1;
                end
            end
        endrule
    end
    rule monitor (configured && sent <= 64);
        Bit#(NUM_PORTS) recipients = sent == 64 ? '1 : maskFor(sent / 4);
        Bit#(NUM_PORTS) acknowledged = taken | pack(readVReg(acked));
        Bool complete = (acknowledged & recipients) == recipients;
        Bool release_selector = complete && (sent == 64 || sent % 4 == 3);
        if (dut.recv[1].accept != complete || dut.recv[0].accept != release_selector) begin
            $display("FAIL Partition accepts phase=%0d token=%0d complete=%b", phase, sent, complete);
            test_failure();
        end
        if (phase != 2 && (!complete || cycle != first_cycle + zeroExtend(sent))) begin
            $display("FAIL Partition II=1 phase=%0d token=%0d cycle=%0d first=%0d", phase, sent, cycle, first_cycle);
            test_failure();
        end
        if (release_selector) selector_sent <= selector_sent + 1;
        if (complete) begin
            sent <= sent + 1; taken <= 0;
            if (sent == 64) $display("Partition phase=%0d: 64 data plus End completed in %0d cycles", phase, cycle - first_cycle + 1);
        end
        else taken <= acknowledged;
    endrule
    rule finished (configured && sent == 65);
        if (!dut.all_outputs_end_token_dequeued) begin $display("FAIL Partition completion"); test_failure(); end
        for (Integer lane = 0; lane < valueOf(NUM_PORTS); lane = lane + 1) begin
            if (end_count[lane] != 1 || isValid(dut.send[lane].dataout) || dut.recv[lane].accept) begin
                $display("FAIL Partition duplicate End/output lane=%0d", lane); test_failure();
            end
        end
        if (selector_sent != 17) begin $display("FAIL selector consumption count"); test_failure(); end
        finished_cycles <= finished_cycles + 1;
        if (finished_cycles == 3) begin
            if (phase == 2) begin $display("PASS shared Partition rank2/rank4, selector shifts0/31/124, II1, independent stalls and End"); test_success(); end
            else begin phase <= phase + 1; configured <= False; end
        end
    endrule
endmodule
