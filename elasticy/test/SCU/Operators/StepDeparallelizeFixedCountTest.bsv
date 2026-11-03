import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import ConfigReg::*;
import StepDeparallelize::*;

// Two query batches: lane 0 owns one head, lane 1 owns seven heads.
// Every head spans two physical tiles. Stall the output periodically.
(* synthesize *)
module mkStepDeparallelizeFixedCountTest(Empty);
    let dut <- mkStepDeparallelize(0);
    Reg#(Bool) configuring <- mkReg(True);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Vector#(2, Reg#(UInt#(8))) tx <- replicateM(mkReg(0));
    Vector#(2, Reg#(Bool)) ended <- replicateM(mkReg(False));
    Reg#(UInt#(8)) received <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);
    Reg#(UInt#(8)) grace <- mkReg(0);
    let source = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    rule tick;
        cycle <= cycle+1;
        if (cycle > 1000) begin $display("FAIL timeout"); $finish(1); end
    endrule
    rule configure(configuring);
        Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) inputs = replicate(tagged Invalid);
        inputs[0]=tagged Valid 0; inputs[1]=tagged Valid 1;
        Vector#(NUM_PORTS, UInt#(8)) counts=replicate(1);
        counts[0]=1; counts[1]=7;
        dut.set_new_config(tagged Valid tagged Tag_StepDeparallelize StepDeparallelizeConfig {
            input_idx: inputs, output_idx: 0, par_factor: 2, rank: 3, switch_cycles: counts });
        configuring <= False;
    endrule
    for (Integer k=0; k<2; k=k+1) begin
        rule drive(!configuring && !ended[k]);
            UInt#(8) limit = k==0 ? 4 : 28;
            UInt#(8) value = k==0 ? (tx[k]/2)*16+tx[k]%2 : (tx[k]/14)*16+2+tx[k]%14;
            StopToken st = tx[k]%2==0 ? 2 : 3;
            ChannelMessageBody body = tx[k] < limit
                ? tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)), st, 2)
                : tagged Tag_EndToken;
            dut.recv[k].datain(pack(ChannelMessage {body: body, id: source}));
        endrule
        rule advance(!configuring && !ended[k] && dut.recv[k].accept());
            UInt#(8) limit = k==0 ? 4 : 28;
            if (tx[k]==limit) ended[k]<=True;
            else tx[k]<=tx[k]+1;
        endrule
    end
    rule check(!configuring);
        if (dut.send.dataout() matches tagged Valid .bits) begin
            ChannelMessage msg=unpack(bits);
            if (done) begin $display("FAIL duplicate output after End"); $finish(1); end
            if (received < 32) begin
                StopToken st=received%2==0 ? 2 : 3;
                if (msg.body != tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(received)),st,2)) begin
                    $display("FAIL ordered data/stop at %0d",received); $finish(1);
                end
            end else if (msg.body != tagged Tag_EndToken) begin
                $display("FAIL missing End"); $finish(1);
            end
            if (cycle%3!=0) begin
                dut.send.ack();
                if (received==32) done<=True;
                else received<=received+1;
            end
        end
    endrule
    rule finish_test(done);
        grace<=grace+1;
        if (grace==5) begin
            $display("FIXED_COUNT_GATHER_PASS: [1,7], two batches, two tiles/head, stalls, End");
            $finish(0);
        end
    endrule
endmodule
