import Vector::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import Configs::*;
import UnifiedMeta::*;

// Expected traces follow standalone Printer/FilterLastTile/HwSimCounter,
// RepeatStatic, Promote/Flatten/TakeLast and Filter equations. Zero counters
// use the shared Count empty-sequence contract (the standalone untriggered
// zero counter never sets count_complete). Filter tc=0 preserves UInt16 wrap.
// Reconfiguration
// shares one synthesized core. Cases 0..18 are repeated with backpressure.
module mkUnifiedMetaBoundaryTest(Empty);
    let dut <- mkUnifiedMeta(0);
    Reg#(UInt#(8)) scenario <- mkReg(0);
    Reg#(Bool) running <- mkReg(False);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Vector#(2, Reg#(UInt#(16))) sent <- replicateM(mkReg(0));
    Reg#(UInt#(16)) received <- mkReg(0);
    Reg#(UInt#(16)) lastOutputCycle <- mkReg(0);
    Reg#(Bool) ended <- mkReg(False);
    UInt#(8) c = scenario % 19;
    Bool stalled = scenario >= 19;
    Bool ready = !stalled || cycle % 7 >= 3;
    Bool fixedCount = c >= 2 && c <= 7;
    Bool dynamicCount = c == 8;
    Bool counter = fixedCount || dynamicCount;
    Bool triggered = c >= 5;
    UInt#(16) limit = c == 2 || c == 5 ? 0 : (c == 3 || c == 6 ? 3 : 19);
    Bool ranks = c >= 10 && c <= 15;
    StopToken rank = c % 2 == 0 ? 0 : 3;
    Bool filter = c >= 16;
    UInt#(16) totalInputs = c == 0 ? 9 : (c == 1 ? 5 : (counter ? (triggered ? 4 : 0) : (c == 9 ? 3 : 9)));
    UInt#(16) total = c == 1 ? 12 : (counter ? (dynamicCount ? 21 : (triggered ? 3 * limit : limit)) : (c == 9 ? 34 : (c == 14 ? 8 : (c == 15 ? 2 : (c == 16 ? 3 : (c == 17 ? 0 : (c == 18 ? 7 : 8)))))));
    let sid = StreamID {id: 7, compute_type: ComputeType_MU};
    let source = GlobalPortID {sid: StreamID {id: 9, compute_type: ComputeType_IO}, pid: 2};
    let generated = GlobalPortID {sid: sid, pid: 3};
    function Data payload(UInt#(16) n);
        return n % 2 == 0 ? tagged Tag_Tile zeroExtend(pack(n + 40)) : tagged Tag_Ref tuple2(zeroExtend(pack(n + 100)), True);
    endfunction
    function StopToken inputST(UInt#(16) n);
        return truncate(n % 5);
    endfunction
    function TileSt inputTST(UInt#(16) n);
        return truncate(n % 4);
    endfunction
    rule tick(running);
        cycle <= cycle + 1;
        if (cycle > 400) begin $display("FAIL boundary timeout scenario=%0d", scenario); $finish(1); end
    endrule
    rule configure(!running);
        running <= True; cycle <= 1; received <= 0; ended <= False;
        for (Integer i = 0; i < 2; i = i + 1) sent[i] <= 0;
        ReconfigurableMetaUnitConfig cfg = tagged Tag_Printer PrinterConfig {input_idx: 2};
        if (c == 1) cfg = tagged Tag_FilterLastTile FilterLastTileConfig {input_idx: 2, output_idx: 3};
        if (fixedCount) cfg = tagged Tag_Counter CounterConfig {input_idx: triggered ? tagged Valid 2 : tagged Invalid, output_idx: 3, max: limit};
        if (dynamicCount) cfg = tagged Tag_FlatMapCounter FlatMapCounterConfig {input_idx: 2, output_idx: 3};
        if (c == 9) cfg = tagged Tag_RepeatStatic RepeatStaticConfig {input_idx: 2, output_idx: 3, num_repeats: 17};
        if (c == 10 || c == 11) cfg = tagged Tag_Promote PromoteConfig {input_idx: 2, output_idx: 3, rank: rank};
        if (c == 12 || c == 13) cfg = tagged Tag_Flatten FlattenConfig {input_idx: 2, output_idx: 3, rank: rank};
        if (c == 14 || c == 15) cfg = tagged Tag_TakeLast TakeLastConfig {input_idx: 2, output_idx: 3, rank: rank};
        if (filter) cfg = tagged Tag_Filter FilterConfig {data_input_idx: 2, ctr_input_idx: 1, output_idx: 3, inclusive: True, tc: c == 16 ? 4 : (c == 17 ? 1 : 0)};
        dut.set_new_config(tagged Valid cfg, sid);
    endrule
    for (Integer lane = 0; lane < 2; lane = lane + 1) begin
        rule feed(running && sent[lane] < totalInputs && (lane == 0 || filter));
            UInt#(16) n = sent[lane];
            Data p = payload(n);
            if (c == 1) begin
                if (n < 3) p = tagged Tag_Tile (n == 0 ? 0 : (n == 1 ? 1 : 9));
                else p = tagged Tag_Ref tuple2(64'hf123, True);
            end
            if (dynamicCount) p = tagged Tag_Tile (n == 0 ? 0 : (n == 1 ? 2 : 19));
            if (filter && lane == 1) p = tagged Tag_Tile (n == 7 ? 65535 : zeroExtend(pack(n)));
            ChannelMessage msg = ChannelMessage {id: source, body: n + 1 == totalInputs ? tagged Tag_EndToken : tagged Tag_Data tuple3(p, inputST(n), inputTST(n))};
            dut.recv[lane].datain(pack(msg));
        endrule
        rule accepted(running && sent[lane] < totalInputs && (lane == 0 || filter));
            if (dut.recv[lane].accept) begin
                sent[lane] <= sent[lane] + 1;
            end
        endrule
    end
    rule printerII1(running && c == 0 && !stalled && sent[0] < totalInputs);
        if (!dut.recv[0].accept) begin $display("FAIL Printer II1"); $finish(1); end
    endrule
    rule checkPrinter(running && c == 0 && !ended);
        for (Integer lane = 0; lane < valueOf(NUM_PORTS); lane = lane + 1)
            if (isValid(dut.send[lane].dataout)) begin $display("FAIL Printer emitted output"); $finish(1); end
        if (sent[0] == totalInputs && dut.all_outputs_end_token_dequeued) ended <= True;
    endrule
    rule drain(running && c != 0 && !ended && ready);
        if (dut.send[0].dataout matches tagged Valid .bits) begin
            UInt#(16) q = received;
            UInt#(16) n = q;
            Data p = payload(n);
            StopToken st = inputST(n);
            TileSt tst = inputTST(n);
            GlobalPortID id = source;
            if (c == 1) begin
                n = q < 2 ? q : (q < 11 ? 2 : 3);
                Bool last = q < 2 || q == 10;
                p = q == 11 ? tagged Tag_Ref tuple2(64'hf123, True) : tagged Tag_Tile (last ? 1 : 2);
                st = q == 11 ? inputST(n) : (last ? inputST(n) + 1 : 2);
                tst = q == 11 ? inputTST(n) : (last ? inputTST(n) + 1 : 0);
            end
            if (counter) begin
                UInt#(16) invocation = dynamicCount ? (q < 2 ? 1 : 2) : (limit == 0 ? 0 : q / limit);
                UInt#(16) index = dynamicCount ? (q < 2 ? q : q - 2) : (limit == 0 ? 0 : q % limit);
                Bool last = dynamicCount ? q == 1 || q == 20 : index + 1 == limit;
                p = tagged Tag_Tile zeroExtend(pack(index));
                st = last ? (triggered ? inputST(invocation) + 1 : 1) : 0;
                tst = triggered ? inputTST(invocation) : 0;
                id = generated;
            end
            if (c == 9) begin
                n = q / 17; Bool last = q % 17 == 16;
                p = n == 0 ? payload(0) : tagged Tag_Ref tuple2(101, last);
                st = last ? inputST(n) + 1 : 0; tst = inputTST(n);
            end
            if (c == 10 || c == 11) st = st >= rank ? st + 1 : st;
            if (c == 12 || c == 13) st = st >= rank ? st - 1 : st;
            if (c == 15) begin n = q * 4 + 3; p = payload(n); st = inputST(n); tst = inputTST(n); end
            ChannelMessage actual = unpack(bits);
            ChannelMessage expected = ChannelMessage {id: id, body: q == total ? tagged Tag_EndToken : tagged Tag_Data tuple3(p, st, tst)};
            if (q > total || bits != pack(expected)) begin $display("FAIL boundary scenario=%0d q=%0d expected ", scenario, q, fshow(expected), " actual ", fshow(actual)); $finish(1); end
            if (!stalled && counter && q > 0 && q < total && cycle != lastOutputCycle + 1) begin $display("FAIL counter II1 case %0d", scenario); $finish(1); end
            lastOutputCycle <= cycle;
            dut.send[0].ack; received <= q + 1;
            if (q == total) ended <= True;
        end else if (!stalled && (c == 1 || c == 9 || (ranks && c != 15)) && received < total) begin
            $display("FAIL boundary II1 scenario=%0d cycle=%0d q=%0d", scenario, cycle, received); $finish(1);
        end
    endrule
    rule nextCase(running && ended && sent[0] == totalInputs && (!filter || sent[1] == totalInputs) && dut.all_outputs_end_token_dequeued);
        $display("PASS boundary scenario %0d", scenario);
        if (scenario == 37) begin $display("PASS shared MU boundary suite: Printer, markers, counts, repeat, ranks, inclusive Filter; stalls and End"); $finish(0); end
        scenario <= scenario + 1; running <= False;
    endrule
endmodule
