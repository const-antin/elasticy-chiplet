package ALU;

import Types::*;
import Parameters::*;
import Configs::*;

// These integer metadata operations use the scalar payload in the low 64 bits.
// Keep the numerical tensor ALU stubs independent of routing arithmetic.
function Tile compute_u64_unary(Tile x, Opcode opc, Bit#(16) constant);
    Bit#(64) value = truncate(x);
    Bit#(64) immediate = zeroExtend(constant);
    if (opc == MUL_CONST_U64)
        return zeroExtend(value * immediate);
    else if (opc == TO_CONST_U64)
        return zeroExtend(immediate);
    else
        return x;
endfunction

interface ALU;
    method Tile compute_unary(Tile x, Opcode opc);
    method Tile compute_binary(Tile x, Tile y, Opcode opc);
endinterface

(* synthesize *)
module mkALU(ALU);
    method Tile compute_unary(Tile x, Opcode opc);
        // Routing metadata must be computed even when tensor arithmetic is mocked.
        Tile result = x;
        if (opc == MULTIHOT_TO_U64) begin
            Bool found = False;
            result = 0;
            for (Integer i = 0; i < 128; i = i + 1) begin
                Tile bit_mask = 1 << i;
                if (!found && (x & bit_mask) != 0) begin
                    result = fromInteger(i);
                    found = True;
                end
            end
        end
        else if (opc == U64_TO_MULTIHOT) begin
            UInt#(8) index = unpack(truncate(x));
            result = x < 128 ? (1 << index) : 0;
        end
        return result;
    endmethod

    method Tile compute_binary(Tile x, Tile y, Opcode opc);
        if (opc == ADD_U64) begin
            Bit#(64) left = truncate(x);
            Bit#(64) right = truncate(y);
            return zeroExtend(left + right);
        end else
            return x + y;
    endmethod
endmodule

endpackage 
