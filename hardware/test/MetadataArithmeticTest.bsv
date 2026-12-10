package MetadataArithmeticTest;
import ALU::*;
import CommitIfc::*;
import UnaryMap::*;
import Configs::*;
import Parameters::*;
import Types::*;

module mkMetadataArithmeticTest(Empty);
    let unary_alu <- mkALU;
    let binary_alu <- mkALU;
    let unary <- mkUnaryMap(unary_alu.compute_unary, 0);
    Reg#(UInt#(4)) test_case <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 2, compute_type: ComputeType_CU}, pid: 0};

    function Tuple4#(Opcode, Bit#(16), Tile, Tile) fixture(UInt#(4) n);
        case (n)
            0: return tuple4(MUL_CONST_U64, 4, 6, 24);
            1: return tuple4(TO_CONST_U64, 7, 90, 7);
            2: return tuple4(MUL_CONST_U64, 3, 'hfffffffffffffffe, 'hfffffffffffffffa);
            3: return tuple4(MUL_CONST_U64, 4, (1 << 100) | 6, 24);
            4: return tuple4(TO_CONST_U64, 0, 'hffffffffffffffff, 0);
            5: return tuple4(TO_CONST_U64, 65535, 90, 65535);
            // Tensor stubs retain whole tiles and ignore tensor immediates.
            6: return tuple4(MUL_CONST_BF16, 4, (1 << 100) | 6, (1 << 100) | 6);
            8: return tuple4(U64_TO_MULTIHOT,0,255,1<<255);
            9: return tuple4(MULTIHOT_TO_U64,0,1<<255,255);
            10: return tuple4(MULTIHOT_TO_U64,0,(1<<255)|(1<<128),128);
            default: return tuple4(ID, 0, (1 << 100) | 90, (1 << 100) | 90);
        endcase
    endfunction

    rule tick;
        cycle <= cycle + 1;
        if (cycle == 1000) $fatal(1, "metadata arithmetic timeout");
    endrule
    rule configure (!configured);
        match {.opc, .constant, .input_tile, .expected} = fixture(test_case);
        unary.set_new_config(tagged Valid tagged Tag_UnaryMap UnaryMapConfig {
            opc: opc, input_idx: 0, output_idx: 0, constant: zeroExtend(constant)});
        configured <= True;
    endrule
    rule send (configured);
        match {.opc, .constant, .input_tile, .expected} = fixture(test_case);
        unary.recv.datain(pack(ChannelMessage {id: gid,
            body: tagged Tag_Data tuple3(tagged Tag_Tile input_tile, 3, 2)}));
    endrule
    rule check (configured && cycle % 3 != 0 &&& unary.send.dataout matches tagged Valid .raw);
        ChannelMessage message = unpack(raw);
        match {.opc, .constant, .input_tile, .expected} = fixture(test_case);
        if (message.body matches tagged Tag_Data {.payload, .st, .t_st}
                &&& payload matches tagged Tag_Tile .actual) begin
            if (actual != expected || st != 3 || t_st != 2 || message.id != gid)
                $fatal(1, "metadata unary case %0d got %h expected %h", test_case, actual, expected);
        end else
            $fatal(1, "metadata unary lost data");
        Tile x = test_case == 0 ? 'hffffffffffffffff : ((1 << 100) | 5);
        Tile y = test_case == 0 ? 2 : 7;
        Opcode binary_op = test_case <= 1 ? ADD_U64 : (test_case <= 3 ? SUB_U64 : ADD_BF16);
        if (test_case == 3) begin x = (1 << 100) | 17; y = 7; end
        Tile binary_expected = test_case == 0 ? 1 : (test_case == 1 ? 12 :
            (test_case == 2 ? 'hfffffffffffffffe : (test_case == 3 ? 10 : ((1 << 100) | 12))));
        if (binary_alu.compute_binary(x, y, binary_op) != binary_expected)
            $fatal(1, "metadata binary case %0d failed", test_case);
        // Test owner comparison with upper tensor bits set. Each result is
        // a one-hot selector, not a boolean and not a tensor arithmetic stub.
        Tile owner = (1 << 100) | zeroExtend(pack(test_case));
        Tile expected_mask = test_case == 7 ? 1 : 2;
        if (unary_alu.compute_binary(owner, 7, ISEQUAL_U64) != expected_mask)
            $fatal(1, "metadata equality owner=%0d lane=7 failed", test_case);
        unary.send.ack;
        if (test_case == 10) begin
            $display("METADATA_ARITHMETIC_PASS 11 cases, wrapping u64 and preserved tensor stubs");
            $finish(0);
        end
        test_case <= test_case + 1;
        configured <= False;
    endrule
endmodule
endpackage
