package FreezeHostController;
import GetPut::*;
import Vector::*;
import Parameters::*;
import Configs::*;
import ModernHeteroSystemImports::*;
import Reconfigurable_Any::*;
import FreezeHostProtocol::*;
import FreezeConfigValidation::*;

// The baseline scheduler has a one-shot lifecycle. Keep that invariant at the
// protocol boundary rather than calling its permanently disabled config port.
module mkFreezeHostController#(Get#(FreezeHostCommand) commands, Put#(Bit#(16)) results,
    function Action configure(AnyGroupConfig cfg), Action launch,
    Bool initialized, Bool finished, Bool pending, Bool memoryError)(Empty);
    Reg#(Bool) running <- mkReg(False);
    Reg#(Bool) launched <- mkReg(False);
    Reg#(Bool) failed <- mkReg(False);
    Reg#(Bool) armed <- mkReg(False);
    Vector#(NUM_RESOURCES,Reg#(Bit#(MAX_STREAM_IDS_PER_TYPE))) configured <- replicateM(mkReg(0));
    rule command (initialized && !running && !failed && !pending && !memoryError);
        let cmd <- commands.get;
        case (cmd) matches
            tagged Configure .cfg:
                if (launched) results.put(5);
                else if (validFreezeConfig(cfg)) begin
                    let loc = fromMaybe(?, getPlacement(cfg));
                    UInt#(TLog#(NUM_RESOURCES)) resource = truncate(locationToLinear(loc.x,loc.y));
                    UInt#(TLog#(MAX_STREAM_IDS_PER_TYPE)) sid = truncate(getStreamID(cfg).id);
                    let used = configured[resource];
                    if (used[sid] == 1) results.put(3);
                    else begin
                        configure(cfg); results.put(0);
                        used[sid] = 1; configured[resource] <= used;
                    end
                end
                else results.put(3);
            tagged Start:
                if (launched) results.put(5);
                else begin launch; launched<=True; running<=True; armed<=False; end
            tagged Reject .code: results.put(code);
        endcase
    endrule
    rule arm_completion (running && !armed);
        armed <= True;
    endrule
    rule error (memoryError && !failed);
        results.put(4); failed <= True;
    endrule
    rule complete (running && armed && !failed && !memoryError && !pending && finished);
        results.put(1); running <= False;
    endrule
endmodule
endpackage
