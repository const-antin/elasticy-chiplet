package PMUSpillGrantAliasTest;
import RWire::*;
interface GrantAlias;
`ifdef REQUIRED_ALIAS
    (* always_ready, always_enabled *)
`else
    (* always_ready *)
`endif
    method Action grant(Bool value);
endinterface
interface LegacyAndAlias;
    (* always_ready, always_enabled *)
    method Action grant(Bool value);
    interface GrantAlias spill_port;
    method Bool observed();
endinterface
(* synthesize *)
module mkLegacyAndAlias(LegacyAndAlias);
    Wire#(Bool) credit <- mkDWire(False);
    method Action grant(Bool value); credit <= value; endmethod
    interface GrantAlias spill_port;
        method Action grant(Bool value); credit <= value; endmethod
    endinterface
    method Bool observed = credit;
endmodule
(* synthesize *)
module mkPMUSpillGrantAliasTest(Empty);
    LegacyAndAlias unit <- mkLegacyAndAlias;
    Reg#(UInt#(8)) cycle <- mkReg(0);
    rule drive_legacy;
        unit.grant(cycle == 1);
    endrule
    rule check;
        if (unit.observed != (cycle == 1)) begin
            $display("FAIL grant alias default/legacy drive"); $finish(1);
        end
        if (cycle == 3) begin
            $display("PASS unused optional spill alias with legacy grant"); $finish(0);
        end
        cycle <= cycle + 1;
    endrule
endmodule
endpackage
