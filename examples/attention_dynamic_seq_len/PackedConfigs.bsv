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
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(16), Cons(fromInteger(1), Nil)))), fromInteger(0)), transposed: False, file_path_id: fromInteger(0)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), rank: fromInteger(3) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(16), Cons(fromInteger(1), Nil)))), fromInteger(0)), transposed: False, file_path_id: fromInteger(2)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), rank: fromInteger(3) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(16), Cons(fromInteger(1), Nil)))), fromInteger(0)), transposed: False, file_path_id: fromInteger(4)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(3) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_3 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(16), Cons(fromInteger(1), Nil)))), fromInteger(0)), transposed: False, file_path_id: fromInteger(6)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:53, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_4 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(1), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(1), Cons(fromInteger(16), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(8)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_5 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(1), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(1), Cons(fromInteger(16), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(10)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(3) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_6 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(1), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(1), Cons(fromInteger(16), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(12)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), rank: fromInteger(3) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_7 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(1), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(1), Cons(fromInteger(16), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(14)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), rank: fromInteger(3) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:48, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_8 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(1), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(1), Cons(fromInteger(16), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(16)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_9 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(1), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(1), Cons(fromInteger(16), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(18)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), rank: fromInteger(3) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:9, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_10 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(1), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(1), Cons(fromInteger(16), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(20)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), rank: fromInteger(3) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:10, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:36, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_11 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), out_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(4), Cons(fromInteger(1), Nil)))), fromInteger(0)), stride: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(4), Cons(fromInteger(1), Cons(fromInteger(16), Nil)))), fromInteger(0)), transposed: True, file_path_id: fromInteger(22)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(3) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:11, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:51, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_12 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_MetaDataGen MetaDataGenConfig { output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), file_path_id: fromInteger(24) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:12, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_13 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_MetaDataGen MetaDataGenConfig { output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), file_path_id: fromInteger(26) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:13, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_14 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_MetaDataGen MetaDataGenConfig { output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), file_path_id: fromInteger(28) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(1), Nil))), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:14, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_15 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_MetaDataGen MetaDataGenConfig { output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), file_path_id: fromInteger(30) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:15, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:43, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_16 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_MetaDataGen MetaDataGenConfig { output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), file_path_id: fromInteger(32) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    id: StreamID{ id:16, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_17 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_MetaDataGen MetaDataGenConfig { output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), file_path_id: fromInteger(34) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    id: StreamID{ id:17, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_18 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_MetaDataGen MetaDataGenConfig { output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), file_path_id: fromInteger(36) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid) }),
    id: StreamID{ id:18, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_19 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_MetaDataGen MetaDataGenConfig { output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), file_path_id: fromInteger(38) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(1), Nil))), tagged Invalid) }),
    id: StreamID{ id:19, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_20 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_MetaDataGen MetaDataGenConfig { output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), file_path_id: fromInteger(40) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:20, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_21 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_MetaDataGen MetaDataGenConfig { output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), file_path_id: fromInteger(42) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:21, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_22 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_MetaDataGen MetaDataGenConfig { output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), file_path_id: fromInteger(44) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:22, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableIO_3META_Config config_23 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_MetaDataGen MetaDataGenConfig { output_idx: fromInteger(0), tensor_shape: vecFromListPad(Cons(fromInteger(16), Cons(fromInteger(1), Cons(fromInteger(1), Nil))), fromInteger(0)), file_path_id: fromInteger(46) }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:23, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True
 };
ReconfigurableCOMPUTE_DIRECT_Config config_24 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(3), output_idx: fromInteger(1), constant: 16'h4300 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_25 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(2), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_26 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(3), constant: 16'h4300 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_27 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(3), output_idx: fromInteger(0), constant: 16'h4300 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(1) }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_28 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(2), output_idx: fromInteger(0), constant: 16'h4300 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_29 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(1), output_idx: fromInteger(2), constant: 16'h4300 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_30 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_31 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(2), output_idx: fromInteger(1), constant: 16'h4300 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_32 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(3), output_idx: fromInteger(0), constant: 16'h4300 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(1) }),
    id: StreamID{ id:6, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_33 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h4300 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_34 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(2), constant: 16'h4300 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_35 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_36 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(2), output_idx: fromInteger(1), constant: 16'h4300 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:9, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_37 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(3), output_idx: fromInteger(0), constant: 16'h4300 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(3) }),
    id: StreamID{ id:10, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_38 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h4300 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:11, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_39 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(3), output_idx: fromInteger(2), constant: 16'h4300 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:12, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_40 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(1), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_41 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(3), constant: 16'h4300 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:13, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:45, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_42 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(3), output_idx: fromInteger(0), constant: 16'h4300 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(1) }),
    id: StreamID{ id:14, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:40, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_43 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: fromInteger(1), output_idx: fromInteger(2), constant: 16'h4300 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:15, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:49, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_44 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(2), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_45 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:16, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_46 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(2), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    mu3: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: fromInteger(1), output_idx: fromInteger(2) }),
    id: StreamID{ id:5, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:36, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_47 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(2), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_48 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(3) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:17, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_49 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(3), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    mu3: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: fromInteger(1), output_idx: fromInteger(1) }),
    id: StreamID{ id:7, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_50 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(3), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_51 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:18, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_52 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    mu3: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: fromInteger(1), output_idx: fromInteger(2) }),
    id: StreamID{ id:9, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:40, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:41, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_53 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:10, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:50, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_54 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(2) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:19, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:42, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_55 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    mu3: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: fromInteger(1), output_idx: fromInteger(3) }),
    id: StreamID{ id:11, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:42, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:46, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:43, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_56 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MASK_ROW_BF16, input_idx: fromInteger(2), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:20, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_57 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MASK_ROW_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:21, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_58 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MASK_ROW_BF16, input_idx: fromInteger(1), output_idx: fromInteger(1), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:22, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_59 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MASK_ROW_BF16, input_idx: fromInteger(3), output_idx: fromInteger(1), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:23, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_60 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MASK_ROW_BF16, input_idx: fromInteger(1), output_idx: fromInteger(3), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:24, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_61 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MASK_ROW_BF16, input_idx: fromInteger(2), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:25, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_62 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MASK_ROW_BF16, input_idx: fromInteger(0), output_idx: fromInteger(3), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:26, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_63 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MASK_ROW_BF16, input_idx: fromInteger(3), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:27, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_64 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    id: StreamID{ id:12, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_65 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:13, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_66 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: fromInteger(1), output_idx: fromInteger(0) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:14, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_67 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: fromInteger(3), output_idx: fromInteger(0) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:15, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_68 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), num_repeats: fromInteger(2) }),
    id: StreamID{ id:16, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_69 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(2), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:17, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_70 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(2) }),
    id: StreamID{ id:18, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_71 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:19, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_72 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: fromInteger(1), output_idx: fromInteger(0) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:20, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_73 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: fromInteger(3), output_idx: fromInteger(0) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:21, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:41, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_74 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    id: StreamID{ id:22, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_75 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:23, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_76 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(3), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    id: StreamID{ id:24, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_77 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:25, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_78 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:26, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_79 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: fromInteger(2), output_idx: fromInteger(0) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:27, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:52, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_80 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), num_repeats: fromInteger(2) }),
    id: StreamID{ id:28, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_81 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(2), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:29, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_82 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(3), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(2) }),
    id: StreamID{ id:30, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_83 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(3), output_idx: fromInteger(1), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:31, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:47, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_84 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: fromInteger(3), output_idx: fromInteger(0) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:32, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:49, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:49, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_85 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig { input_idx: fromInteger(1), output_idx: fromInteger(0) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:33, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:63, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:50, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_86 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu3: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    id: StreamID{ id:34, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_87 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:35, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:52, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_88 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:36, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_89 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(2), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:37, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_90 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:38, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_91 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:39, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_92 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:40, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_93 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(2), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:41, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:50, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_94 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:42, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:45, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:45, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_95 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(3), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:43, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:61, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:46, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_96 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_97 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Random AR_RandCfg{output_idx: fromInteger(1), addr_in_idx: fromInteger(0), transposed: False, base_addr: fromInteger(0), file_path_id: fromInteger(64), scale_row: fromInteger(2), scale_col: fromInteger(4)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:24, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:44, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_98 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(1), output_idx: fromInteger(2), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: SUB_CONST_BF16, input_idx: fromInteger(1), output_idx: fromInteger(1), constant: 16'h3f80 }),
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_99 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ISEQUAL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(3) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:28, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:88, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_100 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu3: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: fromInteger(1), sel_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), min_sel_idx: fromInteger(0) }),
    id: StreamID{ id:44, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:46, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_101 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(2), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(4) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_102 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(1), data_output_idx: fromInteger(3), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_103 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_104 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:29, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:45, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_105 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Nil), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:45, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:46, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_106 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(3), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu3: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid), output_idx: fromInteger(0), num_inputs: fromInteger(2), sel_fifo_idx: fromInteger(1), idx_lo: fromInteger(0), idx_hi: fromInteger(2), partition_indices: vecFromListPad(Nil, 0) }),
    id: StreamID{ id:46, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:47, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_107 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:47, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_108 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Random AW_RandomCfg{input_data_idx: fromInteger(0), input_addr_idx: fromInteger(1), tensor_shape: vecFromListPad(Cons(fromInteger(8192), Cons(fromInteger(1), Cons(fromInteger(2), Cons(fromInteger(4), Nil)))), fromInteger(0)), base_addr: fromInteger(0), file_path_id: fromInteger(80), scale_row: fromInteger(2), scale_col: fromInteger(4)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:25, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_109 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(1), output_idx: fromInteger(2), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_110 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Random AR_RandCfg{output_idx: fromInteger(1), addr_in_idx: fromInteger(0), transposed: False, base_addr: fromInteger(0), file_path_id: fromInteger(85), scale_row: fromInteger(2), scale_col: fromInteger(4)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:26, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:48, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_111 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(2), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: SUB_CONST_BF16, input_idx: fromInteger(1), output_idx: fromInteger(3), constant: 16'h3f80 }),
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_112 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ISEQUAL_BF16, input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(3) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:30, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:89, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_113 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu3: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: fromInteger(1), sel_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid), min_sel_idx: fromInteger(0) }),
    id: StreamID{ id:48, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:50, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_114 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(2), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_115 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), num_repeats: fromInteger(4) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_116 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(3) }),
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_117 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:31, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:49, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_118 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Nil), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:49, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:50, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_119 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu3: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid), output_idx: fromInteger(0), num_inputs: fromInteger(2), sel_fifo_idx: fromInteger(1), idx_lo: fromInteger(0), idx_hi: fromInteger(2), partition_indices: vecFromListPad(Nil, 0) }),
    id: StreamID{ id:50, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:51, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_120 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:51, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_121 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Random AW_RandomCfg{input_data_idx: fromInteger(2), input_addr_idx: fromInteger(1), tensor_shape: vecFromListPad(Cons(fromInteger(4096), Cons(fromInteger(2), Cons(fromInteger(4), Cons(fromInteger(2), Nil)))), fromInteger(0)), base_addr: fromInteger(0), file_path_id: fromInteger(101), scale_row: fromInteger(4), scale_col: fromInteger(2)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:27, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_122 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(1), count_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_123 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(2), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:9, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_124 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:10, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_125 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:52, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_126 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:52, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_127 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(3), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:32, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_128 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h4000 }),
    id: StreamID{ id:33, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_129 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:34, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:90, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_130 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), num_repeats: fromInteger(4) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:11, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_131 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(2), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:12, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_132 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:3, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_133 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(1), partial_input_idx: fromInteger(3), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:35, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_134 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(3), storage_limit: fromInteger(5) }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:13, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_135 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(2), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:36, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:53, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_136 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(3), token_input_idx: fromInteger(3), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:14, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:36, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_137 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:53, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_138 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ROWWISE_SUM_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:37, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:54, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_139 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:54, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_140 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: DIV_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:38, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_141 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Random AW_RandomCfg{input_data_idx: fromInteger(0), input_addr_idx: fromInteger(1), tensor_shape: vecFromListPad(Cons(fromInteger(64), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), base_addr: fromInteger(0), file_path_id: fromInteger(110), scale_row: fromInteger(1), scale_col: fromInteger(4)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:28, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_142 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(0), output_idx: fromInteger(2), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    id: StreamID{ id:15, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_143 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Random AR_RandCfg{output_idx: fromInteger(1), addr_in_idx: fromInteger(0), transposed: False, base_addr: fromInteger(0), file_path_id: fromInteger(115), scale_row: fromInteger(2), scale_col: fromInteger(4)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:29, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:55, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_144 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: SUB_CONST_BF16, input_idx: fromInteger(1), output_idx: fromInteger(3), constant: 16'h3f80 }),
    id: StreamID{ id:16, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_145 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ISEQUAL_BF16, input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:39, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:91, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_146 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(3), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu3: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: fromInteger(1), sel_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid), min_sel_idx: fromInteger(0) }),
    id: StreamID{ id:55, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:40, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:57, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_147 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(4) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:17, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_148 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(2), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:18, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_149 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(2) }),
    id: StreamID{ id:4, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:40, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_150 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:40, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:56, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_151 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Nil), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:56, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:57, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_152 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu3: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid), output_idx: fromInteger(1), num_inputs: fromInteger(2), sel_fifo_idx: fromInteger(1), idx_lo: fromInteger(0), idx_hi: fromInteger(2), partition_indices: vecFromListPad(Nil, 0) }),
    id: StreamID{ id:57, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:58, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_153 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:58, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_154 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Random AW_RandomCfg{input_data_idx: fromInteger(0), input_addr_idx: fromInteger(1), tensor_shape: vecFromListPad(Cons(fromInteger(8192), Cons(fromInteger(1), Cons(fromInteger(2), Cons(fromInteger(4), Nil)))), fromInteger(0)), base_addr: fromInteger(0), file_path_id: fromInteger(131), scale_row: fromInteger(2), scale_col: fromInteger(4)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:30, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_155 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(2), output_idx: fromInteger(1), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    id: StreamID{ id:19, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_156 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Random AR_RandCfg{output_idx: fromInteger(3), addr_in_idx: fromInteger(0), transposed: False, base_addr: fromInteger(0), file_path_id: fromInteger(136), scale_row: fromInteger(2), scale_col: fromInteger(4)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:31, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:59, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_157 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(3), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: SUB_CONST_BF16, input_idx: fromInteger(1), output_idx: fromInteger(1), constant: 16'h3f80 }),
    id: StreamID{ id:20, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:41, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_158 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ISEQUAL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:41, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:92, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_159 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu3: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: fromInteger(3), sel_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid), min_sel_idx: fromInteger(0) }),
    id: StreamID{ id:59, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:42, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:61, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_160 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(2), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:21, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_161 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(2), num_repeats: fromInteger(4) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:22, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_162 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:5, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:42, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_163 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:42, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:60, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_164 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Nil), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:60, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:61, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_165 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu3: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid), output_idx: fromInteger(0), num_inputs: fromInteger(2), sel_fifo_idx: fromInteger(1), idx_lo: fromInteger(0), idx_hi: fromInteger(2), partition_indices: vecFromListPad(Nil, 0) }),
    id: StreamID{ id:61, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:62, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_166 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:62, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_167 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Random AW_RandomCfg{input_data_idx: fromInteger(1), input_addr_idx: fromInteger(3), tensor_shape: vecFromListPad(Cons(fromInteger(4096), Cons(fromInteger(2), Cons(fromInteger(4), Cons(fromInteger(2), Nil)))), fromInteger(0)), base_addr: fromInteger(0), file_path_id: fromInteger(152), scale_row: fromInteger(4), scale_col: fromInteger(2)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:32, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_168 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(0), output_idx: fromInteger(2), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:23, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_169 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:24, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_170 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(2), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:25, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_171 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:6, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:63, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_172 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:63, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:44, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:43, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:44, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_173 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(1), output_idx: fromInteger(1), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:43, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:45, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_174 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h4000 }),
    id: StreamID{ id:44, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:45, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_175 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:45, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:93, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_176 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(4) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:26, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_177 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(3), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(3), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:27, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_178 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:7, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:46, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_179 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(0), partial_input_idx: fromInteger(3), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:46, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:49, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_180 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(3), storage_limit: fromInteger(5) }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:28, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:46, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_181 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(1), partial_input_idx: fromInteger(2), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:47, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:64, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_182 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(2), storage_limit: fromInteger(5) }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:29, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:47, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_183 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:64, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:48, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_184 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ROWWISE_SUM_BF16, input_idx: fromInteger(0), output_idx: fromInteger(3), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:48, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:65, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_185 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(3), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:65, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:49, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_186 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: DIV_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:49, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_187 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Random AW_RandomCfg{input_data_idx: fromInteger(0), input_addr_idx: fromInteger(3), tensor_shape: vecFromListPad(Cons(fromInteger(64), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), base_addr: fromInteger(0), file_path_id: fromInteger(161), scale_row: fromInteger(1), scale_col: fromInteger(4)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:33, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_188 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(2), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(1) }),
    id: StreamID{ id:30, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_189 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Random AR_RandCfg{output_idx: fromInteger(3), addr_in_idx: fromInteger(1), transposed: False, base_addr: fromInteger(0), file_path_id: fromInteger(166), scale_row: fromInteger(2), scale_col: fromInteger(4)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:34, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:66, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_190 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: SUB_CONST_BF16, input_idx: fromInteger(1), output_idx: fromInteger(1), constant: 16'h3f80 }),
    id: StreamID{ id:31, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:50, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_191 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ISEQUAL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:50, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:94, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_192 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu3: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: fromInteger(3), sel_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid), min_sel_idx: fromInteger(0) }),
    id: StreamID{ id:66, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:51, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:68, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_193 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(2), num_repeats: fromInteger(4) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:32, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_194 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:33, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_195 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:8, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:51, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_196 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:51, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:67, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_197 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Nil), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:67, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:68, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_198 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu3: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid), output_idx: fromInteger(0), num_inputs: fromInteger(2), sel_fifo_idx: fromInteger(1), idx_lo: fromInteger(0), idx_hi: fromInteger(2), partition_indices: vecFromListPad(Nil, 0) }),
    id: StreamID{ id:68, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:69, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_199 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:69, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:40, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_200 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Random AW_RandomCfg{input_data_idx: fromInteger(1), input_addr_idx: fromInteger(3), tensor_shape: vecFromListPad(Cons(fromInteger(8192), Cons(fromInteger(1), Cons(fromInteger(2), Cons(fromInteger(4), Nil)))), fromInteger(0)), base_addr: fromInteger(0), file_path_id: fromInteger(182), scale_row: fromInteger(2), scale_col: fromInteger(4)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:35, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_201 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(1), output_idx: fromInteger(3), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    id: StreamID{ id:34, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:36, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_202 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Random AR_RandCfg{output_idx: fromInteger(1), addr_in_idx: fromInteger(0), transposed: False, base_addr: fromInteger(0), file_path_id: fromInteger(187), scale_row: fromInteger(2), scale_col: fromInteger(4)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:36, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:70, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_203 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(1), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: SUB_CONST_BF16, input_idx: fromInteger(1), output_idx: fromInteger(3), constant: 16'h3f80 }),
    id: StreamID{ id:35, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:52, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_204 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ISEQUAL_BF16, input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:52, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:95, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_205 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu3: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: fromInteger(1), sel_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid), min_sel_idx: fromInteger(0) }),
    id: StreamID{ id:70, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:72, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:53, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_206 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(3), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:36, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:36, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_207 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(1), token_input_idx: fromInteger(1), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(1), num_repeats: fromInteger(4) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:37, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_208 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(3), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:9, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:53, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_209 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:53, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:71, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_210 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Nil), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:71, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:72, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_211 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(3), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu3: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid), output_idx: fromInteger(1), num_inputs: fromInteger(2), sel_fifo_idx: fromInteger(1), idx_lo: fromInteger(0), idx_hi: fromInteger(2), partition_indices: vecFromListPad(Nil, 0) }),
    id: StreamID{ id:72, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:73, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_212 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:73, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:42, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_213 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Random AW_RandomCfg{input_data_idx: fromInteger(0), input_addr_idx: fromInteger(1), tensor_shape: vecFromListPad(Cons(fromInteger(4096), Cons(fromInteger(2), Cons(fromInteger(4), Cons(fromInteger(2), Nil)))), fromInteger(0)), base_addr: fromInteger(0), file_path_id: fromInteger(203), scale_row: fromInteger(4), scale_col: fromInteger(2)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:37, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_214 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(1), count_idx: fromInteger(0), output_idx: fromInteger(2), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:38, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_215 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:39, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_216 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(3), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:40, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:40, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_217 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:10, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:74, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_218 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:74, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:54, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:55, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:55, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_219 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:54, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:56, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_220 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(1), constant: 16'h4000 }),
    id: StreamID{ id:55, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:56, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_221 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:56, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:96, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_222 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:41, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:41, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_223 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(1), token_input_idx: fromInteger(3), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(3), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:42, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:42, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_224 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(3) }),
    id: StreamID{ id:11, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:57, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_225 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(3), partial_input_idx: fromInteger(0), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:57, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:43, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:60, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_226 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(2), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:43, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:57, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:43, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_227 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(0), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(2) }),
    id: StreamID{ id:58, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:44, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:75, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_228 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:44, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:44, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:58, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_229 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(2), output_idx: fromInteger(0), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:75, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:59, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_230 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ROWWISE_SUM_BF16, input_idx: fromInteger(0), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:59, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:76, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_231 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(1) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:76, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:60, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_232 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: DIV_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:60, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_233 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Random AW_RandomCfg{input_data_idx: fromInteger(0), input_addr_idx: fromInteger(2), tensor_shape: vecFromListPad(Cons(fromInteger(64), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), base_addr: fromInteger(0), file_path_id: fromInteger(212), scale_row: fromInteger(1), scale_col: fromInteger(4)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:38, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_234 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(0), output_idx: fromInteger(2), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    id: StreamID{ id:45, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:45, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_235 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Random AR_RandCfg{output_idx: fromInteger(0), addr_in_idx: fromInteger(0), transposed: False, base_addr: fromInteger(0), file_path_id: fromInteger(217), scale_row: fromInteger(2), scale_col: fromInteger(4)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:39, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:77, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_236 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(3), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: SUB_CONST_BF16, input_idx: fromInteger(1), output_idx: fromInteger(1), constant: 16'h3f80 }),
    id: StreamID{ id:46, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:46, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:61, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_237 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ISEQUAL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:61, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:97, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_238 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu3: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: fromInteger(0), sel_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid), min_sel_idx: fromInteger(0) }),
    id: StreamID{ id:77, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:62, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:79, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_239 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(2), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:47, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:47, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_240 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(1), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(2), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:48, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:48, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_241 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:12, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:62, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_242 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:62, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:78, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_243 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Nil), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:78, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:40, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:79, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_244 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu3: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid), output_idx: fromInteger(0), num_inputs: fromInteger(2), sel_fifo_idx: fromInteger(1), idx_lo: fromInteger(0), idx_hi: fromInteger(2), partition_indices: vecFromListPad(Nil, 0) }),
    id: StreamID{ id:79, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:80, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_245 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), rank: fromInteger(3) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:80, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:55, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:53, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_246 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Random AW_RandomCfg{input_data_idx: fromInteger(0), input_addr_idx: fromInteger(1), tensor_shape: vecFromListPad(Cons(fromInteger(8192), Cons(fromInteger(1), Cons(fromInteger(2), Cons(fromInteger(4), Nil)))), fromInteger(0)), base_addr: fromInteger(0), file_path_id: fromInteger(233), scale_row: fromInteger(2), scale_col: fromInteger(4)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:40, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_247 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(1), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(1) }),
    id: StreamID{ id:49, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:49, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:41, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_248 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Random AR_RandCfg{output_idx: fromInteger(1), addr_in_idx: fromInteger(1), transposed: False, base_addr: fromInteger(0), file_path_id: fromInteger(238), scale_row: fromInteger(2), scale_col: fromInteger(4)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:41, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:81, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_249 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(2), output_idx: fromInteger(0), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: SUB_CONST_BF16, input_idx: fromInteger(1), output_idx: fromInteger(2), constant: 16'h3f80 }),
    id: StreamID{ id:50, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:50, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:63, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_250 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ISEQUAL_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(0), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:63, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:98, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_251 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu3: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: fromInteger(1), sel_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid), min_sel_idx: fromInteger(0) }),
    id: StreamID{ id:81, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:83, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:64, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_252 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(1), token_input_idx: fromInteger(2), data_output_idx: fromInteger(0), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(1), output_idx: fromInteger(2), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:51, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:51, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_253 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(3), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:52, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:52, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_254 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:13, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:64, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_255 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:64, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:82, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_256 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Nil), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:82, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:83, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:42, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_257 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(3), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(2) }),
    mu3: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil))), tagged Invalid), output_idx: fromInteger(0), num_inputs: fromInteger(2), sel_fifo_idx: fromInteger(1), idx_lo: fromInteger(0), idx_hi: fromInteger(2), partition_indices: vecFromListPad(Nil, 0) }),
    id: StreamID{ id:83, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:84, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_258 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(1), rank: fromInteger(3) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:84, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:57, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_259 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Random AW_RandomCfg{input_data_idx: fromInteger(1), input_addr_idx: fromInteger(2), tensor_shape: vecFromListPad(Cons(fromInteger(4096), Cons(fromInteger(2), Cons(fromInteger(4), Cons(fromInteger(2), Nil)))), fromInteger(0)), base_addr: fromInteger(0), file_path_id: fromInteger(254), scale_row: fromInteger(4), scale_col: fromInteger(2)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:42, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_260 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatRef RepeatRefConfig { input_idx: fromInteger(0), count_idx: fromInteger(1), output_idx: fromInteger(3), rank: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:53, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:54, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:53, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_261 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(2), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(2), num_repeats: fromInteger(2) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:54, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:54, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_262 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(0), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(2), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:55, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:55, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_263 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(1) }),
    id: StreamID{ id:14, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:85, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_264 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(2), Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:85, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:66, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:66, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:65, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_265 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: fromInteger(3), output_idx: fromInteger(2), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:65, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:67, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_266 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(fromInteger(1), Cons(fromInteger(2), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: fromInteger(0), output_idx: fromInteger(1), constant: 16'h4000 }),
    id: StreamID{ id:66, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:67, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_267 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(1), Nil)), 0), output_idx: fromInteger(0) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:67, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:99, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_268 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(1), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(3), data_output_idx: fromInteger(2), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(4) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:56, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:56, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_269 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(1), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(3), storage_limit: fromInteger(5) }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:57, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:57, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_270 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (BinaryMapConfig { input_idx: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(0) }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:15, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:68, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_271 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(0), partial_input_idx: fromInteger(1), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:68, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:71, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:58, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_272 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(3), token_input_idx: fromInteger(3), data_output_idx: fromInteger(1), storage_limit: fromInteger(5) }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:58, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:68, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:58, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_273 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: fromInteger(3), input_idx: fromInteger(0), partial_input_idx: fromInteger(3), partial_output_idx: fromInteger(0), output_idx: fromInteger(1) }),
    cu2: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: fromInteger(1), init: fromInteger(0), input_idx: fromInteger(0), output_idx: fromInteger(0) }),
    id: StreamID{ id:69, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:86, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:59, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurablePMU_3META_COMPUTE_Config config_274 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { rank: fromInteger(2), data_input_idx: fromInteger(2), token_output_idx: fromInteger(0), token_input_idx: fromInteger(0), data_output_idx: fromInteger(3), storage_limit: fromInteger(5) }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:59, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:59, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:69, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_275 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), num_repeats: fromInteger(1) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:86, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:70, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_276 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ROWWISE_SUM_BF16, input_idx: fromInteger(3), output_idx: fromInteger(0), constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:70, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:87, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_277 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: fromInteger(0), output_idx: fromInteger(0), num_repeats: fromInteger(4) }),
    mu2: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: fromInteger(0), output_idx: fromInteger(3), rank: fromInteger(1) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:87, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:71, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableCOMPUTE_DIRECT_Config config_278 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: DIV_BF16, input_idx: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(3), Nil)), 0), output_idx: fromInteger(1) }),
    cu2: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:71, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:43, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableIO_3META_Config config_279 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Random AW_RandomCfg{input_data_idx: fromInteger(1), input_addr_idx: fromInteger(2), tensor_shape: vecFromListPad(Cons(fromInteger(64), Cons(fromInteger(1), Cons(fromInteger(1), Cons(fromInteger(4), Nil)))), fromInteger(0)), base_addr: fromInteger(0), file_path_id: fromInteger(263), scale_row: fromInteger(1), scale_col: fromInteger(4)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:43, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_280 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(3), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:88, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:44, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:46, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_281 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(3), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:89, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:48, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:50, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_282 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(1), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:90, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:36, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_283 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(3), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:91, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:57, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:55, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_284 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(2), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:92, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:59, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:61, compute_type:ComputeType_MU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_285 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:93, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:47, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_286 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(1), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:94, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:66, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:68, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_287 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:95, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:70, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:72, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_288 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:96, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:58, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:41, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_289 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(1), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:97, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:79, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:77, compute_type:ComputeType_MU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_290 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(0), Cons(tagged Valid fromInteger(3), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:98, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:81, compute_type:ComputeType_MU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:83, compute_type:ComputeType_MU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False
 };
ReconfigurableMETA_CHAIN_3_Config config_291 = ReconfigurableMETA_CHAIN_3_Config {
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: vecFromListPad(Cons(tagged Valid fromInteger(2), Cons(tagged Valid fromInteger(0), Nil)), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:99, compute_type: ComputeType_MU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:69, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:56, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False
 };

(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / fromInteger(16); endfunction
  function UInt#(32) modB(UInt#(32) x); return x % fromInteger(16); endfunction
  mkAutoFSM(seq
    while (idx < fromInteger(292))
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
  5: encoder.writeInstruction(tagged Tag_IO_3META config_5);
  6: encoder.writeInstruction(tagged Tag_IO_3META config_6);
  7: encoder.writeInstruction(tagged Tag_IO_3META config_7);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_8);
  9: encoder.writeInstruction(tagged Tag_IO_3META config_9);
  10: encoder.writeInstruction(tagged Tag_IO_3META config_10);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_11);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_12);
  13: encoder.writeInstruction(tagged Tag_IO_3META config_13);
  14: encoder.writeInstruction(tagged Tag_IO_3META config_14);
  15: encoder.writeInstruction(tagged Tag_IO_3META config_15);
  default: noAction;
  endcase
  1: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_16);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_17);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_18);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_19);
  4: encoder.writeInstruction(tagged Tag_IO_3META config_20);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_21);
  6: encoder.writeInstruction(tagged Tag_IO_3META config_22);
  7: encoder.writeInstruction(tagged Tag_IO_3META config_23);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_24);
  9: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_25);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_26);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_27);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_28);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_29);
  14: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_30);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_31);
  default: noAction;
  endcase
  2: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_32);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_33);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_34);
  3: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_35);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_36);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_37);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_38);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_39);
  8: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_40);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_41);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_42);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_43);
  12: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_44);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_45);
  14: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_46);
  15: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_47);
  default: noAction;
  endcase
  3: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_48);
  1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_49);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_50);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_51);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_52);
  5: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_53);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_54);
  7: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_55);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_56);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_57);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_58);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_59);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_60);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_61);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_62);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_63);
  default: noAction;
  endcase
  4: case (j)
  0: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_64);
  1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_65);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_66);
  3: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_67);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_68);
  5: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_69);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_70);
  7: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_71);
  8: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_72);
  9: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_73);
  10: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_74);
  11: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_75);
  12: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_76);
  13: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_77);
  14: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_78);
  15: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_79);
  default: noAction;
  endcase
  5: case (j)
  0: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_80);
  1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_81);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_82);
  3: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_83);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_84);
  5: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_85);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_86);
  7: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_87);
  8: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_88);
  9: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_89);
  10: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_90);
  11: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_91);
  12: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_92);
  13: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_93);
  14: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_94);
  15: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_95);
  default: noAction;
  endcase
  6: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_96);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_97);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_98);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_99);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_100);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_101);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_102);
  7: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_103);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_104);
  9: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_105);
  10: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_106);
  11: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_107);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_108);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_109);
  14: encoder.writeInstruction(tagged Tag_IO_3META config_110);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_111);
  default: noAction;
  endcase
  7: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_112);
  1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_113);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_114);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_115);
  4: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_116);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_117);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_118);
  7: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_119);
  8: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_120);
  9: encoder.writeInstruction(tagged Tag_IO_3META config_121);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_122);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_123);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_124);
  13: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_125);
  14: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_126);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_127);
  default: noAction;
  endcase
  8: case (j)
  0: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_128);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_129);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_130);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_131);
  4: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_132);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_133);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_134);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_135);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_136);
  9: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_137);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_138);
  11: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_139);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_140);
  13: encoder.writeInstruction(tagged Tag_IO_3META config_141);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_142);
  15: encoder.writeInstruction(tagged Tag_IO_3META config_143);
  default: noAction;
  endcase
  9: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_144);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_145);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_146);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_147);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_148);
  5: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_149);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_150);
  7: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_151);
  8: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_152);
  9: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_153);
  10: encoder.writeInstruction(tagged Tag_IO_3META config_154);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_155);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_156);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_157);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_158);
  15: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_159);
  default: noAction;
  endcase
  10: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_160);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_161);
  2: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_162);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_163);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_164);
  5: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_165);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_166);
  7: encoder.writeInstruction(tagged Tag_IO_3META config_167);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_168);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_169);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_170);
  11: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_171);
  12: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_172);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_173);
  14: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_174);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_175);
  default: noAction;
  endcase
  11: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_176);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_177);
  2: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_178);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_179);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_180);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_181);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_182);
  7: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_183);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_184);
  9: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_185);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_186);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_187);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_188);
  13: encoder.writeInstruction(tagged Tag_IO_3META config_189);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_190);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_191);
  default: noAction;
  endcase
  12: case (j)
  0: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_192);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_193);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_194);
  3: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_195);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_196);
  5: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_197);
  6: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_198);
  7: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_199);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_200);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_201);
  10: encoder.writeInstruction(tagged Tag_IO_3META config_202);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_203);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_204);
  13: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_205);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_206);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_207);
  default: noAction;
  endcase
  13: case (j)
  0: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_208);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_209);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_210);
  3: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_211);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_212);
  5: encoder.writeInstruction(tagged Tag_IO_3META config_213);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_214);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_215);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_216);
  9: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_217);
  10: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_218);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_219);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_220);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_221);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_222);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_223);
  default: noAction;
  endcase
  14: case (j)
  0: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_224);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_225);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_226);
  3: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_227);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_228);
  5: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_229);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_230);
  7: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_231);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_232);
  9: encoder.writeInstruction(tagged Tag_IO_3META config_233);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_234);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_235);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_236);
  13: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_237);
  14: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_238);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_239);
  default: noAction;
  endcase
  15: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_240);
  1: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_241);
  2: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_242);
  3: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_243);
  4: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_244);
  5: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_245);
  6: encoder.writeInstruction(tagged Tag_IO_3META config_246);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_247);
  8: encoder.writeInstruction(tagged Tag_IO_3META config_248);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_249);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_250);
  11: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_251);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_252);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_253);
  14: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_254);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_255);
  default: noAction;
  endcase
  16: case (j)
  0: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_256);
  1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_257);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_258);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_259);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_260);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_261);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_262);
  7: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_263);
  8: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_264);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_265);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_266);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_267);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_268);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_269);
  14: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_270);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_271);
  default: noAction;
  endcase
  17: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_272);
  1: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_273);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_274);
  3: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_275);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_276);
  5: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_277);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_278);
  7: encoder.writeInstruction(tagged Tag_IO_3META config_279);
  8: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_280);
  9: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_281);
  10: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_282);
  11: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_283);
  12: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_284);
  13: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_285);
  14: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_286);
  15: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_287);
  default: noAction;
  endcase
  18: case (j)
  0: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_288);
  1: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_289);
  2: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_290);
  3: encoder.writeInstruction(tagged Tag_META_CHAIN_3 config_291);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..292)"); $finish(0); endaction
  endseq);
endmodule
endpackage
