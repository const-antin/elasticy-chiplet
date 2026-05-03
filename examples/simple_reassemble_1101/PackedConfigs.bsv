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
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(13, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(13, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 1, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_1 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(13, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(13, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 1, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 2, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(13, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(13, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 1, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 1, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_3 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(13, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(13, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 1, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 3, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_4 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(10, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(10, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 2, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 1, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_5 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(10, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(10, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 2, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 3, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_6 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(10, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(10, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 2, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 2, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_7 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(10, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(10, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 2, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_8 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(17, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(17, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 3, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 2, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_9 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(17, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(17, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 3, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:9, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_10 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(17, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(17, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 3, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 3, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:10, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_11 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(17, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(17, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 3, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 1, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:11, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_12 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(14, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(14, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 4, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 3, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:12, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_13 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(14, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(14, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 4, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:13, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_14 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(14, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(14, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 4, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 1, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:14, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_15 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(14, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(14, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 4, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 2, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:15, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_16 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(17, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(17, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 5, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 2, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:16, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_17 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(17, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(17, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 5, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 1, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:17, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_18 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(17, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(17, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 5, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 3, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:18, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_19 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(17, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(17, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 5, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:19, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_20 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(10, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(10, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 6, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 1, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:20, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_21 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(10, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(10, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 6, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 2, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:21, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_22 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(10, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(10, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 6, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:22, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_23 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(10, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(10, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 6, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 3, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:23, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_24 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(24, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(24, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 7, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:24, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_25 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(24, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(24, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 7, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 1, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:25, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_26 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(24, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(24, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 7, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 3, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:26, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_27 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(24, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(24, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 7, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 2, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:27, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_28 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(23, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(23, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 8, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 1, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:28, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_29 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(23, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(23, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 8, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 3, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:29, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_30 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(23, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(23, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 8, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 2, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:30, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_31 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(23, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(23, Cons(1, Cons(1, Cons(8, Nil)))), 0), stride: vecFromListPad(Cons(32, Cons(32, Cons(16, Cons(4, Nil)))), 0), transposed: False, file_path_id: 8, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:31, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_32 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenCfg { output_idx: 0, tensor_shape: vecFromListPad(Cons(64, Cons(1, Cons(1, Nil))), 0), file_path_id: 0 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 3, Cons(tagged Valid 0, Nil))), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 3, Cons(tagged Valid 0, Nil))), tagged Invalid) }),
    id: StreamID{ id:32, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_33 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenCfg { output_idx: 0, tensor_shape: vecFromListPad(Cons(64, Cons(1, Cons(1, Nil))), 0), file_path_id: 0 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 32 }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    id: StreamID{ id:33, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_34 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenCfg { output_idx: 0, tensor_shape: vecFromListPad(Cons(64, Cons(1, Cons(1, Nil))), 0), file_path_id: 0 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 32 }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 3, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    id: StreamID{ id:34, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_35 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenCfg { output_idx: 0, tensor_shape: vecFromListPad(Cons(64, Cons(1, Cons(1, Nil))), 0), file_path_id: 0 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu2: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 32 }),
    mu3: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 3, Cons(tagged Valid 0, Cons(tagged Valid 1, Nil))), tagged Invalid) }),
    id: StreamID{ id:35, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_36 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Nil)), tagged Invalid), output_idx: 2, num_inputs: 2, sel_fifo_idx: 2, idx_lo: 6, idx_hi: 7, partition_indices: vecFromListPad(Cons(7, Nil), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_37 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid 3, Cons(tagged Valid 0, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_38 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid), output_idx: 1, num_inputs: 3, sel_fifo_idx: 3, idx_lo: 0, idx_hi: 2, partition_indices: vecFromListPad(Cons(1, Cons(2, Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_39 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 3, Cons(tagged Valid 2, Cons(tagged Valid 1, Nil))), tagged Invalid), output_idx: 0, num_inputs: 3, sel_fifo_idx: 0, idx_lo: 3, idx_hi: 5, partition_indices: vecFromListPad(Cons(4, Cons(5, Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_40 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Cons(tagged Valid 2, Nil))), tagged Invalid), output_idx: 1, num_inputs: 3, sel_fifo_idx: 3, idx_lo: 0, idx_hi: 7, partition_indices: vecFromListPad(Cons(3, Cons(6, Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_41 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 2, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:36, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_42 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 3, Nil)), tagged Invalid), output_idx: 3, num_inputs: 2, sel_fifo_idx: 0, idx_lo: 6, idx_hi: 7, partition_indices: vecFromListPad(Cons(7, Nil), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_43 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 2, output_idx: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid 1, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_44 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 3, Cons(tagged Valid 0, Nil))), tagged Invalid), output_idx: 2, num_inputs: 3, sel_fifo_idx: 1, idx_lo: 0, idx_hi: 2, partition_indices: vecFromListPad(Cons(1, Cons(2, Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_45 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid), output_idx: 0, num_inputs: 3, sel_fifo_idx: 3, idx_lo: 3, idx_hi: 5, partition_indices: vecFromListPad(Cons(4, Cons(5, Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:9, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_46 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Cons(tagged Valid 3, Nil))), tagged Invalid), output_idx: 1, num_inputs: 3, sel_fifo_idx: 1, idx_lo: 0, idx_hi: 7, partition_indices: vecFromListPad(Cons(3, Cons(6, Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:10, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_47 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 3, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:11, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_48 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 3, Cons(tagged Valid 2, Nil)), tagged Invalid), output_idx: 2, num_inputs: 2, sel_fifo_idx: 1, idx_lo: 6, idx_hi: 7, partition_indices: vecFromListPad(Cons(7, Nil), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:12, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_49 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 2, output_idx: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid 0, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:13, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_50 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid), output_idx: 1, num_inputs: 3, sel_fifo_idx: 0, idx_lo: 0, idx_hi: 2, partition_indices: vecFromListPad(Cons(1, Cons(2, Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:14, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_51 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 3, Cons(tagged Valid 0, Nil))), tagged Invalid), output_idx: 0, num_inputs: 3, sel_fifo_idx: 2, idx_lo: 3, idx_hi: 5, partition_indices: vecFromListPad(Cons(4, Cons(5, Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:15, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_52 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 0, Cons(tagged Valid 2, Nil))), tagged Invalid), output_idx: 0, num_inputs: 3, sel_fifo_idx: 3, idx_lo: 0, idx_hi: 7, partition_indices: vecFromListPad(Cons(3, Cons(6, Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:16, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_53 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 1, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:17, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_54 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Nil)), tagged Invalid), output_idx: 3, num_inputs: 2, sel_fifo_idx: 3, idx_lo: 6, idx_hi: 7, partition_indices: vecFromListPad(Cons(7, Nil), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:18, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_55 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid 2, Cons(tagged Valid 1, Nil))), tagged Invalid) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:19, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_56 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 3, Cons(tagged Valid 0, Cons(tagged Valid 1, Nil))), tagged Invalid), output_idx: 1, num_inputs: 3, sel_fifo_idx: 2, idx_lo: 0, idx_hi: 2, partition_indices: vecFromListPad(Cons(1, Cons(2, Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:20, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_57 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Cons(tagged Valid 3, Nil))), tagged Invalid), output_idx: 2, num_inputs: 3, sel_fifo_idx: 1, idx_lo: 3, idx_hi: 5, partition_indices: vecFromListPad(Cons(4, Cons(5, Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:21, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_58 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid), output_idx: 0, num_inputs: 3, sel_fifo_idx: 0, idx_lo: 0, idx_hi: 7, partition_indices: vecFromListPad(Cons(3, Cons(6, Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:22, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurablePMU_3META_COMPUTE_Config config_59 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:23, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_60 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: 2, tensor_shape: vecFromListPad(Cons(128, Cons(1, Cons(1, Cons(8, Nil)))), 0), file_path_id: 19, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:36, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_61 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: 3, tensor_shape: vecFromListPad(Cons(128, Cons(1, Cons(1, Cons(8, Nil)))), 0), file_path_id: 19, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:37, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_62 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: 1, tensor_shape: vecFromListPad(Cons(128, Cons(1, Cons(1, Cons(8, Nil)))), 0), file_path_id: 19, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:38, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };
ReconfigurableIO_3META_Config config_63 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: 0, tensor_shape: vecFromListPad(Cons(128, Cons(1, Cons(1, Cons(8, Nil)))), 0), file_path_id: 19, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:39, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Invalid
 };

(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / 16; endfunction
  function UInt#(32) modB(UInt#(32) x); return x % 16; endfunction
  mkAutoFSM(seq
    while (idx < 64)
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
  8: encoder.writeInstruction(tagged Tag_IO_3META config_24);
  9: encoder.writeInstruction(tagged Tag_IO_3META config_25);
  10: encoder.writeInstruction(tagged Tag_IO_3META config_26);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_27);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_28);
  13: encoder.writeInstruction(tagged Tag_IO_3META config_29);
  14: encoder.writeInstruction(tagged Tag_IO_3META config_30);
  15: encoder.writeInstruction(tagged Tag_IO_3META config_31);
  default: noAction;
  endcase
  2: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_32);
  1: encoder.writeInstruction(tagged Tag_IO_3META config_33);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_34);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_35);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_36);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_37);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_38);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_39);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_40);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_41);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_42);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_43);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_44);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_45);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_46);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_47);
  default: noAction;
  endcase
  3: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_48);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_49);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_50);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_51);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_52);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_53);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_54);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_55);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_56);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_57);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_58);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_59);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_60);
  13: encoder.writeInstruction(tagged Tag_IO_3META config_61);
  14: encoder.writeInstruction(tagged Tag_IO_3META config_62);
  15: encoder.writeInstruction(tagged Tag_IO_3META config_63);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..64)"); $finish(0); endaction
  endseq);
endmodule
endpackage
