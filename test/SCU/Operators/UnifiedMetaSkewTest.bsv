import Vector::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import Configs::*;
import UnifiedMeta::*;

// Longer Rotate/ParallelHelper streams, unequal PromoteOuter lengths,
// and independently starved ParallelSync inputs with asymmetric output stalls.
module mkUnifiedMetaSkewTest(Empty);
    Reg#(UInt#(16)) scenario <- mkReg(5);
    Reg#(Bool) running <- mkReg(False);
    let dut <- mkUnifiedMeta(0);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Vector#(2, Reg#(UInt#(16))) sent <- replicateM(mkReg(0));
    Vector#(2, Reg#(UInt#(16))) received <- replicateM(mkReg(0));
    Vector#(2, Reg#(Bool)) ended <- replicateM(mkReg(False));
    Bool two_inputs = scenario == 4 || scenario == 6 || scenario == 7 || scenario == 9 || scenario == 11;
    Bool two_outputs = scenario == 2 || scenario == 5 || scenario == 7 || scenario == 8 || scenario == 10 || scenario == 12;
    let sid = StreamID {id: truncate(scenario + 1), compute_type: ComputeType_MU};
    function GlobalPortID identity(UInt#(16) lane);
        return GlobalPortID {sid: sid, pid: truncate(lane)};
    endfunction
    function StopToken inputST(UInt#(16) lane, UInt#(16) n);
        return truncate((n + lane) % 3);
    endfunction
    function Data inputPayload(UInt#(16) lane, UInt#(16) n);
        Bool refs = scenario == 0 || scenario == 1 || scenario == 2 || scenario == 3 || scenario == 5 || scenario == 12;
        if (refs && n % 2 == 1)
            return tagged Tag_Ref tuple2(zeroExtend(pack(n + 100)), True);
        else if (scenario == 4 && lane == 1)
            return tagged Tag_Tile zeroExtend(pack(n));
        else return tagged Tag_Tile zeroExtend(pack(lane * 16 + n + 1));
    endfunction
    Bool case_done = ended[0] && (!two_outputs || ended[1]) && sent[0] == (scenario == 6 ? 14 : 13) && (!two_inputs || sent[1] == 13) && dut.all_outputs_end_token_dequeued;
    rule tick(running);
        cycle <= cycle + 1;
        if (cycle > 150) begin $display("FAIL routing timeout case %0d", scenario); $finish(1); end
    endrule
    rule next_case(running && case_done);
        if (scenario == 12) begin
            $display("PASS shared MU skew: Rotate/ParallelHelper 12 tokens, PromoteOuter 13:12 lengths, ParallelSync input starvation and stalls"); $finish(0);
        end
        scenario <= scenario == 7 ? 12 : scenario + 1; running <= False;
    endrule
    rule configure(!running);
        running <= True; cycle <= 1;
        for (Integer i = 0; i < 2; i = i + 1) begin
            sent[i] <= 0; received[i] <= 0; ended[i] <= False;
        end
        Vector#(NUM_PORTS, Maybe#(PortID)) ports = replicate(tagged Invalid);
        ports[0] = tagged Valid 0; ports[1] = tagged Valid 1;
        Vector#(2, PortID) pair_ports = replicate(0); pair_ports[1] = 1;
        ReconfigurableMetaUnitConfig cfg = tagged Tag_Promote PromoteConfig {input_idx: 0, output_idx: 0, rank: 1};
        case (scenario)
            1: cfg = tagged Tag_Flatten FlattenConfig {input_idx: 0, output_idx: 0, rank: 1};
            2: cfg = tagged Tag_Broadcast BroadcastConfig {input_idx: 0, output_idx: ports};
            3: cfg = tagged Tag_TakeLast TakeLastConfig {input_idx: 0, output_idx: 0, rank: 1};
            4: cfg = tagged Tag_Filter FilterConfig {data_input_idx: 0, ctr_input_idx: 1, output_idx: 0, inclusive: False, tc: 4};
            5: cfg = tagged Tag_Rotate RotateConfig {input_idx: 0, output_idx: pair_ports};
            6: cfg = tagged Tag_PromoteOuter PromoteOuterConfig {input_idx: pair_ports, output_idx: 0};
            7: cfg = tagged Tag_ParallelSync ParallelSyncConfig {input_idx: pair_ports, output_idx: pair_ports};
            8: cfg = tagged Tag_Parallelize ParallelizeConfig {input_idx: 0, output_idx: ports, par_factor: 2, grid_rows: 2, grid_cols: 2};
            9: cfg = tagged Tag_Deparallelize DeparallelizeConfig {input_idx: ports, output_idx: 0};
            10: cfg = tagged Tag_StepParallelize StepParallelizeConfig {input_idx: 0, output_idx: ports, par_factor: 2, rank: 1, switch_cycles: replicate(1)};
            11: cfg = tagged Tag_StepDeparallelize StepDeparallelizeConfig {input_idx: ports, output_idx: 0, par_factor: 2, rank: 1, switch_cycles: replicate(1)};
            12: cfg = tagged Tag_ParallelHelper ParallelHelperConfig {input_idx: 0, output_idx: pair_ports};
        endcase
        dut.set_new_config(tagged Valid cfg, sid);
    endrule
    for (Integer lane = 0; lane < 2; lane = lane + 1) begin
        // Feed and accept monitoring deliberately live in separate rules.
        rule feed(running && sent[lane] < (scenario == 6 && lane == 0 ? 14 : 13) && (lane == 0 || two_inputs) && cycle >= fromInteger(lane * 4 + 1) && cycle % 11 != fromInteger(lane + 3));
            ChannelMessage msg = ChannelMessage {id: identity(fromInteger(lane)), body: tagged Tag_EndToken};
            if (sent[lane] < (scenario == 6 && lane == 0 ? 13 : 12))
                msg.body = tagged Tag_Data tuple3(inputPayload(fromInteger(lane), sent[lane]), inputST(fromInteger(lane), sent[lane]), truncate(sent[lane] % 2));
            dut.recv[lane].datain(pack(msg));
        endrule
        rule accepted(running && (lane == 0 || two_inputs));
            if (dut.recv[lane].accept) sent[lane] <= sent[lane] + 1;
        endrule
        rule drain(running && (lane == 0 || two_outputs));
            // Pair/multicast can acknowledge one output several cycles before
            // the other. Accepted copies must never be offered again.
            Bool ready = scenario < 2 || (lane == 0 ? cycle % 5 != 2 : cycle % 7 >= 3);
            if (dut.send[lane].dataout matches tagged Valid .bits) begin
                if (ended[lane]) begin $display("FAIL repeated End case %0d lane %0d", scenario, lane); $finish(1); end
                if (ready) begin
                    UInt#(16) q = received[lane];
                    UInt#(16) n = q;
                    UInt#(16) source = 0;
                    UInt#(16) total = 12;
                    if (scenario == 3) begin n = q * 2 + 1; total = 6; end
                    if (scenario == 4) begin n = q + 1; total = 3; end
                    if (scenario == 5 || scenario == 8 || scenario == 12) begin n = q * 2 + fromInteger(lane); total = 6; end
                    if (scenario == 6 || scenario == 9) begin n = q / 2; source = q % 2; total = scenario == 6 ? 25 : 24; end
                    if (scenario == 7) source = fromInteger(lane);
                    if (scenario == 10) begin
                        total = lane == 0 ? 3 : 1;
                        n = lane == 0 ? (q < 2 ? q : 3) : 2;
                    end
                    if (scenario == 11) begin
                        total = scenario == 6 ? 25 : 24;
                        case (q)
                            0: begin source = 0; n = 0; end
                            1: begin source = 0; n = 1; end
                            2: begin source = 1; n = 0; end
                            3: begin source = 0; n = 2; end
                            4: begin source = 1; n = 1; end
                            5: begin source = 0; n = 3; end
                            6: begin source = 1; n = 2; end
                            7: begin source = 1; n = 3; end
                        endcase
                    end
                    StopToken st = inputST(source, n);
                    TileSt tst = truncate(n % 2);
                    if (scenario == 0 && st >= 1) st = st + 1;
                    if (scenario == 1 && st >= 1) st = st - 1;
                    if (scenario == 6 && q == 24) begin st = st + 1; tst = tst + 1; end
                    if (scenario == 7) st = inputST(1, n);
                    if (scenario == 8) st = q == 0 ? 1 : tst + 2;
                    if (scenario == 9 && source == 0) st = 0;
                    if (scenario == 11) st = min(st, 1);
                    ChannelMessage expected = ChannelMessage {id: identity(source), body: tagged Tag_Data tuple3(inputPayload(source, n), st, tst)};
                    if (q == total) begin
                        UInt#(16) end_source = scenario == 7 ? fromInteger(lane) : (scenario == 6 ? 1 : ((scenario == 9 || scenario == 11) ? 1 : 0));
                        expected = ChannelMessage {id: identity(end_source), body: tagged Tag_EndToken};
                    end
                    ChannelMessage actual = unpack(bits);
                    if (q > total || bits != pack(expected)) begin
                        $display("FAIL routing case %0d lane %0d q %0d expected ", scenario, lane, q, fshow(expected), " got ", fshow(actual)); $finish(1);
                    end
                    if (scenario < 2 && q < 4 && cycle != q + 1) begin
                        $display("FAIL II1 routing case %0d cycle %0d q %0d", scenario, cycle, q); $finish(1);
                    end
                    dut.send[lane].ack;
                    if (q == total) ended[lane] <= True;
                    received[lane] <= q + 1;
                end
            end
        endrule
    end
endmodule
