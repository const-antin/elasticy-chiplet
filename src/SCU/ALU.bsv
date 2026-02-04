package ALU;

import Types::*;
import Parameters::*;
import Configs::*;
import Operation::*;

interface ALU;
    method Tile compute_unary(Tile x, Opcode opc);
    method Tile compute_binary(Tile x, Tile y, Opcode opc);
endinterface

(* synthesize *)
module mkALU(ALU);
    method Tile compute_unary(Tile x, Opcode opc);
        return x;
    endmethod

    method Tile compute_binary(Tile x, Tile y, Opcode opc);
        return x + y;
    endmethod
endmodule

endpackage 
