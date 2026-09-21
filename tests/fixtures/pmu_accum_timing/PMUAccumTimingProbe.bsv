import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import RegFile::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;

module mkPMUAccumTimingProbe(Empty);
    RegFile#(Bit#(16), Bit#(4)) stimulus <- mkRegFileLoad("input.hex", 0, 65535);
    RegFile#(Bit#(16), Bit#(4)) expected <- mkRegFileLoad("expected.hex", 0, 65535);
    RegFile#(Bit#(1), UInt#(32)) counts <- mkRegFileLoad("counts.hex", 0, 1);
    Vector#(3, Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))) fin <- replicateM(replicateM(mkFIFOF));
    Vector#(3, Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits))) fout <- replicateM(replicateM(mkBypassFIFOF));
    Vector#(3, FIFOF#(ChannelMessageBits)) ni <- replicateM(mkFIFOF);
    Vector#(3, FIFOF#(ChannelMessageBits)) no <- replicateM(mkFIFOF);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
    Vector#(3, Reg#(Maybe#(GlobalPortID))) ids <- replicateM(mkReg(tagged Valid gid));
    Vector#(3, MemoryUnit) units;
    for (Integer i=0; i<3; i=i+1)
        units[i] <- mkMemoryUnit(fin[i], fout[i], ids[i], fromInteger(i), 0, 0, ni[i], no[i], replicate(False));
    Vector#(3, Reg#(Bool)) configured <- replicateM(mkReg(False));
    Vector#(3, Reg#(UInt#(32))) sent <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(3, Reg#(Bool)) done <- replicateM(mkReg(False));
    Vector#(3, Reg#(Bit#(16))) rng;
    for (Integer i=0; i<3; i=i+1) rng[i] <- mkReg(fromInteger(44257+i*117));
    Vector#(3, FIFOF#(ChannelMessageBits)) tokens <- replicateM(mkSizedFIFOF(8));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    rule tick;
        cycle <= cycle+1;
    endrule
    rule verdict;
        if (cycle > 200000) begin
            $display("FAIL timeout counts %0d %0d %0d", received[0], received[1], received[2]);
            $finish(1);
        end
        if (done[0] && done[1] && done[2]) begin
            $display("PASS accumulating PMU stop tokens under varied backpressure");
            $finish(0);
        end
    endrule
    for (Integer i=0; i<3; i=i+1) begin
        rule configure(!configured[i]);
            let result <- units[i].set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
                rank: 2, data_input_idx: 0, token_input_idx: 1, token_output_idx: 0,
                data_output_idx: 1, storage_limit: 10, evict_priority: tagged Valid 4,
                accum_rank: tagged Valid 4, repeat_cfg: RepeatConfig {count: 0, rank: 2, promotes: False},
                parallel: tagged Invalid, accum_reduces_t_st_level: True,
                token_promotes_t_st_level: False, passthrough: False});
            configured[i] <= True;
        endrule
        rule credits;
            units[i].offchip_read_credit_grant(True);
            units[i].offchip_write_credit_grant(True);
        endrule
        rule randomize;
            let r=rng[i]; rng[i] <= {r[14:0], r[15]^r[13]^r[12]^r[10]};
        endrule
        rule produce(configured[i] && sent[i] <= counts.sub(0) && (i==0 || rng[i][0]==1));
            ChannelMessage m=ChannelMessage {body: tagged Tag_EndToken, id: gid};
            if (sent[i] < counts.sub(0))
                m.body=tagged Tag_Data tuple3(tagged Tag_Tile 1, unpack(stimulus.sub(truncate(pack(sent[i])))), 0);
            fin[i][0].enq(pack(m)); sent[i] <= sent[i]+1;
        endrule
        rule capture;
            tokens[i].enq(fout[i][0].first); fout[i][0].deq;
        endrule
        rule feedback(i==0 || rng[i][2:1]==0);
            fin[i][1].enq(tokens[i].first); tokens[i].deq;
        endrule
        rule consume(!done[i] && (i==0 || rng[i][4:3]==0));
            ChannelMessage m=unpack(fout[i][1].first); fout[i][1].deq;
            if (m.body matches tagged Tag_Data {.d,.st,.tst}) begin
                StopToken want=unpack(expected.sub(truncate(pack(received[i]))));
                if (received[i]>=counts.sub(1) || st!=want) begin
                    $display("FAIL instance=%0d item=%0d st=%0d expected=%0d cycle=%0d",i,received[i],st,want,cycle);
                    $finish(1);
                end
                received[i] <= received[i]+1;
            end else begin
                if (received[i]!=counts.sub(1)) begin
                    $display("FAIL early End instance=%0d count=%0d expected=%0d",i,received[i],counts.sub(1));
                    $finish(1);
                end
                done[i] <= True;
            end
        endrule
    end
endmodule
