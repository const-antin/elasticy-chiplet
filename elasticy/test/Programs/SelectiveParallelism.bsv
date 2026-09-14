// Selective parallelism pipeline matching Parallelize.bsv:
//
//   Input -> Threshold -> data -> Partition -> sequential ----------> Printer
//                         pred /             -> parallel -> PH -> PS -> DP -> Printer
//
// Groups:
//   IO:0  - AR_Linear feeds Threshold (data out port 0, pred out port 1)
//   MU:0  - Partition (data port 0, selector port 1, seq out 0, par out 1)
//   MU:1  - ParallelHelper -> ParallelSync -> Deparallelize (chain of 3)
//   MU:2  - Printer (sequential on port 0) + Printer (parallel on port 1)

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


// IO:0 — AR_Linear reads input data, Threshold splits into data + predicate
ReconfigurableIO_3META_Config config_0 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{
        output_idx: fromInteger(0),
        tensor_shape: vecFromListPad(Cons(fromInteger(8), Cons(fromInteger(4), Nil)), fromInteger(0)),
        out_shape:    vecFromListPad(Cons(fromInteger(8), Cons(fromInteger(4), Nil)), fromInteger(0)),
        stride:       vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), fromInteger(0)),
        transposed: False,
        file_path_id: fromInteger(0)
    }),
    mu1: tagged Valid (tagged Tag_Threshold ThresholdConfig {
        input_idx:       fromInteger(0),
        data_output_idx: fromInteger(0),
        pred_output_idx: fromInteger(1),
        rank:      fromInteger(1),
        threshold: fromInteger(16)
    }),
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MU }, pid: 0 },
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MU }, pid: 1 },
        Nil)), tagged Invalid),
    ready: True
};

// MU:0 — Partition: data on port 0, selector on port 1
//   output 0 = sequential (under threshold), output 1 = parallel (over threshold)
ReconfigurableMETA_CHAIN_3_Config config_1 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig {
        input_idx:   fromInteger(0),
        sel_idx:     fromInteger(1),
        output_idx:  vecFromListPad(
            Cons(tagged Valid fromInteger(0),
            Cons(tagged Valid fromInteger(1),
            Nil)), tagged Invalid),
        min_sel_idx: fromInteger(0),
        hold_rank:   fromInteger(1)
    }),
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_MU },
    targets: vecFromListPad(
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MU }, pid: 0 },
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MU }, pid: 0 },
        Nil)), tagged Invalid),
    ready: False
};

// MU:1 — ParallelHelper -> ParallelSync -> Deparallelize
//   Splits parallel-path data round-robin, synchronizes stop tokens, merges back
ReconfigurableMETA_CHAIN_3_Config config_2 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_ParallelHelper ParallelHelperConfig {
        input_idx:  fromInteger(0),
        output_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0)
    }),
    mu2: tagged Valid (tagged Tag_ParallelSync ParallelSyncConfig {
        input_idx:  vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0),
        output_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0)
    }),
    mu3: tagged Valid (tagged Tag_Deparallelize DeparallelizeConfig {
        input_idx:  vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid),
        output_idx: fromInteger(0)
    }),
    id: StreamID{ id:1, compute_type: ComputeType_MU },
    targets: vecFromListPad(
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MU }, pid: 1 },
        Nil), tagged Invalid),
    ready: False
};

// MU:2 — Printer sinks: sequential output on port 0, parallel output on port 1
ReconfigurableMETA_CHAIN_3_Config config_3 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: fromInteger(0) }),
    mu2: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: fromInteger(1) }),
    mu3: tagged Invalid,
    id: StreamID{ id:2, compute_type: ComputeType_MU },
    targets: replicate(tagged Invalid),
    ready: False
};

(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  mkAutoFSM(seq
    while (idx < fromInteger(4))
      action
        case (idx)
          0: encoder.writeInstruction(tagged Tag_IO_3META config_0);
          1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_1);
          2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_2);
          3: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_3);
          default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("SelectiveParallelism: touched all configs (0..3)"); $finish(0); endaction
  endseq);
endmodule
endpackage
