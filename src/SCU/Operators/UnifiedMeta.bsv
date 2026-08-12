interface UnifiedMeta;

endinterface 

typedef 4 NUM_PORTS;
typedef 4 NUM_REGS;

typedef 0 NUM_OPCODES

module BranchALU; 
    method UInt#(16) alu(UInt#(4) opcode, UInt#(16) a, UInt#(16) b, UInt#(16) c, UInt#(16) d, UInt#(16) e);
        match (opcode)
            
            default: return 0;
        endmatch
    endmethod 
endmodule 

module UnifiedMeta;

    Vector#(NUM_PORTS, Wire#(UInt#(TAdd#(TLog#(NUM_PORTS))))) output_selectors;
    Vector#(NUM_PORTS, Wire#(UInt#(TAdd#(TLog#(NUM_PORTS))))) output_valid;
    Vector#(NUM_PORTS, Wire#(StopToken)) stop_tokens;

    Vector#(NUM_REGS, Reg#(UInt#(16))) regs;

    

    rule fire;

    endrule 

endmodule 