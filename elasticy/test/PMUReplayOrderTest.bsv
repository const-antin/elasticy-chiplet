// Regression: a fresh reference must not overtake an occupied lookahead slot.
// Sparse arrivals reproduced misordered payloads and stop tokens before the fix.
import Vector::*;
import FIFOF::*;
import RegFile::*;
import Types::*;
import Parameters::*;
import Configs::*;
import ReconfigurableMemoryUnit::*;

module mkPMUReplayOrderTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkFIFOF);
    FIFOF#(ChannelMessageBits) neighbor_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid gid);
    let memory <- mkMemoryUnit(inputs, outputs, my_id, 0, 0, 0, neighbor_in, neighbor_out, replicate(False));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) requested <- mkReg(0);
    FIFOF#(ChannelMessageBits) refs <- mkSizedFIFOF(16);
    Reg#(Bit#(16)) rng <- mkReg(16'hace1);
    Reg#(Bool) configured <- mkReg(False);
    rule tick;
        cycle <= cycle + 1;
        rng <= {rng[14:0],rng[15]^rng[13]^rng[12]^rng[10]};
    endrule
    rule timeout (cycle > 20000);
        $display("FAIL timeout got=%0d",received); $finish(1);
    endrule
    rule configure (!configured);
        my_id <= tagged Valid gid;
        let unused <- memory.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
            rank: 2, data_input_idx: 0, data_output_idx: 0,
            token_input_idx: 1, token_output_idx: 1, storage_limit: 5,
            evict_priority: tagged Valid 4, accum_rank: tagged Invalid,
            repeat_cfg: RepeatConfig {count: 0, rank: 2, promotes: False},
            parallel: tagged Invalid, accum_reduces_t_st_level: False,
            token_promotes_t_st_level: True, passthrough: False });
        configured <= True;
    endrule
    rule grant;
        memory.offchip_read_credit_grant(True);
        memory.offchip_write_credit_grant(True);
    endrule
    rule produce (configured && cycle>30 && sent<64);
        inputs[0].enq(pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile extend(pack(sent)), 2, 2),id:gid}));
        sent <= sent+1;
    endrule
    rule capture;
        refs.enq(outputs[1].first); outputs[1].deq;
    endrule
    rule request (cycle>150 && rng[2:0]==0);
        ChannelMessage m=unpack(refs.first);
        if (m.body matches tagged Tag_Data {.data,.st,.tst} &&& data matches tagged Tag_Ref {.addr,.*}) begin
            Bool last=requested%12==11;
            inputs[1].enq(pack(ChannelMessage {body:tagged Tag_Data tuple3(tagged Tag_Ref tuple2(addr,last),last?1:0,2),id:gid}));
            if(last) refs.deq;
            requested<=requested+1;
        end
    endrule
    rule drain (rng[5]==1);
        ChannelMessage m=unpack(outputs[0].first);outputs[0].deq;
        if(m.body matches tagged Tag_Data {.data,.st,.tst} &&& data matches tagged Tag_Tile .tile) begin
            StopToken want=received%12==11?3:2;
            Tile expected=extend(pack(received/12));
            if(st!=want || tile!=expected) begin
                $display("FAIL cc=%0d output=%0d tile=%h expected=%h st=%0d expected_st=%0d",cycle,received,tile,expected,st,want);$finish(1);
            end
            received<=received+1;
            if(received==767) begin $display("PASS 768 replay outputs in order");$finish(0);end
        end
    endrule
endmodule
