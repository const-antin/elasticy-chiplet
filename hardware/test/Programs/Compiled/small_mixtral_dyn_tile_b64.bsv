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


// Group Configurations
ReconfigurableIO_3META_Config config_0 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(64), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(32), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(64), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(32), Cons(fromInteger(32), Cons(fromInteger(16), Cons(fromInteger(1), Nil)))), fromInteger(0)), transposed: False, file_path_id: fromInteger(0)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenCfg { output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), file_path_id: fromInteger(3) }),
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(2), num_cols: fromInteger(1), num_rows: fromInteger(1), pad_value: tagged Invalid, input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(16) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), num_repeats: fromInteger(16) }),
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenCfg { output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(64), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), file_path_id: fromInteger(2) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(16) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(16) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_3 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(64), Cons(fromInteger(2), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(64), Cons(fromInteger(2), Cons(fromInteger(1), Cons(fromInteger(1), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(1), Cons(fromInteger(16), Cons(fromInteger(1), Nil)))), fromInteger(0)), transposed: False, file_path_id: fromInteger(5)}),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_4 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenCfg { output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(64), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), file_path_id: fromInteger(176) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(16) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(16) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid) }),
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:95, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:94, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableMETA_CHAIN_3_Config config_5 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: fromInteger(2), sel_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid), min_sel_idx: fromInteger(0), hold_rank: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_6 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: fromInteger(3), sel_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid), min_sel_idx: fromInteger(3), hold_rank: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(2), output_idx: fromInteger(0) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_7 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: fromInteger(0), sel_idx: fromInteger(3), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), min_sel_idx: fromInteger(6), hold_rank: 0 }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(0) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_8 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_9 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(3), output_idx: fromInteger(0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_10 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(1), output_idx: fromInteger(0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_11 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_12 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_13 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(1), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_14 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(1), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:9, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_15 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(1), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(3) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:10, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_16 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:11, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_17 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:12, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_18 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(3) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:13, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_19 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:14, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_20 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:15, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_21 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:16, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_22 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(2) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:17, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_23 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(2) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:18, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_24 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(1), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:19, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_25 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(3), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(1), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:20, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_26 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(1), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(3) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:21, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_27 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(3), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(1), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:22, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_28 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(3), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(16), num_cols: fromInteger(1), num_rows: fromInteger(1), pad_value: tagged Valid fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:23, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_29 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: fromInteger(3), sel_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid), min_sel_idx: fromInteger(6), hold_rank: 0 }),
    mu3: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), rank: fromInteger(1) }),
    id: StreamID{ id:24, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_30 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: fromInteger(1), sel_idx: fromInteger(2), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil))), tagged Invalid), min_sel_idx: fromInteger(0), hold_rank: 0 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(1) }),
    id: StreamID{ id:25, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_31 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: fromInteger(2), sel_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid), min_sel_idx: fromInteger(3), hold_rank: 0 }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(1) }),
    id: StreamID{ id:26, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_32 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(2), output_idx: fromInteger(1), num_repeats: fromInteger(32) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:27, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:56, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_33 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(1) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(32) }),
    id: StreamID{ id:28, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:57, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_34 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(1) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(32) }),
    id: StreamID{ id:29, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:58, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_35 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(3), output_idx: fromInteger(3), num_repeats: fromInteger(32) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:30, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:59, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_36 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(1) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(32) }),
    id: StreamID{ id:31, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:60, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_37 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(1) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(32) }),
    id: StreamID{ id:32, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:61, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_38 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(3), output_idx: fromInteger(0), num_repeats: fromInteger(1) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(32) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:33, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:62, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_39 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(1) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), num_repeats: fromInteger(32) }),
    id: StreamID{ id:34, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:63, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_40 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(2), output_idx: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:35, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:92, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:93, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_41 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: fromInteger(3), input_idx: fromInteger(0), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:36, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_42 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(1), Nil))), tagged Invalid) }),
    id: StreamID{ id:36, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_43 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: fromInteger(3), input_idx: fromInteger(1), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_44 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(3), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    id: StreamID{ id:37, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_45 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: fromInteger(3), input_idx: fromInteger(3), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_46 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    id: StreamID{ id:38, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_47 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: fromInteger(3), input_idx: fromInteger(0), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_48 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(3), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    id: StreamID{ id:39, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_49 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: fromInteger(3), input_idx: fromInteger(0), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:40, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_50 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid) }),
    id: StreamID{ id:40, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_51 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(2), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: fromInteger(3), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:41, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_52 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(1), Nil))), tagged Invalid) }),
    id: StreamID{ id:41, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_53 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: fromInteger(3), input_idx: fromInteger(2), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:6, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:42, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_54 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid) }),
    id: StreamID{ id:42, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_55 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: fromInteger(3), input_idx: fromInteger(2), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:7, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:43, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_56 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid) }),
    id: StreamID{ id:43, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_57 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(2), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: fromInteger(3), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:8, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:44, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_58 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:44, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:68, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_59 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(2), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: fromInteger(3), input_idx: fromInteger(0), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:9, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:45, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_60 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:45, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:71, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_61 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: fromInteger(3), input_idx: fromInteger(0), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:10, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:46, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_62 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:46, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:74, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_63 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: fromInteger(3), input_idx: fromInteger(0), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:11, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:47, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_64 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:47, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:77, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_65 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: fromInteger(3), input_idx: fromInteger(3), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:12, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:48, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_66 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:48, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:80, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_67 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: fromInteger(3), input_idx: fromInteger(1), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:13, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:49, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_68 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:49, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:83, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_69 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: fromInteger(3), input_idx: fromInteger(3), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:14, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:50, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_70 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:50, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:86, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_71 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(2), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: fromInteger(3), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:15, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:51, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_72 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:51, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:89, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_73 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), num_repeats: fromInteger(28) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:16, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:40, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_74 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(28) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:17, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:42, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_75 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(28) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:18, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:44, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_76 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), num_repeats: fromInteger(28) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:19, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:46, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_77 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(28) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:20, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:48, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_78 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), num_repeats: fromInteger(28) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:21, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:50, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_79 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(28) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:22, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:36, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:52, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_80 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(28) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:23, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:54, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_81 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(3), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(28), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(71)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_82 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(28), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(72)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_83 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(2), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(28), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(73)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_84 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(1), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(28), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(74)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_85 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(2), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(28), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(75)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:9, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_86 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(3), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(28), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(76)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:10, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_87 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(1), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(28), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(77)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:11, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_88 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(3), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(28), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(78)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:12, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_89 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(3), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:24, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_90 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:25, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_91 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(2) }),
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:40, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_92 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:26, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_93 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:27, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_94 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:41, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_95 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(4) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:28, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_96 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:29, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_97 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(2) }),
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:42, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_98 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(3), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:30, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_99 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:31, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_100 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(3) }),
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:43, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_101 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(3), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(4) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:32, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_102 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:33, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_103 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:4, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:44, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_104 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), num_repeats: fromInteger(4) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:34, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_105 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:35, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_106 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(3) }),
    id: StreamID{ id:5, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:45, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_107 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(3), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(4) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:36, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:36, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_108 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(3), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:37, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_109 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:6, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:46, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_110 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(4) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:38, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_111 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:39, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_112 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:7, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:47, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_113 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(1), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(28), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(95)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:13, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:41, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_114 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(3), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(28), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(96)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:14, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:43, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_115 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(3), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(28), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(97)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:15, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:45, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_116 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(3), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(28), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(98)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:16, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:47, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_117 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(28), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(99)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:17, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:49, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_118 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(1), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(28), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(100)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:18, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:51, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_119 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(2), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(28), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(101)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:19, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:53, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_120 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(28), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(102)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:20, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:55, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_121 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(3), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(4) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:40, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:41, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:40, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_122 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:41, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:41, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_123 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:8, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:52, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_124 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(3), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(4) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:42, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:43, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:42, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_125 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(3), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:43, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:43, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_126 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:9, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:54, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_127 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), num_repeats: fromInteger(4) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:44, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:44, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:45, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_128 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:45, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:45, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_129 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:10, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:56, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_130 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(3), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(4) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:46, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:47, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:46, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_131 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(2), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:47, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:47, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_132 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:11, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:58, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_133 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(2), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:48, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:48, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:49, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_134 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:49, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:49, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_135 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:12, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:60, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_136 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(1), data_output_idx: fromInteger(3), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), num_repeats: fromInteger(4) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:50, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:51, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:50, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_137 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(2), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:51, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:51, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_138 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(3) }),
    id: StreamID{ id:13, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:62, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_139 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(1), data_output_idx: fromInteger(3), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), num_repeats: fromInteger(4) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:52, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:53, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:52, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_140 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(2), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:53, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:53, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_141 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:14, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:64, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_142 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:54, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:54, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:55, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_143 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(1), data_output_idx: fromInteger(2), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:55, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:55, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_144 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:15, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:66, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_145 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:52, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_146 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(3), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:53, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_147 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:53, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_148 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(1), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_149 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(3), constant: 16'h4000 }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_150 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_151 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(1) }),
    id: StreamID{ id:4, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:40, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_152 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:54, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_153 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(1), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:55, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_154 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:55, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_155 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_156 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(2), constant: 16'h4000 }),
    id: StreamID{ id:7, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_157 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(1), constant: 16'h0000 }),
    id: StreamID{ id:8, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_158 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(1), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(3) }),
    id: StreamID{ id:9, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:41, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_159 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:56, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_160 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(1), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:10, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:57, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_161 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:57, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_162 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(1), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:11, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_163 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h4000 }),
    id: StreamID{ id:12, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_164 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(2), constant: 16'h0000 }),
    id: StreamID{ id:13, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_165 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(2), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    id: StreamID{ id:14, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:42, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_166 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:58, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_167 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(1), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:15, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:59, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_168 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:59, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_169 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(1), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:16, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_170 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(2), constant: 16'h4000 }),
    id: StreamID{ id:17, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_171 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    id: StreamID{ id:18, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_172 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    id: StreamID{ id:19, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:43, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_173 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:60, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_174 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(2), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:20, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:61, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_175 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(2), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:61, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_176 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:21, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_177 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(1), constant: 16'h4000 }),
    id: StreamID{ id:22, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_178 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    id: StreamID{ id:23, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_179 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    id: StreamID{ id:24, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:44, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_180 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(3), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:62, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_181 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(1), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:25, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:63, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_182 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:63, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_183 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(2), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:26, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_184 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h4000 }),
    id: StreamID{ id:27, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_185 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    id: StreamID{ id:28, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_186 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(1) }),
    id: StreamID{ id:29, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:45, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_187 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:64, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_188 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(3), output_idx: fromInteger(2), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:30, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:65, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_189 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(2), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:65, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_190 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(2), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:31, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_191 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(1), constant: 16'h4000 }),
    id: StreamID{ id:32, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_192 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    id: StreamID{ id:33, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_193 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(2) }),
    id: StreamID{ id:34, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:46, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_194 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:66, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_195 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(3), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:35, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:67, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_196 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(3), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:67, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:36, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_197 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(1), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:36, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_198 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(1), constant: 16'h4000 }),
    id: StreamID{ id:37, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_199 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    id: StreamID{ id:38, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_200 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(3) }),
    id: StreamID{ id:39, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:47, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_201 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:40, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:56, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_202 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:41, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:59, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_203 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:42, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:62, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_204 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:43, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:65, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_205 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(3) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:44, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:68, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_206 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(2) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:45, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:71, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_207 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:46, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:74, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_208 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:47, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:77, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_209 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(2), tensor_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(32), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(135)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:21, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:57, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_210 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(1), tensor_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(32), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(136)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:22, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:60, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_211 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(1), tensor_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(32), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(137)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:23, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:63, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_212 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(2), tensor_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(32), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(138)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:24, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:66, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_213 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(3), tensor_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(32), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(139)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:25, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:69, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_214 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(2), tensor_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(32), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(140)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:26, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:72, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_215 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(3), tensor_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(32), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(141)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:27, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:75, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_216 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Dynamic AR_DynCfg{output_idx: fromInteger(0), pulse_in_idx: fromInteger(2), tensor_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(32), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(28), Cons(fromInteger(1), Cons(fromInteger(32), Cons(fromInteger(4), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(128), Cons(fromInteger(128), Cons(fromInteger(1), Cons(fromInteger(32), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(142)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:28, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:78, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_217 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(32) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:56, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:56, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:57, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_218 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(3), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:57, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:57, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_219 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:16, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:48, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_220 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(0), partial_input_idx: fromInteger(2), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:48, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:58, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:80, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_221 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(2), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:58, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:58, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:48, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_222 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(32) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:59, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:60, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:59, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_223 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(1), data_output_idx: fromInteger(3), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:60, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:60, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_224 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(2) }),
    id: StreamID{ id:17, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:49, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_225 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(2), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:49, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:61, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:81, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_226 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(3), token_input_idx: fromInteger(3), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:61, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:49, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:61, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_227 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), num_repeats: fromInteger(32) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:62, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:62, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:63, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_228 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(2), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:63, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:63, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_229 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:18, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:50, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_230 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(0), partial_input_idx: fromInteger(2), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:50, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:64, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:82, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_231 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(3), token_input_idx: fromInteger(3), data_output_idx: fromInteger(2), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:64, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:50, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:64, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_232 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(3), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(32) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:65, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:66, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:65, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_233 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(3), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:66, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:66, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_234 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(2) }),
    id: StreamID{ id:19, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:51, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_235 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(2), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:51, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:67, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:83, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_236 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(3), token_input_idx: fromInteger(3), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:67, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:51, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:67, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_237 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(3), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), num_repeats: fromInteger(32) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:68, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:68, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:69, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_238 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(2), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:69, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:69, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_239 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:20, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:52, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_240 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(0), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:52, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:70, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:84, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_241 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(3), token_input_idx: fromInteger(3), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:70, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:52, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:70, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_242 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), num_repeats: fromInteger(32) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:71, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:71, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:72, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_243 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:72, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:72, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_244 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:21, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:53, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_245 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(0), partial_input_idx: fromInteger(2), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:53, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:73, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:85, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_246 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(2), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:73, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:73, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:53, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_247 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(3), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(32) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:74, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:75, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:74, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_248 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(1), data_output_idx: fromInteger(3), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:75, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:75, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_249 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:22, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:54, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_250 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(1), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:54, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:76, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:86, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_251 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(2), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:76, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:54, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:76, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_252 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), num_repeats: fromInteger(32) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:77, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:77, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:78, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_253 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(3), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:78, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:78, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_254 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(2) }),
    id: StreamID{ id:23, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:55, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_255 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(2), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:55, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:79, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:87, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_256 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:79, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:55, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:79, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_257 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: True, split_row: True, input_idx: fromInteger(0), output_idx: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:68, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:56, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_258 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(16) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:69, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:80, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_259 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:70, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:68, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_260 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:80, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:69, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:70, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_261 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: True, split_row: True, input_idx: fromInteger(0), output_idx: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:71, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:57, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_262 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(16) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:72, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:81, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_263 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:73, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:71, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_264 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:81, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:72, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:73, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_265 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: True, split_row: True, input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:74, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:58, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_266 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(16) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:75, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:82, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_267 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:76, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:74, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_268 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:82, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:75, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:76, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_269 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: True, split_row: True, input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:77, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:59, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_270 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(16) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:78, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:83, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_271 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:79, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:77, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_272 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(2), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:83, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:78, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:79, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_273 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: True, split_row: True, input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:80, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:60, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_274 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(16) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:81, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:84, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_275 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:82, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:80, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_276 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:84, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:81, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:82, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_277 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: True, split_row: True, input_idx: fromInteger(3), output_idx: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:83, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:61, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_278 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(16) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:84, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:85, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_279 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(2), output_idx: fromInteger(3), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:85, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:83, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_280 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(2), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:85, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:84, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:85, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_281 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: True, split_row: True, input_idx: fromInteger(1), output_idx: fromInteger(0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:86, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:62, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_282 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(16) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:87, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:86, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_283 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:88, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:86, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_284 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:86, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:87, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:88, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_285 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RetileStreamify TiledRetileStreamifyConfig { filter_mask: True, split_row: True, input_idx: fromInteger(2), output_idx: fromInteger(0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:89, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:63, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_286 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(16) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:90, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:87, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_287 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(2), output_idx: fromInteger(2), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:91, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:89, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_288 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(2), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:87, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:90, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:91, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_289 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(3) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:56, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:92, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_290 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:57, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:92, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_291 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:58, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:92, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_292 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:59, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:93, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_293 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:60, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:93, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_294 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(2) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:61, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:93, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_295 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:62, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:94, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_296 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(2) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:63, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:94, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_297 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)))), tagged Invalid), output_idx: fromInteger(2), num_inputs: fromInteger(3), sel_fifo_idx: fromInteger(2), idx_lo: fromInteger(0), idx_hi: fromInteger(2), partition_indices: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(2), Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:92, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:95, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_298 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Nil)))), tagged Invalid), output_idx: fromInteger(1), num_inputs: fromInteger(3), sel_fifo_idx: fromInteger(2), idx_lo: fromInteger(3), idx_hi: fromInteger(5), partition_indices: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(5), Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:93, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:95, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_299 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid), output_idx: fromInteger(3), num_inputs: fromInteger(2), sel_fifo_idx: fromInteger(1), idx_lo: fromInteger(6), idx_hi: fromInteger(7), partition_indices: vecFromListPad(Cons(fromInteger(7), Nil), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:94, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:95, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_300 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Nil)))), tagged Invalid), output_idx: fromInteger(0), num_inputs: fromInteger(3), sel_fifo_idx: fromInteger(2), idx_lo: fromInteger(0), idx_hi: fromInteger(7), partition_indices: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(6), Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:95, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:64, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_301 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(0), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:64, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:88, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:96, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_302 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5), accum_reduces_t_st_level: False, token_promotes_t_st_level: False }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:88, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:88, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:64, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_303 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: fromInteger(1), num_cols: fromInteger(32), num_rows: fromInteger(1), pad_value: tagged Invalid, input_idx: fromInteger(2), output_idx: fromInteger(0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:96, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_304 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(64), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(32), Nil)))), fromInteger(0)), file_path_id: fromInteger(180)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:29, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };

(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / fromInteger(16); endfunction
  function UInt#(32) modB(UInt#(32) x); return x % fromInteger(16); endfunction
  mkAutoFSM(seq
    while (idx < fromInteger(305))
      action
        let b = divB(idx);
        let j = modB(idx);
        case (b)
  0: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_0);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_1);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_2);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_3);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_4);
  5: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_5);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_6);
  7: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_7);
  8: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_8);
  9: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_9);
  10: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_10);
  11: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_11);
  12: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_12);
  13: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_13);
  14: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_14);
  15: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_15);
  default: noAction;
  endcase
  1: case (j)
  0: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_16);
  1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_17);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_18);
  3: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_19);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_20);
  5: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_21);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_22);
  7: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_23);
  8: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_24);
  9: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_25);
  10: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_26);
  11: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_27);
  12: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_28);
  13: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_29);
  14: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_30);
  15: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_31);
  default: noAction;
  endcase
  2: case (j)
  0: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_32);
  1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_33);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_34);
  3: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_35);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_36);
  5: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_37);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_38);
  7: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_39);
  8: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_40);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_41);
  10: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_42);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_43);
  12: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_44);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_45);
  14: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_46);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_47);
  default: noAction;
  endcase
  3: case (j)
  0: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_48);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_49);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_50);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_51);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_52);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_53);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_54);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_55);
  8: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_56);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_57);
  10: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_58);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_59);
  12: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_60);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_61);
  14: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_62);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_63);
  default: noAction;
  endcase
  4: case (j)
  0: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_64);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_65);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_66);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_67);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_68);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_69);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_70);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_71);
  8: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_72);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_73);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_74);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_75);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_76);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_77);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_78);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_79);
  default: noAction;
  endcase
  5: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_80);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_81);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_82);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_83);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_84);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_85);
  6: encoder.writeInstruction(tagged Tag_IO_3META config_86);
  7: encoder.writeInstruction(tagged Tag_IO_3META config_87);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_88);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_89);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_90);
  11: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_91);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_92);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_93);
  14: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_94);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_95);
  default: noAction;
  endcase
  6: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_96);
  1: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_97);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_98);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_99);
  4: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_100);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_101);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_102);
  7: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_103);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_104);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_105);
  10: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_106);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_107);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_108);
  13: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_109);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_110);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_111);
  default: noAction;
  endcase
  7: case (j)
  0: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_112);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_113);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_114);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_115);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_116);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_117);
  6: encoder.writeInstruction(tagged Tag_IO_3META config_118);
  7: encoder.writeInstruction(tagged Tag_IO_3META config_119);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_120);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_121);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_122);
  11: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_123);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_124);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_125);
  14: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_126);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_127);
  default: noAction;
  endcase
  8: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_128);
  1: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_129);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_130);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_131);
  4: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_132);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_133);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_134);
  7: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_135);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_136);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_137);
  10: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_138);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_139);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_140);
  13: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_141);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_142);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_143);
  default: noAction;
  endcase
  9: case (j)
  0: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_144);
  1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_145);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_146);
  3: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_147);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_148);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_149);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_150);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_151);
  8: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_152);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_153);
  10: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_154);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_155);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_156);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_157);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_158);
  15: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_159);
  default: noAction;
  endcase
  10: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_160);
  1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_161);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_162);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_163);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_164);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_165);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_166);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_167);
  8: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_168);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_169);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_170);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_171);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_172);
  13: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_173);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_174);
  15: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_175);
  default: noAction;
  endcase
  11: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_176);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_177);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_178);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_179);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_180);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_181);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_182);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_183);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_184);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_185);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_186);
  11: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_187);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_188);
  13: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_189);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_190);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_191);
  default: noAction;
  endcase
  12: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_192);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_193);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_194);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_195);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_196);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_197);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_198);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_199);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_200);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_201);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_202);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_203);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_204);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_205);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_206);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_207);
  default: noAction;
  endcase
  13: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_208);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_209);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_210);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_211);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_212);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_213);
  6: encoder.writeInstruction(tagged Tag_IO_3META config_214);
  7: encoder.writeInstruction(tagged Tag_IO_3META config_215);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_216);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_217);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_218);
  11: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_219);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_220);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_221);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_222);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_223);
  default: noAction;
  endcase
  14: case (j)
  0: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_224);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_225);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_226);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_227);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_228);
  5: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_229);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_230);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_231);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_232);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_233);
  10: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_234);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_235);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_236);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_237);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_238);
  15: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_239);
  default: noAction;
  endcase
  15: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_240);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_241);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_242);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_243);
  4: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_244);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_245);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_246);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_247);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_248);
  9: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_249);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_250);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_251);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_252);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_253);
  14: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_254);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_255);
  default: noAction;
  endcase
  16: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_256);
  1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_257);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_258);
  3: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_259);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_260);
  5: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_261);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_262);
  7: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_263);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_264);
  9: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_265);
  10: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_266);
  11: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_267);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_268);
  13: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_269);
  14: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_270);
  15: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_271);
  default: noAction;
  endcase
  17: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_272);
  1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_273);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_274);
  3: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_275);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_276);
  5: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_277);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_278);
  7: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_279);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_280);
  9: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_281);
  10: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_282);
  11: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_283);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_284);
  13: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_285);
  14: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_286);
  15: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_287);
  default: noAction;
  endcase
  18: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_288);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_289);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_290);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_291);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_292);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_293);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_294);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_295);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_296);
  9: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_297);
  10: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_298);
  11: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_299);
  12: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_300);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_301);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_302);
  15: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_303);
  default: noAction;
  endcase
  19: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_304);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..305)"); $finish(0); endaction
  endseq);
endmodule
endpackage
