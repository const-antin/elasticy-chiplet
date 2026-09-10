import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import CommitIfc::*;
import StepParallelize::*;

// Checks direct transfer on the first cycle, per-message IDs, grid/rank
// routing, II=1, independent stalls, End exactly once, and configuration reset.
(* synthesize *)
module mkStepParallelizeDirectTest(Empty);
    let dut <- mkStepParallelize(0);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(8)) scenario <- mkReg(0);
    Reg#(Bool) checking_end <- mkReg(False);
    Reg#(Bool) configuring <- mkReg(True);
    Reg#(UInt#(8)) tx <- mkReg(0);
    Vector#(NUM_PORTS, Reg#(Bool)) ended <- replicateM(mkReg(False));
    Vector#(NUM_PORTS, Wire#(Bool)) acked <- replicateM(mkDWire(False));
    function UInt#(8) factor(UInt#(8) s);
        return (s % 3) + 2;
    endfunction
    function UInt#(8) length(UInt#(8) s);
        return s < 3 ? 20 : (s < 6 ? factor(s) : (s < 9 ? 1 : 0));
    endfunction
    function UInt#(8) laneFor(UInt#(8) n, UInt#(8) pf);
        UInt#(8) lane = 0;
        UInt#(8) hits = 0;
        for (UInt#(8) i = 0; i < 20; i = i + 1) begin
            if (i < n && i % 3 >= 1) begin
                hits = hits + 1;
                if (hits >= lane + 1) begin
                    hits = 0;
                    lane = (lane + 1 == pf) ? 0 : lane + 1;
                end
            end
        end
        return scenario < 3 ? lane : n % pf;
    endfunction
    function GlobalPortID source(UInt#(8) n);
        return GlobalPortID { sid: StreamID { id: extend(n), compute_type: ComputeType_MU }, pid: truncate(n) };
    endfunction
    function Bool ready(Integer k);
        return scenario == 0 || cycle % fromInteger(k+2) == 0;
    endfunction
    rule tick;
        cycle <= cycle + 1;
        if (cycle > 1000) begin
            $display("FAIL timeout"); $finish(1);
        end
    endrule
    function UInt#(8) switchCycles(Integer k);
        return fromInteger(k+1);
    endfunction
    rule configure(configuring);
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) outputs = replicate(tagged Invalid);
        for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1)
            if (fromInteger(k) < factor(scenario)) outputs[k] = tagged Valid fromInteger(k);
        dut.set_new_config(tagged Valid tagged Tag_StepParallelize StepParallelizeConfig {
                input_idx: 0, output_idx: outputs, par_factor: factor(scenario),
                rank: scenario < 3 ? 1 : 0, switch_cycles: scenario < 3 ? genWith(switchCycles) : replicate(1)
        });
        configuring <= False;
        tx <= 0;
        for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) ended[k] <= False;
    endrule
    rule drive(!configuring && !checking_end);
        ChannelMessageBody body = tx < length(scenario)
            ? tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(tx)), truncate(tx % 3), 2)
            : tagged Tag_EndToken;
        dut.recv.datain(pack(ChannelMessage {body: body, id: source(tx)}));
    endrule
    for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
        rule check(!configuring && !checking_end);
            if (dut.send[k].dataout() matches tagged Valid .bits) begin
                ChannelMessage msg = unpack(bits);
                if (msg.id != source(tx) || ended[k]) begin
                    $display("FAIL source ID or duplicate End"); $finish(1);
                end
                if (tx < length(scenario)) begin
                    UInt#(8) n = tx;
                    UInt#(8) pf = factor(scenario);
                    StopToken expected_st = truncate(n % 3);
                    if (fromInteger(k) != laneFor(n, pf) ||
                        msg.body != tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(tx)), expected_st, 2)) begin
                        $display("FAIL data scenario=%0d tx=%0d lane=%0d", scenario, tx, k); $finish(1);
                    end
                end else if (fromInteger(k) >= factor(scenario) || msg.body != tagged Tag_EndToken) begin
                    $display("FAIL End recipient"); $finish(1);
                end
                if (ready(k)) begin
                    dut.send[k].ack();
                    acked[k] <= True;
                end
            end else if (tx < length(scenario) && fromInteger(k) == laneFor(tx, factor(scenario))) begin
                $display("FAIL missing direct output"); $finish(1);
            end
        endrule
    end
    rule verify_end(checking_end);
                if (!dut.all_outputs_end_token_dequeued()) begin
                    $display("FAIL End completion metadata"); $finish(1);
                end
                if (scenario == 12) begin
                    $display("PASS StepParallelize direct trace, factors 2/3/4, stalls, singleton, empty, reconfiguration");
                    $finish(0);
                end
        checking_end <= False;
        configuring <= True;
    endrule
    rule advance(!configuring && !checking_end);
        for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1)
            if (tx == length(scenario) && acked[k]) ended[k] <= True;
        Bool expected_accept = False;
        if (tx < length(scenario)) begin
            expected_accept = acked[laneFor(tx, factor(scenario))];
        end else begin
            expected_accept = True;
            for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1)
                if (fromInteger(k) < factor(scenario))
                    expected_accept = expected_accept && (ended[k] || acked[k]);
        end
        if (dut.recv.accept() != expected_accept) begin
            $display("FAIL premature or missing upstream ack"); $finish(1);
        end
        if (tx < length(scenario) && scenario == 0 && !dut.recv.accept()) begin
            $display("FAIL II=1"); $finish(1);
        end
        if (dut.recv.accept()) begin
            if (tx < length(scenario)) tx <= tx + 1;
            else begin
                scenario <= scenario + 1;
                checking_end <= True;
            end
        end
    endrule
endmodule
