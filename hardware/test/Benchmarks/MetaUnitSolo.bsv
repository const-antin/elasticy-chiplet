import Vector::*;
import FIFOF::*;
import GetPut::*;
import Types::*;
import Parameters::*;
import Configs::*;
import ReconfigurableMetaUnit::*;

interface MetaUnitSolo;
    interface Vector#(NUM_PORTS, Put#(ChannelMessageBits)) inputs;
    interface Vector#(NUM_PORTS, Get#(ChannelMessageBits)) outputs;
    method Action configure(Maybe#(ReconfigurableMetaUnitConfig) cfg, StreamID sid);
    method Bool completed;
endinterface

// Keep configuration externally visible and preserve a synthesis boundary:
// every supported operator remains present regardless of benchmark workload.
(* synthesize *)
module mkMetaUnitSolo(MetaUnitSolo);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let dut <- mkReconfigurableMetaUnit(input_fifos, output_fifos, my_id, 0);
    interface inputs = map(toPut, input_fifos);
    interface outputs = map(toGet, output_fifos);
    method Action configure(Maybe#(ReconfigurableMetaUnitConfig) cfg, StreamID sid);
        my_id <= tagged Valid GlobalPortID {sid: sid, pid: 0};
        dut.set_new_config(cfg, sid);
    endmethod
    method Bool completed = dut.all_outputs_end_token_dequeued;
endmodule

(* synthesize *)
module mkMetaUnitBenchmark(Empty);
    let dut <- mkMetaUnitSolo;
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) selector_sent <- mkReg(0);
    Vector#(NUM_PORTS, Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(NUM_PORTS, Reg#(Bool)) ended <- replicateM(mkReg(False));
    Reg#(Bool) partition_mode <- mkReg(False);
    Reg#(Bool) repeat_mode <- mkReg(False);
    StreamID sid = StreamID {id: 7, compute_type: ComputeType_MU};
    GlobalPortID gid = GlobalPortID {sid: sid, pid: 0};
    UInt#(32) count = 1000000;
    rule tick;
        cycle <= cycle + 1;
        if (cycle > 10000000) begin $display("FAIL timeout"); $finish(1); end
    endrule
    rule configure(cycle == 0);
        Bool partition_arg <- $test$plusargs("partition");
        Bool repeat_arg <- $test$plusargs("repeat");
        partition_mode <= partition_arg;
        repeat_mode <= repeat_arg;
        Vector#(NUM_PORTS, Maybe#(PortID)) ports = newVector;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) ports[i] = tagged Valid fromInteger(i);
        if (partition_arg)
            dut.configure(tagged Valid tagged Tag_Partition PartitionConfig {
                input_idx: 0, sel_idx: 1, output_idx: ports, min_sel_idx: 0, hold_rank: 0}, sid);
        else if (repeat_arg)
            dut.configure(tagged Valid tagged Tag_RepeatStatic RepeatStaticConfig {
                input_idx: 0, output_idx: 0, num_repeats: 1}, sid);
        else
            dut.configure(tagged Valid tagged Tag_Broadcast BroadcastConfig {
                input_idx: 0, output_idx: ports}, sid);
    endrule
    rule feed(cycle > 0 && sent <= count);
        dut.inputs[0].put(pack(ChannelMessage {id: gid,
            body: sent == count ? tagged Tag_EndToken :
                tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(sent)), 1, 3)}));
        sent <= sent + 1;
    endrule
    rule selectors(cycle > 0 && partition_mode && selector_sent <= count);
        dut.inputs[1].put(pack(ChannelMessage {id: gid,
            body: selector_sent == count ? tagged Tag_EndToken :
                tagged Tag_Data tuple3(tagged Tag_Tile 15, 1, 3)}));
        selector_sent <= selector_sent + 1;
    endrule
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule drain(cycle > 0 && (!repeat_mode || i == 0));
            let bits <- dut.outputs[i].get;
            ChannelMessage msg = unpack(bits);
            if (msg.body matches tagged Tag_Data {tagged Tag_Tile .payload, .st, .tst}) begin
                if (payload != zeroExtend(pack(received[i])) || tst != 3 || msg.id != gid) begin
                    $display("FAIL payload/metadata lane=%0d n=%0d", i, received[i]); $finish(1);
                end
                received[i] <= received[i] + 1;
            end else if (msg.body == tagged Tag_EndToken) begin
                if (received[i] != count) begin $display("FAIL count lane=%0d", i); $finish(1); end
                ended[i] <= True;
            end else begin $display("FAIL payload type"); $finish(1); end
        endrule
    end
    rule finish(ended[0] && (repeat_mode || (ended[1] && ended[2] && ended[3])) && dut.completed);
        $display("PASS benchmark partition=%0d repeat=%0d tokens=%0d cycles=%0d", partition_mode, repeat_mode, count, cycle);
        $finish(0);
    endrule
endmodule
