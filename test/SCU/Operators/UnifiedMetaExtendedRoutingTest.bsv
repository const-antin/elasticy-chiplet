import Vector::*;
import RegFile::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import Configs::*;
import UnifiedMeta::*;

// Fixed expected traces transcribed from standalone operators' traversal:
// grid row resets, qualifying stop-token switch counts, ended-lane skipping,
// multicast and reference group expansion. No DUT state is used by the oracle.
module mkUnifiedMetaExtendedRoutingTest(Empty);
    RegFile#(Bit#(12), Bit#(24)) traceROM <- mkRegFileLoad("test/SCU/Operators/UnifiedMetaExtendedRoutingExpected.mem", 0, 4095);
    let dut <- mkUnifiedMeta(0);
    Reg#(UInt#(8)) scenario <- mkReg(0);
    UInt#(8) c = scenario % 15;
    Reg#(Bool) running <- mkReg(False);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Vector#(4, Reg#(UInt#(16))) sent <- replicateM(mkReg(0));
    Vector#(4, Reg#(UInt#(16))) received <- replicateM(mkReg(0));
    Vector#(4, Reg#(Bool)) ended <- replicateM(mkReg(False));
    let sid = StreamID {id: 5, compute_type: ComputeType_MU};
    function UInt#(16) inputLength(Integer lane);
        UInt#(16) n = 0;
        case (c)
            0: begin if (lane == 0) n = 24; end
            1: begin if (lane == 0) n = 24; end
            2: begin if (lane == 0) n = 32; end
            3: begin if (lane == 0) n = 32; end
            4: begin if (lane == 0) n = 4; if (lane == 1) n = 9; if (lane == 2) n = 6; end
            5: begin if (lane == 0) n = 4; if (lane == 1) n = 9; if (lane == 2) n = 6; if (lane == 3) n = 12; end
            6: begin if (lane == 0) n = 4; if (lane == 1) n = 9; if (lane == 2) n = 6; end
            7: begin if (lane == 0) n = 4; if (lane == 1) n = 9; if (lane == 2) n = 6; if (lane == 3) n = 12; end
            8: begin if (lane == 0) n = 13; end
            9: begin if (lane == 0) n = 13; end
            10: begin if (lane == 0) n = 13; end
            11: begin if (lane == 0) n = 3; if (lane == 1) n = 14; end
            12: begin if (lane == 0) n = 8; if (lane == 1) n = 6; end
            13: begin if (lane == 0) n = 3; if (lane == 1) n = 14; end
            14: begin if (lane == 0) n = 8; if (lane == 1) n = 6; end
        endcase
        return n;
    endfunction
    function UInt#(16) outputLength(Integer lane);
        UInt#(16) n = 0;
        case (c)
            0: begin if (lane == 0) n = 10; if (lane == 1) n = 10; if (lane == 2) n = 6; end
            1: begin if (lane == 0) n = 10; if (lane == 1) n = 6; if (lane == 2) n = 6; if (lane == 3) n = 5; end
            2: begin if (lane == 0) n = 9; if (lane == 1) n = 13; if (lane == 2) n = 12; end
            3: begin if (lane == 0) n = 8; if (lane == 1) n = 8; if (lane == 2) n = 9; if (lane == 3) n = 10; end
            4: begin if (lane == 0) n = 17; end
            5: begin if (lane == 0) n = 28; end
            6: begin if (lane == 0) n = 17; end
            7: begin if (lane == 0) n = 28; end
            8: begin if (lane == 0) n = 13; end
            9: begin if (lane == 0) n = 13; if (lane == 1) n = 13; if (lane == 2) n = 13; end
            10: begin if (lane == 0) n = 13; if (lane == 1) n = 13; if (lane == 2) n = 13; if (lane == 3) n = 13; end
            11: begin if (lane == 0) n = 4; end
            12: begin if (lane == 0) n = 6; end
            13: begin if (lane == 0) n = 5; end
            14: begin if (lane == 0) n = 3; end
        endcase
        return n;
    endfunction
    function ChannelMessage expected(Integer lane, UInt#(16) q);
        UInt#(16) key = zeroExtend(c) * 256 + fromInteger(lane) * 64 + q;
        Bit#(24) entry = traceROM.sub(truncate(pack(key)));
        UInt#(16) n = zeroExtend(unpack(entry[7:0]));
        UInt#(16) src = zeroExtend(unpack(entry[9:8]));
        StopToken st = unpack(zeroExtend(entry[13:10]));
        TileSt tst = unpack(zeroExtend(entry[17:14]));
        Bool terminal = unpack(entry[18]);
        Data p = c >= 11 || n % 2 == 0 ? tagged Tag_Tile zeroExtend(pack(src * 100 + n + 1)) : tagged Tag_Ref tuple2(zeroExtend(pack(src * 100 + n + 1)), True);
        return ChannelMessage {id: GlobalPortID {sid: sid, pid: c >= 11 ? 0 : truncate(src)}, body: terminal ? tagged Tag_EndToken : tagged Tag_Data tuple3(p, st, tst)};
    endfunction
    rule tick(running);
        cycle <= cycle + 1;
        if (cycle > 500) begin $display("FAIL extended routing timeout case %0d", scenario); $finish(1); end
    endrule
    rule configure(!running);
        running <= True; cycle <= 1;
        for (Integer i = 0; i < 4; i = i + 1) begin sent[i] <= 0; received[i] <= 0; ended[i] <= False; end
        Vector#(NUM_PORTS, Maybe#(PortID)) ports = replicate(tagged Invalid);
        Vector#(NUM_PORTS, UInt#(8)) switches = newVector;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            switches[i] = fromInteger(i + 2);
            if (fromInteger(i) < (c == 0 || c == 2 || c == 4 || c == 6 || c == 9 ? 3 : (c == 8 ? 1 : 4))) ports[i] = tagged Valid fromInteger(3 - i);
        end
        ReconfigurableMetaUnitConfig cfg = tagged Tag_Printer PrinterConfig {input_idx: 0};
        case (c)
            0: cfg = tagged Tag_Parallelize ParallelizeConfig {input_idx: 3, output_idx: ports, par_factor: 3, grid_rows: 3, grid_cols: 5};
            1: cfg = tagged Tag_Parallelize ParallelizeConfig {input_idx: 3, output_idx: ports, par_factor: 4, grid_rows: 3, grid_cols: 5};
            2: cfg = tagged Tag_StepParallelize StepParallelizeConfig {input_idx: 3, output_idx: ports, par_factor: 3, rank: 2, switch_cycles: switches};
            3: cfg = tagged Tag_StepParallelize StepParallelizeConfig {input_idx: 3, output_idx: ports, par_factor: 4, rank: 2, switch_cycles: switches};
            4: cfg = tagged Tag_Deparallelize DeparallelizeConfig {input_idx: ports, output_idx: 3};
            5: cfg = tagged Tag_Deparallelize DeparallelizeConfig {input_idx: ports, output_idx: 3};
            6: cfg = tagged Tag_StepDeparallelize StepDeparallelizeConfig {input_idx: ports, output_idx: 3, par_factor: 3, rank: 2, switch_cycles: switches};
            7: cfg = tagged Tag_StepDeparallelize StepDeparallelizeConfig {input_idx: ports, output_idx: 3, par_factor: 4, rank: 2, switch_cycles: switches};
            8: cfg = tagged Tag_Broadcast BroadcastConfig {input_idx: 3, output_idx: ports};
            9: cfg = tagged Tag_Broadcast BroadcastConfig {input_idx: 3, output_idx: ports};
            10: cfg = tagged Tag_Broadcast BroadcastConfig {input_idx: 3, output_idx: ports};
            11: cfg = tagged Tag_ExpandRef ExpandRefConfig {input_data: 3, input_ref: 1, output_idx: 2, rank: 2};
            12: cfg = tagged Tag_ExpandRef ExpandRefConfig {input_data: 3, input_ref: 1, output_idx: 2, rank: 2};
            13: cfg = tagged Tag_RepeatRef RepeatRefConfig {input_data: 3, input_ref: 1, output_idx: 2, rank: 2};
            14: cfg = tagged Tag_RepeatRef RepeatRefConfig {input_data: 3, input_ref: 1, output_idx: 2, rank: 2};
        endcase
        dut.set_new_config(tagged Valid cfg, sid);
    endrule
    for (Integer lane = 0; lane < 4; lane = lane + 1) begin
        rule feed(running && sent[lane] < inputLength(lane) && (scenario >= 15 || (cycle >= fromInteger(lane * 3 + 1) && cycle % 11 != fromInteger(lane + 3))));
            let n = sent[lane];
            UInt#(16) value = fromInteger(lane * 100) + n + 1;
            Data p = c >= 11 || n % 2 == 0 ? tagged Tag_Tile zeroExtend(pack(value)) : tagged Tag_Ref tuple2(zeroExtend(pack(value)), True);
            dut.recv[lane].datain(pack(ChannelMessage {id: GlobalPortID {sid: sid, pid: c >= 11 ? 0 : fromInteger(lane)}, body: n + 1 == inputLength(lane) ? tagged Tag_EndToken : tagged Tag_Data tuple3(p, truncate((n + fromInteger(lane)) % 4), truncate(n % 3))}));
        endrule
        rule accepted(running && sent[lane] < inputLength(lane));
            if (dut.recv[lane].accept) sent[lane] <= sent[lane] + 1;
        endrule
        rule noRepeatedEnd(running && ended[lane]);
            if (isValid(dut.send[lane].dataout)) begin $display("FAIL extended repeated End"); $finish(1); end
        endrule
        rule drain(running && !ended[lane] && outputLength(lane) != 0);
            if (dut.send[lane].dataout matches tagged Valid .bits) begin
                if (ended[lane]) begin $display("FAIL extended repeated End"); $finish(1); end
                if (scenario >= 15 || cycle % 7 >= fromInteger(lane)) begin
                    ChannelMessage exp = expected(lane, received[lane]);
                    ChannelMessage got = unpack(bits);
                    if (received[lane] >= outputLength(lane) || bits != pack(exp)) begin $display("FAIL extended case=%0d lane=%0d q=%0d expected ", scenario, lane, received[lane], fshow(exp), " actual ", fshow(got)); $finish(1); end
                    dut.send[lane].ack;
                    received[lane] <= received[lane] + 1;
                    if (received[lane] + 1 == outputLength(lane)) ended[lane] <= True;
                end
            end
        endrule
    end
    rule scatterII1(running && scenario >= 15 && (c < 4 || (c >= 8 && c <= 10)) && sent[0] < inputLength(0));
        if (!dut.recv[0].accept) begin $display("FAIL extended scatter/multicast II1 case=%0d", c); $finish(1); end
    endrule
    Bool done = True;
    for (Integer i = 0; i < 4; i = i + 1) done = done && sent[i] == inputLength(i) && (outputLength(i) == 0 || ended[i]);
    rule nextCase(running && done && dut.all_outputs_end_token_dequeued);
        $display("PASS extended routing case %0d", scenario);
        if (scenario == 29) begin $display("PASS shared extended routing factors 3/4, unequal lengths, skew, multicast maps, scatter/multicast II1, tile reference expansion, asymmetric End"); $finish(0); end
        scenario <= scenario + 1; running <= False;
    endrule
endmodule
