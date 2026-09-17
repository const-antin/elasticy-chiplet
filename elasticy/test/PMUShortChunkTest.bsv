import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;
import PMUTypes::*;
import GetPut::*;
import ConfigReg::*;

// Regression for an internal reference accepted while the data end token retires.
// Production pipeline FIFOs and the captured arrival schedule expose the race:
// the unfixed RMU replays the last 8-tile chunk (136 outputs for 128 inputs).
// Unique payloads check every repeat, and completion requires exactly one end.
module mkPMUShortChunkCase#(Integer repeats, Bool backpressure, Integer internal_port)(Empty);

    Bool reuse_ports = internal_port >= 0;
    Integer data_out_port = reuse_ports ? 0 : 1;

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkPipelineFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 1,
        data_input_idx: 0,
        token_input_idx: fromInteger(reuse_ports ? internal_port : 1),
        token_output_idx: fromInteger(reuse_ports ? internal_port : 0),
        data_output_idx: fromInteger(data_out_port),
        storage_limit: 5,
        evict_priority: tagged Valid 4,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: fromInteger(repeats), rank: 1, promotes: True },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile data, st, 0),
            id: gid
        };
    endfunction

    function UInt#(32) arrival(UInt#(32) idx);
        case (idx)
            0: return 700;
            1: return 701;
            2: return 702;
            3: return 703;
            4: return 704;
            5: return 705;
            6: return 706;
            7: return 707;
            8: return 708;
            9: return 709;
            10: return 710;
            11: return 712;
            12: return 713;
            13: return 714;
            14: return 715;
            15: return 716;
            16: return 717;
            17: return 718;
            18: return 719;
            19: return 721;
            20: return 722;
            21: return 723;
            22: return 724;
            23: return 725;
            24: return 726;
            25: return 727;
            26: return 728;
            27: return 730;
            28: return 731;
            29: return 732;
            30: return 733;
            31: return 734;
            32: return 735;
            33: return 736;
            34: return 737;
            35: return 739;
            36: return 740;
            37: return 741;
            38: return 742;
            39: return 743;
            40: return 744;
            41: return 745;
            42: return 762;
            43: return 764;
            44: return 765;
            45: return 766;
            46: return 767;
            47: return 768;
            48: return 769;
            49: return 770;
            50: return 771;
            51: return 773;
            52: return 774;
            53: return 775;
            54: return 776;
            55: return 777;
            56: return 778;
            57: return 779;
            58: return 781;
            59: return 783;
            60: return 784;
            61: return 785;
            62: return 786;
            63: return 787;
            64: return 788;
            65: return 789;
            66: return 790;
            67: return 792;
            68: return 793;
            69: return 794;
            70: return 795;
            71: return 796;
            72: return 797;
            73: return 798;
            74: return 799;
            75: return 801;
            76: return 802;
            77: return 803;
            78: return 804;
            79: return 806;
            80: return 807;
            81: return 808;
            82: return 809;
            83: return 811;
            84: return 812;
            85: return 813;
            86: return 814;
            87: return 815;
            88: return 816;
            89: return 817;
            90: return 818;
            91: return 820;
            92: return 821;
            93: return 822;
            94: return 823;
            95: return 824;
            96: return 825;
            97: return 826;
            98: return 827;
            99: return 829;
            100: return 830;
            101: return 831;
            102: return 832;
            103: return 833;
            104: return 834;
            105: return 835;
            106: return 836;
            107: return 838;
            108: return 840;
            109: return 841;
            110: return 842;
            111: return 843;
            112: return 844;
            113: return 846;
            114: return 847;
            115: return 848;
            116: return 849;
            117: return 850;
            118: return 851;
            119: return 852;
            120: return 854;
            121: return 855;
            122: return 856;
            123: return 857;
            124: return 858;
            125: return 859;
            126: return 860;
            127: return 862;
            default: return 10000;
        endcase
    endfunction

    UInt#(32) expected = fromInteger(128 * repeats);

    Reg#(UInt#(32)) tiles_out  <- mkReg(0);
    Reg#(Bool) end_seen <- mkReg(False);
    Reg#(UInt#(32)) bad_values <- mkReg(0);
    Reg#(UInt#(32)) gen_idx    <- mkReg(0);

    // Each 2-tile chunk repeats before advancing to the next chunk.
    rule drain_data (out_fifos[data_out_port].notEmpty && (!backpressure || (cycle_ctr % 5 != 0 && cycle_ctr % 7 != 0)));
        out_fifos[data_out_port].deq;
        ChannelMessage m = unpack(out_fifos[data_out_port].first);
        if (m.body matches tagged Tag_Data {.inner, .st, .t_st}
            &&& inner matches tagged Tag_Tile .tv) begin
            UInt#(32) want = (tiles_out / fromInteger(2 * repeats)) * 2 + tiles_out % 2;
            UInt#(32) got  = unpack(truncate(pack(tv)));
            if (got != want || end_seen) begin
                bad_values <= bad_values + 1;
                $display("[cc %0d] MISMATCH at output %0d: got %0d, expected %0d",
                         cycle_ctr, tiles_out, got, want);
            end
            tiles_out <= tiles_out + 1;
        end else if (m.body matches tagged Tag_EndToken) begin
            if (end_seen) begin
                $display("FAIL: duplicate end token");
                $finish(1);
            end
            end_seen <= True;
        end
    endrule

    // Count-one repeat consumes its token conduit internally.
    rule reject_external_token (!reuse_ports && out_fifos[0].notEmpty);
        $display("FAIL: unexpected external token in internal self-loop mode");
        $finish(1);
    endrule

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space; let _ <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space; let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;   let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;       let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;  let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) end_sent <- mkReg(False);
    rule configure (!configured);
        my_id <= tagged Valid gid;
        rmu.set_new_config(tagged Valid buf_cfg);
        configured <= True;
    endrule
    rule produce (configured && gen_idx < 128 && cycle_ctr >= arrival(gen_idx));
        StopToken st = gen_idx == 127 ? 4 : (gen_idx % 4 == 3 ? 2 : (gen_idx % 2 == 1 ? 1 : 0));
        in_fifos[0].enq(pack(make_tile(gen_idx, st)));
        gen_idx <= gen_idx + 1;
    endrule
    rule send_end (configured && gen_idx == 128 && !end_sent);
        in_fifos[0].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
        end_sent <= True;
    endrule

    // Fill every reclaimed lane with independent traffic while PMU replay is
    // active. Include same-stream Refs and EndTokens to catch accidental token
    // classification, and compare the entire message (payload, stops and ID).
    Vector#(NUM_PORTS, Reg#(UInt#(32))) bypass_sent <- replicateM(mkReg(0));
    Vector#(NUM_PORTS, Reg#(UInt#(32))) bypass_received <- replicateM(mkReg(0));
    function ChannelMessage bypass_message(Integer lane, UInt#(32) idx);
        ChannelMessage msg = make_tile(idx + fromInteger(lane * 1000), truncate(idx));
        if (idx % 3 == 1)
            msg.body = tagged Tag_Data tuple3(tagged Tag_Ref tuple2(unpack(zeroExtend(pack(idx))), True), 2, 1);
        else if (idx % 3 == 2)
            msg.body = tagged Tag_EndToken;
        return msg;
    endfunction
    for (Integer i = 1; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule send_bypass (reuse_ports && configured && cycle_ctr >= 700 && bypass_sent[i] < 256);
            in_fifos[i].enq(pack(bypass_message(i, bypass_sent[i])));
            bypass_sent[i] <= bypass_sent[i] + 1;
        endrule
        rule check_bypass (reuse_ports && out_fifos[i].notEmpty && cycle_ctr % 5 != 0);
            if (out_fifos[i].first != pack(bypass_message(i, bypass_received[i]))) begin
                $display("FAIL: reclaimed lane %0d changed message %0d", i, bypass_received[i]);
                $finish(1);
            end
            out_fifos[i].deq;
            bypass_received[i] <= bypass_received[i] + 1;
        endrule
    end
    rule finish_test (cycle_ctr == 3000);
        Bool bypass_ok = True;
        for (Integer i = 1; i < valueOf(NUM_PORTS); i = i + 1)
            if (reuse_ports && (bypass_sent[i] != 256 || bypass_received[i] != 256))
                bypass_ok = False;
        $display("RESULT: sent=%0d output=%0d mismatches=%0d", gen_idx, tiles_out, bad_values);
        if (gen_idx == 128 && tiles_out == expected && bad_values == 0 && end_seen && bypass_ok)
            $display("PASS: token retirement repeats=%0d backpressure=%0d outputs=%0d and end, internal_port=%0d", repeats, pack(backpressure), tiles_out, internal_port);
        else $display("FAIL: pipeline promotion count or payload mismatch");
        $finish(0);
    endrule
endmodule

module mkPMUShortChunkTest(Empty);
    let test_case <- mkPMUShortChunkCase(1, False, -1);
endmodule

module mkPMUShortChunkBackpressureTest(Empty);
    let test_case <- mkPMUShortChunkCase(1, True, -1);
endmodule

module mkPMUShortChunkRepeatTest(Empty);
    let test_case <- mkPMUShortChunkCase(4, True, -1);
endmodule

module mkPMUInternalLoopReusedPortsTest(Empty);
    let test_case <- mkPMUShortChunkCase(1, True, 1);
endmodule

module mkPMUInternalLoopSharedDataPortTest(Empty);
    let test_case <- mkPMUShortChunkCase(4, True, 0);
endmodule
