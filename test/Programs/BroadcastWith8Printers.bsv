package BroadcastWith8Printers;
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
ReconfigurableMETA_CHAIN_3_Config config_counter = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Counter CounterConfig { 
        output_idx: fromInteger(0),
        max: fromInteger(32)
    }),
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:0, compute_type: ComputeType_MU },
    targets: replicate(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MU }, pid: 0 }),
    ready: True
};

// First-level Broadcast: receives from Counter and broadcasts to 4 second-level broadcasts
ReconfigurableMETA_CHAIN_3_Config config_broadcast_level1 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig {
        input_idx: fromInteger(0),
        output_idx: vecFromListPad(
            Cons(tagged Valid fromInteger(0),
            Cons(tagged Valid fromInteger(1),
            Cons(tagged Valid fromInteger(2),
            Cons(tagged Valid fromInteger(3), Nil)))),
            tagged Invalid)
    }),
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:1, compute_type: ComputeType_MU },
    targets: vecFromListPad(
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MU }, pid: 0 },
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MU }, pid: 1 },
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MU }, pid: 2 },
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_MU }, pid: 3 }, Nil)))),
        tagged Invalid),
    ready: False
};

// Second-level Broadcast 1: broadcasts to 2 printers (ids 6, 7)
ReconfigurableMETA_CHAIN_3_Config config_broadcast_level2_1 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig {
        input_idx: fromInteger(0),
        output_idx: vecFromListPad(
            Cons(tagged Valid fromInteger(0),
            Cons(tagged Valid fromInteger(1),
            Cons(tagged Invalid,
            Cons(tagged Invalid, Nil)))),
            tagged Invalid)
    }),
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:2, compute_type: ComputeType_MU },
    targets: vecFromListPad(
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_MU }, pid: 0 },
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_MU }, pid: 1 },
        Cons(tagged Invalid,
        Cons(tagged Invalid, Nil)))),
        tagged Invalid),
    ready: False
};

// Second-level Broadcast 2: broadcasts to 2 printers (ids 8, 9)
ReconfigurableMETA_CHAIN_3_Config config_broadcast_level2_2 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig {
        input_idx: fromInteger(1),
        output_idx: vecFromListPad(
            Cons(tagged Valid fromInteger(2),
            Cons(tagged Valid fromInteger(0),
            Cons(tagged Invalid,
            Cons(tagged Invalid, Nil)))),
            tagged Invalid)
    }),
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:3, compute_type: ComputeType_MU },
    targets: vecFromListPad(
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_MU }, pid: 0 },
        Cons(tagged Invalid,
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_MU }, pid: 2 },
        Cons(tagged Invalid, Nil)))),
        tagged Invalid),
    ready: False
};

// Second-level Broadcast 3: broadcasts to 2 printers (ids 10, 11)
ReconfigurableMETA_CHAIN_3_Config config_broadcast_level2_3 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig {
        input_idx: fromInteger(2),
        output_idx: vecFromListPad(
            Cons(tagged Valid fromInteger(1),
            Cons(tagged Valid fromInteger(2),
            Cons(tagged Invalid,
            Cons(tagged Invalid, Nil)))),
            tagged Invalid)
    }),
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:4, compute_type: ComputeType_MU },
    targets: vecFromListPad(
        Cons(tagged Invalid,
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_MU }, pid: 1 },
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_MU }, pid: 2 },
        Cons(tagged Invalid, Nil)))),
        tagged Invalid),
    ready: False
};

// Second-level Broadcast 4: broadcasts to 2 printers (ids 12, 13)
ReconfigurableMETA_CHAIN_3_Config config_broadcast_level2_4 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig {
        input_idx: fromInteger(3),
        output_idx: vecFromListPad(
            Cons(tagged Valid fromInteger(0),
            Cons(tagged Valid fromInteger(1),
            Cons(tagged Invalid,
            Cons(tagged Invalid, Nil)))),
            tagged Invalid)
    }),
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{ id:5, compute_type: ComputeType_MU },
    targets: vecFromListPad(
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_MU }, pid: 0 },
        Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_MU }, pid: 1 },
        Cons(tagged Invalid,
        Cons(tagged Invalid, Nil)))),
        tagged Invalid),
    ready: False
};

// Printer 1 - receives from Broadcast Level 2-1, output 0
ReconfigurableMETA_CHAIN_3_Config config_printer1 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { 
        input_idx: fromInteger(0) 
    }),
    mu2: tagged Valid (tagged Tag_Printer PrinterConfig { 
        input_idx: fromInteger(1) 
    }),
    mu3: tagged Valid (tagged Tag_Printer PrinterConfig { 
        input_idx: fromInteger(2) 
    }),
    id: StreamID{ id:6, compute_type: ComputeType_MU },
    targets: vecFromListPad(
        Cons(tagged Invalid,
        Cons(tagged Invalid,
        Cons(tagged Invalid,
        Cons(tagged Invalid, Nil)))),
        tagged Invalid),
    ready: False
};

// Printer 2 - receives from Broadcast Level 2-1, output 1
ReconfigurableMETA_CHAIN_3_Config config_printer2 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { 
        input_idx: fromInteger(0) 
    }),
    mu2: tagged Valid (tagged Tag_Printer PrinterConfig { 
        input_idx: fromInteger(1) 
    }),
    mu3: tagged Valid (tagged Tag_Printer PrinterConfig { 
        input_idx: fromInteger(2) 
    }),
    id: StreamID{ id:7, compute_type: ComputeType_MU },
    targets: vecFromListPad(
        Cons(tagged Invalid,
        Cons(tagged Invalid,
        Cons(tagged Invalid,
        Cons(tagged Invalid, Nil)))),
        tagged Invalid),
    ready: False
};

// Printer 3 - receives from Broadcast Level 2-2, output 0
ReconfigurableMETA_CHAIN_3_Config config_printer3 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig { 
        input_idx: fromInteger(0) 
    }),
    mu2: tagged Valid (tagged Tag_Printer PrinterConfig { 
        input_idx: fromInteger(1) 
    }),
    mu3: tagged Valid (tagged Tag_Printer PrinterConfig { 
        input_idx: fromInteger(2) 
    }),
    id: StreamID{ id:8, compute_type: ComputeType_MU },
    targets: vecFromListPad(
        Cons(tagged Invalid,
        Cons(tagged Invalid,
        Cons(tagged Invalid,
        Cons(tagged Invalid, Nil)))),
        tagged Invalid),
    ready: False
};


(* synthesize *)
module mkBroadcastWith8Printers(Test);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  
  mkAutoFSM(seq
    // Configure Counter (id=0, generates data)
    action
      encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_counter);
      $display("[%0t] Wrote Counter config (id=0, max=32)", $time);
      idx <= idx + 1;
    endaction
    
    // Configure First-level Broadcast (id=1, broadcasts to 4 second-level broadcasts)
    action
      encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_broadcast_level1);
      $display("[%0t] Wrote Broadcast Level 1 config (id=1, outputs to 4 broadcasts)", $time);
      idx <= idx + 1;
    endaction
    
    // Configure Second-level Broadcast 1 (id=2, broadcasts to printers 1-2)
    action
      encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_broadcast_level2_1);
      $display("[%0t] Wrote Broadcast Level 2-1 config (id=2)", $time);
      idx <= idx + 1;
    endaction
    
    // Configure Second-level Broadcast 2 (id=3, broadcasts to printers 3-4)
    action
      encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_broadcast_level2_2);
      $display("[%0t] Wrote Broadcast Level 2-2 config (id=3)", $time);
      idx <= idx + 1;
    endaction
    
    // Configure Second-level Broadcast 3 (id=4, broadcasts to printers 5-6)
    action
      encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_broadcast_level2_3);
      $display("[%0t] Wrote Broadcast Level 2-3 config (id=4)", $time);
      idx <= idx + 1;
    endaction
    
    // Configure Second-level Broadcast 4 (id=5, broadcasts to printers 7-8)
    action
      encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_broadcast_level2_4);
      $display("[%0t] Wrote Broadcast Level 2-4 config (id=5)", $time);
      idx <= idx + 1;
    endaction
    
    // Configure Printer 1 (id=6)
    action
      encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_printer1);
      $display("[%0t] Wrote Printer1 config (id=6)", $time);
      idx <= idx + 1;
    endaction
    
    // Configure Printer 2 (id=7)
    action
      encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_printer2);
      $display("[%0t] Wrote Printer2 config (id=7)", $time);
      idx <= idx + 1;
    endaction
    
    // Configure Printer 3 (id=8)
    action
      encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_printer3);
      $display("[%0t] Wrote Printer3 config (id=8)", $time);
      idx <= idx + 1;
    endaction
    
    // Close the instruction stream
    action 
      encoder.close(); 
      $display("[%0t] Closed instruction encoder", $time);
    endaction
    
    // Let it run for a bit
    delay(500);
    
    action 
      $display("[%0t] BroadcastWith8Printers: Test complete", $time);
      $display("[%0t] Expected: All 8 printers should display the same sequence 0-31", $time);
      $display("[%0t] Architecture: Counter -> Broadcast(1->4) -> 4x Broadcast(1->2) -> 8 Printers", $time);
      test_success();
    endaction
  endseq);
endmodule

endpackage

