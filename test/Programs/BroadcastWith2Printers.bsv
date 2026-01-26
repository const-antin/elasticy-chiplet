package BroadcastWith2Printers;
import Reconfigurable_Any::*;
import SerDesInstruction::*;
import Types::*; import Parameters::*; import Configs::*; import Operation::*;
import Vector::*; import List::*; import StmtFSM::*;
import TestBase::*;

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

// Counter generates numbers 0-31

ReconfigurableIO_3META_Config in_a = ReconfigurableIO_3META_Config {
    io1: tagged Invalid,
    /* Valid (
      tagged Tag_AR_Linear AR_LinearCfg { 
        output_idx: fromInteger(0), 
        tensor_shape: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), 
        out_shape: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), 
        stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), 
        transposed: False, 
        file_path_id: fromInteger(0), 
        id: GlobalPortID{ sid: StreamID{ id:0, compute_type: ComputeType_IO }, pid: 0 } }),*/
    mu1: tagged Valid (tagged Tag_Counter CounterConfig { 
        output_idx: fromInteger(0),
        max: fromInteger(128),
        my_id: GlobalPortID{ sid: StreamID{ id:0, compute_type: ComputeType_IO }, pid: 0 }
    }),
    // mu1: tagged Valid (tagged Tag_Counter CounterConfig { 
    //     output_idx: fromInteger(0),
    //     max: fromInteger(128),
    //     my_id: GlobalPortID{ sid: StreamID{ id:0, compute_type: ComputeType_MU }, pid: 0 }
    // }),
    mu2: tagged Invalid, //tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 0 },
    // mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig {
    //     input_idx: fromInteger(0),
    //     output_idx: vecFromListPad(
    //         Cons(tagged Valid fromInteger(1),
    //         Cons(tagged Valid fromInteger(0), // Valid fromInteger(1),
    //         Cons(tagged Invalid,
    //         Cons(tagged Invalid, Nil)))),
    //         tagged Invalid)
    // }),
    // mu2: tagged Invalid, //tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 0 },
    mu3: tagged Invalid, //tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 1 },
    // mu3: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 1 }), //tagged Tag_Printer PrinterConfig { input_idx: 1 },
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 0 },
        Cons(tagged Invalid,
        Cons(tagged Invalid,
        Cons(tagged Invalid, Nil)))),
        tagged Invalid),
    ready: True
};

ReconfigurableIO_3META_Config in_b = ReconfigurableIO_3META_Config {
    io1: tagged Invalid, /*tagged Valid (
      tagged Tag_AR_Linear AR_LinearCfg { 
        output_idx: fromInteger(1), 
        tensor_shape: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), 
        out_shape: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), 
        stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), 
        transposed: False, 
        file_path_id: fromInteger(0), 
        id: GlobalPortID{ sid: StreamID{ id:1, compute_type: ComputeType_IO }, pid: 1 } }),*/
    mu1: tagged Valid (tagged Tag_Counter CounterConfig { 
        output_idx: fromInteger(1),
        max: fromInteger(128),
        my_id: GlobalPortID{ sid: StreamID{ id:1, compute_type: ComputeType_IO }, pid: 1 }
    }),
    // mu1: tagged Valid (tagged Tag_Counter CounterConfig { 
    //     output_idx: fromInteger(0),
    //     max: fromInteger(128),
    //     my_id: GlobalPortID{ sid: StreamID{ id:0, compute_type: ComputeType_MU }, pid: 0 }
    // }),
    mu2: tagged Invalid, //tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 0 },
    // mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig {
    //     input_idx: fromInteger(0),
    //     output_idx: vecFromListPad(
    //         Cons(tagged Valid fromInteger(1),
    //         Cons(tagged Valid fromInteger(0), // Valid fromInteger(1),
    //         Cons(tagged Invalid,
    //         Cons(tagged Invalid, Nil)))),
    //         tagged Invalid)
    // }),
    // mu2: tagged Invalid, //tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 0 },
    mu3: tagged Invalid, //tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 1 },
    // mu3: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 1 }), //tagged Tag_Printer PrinterConfig { input_idx: 1 },
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(
        Cons(tagged Invalid,
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 },
        Cons(tagged Invalid,
        Cons(tagged Invalid, Nil)))),
        tagged Invalid),
    ready: True
};

ReconfigurableCOMPUTE_DIRECT_Config cu_a = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MU }, pid: 0 }),
    ready: False
};

// Broadcast receives from Counter and broadcasts to 2 printers
ReconfigurableMETA_CHAIN_3_Config config_broadcast = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast (BroadcastConfig {
        input_idx: fromInteger(0),
        output_idx: cons(tagged Valid fromInteger(0),
                    cons(tagged Valid fromInteger(1),
                    cons(tagged Valid fromInteger(2), 
                    cons(tagged Valid fromInteger(3),
                     nil))))
    })),
    mu2: tagged Invalid,
    mu3: tagged Invalid, //tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 3 }), //tagged Tag_Printer PrinterConfig { input_idx: 1 },
    id: StreamID{ id:1, compute_type: ComputeType_MU },
    targets: vecFromListPad(
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MU }, pid: 0 },
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MU }, pid: 1 },
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MU }, pid: 2 },
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_MU }, pid: 3 },
          Nil)))),
        tagged Invalid),
    ready: False
};

// Printer 1 - receives broadcast output 0
ReconfigurableMETA_CHAIN_3_Config config_printer1 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { 
        input_idx: fromInteger(0) 
    }),
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:2, compute_type: ComputeType_MU },
    targets: replicate(tagged Invalid),
    ready: False
};

// Printer 2 - receives broadcast output 1
ReconfigurableMETA_CHAIN_3_Config config_printer2 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { 
        input_idx: fromInteger(1) 
    }),
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:3, compute_type: ComputeType_MU },
    targets: replicate(tagged Invalid),
    ready: False
};

ReconfigurableMETA_CHAIN_3_Config config_printer3 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { 
        input_idx: fromInteger(2) 
    }),
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:4, compute_type: ComputeType_MU },
    targets: replicate(tagged Invalid),
    ready: False
};

ReconfigurableMETA_CHAIN_3_Config config_printer4 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { 
        input_idx: fromInteger(3) 
    }),
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:5, compute_type: ComputeType_MU },
    targets: replicate(tagged Invalid),
    ready: False
};

(* synthesize *)
module mkBroadcastWith2Printers(Test);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  
  mkAutoFSM(seq
    // Configure Counter (id=0, generates data)
    action
      encoder.writeInstruction(tagged Tag_IO_3META in_a);
      $display("[%0t] Wrote Counter config (id=0, max=32)", $time);
    endaction

    action 
      encoder.writeInstruction(tagged Tag_IO_3META in_b);
      $display("[%0t] Wrote Counter config (id=1, max=32)", $time);
    endaction 

    action 
      encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT cu_a);
      $display("[%0t] Wrote ComputeDirect config (id=0)", $time);
    endaction 
    
    // Configure Broadcast (id=1, broadcasts to 2 printers)
    action
      encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_broadcast);
      $display("[%0t] Wrote Broadcast config (id=1, outputs to printers 0 and 1)", $time);
    endaction
    
    // Configure Printer 1 (id=2, receives from broadcast output 0)
    action
      encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_printer1);
      $display("[%0t] Wrote Printer1 config (id=2)", $time);
    endaction
    
    // Configure Printer 2 (id=3, receives from broadcast output 1)
    action
      encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_printer2);
      $display("[%0t] Wrote Printer2 config (id=3)", $time);
    endaction

    // Configure Printer 3 (id=4, receives from broadcast output 2)
    action
      encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_printer3);
      $display("[%0t] Wrote Printer3 config (id=4)", $time);
    endaction
    
    // Configure Printer 4 (id=5, receives from broadcast output 3)
    action
      encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_printer4);
      $display("[%0t] Wrote Printer4 config (id=5)", $time);
    endaction
    
    // Close the instruction stream
    action 
      encoder.close(); 
      $display("[%0t] Closed instruction encoder", $time);
    endaction
    
    // Let it run for a bit
    delay(300);
    
    action 
      $display("[%0t] BroadcastWith2Printers: Test complete", $time);
      $display("[%0t] Expected: Both printers should display the same sequence 0-31", $time);
      $display("[%0t] Architecture: Counter -> Broadcast(1->2) -> 2 Printers", $time);
      test_success();
    endaction
  endseq);
endmodule

endpackage



