import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import ReconfigurableMetaUnit::*;
import Types::*;
import Parameters::*;
import Configs::*;
import CommitIfc::*;
import ReconfigurableIOUnit::*;

// Shape [32,1,1]: the reference reader closes two trailing dimensions
// per entry and three on the final entry; Flatten(rank3) removes that level.
// The configured 32-entry stream must terminate even though the reader's table
// holds 64 entries. The private test runtime supplies 0.hex containing 0..63.
module mkMetaDataGenPipelineTest(Empty);
    Vector#(5, Vector#(4, FIFOF#(ChannelMessageBits))) pipes <- replicateM(replicateM(mkPipelineFIFOF));
    let inputs = pipes[0];
    let outputs = pipes[4];
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID {
        sid: StreamID { id: 8, compute_type: ComputeType_IO }, pid: 0 });
    let gen <- mkReconfigurableIOUnit(inputs, pipes[1], my_id, 0);
    let mu1 <- mkReconfigurableMetaUnit(pipes[1], pipes[2], my_id, 1);
    let mu2 <- mkReconfigurableMetaUnit(pipes[2], pipes[3], my_id, 2);
    let mu3 <- mkReconfigurableMetaUnit(pipes[3], outputs, my_id, 3);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Vector#(2, Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(2, Reg#(Bool)) ended <- replicateM(mkReg(False));

    rule configure (!configured);
        Vector#(8, UInt#(32)) shape = replicate(0);
        shape[0] = 32;
        shape[1] = 1;
        shape[2] = 1;
        gen.set_new_config(tagged Valid (tagged Tag_MetaDataGen MetaDataGenCfg {
            output_idx: 0, tensor_shape: shape, file_path_id: 0
        }), StreamID { id: 8, compute_type: ComputeType_IO });
        let sid = StreamID { id: 8, compute_type: ComputeType_IO };
        mu1.set_new_config(tagged Valid (tagged Tag_Flatten FlattenConfig {
            input_idx: 0, output_idx: 0, rank: 3 }), sid);
        Vector#(4, Maybe#(UInt#(2))) targets = replicate(tagged Invalid);
        targets[0] = tagged Valid 0;
        targets[1] = tagged Valid 1;
        mu2.set_new_config(tagged Valid (tagged Tag_Broadcast BroadcastConfig {
            input_idx: 0, output_idx: targets }), sid);
        mu3.set_new_config(tagged Invalid, sid);
        configured <= True;
    endrule

    rule grant_credit;
        gen.offchip_read_credit_grant(gen.offchip_read_credit_wanted());
    endrule

    rule tick;
        cycles <= cycles + 1;
    endrule

    rule timeout_test (cycles == 1000);
        $display("FAIL: missing metadata end token after %0d data entries", received[0]);
        $finish(1);
    endrule

    for (Integer port = 0; port < 2; port = port + 1) begin
        rule receive_data (configured && cycles % 3 != fromInteger(port) && outputs[port].notEmpty);
            ChannelMessage msg = unpack(outputs[port].first);
            outputs[port].deq;
            if (msg.body matches tagged Tag_Data {.data, .st, .*}
                &&& data matches tagged Tag_Tile .tile) begin
                StopToken expected_st = 2;
                if (ended[port] || received[port] >= 32 || tile != zeroExtend(pack(received[port])) || st != expected_st) begin
                    $display("FAIL: pipeline port%0d entry%0d st%0d expected%0d", port, received[port], st, expected_st);
                    $finish(1);
                end
                received[port] <= received[port] + 1;
            end else if (msg.body matches tagged Tag_EndToken) begin
                if (received[port] != 32 || ended[port]) begin
                    $display("FAIL: pipeline port%0d end after%0d", port, received[port]);
                    $finish(1);
                end
                ended[port] <= True;
            end else begin
                $display("FAIL: unexpected pipeline message");
                $finish(1);
            end
        endrule
    end
    rule finish_test (ended[0] && ended[1]);
        $display("PASS: metadata flatten broadcast pipeline, both exact32 streams and ends under independent backpressure");
        $finish(0);
    endrule
endmodule
