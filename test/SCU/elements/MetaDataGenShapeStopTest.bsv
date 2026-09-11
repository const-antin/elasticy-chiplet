import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import CommitIfc::*;
import ReconfigurableIOUnit::*;

// Reference: prepack_df_sim.rs lowers metadata to LinearAddressReader.
// Its shape walker counts trailing completed dimensions: [32,1,1] yields
// two on ordinary entries, three on the final entry, then a separate End.
// The configured 32-entry stream must terminate even though the reader's table
// holds 64 entries. The private test runtime supplies 0.hex containing 0..63.
module mkMetaDataGenShapeStopTest(Empty);
    let gen <- mkMetaDataGen(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);

    rule configure (!configured);
        Vector#(8, UInt#(32)) shape = replicate(0);
        shape[0] = 32;
        shape[1] = 1;
        shape[2] = 1;
        gen.set_new_config(tagged Valid (tagged Tag_MetaDataGen MetaDataGenCfg {
            output_idx: 0, tensor_shape: shape, file_path_id: 0
        }), StreamID { id: 0, compute_type: ComputeType_IO });
        configured <= True;
    endrule

    rule tick;
        cycles <= cycles + 1;
    endrule

    rule timeout_test (cycles == 1000);
        $display("FAIL: missing metadata end token after %0d data entries", received);
        $finish(1);
    endrule

    rule receive_data (configured && cycles % 3 != 0 &&& gen.send.dataout matches tagged Valid .raw);
        ChannelMessage msg = unpack(raw);
        gen.send.ack;
        if (msg.body matches tagged Tag_Data {.data, .st, .*}
            &&& data matches tagged Tag_Tile .tile) begin
            StopToken expected_st = received == 31 ? 3 : 2;
            if (received >= 32 || tile != zeroExtend(pack(received)) || st != expected_st) begin
                $display("FAIL: metadata entry %0d st=%0d expected_st=%0d", received, st, expected_st);
                $finish(1);
            end
            received <= received + 1;
        end else if (msg.body matches tagged Tag_EndToken) begin
            if (received != 32) begin
                $display("FAIL: metadata end after %0d entries, expected 32", received);
                $finish(1);
            end
            $display("PASS: all 32 metadata values, final stop, and end token under backpressure");
            $finish(0);
        end else begin
            $display("FAIL: unexpected metadata message");
            $finish(1);
        end
    endrule
endmodule
