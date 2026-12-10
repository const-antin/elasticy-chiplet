// AR_Linear reads data, SelectGen generates selectors.
// Partition splits data into two streams based on selector.
// Each stream goes through Rotate → PromoteOuter → Printer.

package PackedConfigs;
import Reconfigurable_Any::*;
import SerDesInstruction::*;
import Types::*; import Parameters::*; import Configs::*; import Operation::*;
import Vector::*; import List::*; import StmtFSM::*;

function Vector#(n, t) vecFromListPad(List#(t) xs, t pad)
  provisos (Bits#(t, _));

  function Vector#(n, t) fill(Integer i, List#(t) lst, Vector#(n, t) acc);
    Vector#(n, t) out;
    if (i >= valueOf(n)) begin
      out = acc;
    end else begin
      case (lst) matches
        tagged Nil: begin
          out = acc;
        end
        default: begin
          let h    = List::head(lst);
          let rest = List::tail(lst);
          Vector#(n, t) tmp = acc;
          tmp[i] = h;
          out = fill(i + 1, rest, tmp);
        end
      endcase
    end
    return out;
  endfunction

  return fill(0, xs, replicate(pad));
endfunction

(* synthesize *)
module mkPackedConfigsSmoke(Empty);

// IO group 0: AR_Linear reads data tiles
ReconfigurableIO_3META_Config config_0 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenCfg{
        output_idx: fromInteger(0),
        tensor_shape: vecFromListPad(Cons(fromInteger(10), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), fromInteger(0)),
        file_path_id: fromInteger(5)
    }),
    mu1: tagged Invalid,
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    /*
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig {
        input_idx: fromInteger(0),
        output_idx: fromInteger(0),
        rank: fromInteger(3)
    }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig {
        input_idx: fromInteger(0),
        output_idx: fromInteger(0),
        rank: fromInteger(2)
    }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig {
        input_idx: fromInteger(0),
        output_idx: fromInteger(0),
        rank: fromInteger(1)
    }),*/
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MU }, pid: 0 }, Nil), tagged Invalid),
    ready: True
};

// IO group 1: SelectGen generates selector values
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenCfg{
        output_idx: fromInteger(1),
        tensor_shape: vecFromListPad(Cons(fromInteger(10), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)),
        file_path_id: fromInteger(1)
    }),
    mu1: tagged Invalid,
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MU }, pid: 1 }, Nil)), tagged Invalid),
    ready: True
};

// MU group 0: Partition — data on port 0, selector on port 1, outputs to ports 0 and 1
ReconfigurableMETA_CHAIN_3_Config config_2 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Partition PartitionConfig {
        input_idx: fromInteger(0),
        sel_idx: fromInteger(1),
        output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid),
        min_sel_idx: fromInteger(0),
        hold_rank: 0
    },
    mu2: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(0)},
    mu3: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(1)},
    id: StreamID{ id:0, compute_type: ComputeType_MU },
    targets: vecFromListPad(
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MU }, pid: 0 },
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MU }, pid: 1 },
        Nil)), tagged Invalid),
    ready: False
};

// MU group 1: Rotate → PromoteOuter → Printer (partition output 0 path)
ReconfigurableMETA_CHAIN_3_Config config_3 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Rotate RotateConfig {
        input_idx: fromInteger(0),
        output_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), fromInteger(0))
    },
    // mu2: tagged Valid tagged Tag_PromoteOuter PromoteOuterConfig {
    //     input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), fromInteger(0)),
    //     output_idx: fromInteger(0)
    // },
    mu2: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(0)},
    mu3: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(1)},
    id: StreamID{ id:1, compute_type: ComputeType_MU },
    targets: replicate(tagged Invalid),
    ready: False
};

// MU group 2: Rotate → PromoteOuter → Printer (partition output 1 path)
ReconfigurableMETA_CHAIN_3_Config config_4 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid tagged Tag_Rotate RotateConfig {
        input_idx: fromInteger(1),
        output_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), fromInteger(0))
    },
    // mu2: tagged Valid tagged Tag_PromoteOuter PromoteOuterConfig {
    //     input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), fromInteger(0)),
    //     output_idx: fromInteger(0)
    // },
    mu2: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(1)},
    mu3: tagged Valid tagged Tag_Printer PrinterConfig {input_idx: fromInteger(0)},
    id: StreamID{ id:2, compute_type: ComputeType_MU },
    targets: replicate(tagged Invalid),
    ready: False
};

  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / fromInteger(16); endfunction
  function UInt#(32) modB(UInt#(32) x); return x % fromInteger(16); endfunction
  mkAutoFSM(seq
    while (idx < fromInteger(7))
      action
        let b = divB(idx);
        let j = modB(idx);
        case (b)
  0: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_0);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_1);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_2);
  3: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_3);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_4);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..7)"); $finish(0); endaction
  endseq);
endmodule
endpackage
