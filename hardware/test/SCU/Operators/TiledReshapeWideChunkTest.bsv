package TiledReshapeWideChunkTest;
import Types::*;
import Parameters::*;
import Configs::*;
import CommitIfc::*;
import TiledReshape::*;

// Cross the old 8-bit boundary and exercise counter reset under backpressure.
(* synthesize *)
module mkTiledReshapeWideChunkTest(Empty);
    let dut <- mkTiledReshape(0);
    Reg#(UInt#(3)) test_case <- mkReg(0);
    Reg#(UInt#(2)) phase <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(16)) chunk <- mkReg(0);
    GlobalPortID gpid = GlobalPortID { sid: StreamID { id: 7, compute_type: ComputeType_MU }, pid: 0 };

    function UInt#(16) case_chunk(UInt#(3) c);
        case (c)
            0: return 128;
            1: return 255;
            2: return 256;
            3: return 257;
            4: return 512;
            5: return 2048;
            default: return 65535;
        endcase
    endfunction

    rule tick;
        cycles <= cycles + 1;
        if (cycles > 500000) $fatal(1, "TiledReshape wide chunk timeout");
    endrule
    rule configure (phase == 0);
        let n = case_chunk(test_case);
        TiledReshapeConfig cfg = TiledReshapeConfig {
            chunk_size: n, num_cols: 1, num_rows: 1,
            pad_value: tagged Valid 0, input_idx: 0, output_idx: 0 };
        dut.set_new_config(tagged Valid tagged Tag_TiledReshape cfg);
        chunk <= n;
        received <= 0;
        phase <= 1;
    endrule
    rule offer (phase == 1);
        UInt#(32) total = zeroExtend(chunk) * 2;
        ChannelMessage msg = ChannelMessage {
            id: gpid, body: received < total ? tagged Tag_Data tuple3(tagged Tag_Tile 0, 2, 0) : tagged Tag_EndToken };
        dut.recv.datain(pack(msg));
    endrule
    rule consume (phase == 1 && cycles % 3 == 0);
        if (dut.send.dataout() matches tagged Valid .raw) begin
            ChannelMessage msg = unpack(raw);
            case (msg.body) matches
                tagged Tag_Data {.tile, .st, .tst}: begin
                    UInt#(32) n = zeroExtend(chunk);
                    StopToken expected = (received + 1) % n == 0 ? 3 : 2;
                    if (st != expected || tst != 0 || msg.id != gpid)
                        $fatal(1, "chunk=%0d beat=%0d st=%0d expected=%0d", chunk, received, st, expected);
                    received <= received + 1;
                end
                tagged Tag_EndToken: begin
                    if (received != zeroExtend(chunk) * 2)
                        $fatal(1, "chunk=%0d wrong output count=%0d", chunk, received);
                    phase <= 2;
                end
                default: $fatal(1, "unexpected reshape output");
            endcase
            dut.send.ack();
        end
    endrule
    rule completed (phase == 2);
        if (!dut.all_outputs_end_token_dequeued())
            $fatal(1, "reshape did not complete after acknowledged end");
        $display("PASS TiledReshape chunk=%0d: two chunks, backpressure, end, reconfigure", chunk);
        if (test_case == 6) $finish(0);
        test_case <= test_case + 1;
        phase <= 0;
    endrule
endmodule
endpackage
