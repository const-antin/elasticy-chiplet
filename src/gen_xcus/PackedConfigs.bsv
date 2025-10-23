package PackedConfigs;
import Reconfigurable_Any::*;
import SerDesInstruction::*;
import Types::*;
import Operation::*;
import Vector::*;
import List::*;
import StmtFSM::*;
import ReconfigurablePMUUnit::*;
import ReconfigurableMU::*;
import ReconfigurableCU::*;
import ReconfigurableIOUnit::*;
import ReconfigurableTileUnit::*;
import Reconfigurable_IO_1META::*;
import Reconfigurable_META_CHAIN_1::*;
import Reconfigurable_PMU_1META::*;
import Reconfigurable_MATMUL_1PRE_0POST::*;
import Reconfigurable_COMPUTE_DIRECT::*;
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


// Group Configurations
ReconfigurableIO_1META_Config config_0 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_AddressReader AddressReaderConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:5, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_1 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(1) }),
    id: InstructionIdx{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:6, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_2 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_AddressReader AddressReaderConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid), id: fromInteger(1) }),
    id: InstructionIdx{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:15, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:16, compute_type:ComputeType_MU }, pid: 1 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:17, compute_type:ComputeType_MU }, pid: 3 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_3 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(1) }),
    id: InstructionIdx{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:7, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_4 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:8, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_5 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:5, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:13, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:12, compute_type:ComputeType_MU }, pid: 1 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:14, compute_type:ComputeType_MU }, pid: 3 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_6 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:6, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:9, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_7 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), num_repeats: fromInteger(1) }),
    id: InstructionIdx{ id:7, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:10, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_8 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:8, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:11, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:293, compute_type:ComputeType_MU }, pid: 2 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:294, compute_type:ComputeType_MU }, pid: 3 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_9 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:9, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:12, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:13, compute_type:ComputeType_MU }, pid: 1 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:14, compute_type:ComputeType_MU }, pid: 2 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_10 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:10, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:16, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:15, compute_type:ComputeType_MU }, pid: 1 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:17, compute_type:ComputeType_MU }, pid: 2 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_11 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:11, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:280, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:261, compute_type:ComputeType_MU }, pid: 3 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_12 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig { id: fromInteger(0), input_idx: fromInteger(1), sel_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid), min_sel_idx: fromInteger(0) }),
    id: InstructionIdx{ id:12, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:18, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:19, compute_type:ComputeType_MU }, pid: 1 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:20, compute_type:ComputeType_MU }, pid: 2 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_13 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig { id: fromInteger(0), input_idx: fromInteger(0), sel_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid), min_sel_idx: fromInteger(3) }),
    id: InstructionIdx{ id:13, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:21, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:22, compute_type:ComputeType_MU }, pid: 1 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:23, compute_type:ComputeType_MU }, pid: 2 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_14 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig { id: fromInteger(0), input_idx: fromInteger(3), sel_idx: fromInteger(2), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid), min_sel_idx: fromInteger(6) }),
    id: InstructionIdx{ id:14, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:24, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:25, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_15 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig { id: fromInteger(0), input_idx: fromInteger(0), sel_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid), min_sel_idx: fromInteger(0) }),
    id: InstructionIdx{ id:15, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:26, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:27, compute_type:ComputeType_MU }, pid: 1 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:28, compute_type:ComputeType_MU }, pid: 2 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_16 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig { id: fromInteger(0), input_idx: fromInteger(1), sel_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid), min_sel_idx: fromInteger(3) }),
    id: InstructionIdx{ id:16, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:29, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:30, compute_type:ComputeType_MU }, pid: 1 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:31, compute_type:ComputeType_MU }, pid: 2 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_17 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig { id: fromInteger(0), input_idx: fromInteger(3), sel_idx: fromInteger(2), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid), min_sel_idx: fromInteger(6) }),
    id: InstructionIdx{ id:17, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:32, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:33, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_18 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(64), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:18, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:35, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:34, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_19 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(64), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:19, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:37, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:36, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_20 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(64), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(2), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:20, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:38, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:39, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_21 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(64), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:21, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:41, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:40, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_22 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(64), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:22, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:43, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:42, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_23 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(64), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(2), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:23, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:44, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:45, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_24 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(64), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:24, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:46, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:47, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_25 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(64), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:25, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:49, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:48, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_26 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:26, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:50, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_27 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:27, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:51, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_28 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), id: fromInteger(0), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:28, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:52, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_29 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:29, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:53, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_30 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:30, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:54, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_31 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), id: fromInteger(0), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:31, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:55, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_32 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:32, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:56, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_33 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:33, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:57, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_34 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(8), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:34, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:148, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_35 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(8), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:35, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:220, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_36 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(8), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:36, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:157, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_37 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(8), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:37, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:223, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_38 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(8), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:38, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:166, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_39 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(8), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:39, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:226, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_40 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(8), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:40, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:175, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_41 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(8), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:41, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:229, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_42 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(8), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:42, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:184, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_43 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(8), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:43, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:232, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_44 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(8), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:44, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:193, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_45 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(8), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:45, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:235, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_46 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(8), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:46, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:202, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_47 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(8), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:47, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:238, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_48 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(8), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:48, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:211, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_49 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(8), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:49, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:241, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_50 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(0), rank: fromInteger(1) }),
    id: InstructionIdx{ id:50, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:248, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_51 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(0), rank: fromInteger(1) }),
    id: InstructionIdx{ id:51, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:254, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_52 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(0), rank: fromInteger(1) }),
    id: InstructionIdx{ id:52, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:260, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_53 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(0), rank: fromInteger(1) }),
    id: InstructionIdx{ id:53, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:267, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_54 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(0), rank: fromInteger(1) }),
    id: InstructionIdx{ id:54, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:273, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_55 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(0), rank: fromInteger(1) }),
    id: InstructionIdx{ id:55, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:279, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_56 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(0), rank: fromInteger(1) }),
    id: InstructionIdx{ id:56, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:286, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_57 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(0), rank: fromInteger(1) }),
    id: InstructionIdx{ id:57, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:292, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableIO_1META_Config config_58 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:58, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:83, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_59 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:59, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:84, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_60 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:60, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:85, compute_type:ComputeType_PMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_61 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:61, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:86, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_62 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:62, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:87, compute_type:ComputeType_PMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_63 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:63, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:88, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_64 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:64, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:89, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_65 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:65, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:90, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_66 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:66, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:91, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_67 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:67, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:92, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_68 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:68, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:93, compute_type:ComputeType_PMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_69 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:69, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:94, compute_type:ComputeType_PMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_70 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:70, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:95, compute_type:ComputeType_PMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_71 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:71, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:96, compute_type:ComputeType_PMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_72 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:72, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:97, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_73 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:73, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:98, compute_type:ComputeType_PMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_74 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:74, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:99, compute_type:ComputeType_PMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_75 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:75, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:100, compute_type:ComputeType_PMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_76 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:76, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:101, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_77 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:77, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:102, compute_type:ComputeType_PMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_78 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:78, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:103, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_79 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:79, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:104, compute_type:ComputeType_PMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_80 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:80, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:105, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_81 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_DynOffChipLoad DynOffChipLoadConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), rank: fromInteger(3) }),
    id: InstructionIdx{ id:81, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:106, compute_type:ComputeType_PMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurableIO_1META_Config config_82 = ReconfigurableIO_1META_Config {
    io1: tagged Valid (tagged Tag_AddressWriter AddressWriterConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), target_pid: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:82, compute_type: ComputeType_IO },
    targets: vecFromListPad(Nil, GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_IO }, pid:0})
 };
ReconfigurablePMU_1META_Config config_83 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:83, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:107, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_84 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:84, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:108, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_85 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:85, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:109, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_86 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:86, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:110, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_87 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:87, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:111, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_88 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:88, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:112, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_89 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:89, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:113, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_90 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:90, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:114, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_91 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:91, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:115, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_92 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:92, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:117, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_93 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:93, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:119, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_94 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:94, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:121, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_95 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:95, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:123, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_96 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:96, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:125, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_97 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:97, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:127, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_98 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:98, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:129, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_99 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:99, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:131, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_100 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:100, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:132, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_101 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:101, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:133, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_102 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:102, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:134, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_103 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:103, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:135, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_104 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:104, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:136, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_105 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:105, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:137, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_106 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:106, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:138, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_107 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:107, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:116, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_108 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:108, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:118, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_109 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:109, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:120, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_110 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:110, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:122, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_111 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:111, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:124, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_112 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:112, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:126, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_113 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:113, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:128, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_114 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:114, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:130, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_115 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:115, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:116, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_116 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: SILU_FP32, id: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_FP32, id: fromInteger(1), input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:116, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:139, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_117 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:117, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:118, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_118 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: SILU_FP32, id: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_FP32, id: fromInteger(1), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:118, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:140, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_119 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:119, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:120, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_120 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: SILU_FP32, id: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_FP32, id: fromInteger(1), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:120, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:141, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_121 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:121, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:122, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_122 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: SILU_FP32, id: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_FP32, id: fromInteger(1), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:122, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:142, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_123 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:123, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:124, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_124 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: SILU_FP32, id: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_FP32, id: fromInteger(1), input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:124, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:143, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_125 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:125, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:126, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_126 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: SILU_FP32, id: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_FP32, id: fromInteger(1), input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:126, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:144, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_127 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:127, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:128, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_128 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: SILU_FP32, id: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_FP32, id: fromInteger(1), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:128, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:145, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_129 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:129, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:130, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_130 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: SILU_FP32, id: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_FP32, id: fromInteger(1), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:130, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:146, compute_type:ComputeType_PMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_131 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:131, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:244, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_132 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:132, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:250, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_133 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:133, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:256, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_134 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:134, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:263, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_135 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:135, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:269, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_136 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:136, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:275, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_137 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: InstructionIdx{ id:137, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:282, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurableMATMUL_1PRE_0POST_Config config_138 = ReconfigurableMATMUL_1PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_Matmul BinaryMapConfig { id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_FP32, rank: fromInteger(1), init: fromInteger(0), id: fromInteger(1), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:138, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:288, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_139 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:139, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:131, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_140 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:140, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:132, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_141 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:141, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:133, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_142 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:142, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:134, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_143 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:143, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:135, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_144 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:144, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:136, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_145 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:145, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:137, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_146 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(64) }),
    id: InstructionIdx{ id:146, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:138, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_147 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:147, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:148, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_148 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ID, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:148, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:147, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:149, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_149 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:149, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:150, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_150 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:150, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:151, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:74, compute_type:ComputeType_IO }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_151 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(1), Nil))), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:151, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:152, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:66, compute_type:ComputeType_IO }, pid: 1 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:58, compute_type:ComputeType_IO }, pid: 2 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_152 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(28) }),
    id: InstructionIdx{ id:152, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:153, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_153 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:153, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:154, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:155, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_154 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:154, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:107, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_155 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:155, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:115, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_156 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:156, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:157, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_157 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ID, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:157, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:156, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:158, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_158 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:158, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:159, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_159 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:159, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:160, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:75, compute_type:ComputeType_IO }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_160 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:160, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:161, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:59, compute_type:ComputeType_IO }, pid: 1 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:67, compute_type:ComputeType_IO }, pid: 2 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_161 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(28) }),
    id: InstructionIdx{ id:161, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:162, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_162 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:162, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:163, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:164, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_163 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:163, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:108, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_164 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:164, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:117, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_165 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:165, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:166, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_166 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ID, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(0), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:166, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:167, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:165, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_167 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:167, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:168, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_168 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:168, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:169, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:76, compute_type:ComputeType_IO }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_169 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:169, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:170, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:60, compute_type:ComputeType_IO }, pid: 1 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:68, compute_type:ComputeType_IO }, pid: 2 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_170 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(28) }),
    id: InstructionIdx{ id:170, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:171, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_171 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:171, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:173, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:172, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_172 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:172, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:109, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_173 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:173, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:119, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_174 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:174, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:175, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_175 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ID, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(0), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:175, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:176, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:174, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_176 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:176, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:177, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_177 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:177, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:178, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:77, compute_type:ComputeType_IO }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_178 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(1), Nil))), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:178, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:179, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:69, compute_type:ComputeType_IO }, pid: 1 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:61, compute_type:ComputeType_IO }, pid: 2 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_179 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(28) }),
    id: InstructionIdx{ id:179, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:180, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_180 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:180, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:181, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:182, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_181 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:181, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:110, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_182 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:182, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:121, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_183 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:183, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:184, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_184 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ID, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(0), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:184, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:185, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:183, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_185 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:185, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:186, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_186 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:186, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:187, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:78, compute_type:ComputeType_IO }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_187 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(1), Nil))), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:187, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:188, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:70, compute_type:ComputeType_IO }, pid: 1 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:62, compute_type:ComputeType_IO }, pid: 2 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_188 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(28) }),
    id: InstructionIdx{ id:188, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:189, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_189 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:189, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:191, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:190, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_190 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:190, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:111, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_191 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:191, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:123, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_192 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:192, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:193, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_193 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ID, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:193, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:192, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:194, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_194 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:194, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:195, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_195 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:195, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:196, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:79, compute_type:ComputeType_IO }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_196 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(1), Nil))), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:196, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:197, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:71, compute_type:ComputeType_IO }, pid: 1 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:63, compute_type:ComputeType_IO }, pid: 2 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_197 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(28) }),
    id: InstructionIdx{ id:197, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:198, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_198 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:198, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:200, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:199, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_199 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:199, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:112, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_200 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:200, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:125, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_201 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:201, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:202, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_202 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ID, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:202, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:201, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:203, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_203 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:203, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:204, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_204 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:204, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:205, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:80, compute_type:ComputeType_IO }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_205 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(1), Nil))), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:205, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:206, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:72, compute_type:ComputeType_IO }, pid: 1 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:64, compute_type:ComputeType_IO }, pid: 2 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_206 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(28) }),
    id: InstructionIdx{ id:206, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:207, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_207 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:207, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:208, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:209, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_208 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:208, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:113, compute_type:ComputeType_MMU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_209 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:209, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:127, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_210 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:210, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:211, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_211 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ID, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(0), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:211, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:212, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:210, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_212 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:212, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:213, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_213 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:213, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:214, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:81, compute_type:ComputeType_IO }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_214 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:214, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:215, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:65, compute_type:ComputeType_IO }, pid: 1 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:73, compute_type:ComputeType_IO }, pid: 2 }, Nil))), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_215 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(28) }),
    id: InstructionIdx{ id:215, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:216, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_216 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), id: fromInteger(0) }),
    id: InstructionIdx{ id:216, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:218, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:217, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_217 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:217, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:114, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_218 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:218, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:129, compute_type:ComputeType_MMU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_219 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:219, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:220, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_220 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ID, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:220, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:219, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:221, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_221 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:221, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:247, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_222 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:222, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:223, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_223 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ID, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:223, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:222, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:224, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_224 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:224, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:253, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_225 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:225, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:226, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_226 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ID, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:226, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:225, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:227, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_227 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:227, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:259, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_228 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:228, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:229, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_229 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ID, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(0), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:229, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:230, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:228, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_230 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:230, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:266, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_231 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:231, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:232, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_232 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ID, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:232, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:231, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:233, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_233 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:233, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:272, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_234 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:234, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:235, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_235 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ID, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:235, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:234, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:236, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_236 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:236, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:278, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_237 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:237, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:238, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_238 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ID, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:238, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:237, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:239, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_239 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:239, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:285, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_240 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:240, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:241, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_241 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ID, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(0), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:241, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:242, compute_type:ComputeType_MU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:240, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_242 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:242, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:291, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_243 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:243, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:244, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_244 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_FP32, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:244, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:245, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:243, compute_type:ComputeType_PMU }, pid: 2 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_245 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:245, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:246, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_246 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:246, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:247, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_247 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { id: fromInteger(0), filter_mask: True, split_row: True, input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:247, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:248, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_248 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_FP32, id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:248, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:261, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_249 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:249, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:250, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_250 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_FP32, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:250, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:249, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:251, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_251 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:251, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:252, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_252 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:252, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:253, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_253 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { id: fromInteger(0), filter_mask: True, split_row: True, input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:253, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:254, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_254 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_FP32, id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:254, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:261, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_255 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:255, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:256, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_256 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_FP32, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(0), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:256, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:257, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:255, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_257 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:257, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:258, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_258 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:258, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:259, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_259 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { id: fromInteger(0), filter_mask: True, split_row: True, input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:259, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:260, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_260 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_FP32, id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(2) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:260, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:261, compute_type:ComputeType_MU }, pid: 2 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_261 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Nil)))), tagged Invalid), output_idx: fromInteger(0), id: fromInteger(0), num_inputs: fromInteger(3), sel_fifo_idx: fromInteger(2), idx_lo: fromInteger(0), idx_hi: fromInteger(2), partition_indices: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(2), Nil)), 0) }),
    id: InstructionIdx{ id:261, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:294, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_262 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:262, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:263, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_263 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_FP32, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(0), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:263, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:264, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:262, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_264 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:264, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:265, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_265 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:265, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:266, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_266 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { id: fromInteger(0), filter_mask: True, split_row: True, input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:266, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:267, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_267 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_FP32, id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:267, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:280, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_268 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(2) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:268, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:269, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_269 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_FP32, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:269, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:270, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:268, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_270 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:270, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:271, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_271 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:271, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:272, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_272 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { id: fromInteger(0), filter_mask: True, split_row: True, input_idx: fromInteger(1), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:272, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:273, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_273 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_FP32, id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:273, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:280, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_274 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:274, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:275, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_275 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_FP32, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:275, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:274, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:276, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_276 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:276, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:277, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_277 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:277, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:278, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_278 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { id: fromInteger(0), filter_mask: True, split_row: True, input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:278, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:279, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_279 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_FP32, id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(2) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:279, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:280, compute_type:ComputeType_MU }, pid: 2 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_280 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil)))), tagged Invalid), output_idx: fromInteger(1), id: fromInteger(0), num_inputs: fromInteger(3), sel_fifo_idx: fromInteger(2), idx_lo: fromInteger(3), idx_hi: fromInteger(5), partition_indices: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(5), Nil)), 0) }),
    id: InstructionIdx{ id:280, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:294, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_281 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:281, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:282, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_282 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_FP32, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:282, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:283, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:281, compute_type:ComputeType_PMU }, pid: 2 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_283 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:283, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:284, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_284 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:284, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:285, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_285 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { id: fromInteger(0), filter_mask: True, split_row: True, input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:285, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:286, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_286 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_FP32, id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:286, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:293, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_287 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:287, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:288, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_288 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_FP32, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(0), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:288, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:289, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:287, compute_type:ComputeType_PMU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_289 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), id: fromInteger(1), num_repeats: fromInteger(8) }),
    id: InstructionIdx{ id:289, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:290, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_290 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), id: fromInteger(0), rank: fromInteger(2) }),
    id: InstructionIdx{ id:290, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:291, compute_type:ComputeType_MU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_291 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { id: fromInteger(0), filter_mask: True, split_row: True, input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:291, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:292, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_292 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_FP32, id: fromInteger(0), input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:292, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:293, compute_type:ComputeType_MU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_293 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid), output_idx: fromInteger(2), id: fromInteger(0), num_inputs: fromInteger(2), sel_fifo_idx: fromInteger(1), idx_lo: fromInteger(6), idx_hi: fromInteger(7), partition_indices: vecFromListPad(Cons(fromInteger(7), Nil), 0) }),
    id: InstructionIdx{ id:293, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:294, compute_type:ComputeType_MU }, pid: 2 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_294 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Nil)))), tagged Invalid), output_idx: fromInteger(0), id: fromInteger(0), num_inputs: fromInteger(3), sel_fifo_idx: fromInteger(2), idx_lo: fromInteger(0), idx_hi: fromInteger(7), partition_indices: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(6), Nil)), 0) }),
    id: InstructionIdx{ id:294, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:296, compute_type:ComputeType_CU }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };
ReconfigurablePMU_1META_Config config_295 = ReconfigurablePMU_1META_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { id: fromInteger(0), rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(2) }),
    mu1: tagged Invalid /* no meta node in group */,
    id: InstructionIdx{ id:295, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:296, compute_type:ComputeType_CU }, pid: 1 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_PMU }, pid:0})
 };
ReconfigurableCOMPUTE_DIRECT_Config config_296 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_FP32, rank: fromInteger(3), id: fromInteger(0), input_idx: fromInteger(0), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: InstructionIdx{ id:296, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:295, compute_type:ComputeType_PMU }, pid: 0 }, Cons(GlobalPortID{ sid: InstructionIdx{ id:297, compute_type:ComputeType_MU }, pid: 1 }, Nil)), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_CU }, pid:0})
 };
ReconfigurableMETA_CHAIN_1_Config config_297 = ReconfigurableMETA_CHAIN_1_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { id: fromInteger(0), chunk_size: fromInteger(1), num_cols: fromInteger(64), num_rows: fromInteger(1), pad_value: tagged Invalid, input_idx: fromInteger(1), output_idx: fromInteger(0) }),
    id: InstructionIdx{ id:297, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(GlobalPortID{ sid: InstructionIdx{ id:82, compute_type:ComputeType_IO }, pid: 0 }, Nil), GlobalPortID{sid: InstructionIdx{ id:0, compute_type: ComputeType_MU }, pid:0})
 };

(* synthesize *)
module mkPackedConfigsSmoke(Empty);
    InstructionEncoder#(AnyReconfigurableConfig) encoder <- mkInstructionEncoder;
    Reg#(UInt#(32)) idx <- mkReg(0);

    mkAutoFSM (
    seq
        while (idx < fromInteger(298))
            action
                case (idx)
                  0: encoder.writeInstruction(tagged Tag_IO_1META config_0);
          1: encoder.writeInstruction(tagged Tag_IO_1META config_1);
          2: encoder.writeInstruction(tagged Tag_IO_1META config_2);
          3: encoder.writeInstruction(tagged Tag_IO_1META config_3);
          4: encoder.writeInstruction(tagged Tag_IO_1META config_4);
          5: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_5);
          6: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_6);
          7: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_7);
          8: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_8);
          9: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_9);
          10: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_10);
          11: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_11);
          12: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_12);
          13: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_13);
          14: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_14);
          15: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_15);
          16: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_16);
          17: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_17);
          18: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_18);
          19: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_19);
          20: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_20);
          21: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_21);
          22: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_22);
          23: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_23);
          24: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_24);
          25: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_25);
          26: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_26);
          27: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_27);
          28: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_28);
          29: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_29);
          30: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_30);
          31: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_31);
          32: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_32);
          33: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_33);
          34: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_34);
          35: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_35);
          36: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_36);
          37: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_37);
          38: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_38);
          39: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_39);
          40: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_40);
          41: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_41);
          42: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_42);
          43: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_43);
          44: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_44);
          45: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_45);
          46: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_46);
          47: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_47);
          48: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_48);
          49: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_49);
          50: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_50);
          51: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_51);
          52: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_52);
          53: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_53);
          54: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_54);
          55: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_55);
          56: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_56);
          57: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_57);
          58: encoder.writeInstruction(tagged Tag_IO_1META config_58);
          59: encoder.writeInstruction(tagged Tag_IO_1META config_59);
          60: encoder.writeInstruction(tagged Tag_IO_1META config_60);
          61: encoder.writeInstruction(tagged Tag_IO_1META config_61);
          62: encoder.writeInstruction(tagged Tag_IO_1META config_62);
          63: encoder.writeInstruction(tagged Tag_IO_1META config_63);
          64: encoder.writeInstruction(tagged Tag_IO_1META config_64);
          65: encoder.writeInstruction(tagged Tag_IO_1META config_65);
          66: encoder.writeInstruction(tagged Tag_IO_1META config_66);
          67: encoder.writeInstruction(tagged Tag_IO_1META config_67);
          68: encoder.writeInstruction(tagged Tag_IO_1META config_68);
          69: encoder.writeInstruction(tagged Tag_IO_1META config_69);
          70: encoder.writeInstruction(tagged Tag_IO_1META config_70);
          71: encoder.writeInstruction(tagged Tag_IO_1META config_71);
          72: encoder.writeInstruction(tagged Tag_IO_1META config_72);
          73: encoder.writeInstruction(tagged Tag_IO_1META config_73);
          74: encoder.writeInstruction(tagged Tag_IO_1META config_74);
          75: encoder.writeInstruction(tagged Tag_IO_1META config_75);
          76: encoder.writeInstruction(tagged Tag_IO_1META config_76);
          77: encoder.writeInstruction(tagged Tag_IO_1META config_77);
          78: encoder.writeInstruction(tagged Tag_IO_1META config_78);
          79: encoder.writeInstruction(tagged Tag_IO_1META config_79);
          80: encoder.writeInstruction(tagged Tag_IO_1META config_80);
          81: encoder.writeInstruction(tagged Tag_IO_1META config_81);
          82: encoder.writeInstruction(tagged Tag_IO_1META config_82);
          83: encoder.writeInstruction(tagged Tag_PMU_1META config_83);
          84: encoder.writeInstruction(tagged Tag_PMU_1META config_84);
          85: encoder.writeInstruction(tagged Tag_PMU_1META config_85);
          86: encoder.writeInstruction(tagged Tag_PMU_1META config_86);
          87: encoder.writeInstruction(tagged Tag_PMU_1META config_87);
          88: encoder.writeInstruction(tagged Tag_PMU_1META config_88);
          89: encoder.writeInstruction(tagged Tag_PMU_1META config_89);
          90: encoder.writeInstruction(tagged Tag_PMU_1META config_90);
          91: encoder.writeInstruction(tagged Tag_PMU_1META config_91);
          92: encoder.writeInstruction(tagged Tag_PMU_1META config_92);
          93: encoder.writeInstruction(tagged Tag_PMU_1META config_93);
          94: encoder.writeInstruction(tagged Tag_PMU_1META config_94);
          95: encoder.writeInstruction(tagged Tag_PMU_1META config_95);
          96: encoder.writeInstruction(tagged Tag_PMU_1META config_96);
          97: encoder.writeInstruction(tagged Tag_PMU_1META config_97);
          98: encoder.writeInstruction(tagged Tag_PMU_1META config_98);
          99: encoder.writeInstruction(tagged Tag_PMU_1META config_99);
          100: encoder.writeInstruction(tagged Tag_PMU_1META config_100);
          101: encoder.writeInstruction(tagged Tag_PMU_1META config_101);
          102: encoder.writeInstruction(tagged Tag_PMU_1META config_102);
          103: encoder.writeInstruction(tagged Tag_PMU_1META config_103);
          104: encoder.writeInstruction(tagged Tag_PMU_1META config_104);
          105: encoder.writeInstruction(tagged Tag_PMU_1META config_105);
          106: encoder.writeInstruction(tagged Tag_PMU_1META config_106);
          107: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_107);
          108: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_108);
          109: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_109);
          110: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_110);
          111: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_111);
          112: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_112);
          113: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_113);
          114: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_114);
          115: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_115);
          116: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_116);
          117: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_117);
          118: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_118);
          119: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_119);
          120: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_120);
          121: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_121);
          122: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_122);
          123: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_123);
          124: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_124);
          125: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_125);
          126: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_126);
          127: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_127);
          128: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_128);
          129: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_129);
          130: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_130);
          131: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_131);
          132: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_132);
          133: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_133);
          134: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_134);
          135: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_135);
          136: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_136);
          137: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_137);
          138: encoder.writeInstruction(tagged Tag_MATMUL_1PRE_0POST config_138);
          139: encoder.writeInstruction(tagged Tag_PMU_1META config_139);
          140: encoder.writeInstruction(tagged Tag_PMU_1META config_140);
          141: encoder.writeInstruction(tagged Tag_PMU_1META config_141);
          142: encoder.writeInstruction(tagged Tag_PMU_1META config_142);
          143: encoder.writeInstruction(tagged Tag_PMU_1META config_143);
          144: encoder.writeInstruction(tagged Tag_PMU_1META config_144);
          145: encoder.writeInstruction(tagged Tag_PMU_1META config_145);
          146: encoder.writeInstruction(tagged Tag_PMU_1META config_146);
          147: encoder.writeInstruction(tagged Tag_PMU_1META config_147);
          148: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_148);
          149: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_149);
          150: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_150);
          151: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_151);
          152: encoder.writeInstruction(tagged Tag_PMU_1META config_152);
          153: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_153);
          154: encoder.writeInstruction(tagged Tag_PMU_1META config_154);
          155: encoder.writeInstruction(tagged Tag_PMU_1META config_155);
          156: encoder.writeInstruction(tagged Tag_PMU_1META config_156);
          157: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_157);
          158: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_158);
          159: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_159);
          160: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_160);
          161: encoder.writeInstruction(tagged Tag_PMU_1META config_161);
          162: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_162);
          163: encoder.writeInstruction(tagged Tag_PMU_1META config_163);
          164: encoder.writeInstruction(tagged Tag_PMU_1META config_164);
          165: encoder.writeInstruction(tagged Tag_PMU_1META config_165);
          166: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_166);
          167: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_167);
          168: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_168);
          169: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_169);
          170: encoder.writeInstruction(tagged Tag_PMU_1META config_170);
          171: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_171);
          172: encoder.writeInstruction(tagged Tag_PMU_1META config_172);
          173: encoder.writeInstruction(tagged Tag_PMU_1META config_173);
          174: encoder.writeInstruction(tagged Tag_PMU_1META config_174);
          175: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_175);
          176: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_176);
          177: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_177);
          178: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_178);
          179: encoder.writeInstruction(tagged Tag_PMU_1META config_179);
          180: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_180);
          181: encoder.writeInstruction(tagged Tag_PMU_1META config_181);
          182: encoder.writeInstruction(tagged Tag_PMU_1META config_182);
          183: encoder.writeInstruction(tagged Tag_PMU_1META config_183);
          184: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_184);
          185: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_185);
          186: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_186);
          187: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_187);
          188: encoder.writeInstruction(tagged Tag_PMU_1META config_188);
          189: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_189);
          190: encoder.writeInstruction(tagged Tag_PMU_1META config_190);
          191: encoder.writeInstruction(tagged Tag_PMU_1META config_191);
          192: encoder.writeInstruction(tagged Tag_PMU_1META config_192);
          193: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_193);
          194: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_194);
          195: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_195);
          196: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_196);
          197: encoder.writeInstruction(tagged Tag_PMU_1META config_197);
          198: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_198);
          199: encoder.writeInstruction(tagged Tag_PMU_1META config_199);
          200: encoder.writeInstruction(tagged Tag_PMU_1META config_200);
          201: encoder.writeInstruction(tagged Tag_PMU_1META config_201);
          202: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_202);
          203: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_203);
          204: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_204);
          205: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_205);
          206: encoder.writeInstruction(tagged Tag_PMU_1META config_206);
          207: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_207);
          208: encoder.writeInstruction(tagged Tag_PMU_1META config_208);
          209: encoder.writeInstruction(tagged Tag_PMU_1META config_209);
          210: encoder.writeInstruction(tagged Tag_PMU_1META config_210);
          211: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_211);
          212: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_212);
          213: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_213);
          214: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_214);
          215: encoder.writeInstruction(tagged Tag_PMU_1META config_215);
          216: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_216);
          217: encoder.writeInstruction(tagged Tag_PMU_1META config_217);
          218: encoder.writeInstruction(tagged Tag_PMU_1META config_218);
          219: encoder.writeInstruction(tagged Tag_PMU_1META config_219);
          220: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_220);
          221: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_221);
          222: encoder.writeInstruction(tagged Tag_PMU_1META config_222);
          223: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_223);
          224: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_224);
          225: encoder.writeInstruction(tagged Tag_PMU_1META config_225);
          226: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_226);
          227: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_227);
          228: encoder.writeInstruction(tagged Tag_PMU_1META config_228);
          229: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_229);
          230: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_230);
          231: encoder.writeInstruction(tagged Tag_PMU_1META config_231);
          232: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_232);
          233: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_233);
          234: encoder.writeInstruction(tagged Tag_PMU_1META config_234);
          235: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_235);
          236: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_236);
          237: encoder.writeInstruction(tagged Tag_PMU_1META config_237);
          238: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_238);
          239: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_239);
          240: encoder.writeInstruction(tagged Tag_PMU_1META config_240);
          241: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_241);
          242: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_242);
          243: encoder.writeInstruction(tagged Tag_PMU_1META config_243);
          244: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_244);
          245: encoder.writeInstruction(tagged Tag_PMU_1META config_245);
          246: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_246);
          247: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_247);
          248: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_248);
          249: encoder.writeInstruction(tagged Tag_PMU_1META config_249);
          250: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_250);
          251: encoder.writeInstruction(tagged Tag_PMU_1META config_251);
          252: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_252);
          253: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_253);
          254: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_254);
          255: encoder.writeInstruction(tagged Tag_PMU_1META config_255);
          256: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_256);
          257: encoder.writeInstruction(tagged Tag_PMU_1META config_257);
          258: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_258);
          259: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_259);
          260: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_260);
          261: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_261);
          262: encoder.writeInstruction(tagged Tag_PMU_1META config_262);
          263: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_263);
          264: encoder.writeInstruction(tagged Tag_PMU_1META config_264);
          265: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_265);
          266: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_266);
          267: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_267);
          268: encoder.writeInstruction(tagged Tag_PMU_1META config_268);
          269: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_269);
          270: encoder.writeInstruction(tagged Tag_PMU_1META config_270);
          271: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_271);
          272: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_272);
          273: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_273);
          274: encoder.writeInstruction(tagged Tag_PMU_1META config_274);
          275: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_275);
          276: encoder.writeInstruction(tagged Tag_PMU_1META config_276);
          277: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_277);
          278: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_278);
          279: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_279);
          280: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_280);
          281: encoder.writeInstruction(tagged Tag_PMU_1META config_281);
          282: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_282);
          283: encoder.writeInstruction(tagged Tag_PMU_1META config_283);
          284: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_284);
          285: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_285);
          286: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_286);
          287: encoder.writeInstruction(tagged Tag_PMU_1META config_287);
          288: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_288);
          289: encoder.writeInstruction(tagged Tag_PMU_1META config_289);
          290: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_290);
          291: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_291);
          292: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_292);
          293: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_293);
          294: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_294);
          295: encoder.writeInstruction(tagged Tag_PMU_1META config_295);
          296: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_296);
          297: encoder.writeInstruction(tagged Tag_META_CHAIN_1 config_297);
          default: noAction;
                endcase
                idx <= idx + 1;
            endaction
            action
                $display("PackedConfigs: touched all configs (0..298)");
                $finish(0);
            endaction
        endseq
    );
endmodule
endpackage
        