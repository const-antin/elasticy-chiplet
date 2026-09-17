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
    io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0, tensor_shape: vecFromListPad(Cons(64, Cons(1, Cons(1, Cons(32, Nil)))), 0), out_shape: vecFromListPad(Cons(1, Cons(64, Cons(1, Cons(1, Cons(32, Nil))))), 0), stride: vecFromListPad(Cons(0, Cons(32, Cons(32, Cons(16, Cons(1, Nil))))), 0), transposed: False, file_path_id: 0, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 3, Cons(tagged Valid 2, Nil))), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_1 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: 0, sel_idx: 3, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 0, Cons(tagged Valid 1, Nil))), tagged Invalid), hold_rank: 2, min_sel_idx: 0 }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 2, output_idx: vecFromListPad(Cons(2, Cons(3, Nil)), 0) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:0, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:41, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:42, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_2 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenCfg { output_idx: 0, tensor_shape: vecFromListPad(Cons(64, Cons(1, Cons(1, Nil))), 0), file_path_id: 2 }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 3, Cons(tagged Valid 1, Cons(tagged Valid 0, Nil))), tagged Invalid) }),
    mu2: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: 2, sel_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Nil)), tagged Invalid), hold_rank: 2, min_sel_idx: 6 }),
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_3 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Partition PartitionConfig { input_idx: 3, sel_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 1, Cons(tagged Valid 2, Nil))), tagged Invalid), hold_rank: 2, min_sel_idx: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:1, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_4 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_SelectGen SelectGenCfg { output_idx: 0, tensor_shape: vecFromListPad(Cons(86, Cons(1, Cons(1, Nil))), 0), file_path_id: 62 }),
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 3, Cons(tagged Valid 1, Nil))), tagged Invalid), output_idx: 3, num_inputs: 3, sel_fifo_idx: 2, idx_lo: 0, idx_hi: 7, partition_indices: vecFromListPad(Cons(3, Cons(6, Nil)), 0) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Cons(tagged Valid 0, Nil))), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Nil)), tagged Invalid), output_idx: 1, num_inputs: 2, sel_fifo_idx: 1, idx_lo: 6, idx_hi: 7, partition_indices: vecFromListPad(Cons(7, Nil), 0) }),
    id: StreamID{ id:2, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_5 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: 3, input_idx: 2, partial_input_idx: 3, partial_output_idx: 3, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 32, num_rows: 1, pad_value: tagged Valid 0, input_idx: 1, output_idx: 2 }),
    id: StreamID{ id:0, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_6 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: 3, input_idx: 0, partial_input_idx: 1, partial_output_idx: 2, output_idx: 3 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 32, num_rows: 1, pad_value: tagged Valid 0, input_idx: 3, output_idx: 0 }),
    id: StreamID{ id:1, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_7 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: 3, input_idx: 3, partial_input_idx: 2, partial_output_idx: 1, output_idx: 2 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_EagerMerge EagerMerge2 { data_inputs: vecFromListPad(Cons(0, Cons(2, Nil)), 0), selector_inputs: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Nil)), tagged Invalid), output_idx: 0, selector_output_idx: 3, merge_rank: 2, input_offsets: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(1), Nil)), 0) }),
    id: StreamID{ id:2, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_8 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: 3, input_idx: 1, partial_input_idx: 0, partial_output_idx: 0, output_idx: 1 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_EagerMerge EagerMerge2 { data_inputs: vecFromListPad(Cons(1, Cons(3, Nil)), 0), selector_inputs: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Nil)), tagged Invalid), output_idx: 1, selector_output_idx: 2, merge_rank: 2, input_offsets: vecFromListPad(Cons(fromInteger(2), Cons(fromInteger(3), Nil)), 0) }),
    id: StreamID{ id:3, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_9 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: 3, input_idx: 0, partial_input_idx: 3, partial_output_idx: 1, output_idx: 3 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 32, num_rows: 1, pad_value: tagged Valid 0, input_idx: 2, output_idx: 0 }),
    id: StreamID{ id:4, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_10 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: 3, input_idx: 0, partial_input_idx: 1, partial_output_idx: 1, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_EagerMerge EagerMerge2 { data_inputs: vecFromListPad(Cons(3, Cons(0, Nil)), 0), selector_inputs: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Nil)), tagged Invalid), output_idx: 0, selector_output_idx: 3, merge_rank: 2, input_offsets: vecFromListPad(Cons(fromInteger(4), Cons(fromInteger(5), Nil)), 0) }),
    id: StreamID{ id:5, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_11 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: 3, input_idx: 0, partial_input_idx: 1, partial_output_idx: 1, output_idx: 2 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 32, num_rows: 1, pad_value: tagged Valid 0, input_idx: 2, output_idx: 0 }),
    id: StreamID{ id:6, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_12 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: RETILE_ROW_BF16, rank: 3, input_idx: 0, partial_input_idx: 1, partial_output_idx: 3, output_idx: 0 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_EagerMerge EagerMerge2 { data_inputs: vecFromListPad(Cons(2, Cons(0, Nil)), 0), selector_inputs: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Nil)), tagged Invalid), output_idx: 1, selector_output_idx: 2, merge_rank: 2, input_offsets: vecFromListPad(Cons(fromInteger(6), Cons(fromInteger(7), Nil)), 0) }),
    id: StreamID{ id:7, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:15, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_13 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: 3, input_idx: 3, partial_input_idx: 0, partial_output_idx: 0, output_idx: 1 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:40, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_14 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 3, token_output_idx: 0, token_input_idx: 0, data_output_idx: 3, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:2, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_15 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_EagerMerge EagerMerge2 { data_inputs: vecFromListPad(Cons(0, Cons(1, Nil)), 0), selector_inputs: vecFromListPad(Cons(tagged Valid 3, Cons(tagged Valid 2, Nil)), tagged Invalid), output_idx: 0, selector_output_idx: 2, merge_rank: 2, input_offsets: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(0), Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_16 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(2, Cons(3, Nil)), 0), output_idx: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_17 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_EagerMerge EagerMerge2 { data_inputs: vecFromListPad(Cons(0, Cons(1, Nil)), 0), selector_inputs: vecFromListPad(Cons(tagged Valid 3, Cons(tagged Valid 2, Nil)), tagged Invalid), output_idx: 0, selector_output_idx: 3, merge_rank: 2, input_offsets: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(0), Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_18 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 32, num_rows: 1, pad_value: tagged Valid 0, input_idx: 0, output_idx: 3 }),
    mu2: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 0 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_19 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 3, token_input_idx: 3, data_output_idx: 2, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:7, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_20 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 32, num_rows: 1, pad_value: tagged Valid 0, input_idx: 2, output_idx: 1 }),
    mu2: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(3, Nil)), 0), output_idx: 2 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:8, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(7) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_21 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:9, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_22 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0), output_idx: 3 }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:10, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_23 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:11, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_24 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 2, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:12, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_25 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 1, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu2: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 2 }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 32, num_rows: 1, pad_value: tagged Valid 0, input_idx: 3, output_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:13, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_26 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 3, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:14, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_27 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_EagerMerge EagerMerge2 { data_inputs: vecFromListPad(Cons(0, Cons(1, Nil)), 0), selector_inputs: vecFromListPad(Cons(tagged Valid 3, Cons(tagged Valid 2, Nil)), tagged Invalid), output_idx: 1, selector_output_idx: 2, merge_rank: 2, input_offsets: vecFromListPad(Cons(fromInteger(0), Cons(fromInteger(0), Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:15, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_28 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 3 }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 2, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:16, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:16, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_29 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 3 }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 2, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:17, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:17, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_30 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:18, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:18, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_31 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu2: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 2 }),
    mu3: tagged Valid (tagged Tag_TiledReshape TiledReshapeConfig { chunk_size: 32, num_cols: 32, num_rows: 1, pad_value: tagged Valid 0, input_idx: 3, output_idx: 0 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:19, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_32 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:20, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:20, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_33 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 3 }),
    mu2: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 2, output_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:21, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:21, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:19, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(9) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_34 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 3, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:22, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:22, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:7, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(6) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_35 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 5, data_input_idx: 0, token_output_idx: 2, token_input_idx: 2, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 5 }),
    mu1: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:23, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:23, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_36 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 5, data_input_idx: 3, token_output_idx: 0, token_input_idx: 0, data_output_idx: 2, storage_limit: 5, evict_priority: tagged Valid 5 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:24, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:24, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_37 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 3 }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(2, Cons(3, Nil)), 0), output_idx: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:25, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_38 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_PromoteOuter PromoteOuterConfig { input_idx: vecFromListPad(Cons(1, Cons(3, Nil)), 0), output_idx: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:26, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_39 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 3, data_input_idx: 2, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 3 }),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 1, output_idx: 1, rank: 3 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 1, Cons(tagged Valid 2, Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 2, output_idx: vecFromListPad(Cons(2, Cons(3, Nil)), 0) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:27, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:27, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:25, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(8), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_40 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 3, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 1, num_repeats: 28 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 3, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 3, Nil)), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 2 }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:28, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:28, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_41 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 28 }),
    mu2: tagged Valid (tagged Tag_Printer PrinterConfig { input_idx: 3 }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:29, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:29, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_42 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 2, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 2, num_repeats: 1 }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 1, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 3, Cons(tagged Valid 1, Nil))), tagged Invalid) }),
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:30, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:3, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:5, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:30, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:4, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_43 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Random AR_RandCfg{output_idx: 0, addr_in_idx: 0, transposed: False, base_addr: 0, file_path_id: 33, scale_row: 32, scale_col: 4}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 3, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:3, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_44 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Random AR_RandCfg{output_idx: 0, addr_in_idx: 3, transposed: False, base_addr: 0, file_path_id: 36, scale_row: 32, scale_col: 4}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 0, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:4, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(2) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_45 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AR_Random AR_RandCfg{output_idx: 0, addr_in_idx: 1, transposed: False, base_addr: 0, file_path_id: 41, scale_row: 4, scale_col: 32}),
    mu1: tagged Valid (tagged Tag_Flatten FlattenConfig { input_idx: 0, output_idx: 1, rank: 3 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:5, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:36, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(1) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_46 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 0, token_input_idx: 1, data_output_idx: 3, storage_limit: 5, evict_priority: tagged Valid 3 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 1, num_repeats: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:31, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:31, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_47 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 3, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:32, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:32, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_48 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { input_idx: vecFromListPad(Cons(3, Cons(0, Nil)), 0), output_idx: 0 }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 3 }),
    id: StreamID{ id:0, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(5) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_49 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 3, token_output_idx: 0, token_input_idx: 0, data_output_idx: 2, storage_limit: 5, evict_priority: tagged Valid 3 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 4 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:33, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:33, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(7), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_50 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:34, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:34, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(2) },
    order_index: 1
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_51 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { input_idx: vecFromListPad(Cons(2, Cons(0, Nil)), 0), output_idx: 0 }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 2 }),
    id: StreamID{ id:1, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_52 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(1, Cons(0, Nil)), 0), output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(3, Cons(0, Nil)), 0), output_idx: 0 }),
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 2, output_idx: vecFromListPad(Cons(tagged Valid 2, Cons(tagged Valid 1, Nil)), tagged Invalid) }),
    id: StreamID{ id:9, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:10, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_53 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: MUL_CONST_BF16, input_idx: 2, output_idx: 0, constant: 16'h0000 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Valid 0, Cons(tagged Valid 2, Cons(tagged Valid 3, Nil))), tagged Invalid) }),
    id: StreamID{ id:10, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:12, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_54 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: 0, output_idx: 3, constant: 16'h0000 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: 1, output_idx: 0, constant: 16'h0000 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:11, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:9, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_55 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: MUL_BF16, input_idx: vecFromListPad(Cons(2, Cons(3, Nil)), 0), output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: DIV_CONST_BF16, input_idx: 0, output_idx: 2, constant: 16'h4000 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:12, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:13, compute_type:ComputeType_CU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurableCOMPUTE_DIRECT_Config config_56 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { opc: ADD_BF16, input_idx: vecFromListPad(Cons(3, Cons(2, Nil)), 0), output_idx: 0 }),
    cu2: tagged Valid (tagged Tag_UnaryMap UnaryMapConfig { opc: ADD_CONST_BF16, input_idx: 0, output_idx: 1, constant: 16'h0000 }),
    mu1: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:13, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:11, compute_type:ComputeType_CU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(5) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_57 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 1, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 3 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 1, output_idx: 1, num_repeats: 32 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:35, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:35, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(3) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_58 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 2 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:36, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:36, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_MMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableMATMUL_0PRE_0POST_Config config_59 = ReconfigurableMATMUL_0PRE_0POST_Config {
    mmu1: tagged Valid (tagged Tag_BinaryMap BinaryMapConfig { input_idx: vecFromListPad(Cons(0, Cons(1, Nil)), 0), output_idx: 0 }),
    cu1: tagged Valid (tagged Tag_Accum AccumulateConfig { opc: ADD_BF16, rank: 1, init: 0, input_idx: 0, output_idx: 0 }),
    id: StreamID{ id:2, compute_type: ComputeType_MMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurableCOMPUTE_DIRECT_Config config_60 = ReconfigurableCOMPUTE_DIRECT_Config {
    cu1: tagged Valid (tagged Tag_AccumBigTile AccumulateBigTileConfig { opc: ADD_BF16, rank: 3, input_idx: 0, partial_input_idx: 3, partial_output_idx: 0, output_idx: 1 }),
    cu2: tagged Invalid /* no compute node in group */,
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 1, output_idx: vecFromListPad(Cons(1, Cons(3, Nil)), 0) }),
    id: StreamID{ id:14, compute_type: ComputeType_CU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:26, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(6), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_61 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 1, token_input_idx: 1, data_output_idx: 3, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:37, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:37, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:14, compute_type:ComputeType_CU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_62 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil))), tagged Invalid), output_idx: 3, num_inputs: 3, sel_fifo_idx: 1, idx_lo: 3, idx_hi: 5, partition_indices: vecFromListPad(Cons(4, Cons(5, Nil)), 0) }),
    mu2: tagged Valid (tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid 0, Cons(tagged Valid 1, Nil))), tagged Invalid) }),
    mu3: tagged Valid (tagged Tag_Reassemble ReassembleConfig { input_idx: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil))), tagged Invalid), output_idx: 0, num_inputs: 3, sel_fifo_idx: 0, idx_lo: 0, idx_hi: 2, partition_indices: vecFromListPad(Cons(1, Cons(2, Nil)), 0) }),
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:38, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:38, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:2, compute_type:ComputeType_IO }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(6) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_63 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 0, token_output_idx: 3, token_input_idx: 3, data_output_idx: 0, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:39, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_CU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:39, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(3), y: fromInteger(4) },
    order_index: 1
 };
ReconfigurablePMU_3META_COMPUTE_Config config_64 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Valid (tagged Tag_Bufferize BufferizeConfig { size_hint: 0, rank: 2, data_input_idx: 1, token_output_idx: 0, token_input_idx: 0, data_output_idx: 1, storage_limit: 5, evict_priority: tagged Valid 4 }),
    mu1: tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig { input_idx: 0, output_idx: 0, num_repeats: 1 }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:40, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:40, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_IO }, pid: 1 }, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(4) },
    order_index: 0
 };
ReconfigurableIO_3META_Config config_65 = ReconfigurableIO_3META_Config {
    io1: tagged Valid (tagged Tag_AW_Linear AW_LinearCfg{input_idx: 1, tensor_shape: vecFromListPad(Cons(86, Cons(1, Cons(1, Cons(32, Nil)))), 0), file_path_id: 66, ragged: vecFromListPad(Cons(False, Cons(False, Cons(False, Cons(False, Nil)))), False)}),
    mu1: tagged Invalid /* no meta node in group */,
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    id: StreamID{ id:6, compute_type: ComputeType_IO },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(1), y: fromInteger(3) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_66 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 0, output_idx: vecFromListPad(Cons(1, Cons(2, Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:41, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 1 }, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:6, compute_type:ComputeType_PMU }, pid: 2 }, Cons(tagged Invalid, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(5), y: fromInteger(8) },
    order_index: 0
 };
ReconfigurablePMU_3META_COMPUTE_Config config_67 = ReconfigurablePMU_3META_COMPUTE_Config {
    pmu1: tagged Invalid /* no pmu node in group */,
    mu1: tagged Valid (tagged Tag_Rotate RotateConfig { input_idx: 1, output_idx: vecFromListPad(Cons(0, Cons(3, Nil)), 0) }),
    mu2: tagged Invalid /* no meta node in group */,
    mu3: tagged Invalid /* no meta node in group */,
    cu1: tagged Invalid /* no compute node in group */,
    id: StreamID{ id:42, compute_type: ComputeType_PMU },
    targets: vecFromListPad(Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 0 }, Cons(tagged Invalid, Cons(tagged Invalid, Cons(tagged Valid GlobalPortID{ sid: StreamID{ id:8, compute_type:ComputeType_PMU }, pid: 3 }, Nil)))), tagged Invalid),
    ready: False,
    placement: tagged Valid Location{ x: fromInteger(4), y: fromInteger(7) },
    order_index: 0
 };

(* synthesize *)
module mkPackedConfigsSmoke(Empty);
  InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
  Reg#(UInt#(32)) idx <- mkReg(0);
  function UInt#(32) divB(UInt#(32) x); return x / 16; endfunction
  function UInt#(32) modB(UInt#(32) x); return x % 16; endfunction
  mkAutoFSM(seq
    while (idx < 68)
      action
        let b = divB(idx);
        let j = modB(idx);
        case (b)
  0: case (j)
  0: encoder.writeInstruction(tagged Tag_IO_3META config_0);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_1);
  2: encoder.writeInstruction(tagged Tag_IO_3META config_2);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_3);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_5);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_6);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_7);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_8);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_9);
  9: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_10);
  10: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_11);
  11: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_12);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_14);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_15);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_16);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_17);
  default: noAction;
  endcase
  1: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_18);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_19);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_20);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_21);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_22);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_23);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_24);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_25);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_26);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_27);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_28);
  11: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_29);
  12: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_30);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_31);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_32);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_33);
  default: noAction;
  endcase
  2: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_34);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_35);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_36);
  3: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_66);
  4: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_67);
  5: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_37);
  6: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_38);
  7: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_39);
  8: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_40);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_41);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_42);
  11: encoder.writeInstruction(tagged Tag_IO_3META config_43);
  12: encoder.writeInstruction(tagged Tag_IO_3META config_44);
  13: encoder.writeInstruction(tagged Tag_IO_3META config_45);
  14: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_46);
  15: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_47);
  default: noAction;
  endcase
  3: case (j)
  0: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_48);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_49);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_50);
  3: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_51);
  4: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_52);
  5: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_53);
  6: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_54);
  7: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_55);
  8: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_56);
  9: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_57);
  10: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_58);
  11: encoder.writeInstruction(tagged Tag_MATMUL_0PRE_0POST config_59);
  12: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_60);
  13: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_61);
  14: encoder.writeInstruction(tagged Tag_IO_3META config_4);
  15: encoder.writeInstruction(tagged Tag_COMPUTE_DIRECT config_13);
  default: noAction;
  endcase
  4: case (j)
  0: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_62);
  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_63);
  2: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_64);
  3: encoder.writeInstruction(tagged Tag_IO_3META config_65);
  default: noAction;
  endcase
        default: noAction;
        endcase
        idx <= idx + 1;
      endaction
    action encoder.close(); endaction
    action $display("PackedConfigs: touched all configs (0..68)"); $finish(0); endaction
  endseq);
endmodule
endpackage
