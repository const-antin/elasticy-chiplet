import Parameters::*;
import Vector::*;

// Stage counts for each group type

typeclass HasStreamID#(type t);
    function StreamID getStreamID(t x);
endtypeclass

// Optional destination coordinate override for routing

// Definition of Meta-Node Configs
typedef struct {
    StopToken rank;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} AccumRetileConfig deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) output_idx;
} BroadcastConfig deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_data;
    UInt#(TLog#(NUM_PORTS)) input_ref;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    UInt#(8) rank;
} ExpandRefConfig deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    StopToken rank;
} FlattenConfig deriving (Bits, FShow, Eq);

typedef 128 MAX_PARTITION;
typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) sel_idx;
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) output_idx;
    UInt#(TLog#(MAX_PARTITION)) min_sel_idx;
    StopToken hold_rank;
} PartitionConfig deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    StopToken rank;
} PromoteConfig deriving (Bits, FShow, Eq);

typedef 4 MAX_FANIN;
typedef 4 REASSEMBLE_MAX_NUM_INPUTS;
typedef 4 REASSEMBLE_MAX_NUM_OUTPUTS;
typedef struct {
    Vector#(REASSEMBLE_MAX_NUM_INPUTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    UInt#(TLog#(NUM_PORTS)) num_inputs;
    UInt#(TLog#(NUM_PORTS)) sel_fifo_idx;
    UInt#(8) idx_lo;
    UInt#(8) idx_hi;
    Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) partition_indices;
} ReassembleConfig deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    UInt#(TLog#(NUM_PORTS)) pad_stream;
    UInt#(8) split_dim;
    UInt#(16) chunk_size;
    Maybe#(Scalar) pad_value;
} ReshapeConfig deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    UInt#(8) num_repeats;
} RepeatStaticConfig deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_data;
    UInt#(TLog#(NUM_PORTS)) input_ref;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    UInt#(8) rank;
} RepeatRefConfig deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    Vector#(2, UInt#(TLog#(NUM_PORTS))) output_idx;
} RotateConfig deriving (Bits, FShow, Eq);

typedef struct {
    Vector#(2, UInt#(TLog#(NUM_PORTS))) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} PromoteOuterConfig deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(8) chunk_size;
    UInt#(8) num_cols;
    UInt#(8) num_rows;
    Maybe#(Scalar) pad_value;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} TiledReshapeConfig deriving (Bits, FShow, Eq);

typedef struct {
    Bool filter_mask;
    Bool split_row;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} TiledRetileStreamifyConfig deriving (Bits, FShow, Eq);

typedef struct {
    Maybe#(UInt#(TLog#(NUM_PORTS))) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    UInt#(16) max;
} CounterConfig deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
} PrinterConfig deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    Vector#(2, UInt#(TLog#(NUM_PORTS))) output_idx;
} ParallelHelperConfig deriving (Bits, FShow, Eq);

typedef struct {
    Vector#(2, UInt#(TLog#(NUM_PORTS))) input_idx;
    Vector#(2, UInt#(TLog#(NUM_PORTS))) output_idx;
} ParallelSyncConfig deriving (Bits, FShow, Eq);

typedef struct {
    Vector#(2, UInt#(TLog#(NUM_PORTS))) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} DeparallelizeConfig deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) data_output_idx;
    UInt#(TLog#(NUM_PORTS)) pred_output_idx;
    StopToken rank;
    UInt#(32) threshold;
} ThresholdConfig deriving (Bits, FShow, Eq);

typedef union tagged {
    AccumRetileConfig Tag_AccumRetile;
    BroadcastConfig Tag_Broadcast;
    ExpandRefConfig Tag_ExpandRef;
    FlattenConfig Tag_Flatten;
    PartitionConfig Tag_Partition;
    PromoteConfig Tag_Promote;
    PromoteOuterConfig Tag_PromoteOuter;
    ReassembleConfig Tag_Reassemble;
    RepeatStaticConfig Tag_RepeatStatic;
    RepeatRefConfig Tag_RepeatRef;
    ReshapeConfig Tag_Reshape;
    RotateConfig Tag_Rotate;
    TiledReshapeConfig Tag_TiledReshape;
    TiledRetileStreamifyConfig Tag_RetileStreamify;
    CounterConfig Tag_Counter;
    PrinterConfig Tag_Printer;
    ParallelHelperConfig Tag_ParallelHelper;
    ParallelSyncConfig Tag_ParallelSync;
    DeparallelizeConfig Tag_Deparallelize;
    ThresholdConfig Tag_Threshold;
} ReconfigurableMetaUnitConfig deriving (Bits, FShow, Eq);

// Definition of Meta-Node State 
typedef struct {
    Tile acc;
    UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1)) col_ptr;
} AccumRetileState deriving (Bits, FShow, Eq);

typedef struct {
    Vector#(NUM_PORTS, Bool) dequeued;
} BroadcastState deriving (Bits, FShow, Eq);

typedef struct {UInt#(16) cur; UInt#(8) st;} CounterState deriving (Bits, FShow, Eq);

typedef struct {} ExpandRefState deriving (Bits, FShow, Eq);

typedef struct {} FlattenState deriving (Bits, FShow, Eq);

typedef struct {
    Vector#(NUM_PORTS, Bool) dequeued;
} PartitionState deriving (Bits, FShow, Eq);

typedef struct {} PromoteState deriving (Bits, FShow, Eq);

typedef struct {
    Bool delayed_input_1;  // True = first input delayed, False = second
} PromoteOuterState deriving (Bits, FShow, Eq);

typedef struct {} PrinterState deriving (Bits, FShow, Eq);

typedef struct {} ReassembleState deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(8) count;
} RepeatStaticState deriving (Bits, FShow, Eq);

typedef struct {} RepeatRefState deriving (Bits, FShow, Eq);

// EndToken is Bit#(1) in Types.bsv; avoid importing Types here (circular deps)
typedef struct {
    UInt#(16) counter;
    Bool padding;
    UInt#(16) pad_remaining;
    StopToken held_stop;
    Bit#(1) held_end_token;  // same as Types::EndToken
} ReshapeState deriving (Bits, FShow, Eq);

typedef struct {
    Bool current_output;
} RotateState deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(8) col_this_rank;
    UInt#(8) count_this_rank;
    UInt#(8) row_this_rank;
    Bool started_padding;
} TiledReshapeState deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(TAdd#(TLog#(TILE_SIZE), 1)) col_idx;
} TiledRetileStreamifyState deriving (Bits, FShow, Eq);

typedef struct {
    Bool flip;
} ParallelHelperState deriving (Bits, FShow, Eq);

typedef struct {} ParallelSyncState deriving (Bits, FShow, Eq);

typedef struct {
    Bool do_a;
} DeparallelizeState deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(32) cur_count;
    Bool last_pred;
} ThresholdState deriving (Bits, FShow, Eq);

typedef union tagged {
    AccumRetileState Tag_AccumRetile;
    BroadcastState Tag_Broadcast;
    FlattenState Tag_Flatten;
    ExpandRefState Tag_ExpandRef;
    PartitionState Tag_Partition;
    PromoteState Tag_Promote;
    PromoteOuterState Tag_PromoteOuter;
    ReassembleState Tag_Reassemble;
    RepeatStaticState Tag_RepeatStatic;
    RepeatRefState Tag_RepeatRef;
    ReshapeState Tag_Reshape;
    RotateState Tag_Rotate;
    TiledReshapeState Tag_TiledReshape;
    TiledRetileStreamifyState Tag_RetileStreamify;
    CounterState Tag_Counter;
    PrinterState Tag_Printer;
    ParallelHelperState Tag_ParallelHelper;
    ParallelSyncState Tag_ParallelSync;
    DeparallelizeState Tag_Deparallelize;
    ThresholdState Tag_Threshold;
} ReconfigurableMetaUnitState deriving (Bits, FShow, Eq);

// All data required to preempt/resume a meta-node
typedef Tuple2#(Maybe#(ReconfigurableMetaUnitConfig), Maybe#(ReconfigurableMetaUnitState)) ReconfigurableMetaUnitSnapshot;

// Universal decode function that extracts input and output indices from any metaunit config
// Returns: (input_indices, output_indices) where each is Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))
function Tuple2#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))), Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))))
    decodeMetaUnitIndices(ReconfigurableMetaUnitConfig cfg);

    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) input_indices = replicate(tagged Invalid);
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) output_indices = replicate(tagged Invalid);

    case (cfg) matches
        tagged Tag_AccumRetile .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_Broadcast .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices = x.output_idx;
        end
        tagged Tag_Flatten .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_ExpandRef .x: begin
            input_indices[0] = tagged Valid x.input_data;
            input_indices[1] = tagged Valid x.input_ref;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_Partition .x: begin
            input_indices[0] = tagged Valid x.sel_idx;
            input_indices[1] = tagged Valid x.input_idx;
            output_indices = x.output_idx;
        end
        tagged Tag_Promote .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_PromoteOuter .x: begin
            input_indices[0] = tagged Valid x.input_idx[0];
            input_indices[1] = tagged Valid x.input_idx[1];
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_Reassemble .x: begin
            // Reassemble has vector of input indices, but only up to REASSEMBLE_MAX_NUM_INPUTS
            // Selector input index should be used here.
            input_indices[0] = tagged Valid x.sel_fifo_idx;
            for (Integer i = 1; i < valueOf(REASSEMBLE_MAX_NUM_INPUTS) && i < valueOf(NUM_PORTS); i = i + 1) begin
                input_indices[i] = x.input_idx[i-1];
            end
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_RepeatStatic .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_RepeatRef .x: begin
            input_indices[0] = tagged Valid x.input_data;
            input_indices[1] = tagged Valid x.input_ref;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_Reshape .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_Rotate .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx[0];
            output_indices[1] = tagged Valid x.output_idx[1];
        end
        tagged Tag_TiledReshape .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_RetileStreamify .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_Counter .x: begin
            // Counter has no input, only output
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_Printer .x: begin
            // Printer has no output, only input
            input_indices[0] = tagged Valid x.input_idx;
        end
        tagged Tag_ParallelHelper .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx[0];
            output_indices[1] = tagged Valid x.output_idx[1];
        end
        tagged Tag_ParallelSync .x: begin
            input_indices[0] = tagged Valid x.input_idx[0];
            input_indices[1] = tagged Valid x.input_idx[1];
            output_indices[0] = tagged Valid x.output_idx[0];
            output_indices[1] = tagged Valid x.output_idx[1];
        end
        tagged Tag_Deparallelize .x: begin
            input_indices[0] = tagged Valid x.input_idx[0];
            input_indices[1] = tagged Valid x.input_idx[1];
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_Threshold .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.data_output_idx;
            output_indices[1] = tagged Valid x.pred_output_idx;
        end
    endcase

    return tuple2(input_indices, output_indices);
endfunction

function Tuple2#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))), Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))))
    decodeIOUnitIndices(ReconfigurableIOUnitConfig cfg);

    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) input_indices = replicate(tagged Invalid);
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) output_indices = replicate(tagged Invalid);

    case (cfg) matches
        tagged Tag_AR_Linear .x: begin
            // AR_Linear: 1 input, 1 output
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_AR_Dynamic .x: begin
            // AR_Dynamic: 1 pulse input, 1 output
            input_indices[0] = tagged Valid x.pulse_in_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_AR_Random .x: begin
            // AR_Random: 1 input (addr), 1 output (data)
            input_indices[0] = tagged Valid x.addr_in_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_AW_Linear .x: begin
            // AW_Linear: 1 input, 1 output
            input_indices[0] = tagged Valid x.input_idx;
        end
        tagged Tag_AW_Random .x: begin
            // AW_Random: 2 inputs (addr, data); no output
            input_indices[0] = tagged Valid x.input_addr_idx;
            input_indices[1] = tagged Valid x.input_data_idx;
        end
        tagged Tag_SelectGen .x: begin
            // SelectGen: 1 input, 1 output
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_MetaDataGen .x: begin
            output_indices[0] = tagged Valid x.output_idx;
        end
    endcase


    return tuple2(input_indices, output_indices);
endfunction

function Tuple2#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))), Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))))
    decodeComputeUnitIndices(ReconfigurableComputeUnitConfig cfg);

    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) input_indices = replicate(tagged Invalid);
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) output_indices = replicate(tagged Invalid);

    case (cfg) matches
        tagged Tag_UnaryMap .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_BinaryMap .x: begin
            input_indices[0] = tagged Valid x.input_idx[0];
            input_indices[1] = tagged Valid x.input_idx[1];
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_AccumBigTile .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            input_indices[1] = tagged Valid x.partial_input_idx;
            output_indices[0] = tagged Valid x.output_idx;
            output_indices[1] = tagged Valid x.partial_output_idx;
        end
        tagged Tag_Accum .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
    endcase

    return tuple2(input_indices, output_indices);
endfunction

typedef enum {
    ADD_BF16,
    SUB_BF16,
    MUL_BF16,
    DIV_BF16,
    LT_BF16,
    MAX_BF16,
    MIN_BF16,
    EXP_BF16,
    POW_BF16,
    COS_BF16,
    SIN_BF16,
    LEQ_BF16,
    MODULO_BF16,
    NEGATE_BF16,
    ID,
    SQUARE_BF16,
    TANH_BF16,
    MATMUL_BF16,
    MATMUL_T_BF16,
    SCALE_ADD_BF16,
    SILU_BF16
} Opcode deriving (Bits, FShow, Eq);

typedef struct {
    Opcode opc;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} UnaryMapConfig deriving (Bits, FShow, Eq);

typedef struct {
    Opcode opc;
    Vector#(2, UInt#(TLog#(NUM_PORTS))) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} BinaryMapConfig deriving (Bits, FShow, Eq);

typedef struct {
    Opcode opc;
    StopToken rank;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) partial_input_idx;
    UInt#(TLog#(NUM_PORTS)) partial_output_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} AccumulateBigTileConfig deriving (Bits, FShow, Eq);

typedef struct {
    Opcode opc;
    StopToken rank;
    Scalar init;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} AccumulateConfig deriving (Bits, FShow, Eq);

typedef union tagged {
    AccumulateBigTileConfig Tag_AccumBigTile;
    AccumulateConfig Tag_Accum;
    UnaryMapConfig Tag_UnaryMap;
    BinaryMapConfig Tag_BinaryMap;
} ReconfigurableComputeUnitConfig deriving (Bits, FShow, Eq);

typedef struct {
} BinaryMapState deriving (Bits, FShow, Eq);

typedef struct {
} UnaryMapState deriving (Bits, FShow, Eq);

typedef enum {
    AccumBigTile_Fill,
    AccumBigTile_Accum,
    AccumBigTile_Drain
} AccumBigTileState deriving (Bits, FShow, Eq);

typedef struct {
    Maybe#(Tile) acc;
} AccumulateState deriving (Bits, FShow, Eq);

typedef union tagged {
    AccumBigTileState Tag_AccumBigTile;
    AccumulateState Tag_Accum;
    UnaryMapState Tag_UnaryMap;
    BinaryMapState Tag_BinaryMap;
} ReconfigurableComputeUnitState deriving (Bits, FShow, Eq);

// All data required to preempt/resume a compute-node
typedef Tuple2#(Maybe#(ReconfigurableComputeUnitConfig), Maybe#(ReconfigurableComputeUnitState)) ReconfigurableComputeUnitSnapshot;

// GemmNode: systolic GEMM processing element
typedef struct {
    UInt#(TLog#(NUM_PORTS)) a_input_idx;
    UInt#(TLog#(NUM_PORTS)) b_input_idx;
    UInt#(TLog#(NUM_PORTS)) c_input_idx;
    UInt#(TLog#(NUM_PORTS)) a_output_idx;
    UInt#(TLog#(NUM_PORTS)) b_output_idx;
    UInt#(TLog#(NUM_PORTS)) c_output_idx;
    UInt#(8) num_weight_loads;
    UInt#(8) size;
    Bool is_left;
    Bool is_top;
} GemmNodeConfig deriving (Bits, FShow, Eq);

typedef union tagged {
    UInt#(8) GemmPhase_LoadingWeights;
    UInt#(8) GemmPhase_Computing;
} GemmNodePhase deriving (Bits, FShow, Eq);

typedef struct {
    GemmNodePhase phase;
    Maybe#(Tile) stored_weight;
    UInt#(8) prefetch_count;
    Bool prefetch_done;
} GemmNodeState deriving (Bits, FShow, Eq);

typedef union tagged {
    BinaryMapConfig Tag_BinaryMap;
    GemmNodeConfig  Tag_GemmNode;
} ReconfigurableMatmulUnitConfig deriving (Bits, FShow, Eq);

typedef union tagged {
    BinaryMapState Tag_BinaryMap;
    GemmNodeState  Tag_GemmNode;
} ReconfigurableMatmulUnitState deriving (Bits, FShow, Eq);

typedef Tuple2#(Maybe#(ReconfigurableMatmulUnitConfig), Maybe#(ReconfigurableMatmulUnitState)) ReconfigurableMatmulUnitSnapshot;

typedef union tagged {
    BufferizeConfig Tag_Bufferize;
} ReconfigurableMemoryUnitConfig deriving (Bits, FShow, Eq);

typedef union tagged {
    BufferizeState Tag_Bufferize;
} ReconfigurableMemoryUnitState deriving (Bits, FShow, Eq);

typedef Tuple2#(Maybe#(ReconfigurableMemoryUnitConfig), Maybe#(ReconfigurableMemoryUnitState))
    ReconfigurableMemoryUnitSnapshot;

// Per-mode cfgs
typedef struct { PortID output_idx; Vector#(8, UInt#(32)) tensor_shape; Vector#(8, UInt#(32)) out_shape; Vector#(8, UInt#(32)) stride; Bool transposed; Int#(32) file_path_id;} AR_LinearCfg deriving (Bits, FShow, Eq);
typedef struct { PortID output_idx; PortID pulse_in_idx; Vector#(8, UInt#(32)) tensor_shape; Vector#(8, UInt#(32)) out_shape; Vector#(8, UInt#(32)) stride; Bool transposed; Int#(32) file_path_id;} AR_DynCfg deriving (Bits, FShow, Eq);
// Must expand address (given in logical terms) to physical address here using scale factors
typedef struct { PortID output_idx; PortID addr_in_idx; Bool transposed; Int#(32) base_addr; Int#(32) file_path_id; Int#(32) scale_row; Int#(32) scale_col; } AR_RandCfg deriving (Bits, FShow, Eq);
typedef struct { PortID input_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) file_path_id;} AW_LinearCfg deriving (Bits, FShow, Eq);
typedef struct { PortID input_data_idx; PortID input_addr_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) base_addr; Int#(32) file_path_id; Int#(32) scale_row; Int#(32) scale_col; } AW_RandCfg deriving (Bits, FShow, Eq);
typedef struct { PortID output_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) file_path_id; } SelectGenCfg deriving (Bits, FShow, Eq);
typedef struct { PortID output_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) file_path_id; } MetaDataGenCfg deriving (Bits, FShow, Eq);

// Per-mode States
typedef struct { Vector#(8, UInt#(32)) extent; Vector#(8, Bool) activeReg; Vector#(8, UInt#(32)) idxV; UInt#(4) lastDim; } AR_LinearState deriving (Bits, FShow, Eq);
typedef struct { Vector#(8, UInt#(32)) extent; Vector#(8, Bool) activeReg; Vector#(8, UInt#(32)) idxV; UInt#(4) lastDim; UInt#(32) totalTiles; UInt#(32) emitted; } AR_DynState deriving (Bits, FShow, Eq);
typedef struct { UInt#(32) r; UInt#(32) c; } AR_RandState deriving (Bits, FShow, Eq);
typedef struct { UInt#(32) seen; } AW_LinearState deriving (Bits, FShow, Eq);
typedef struct { UInt#(32) seen; UInt#(32) curAddr; } AW_RandState deriving (Bits, FShow, Eq);
typedef struct { Int#(32) nextIdx; } SelectGenState deriving (Bits, FShow, Eq);
typedef struct { Int#(32) nextIdx; } MetaDataGenState deriving (Bits, FShow, Eq);

typedef union tagged {
    AR_LinearCfg    Tag_AR_Linear;
    AR_DynCfg       Tag_AR_Dynamic;
    AR_RandCfg      Tag_AR_Random;
    AW_LinearCfg    Tag_AW_Linear;
    AW_RandCfg      Tag_AW_Random;
    SelectGenCfg    Tag_SelectGen;
    MetaDataGenCfg  Tag_MetaDataGen;
} ReconfigurableIOUnitConfig deriving (Bits, FShow, Eq);

typedef union tagged {
    AR_LinearState    Tag_AR_Linear;
    AR_DynState       Tag_AR_Dynamic;
    AR_RandState      Tag_AR_Random;
    AW_LinearState    Tag_AW_Linear;
    AW_RandState      Tag_AW_Random;
    SelectGenState    Tag_SelectGen;
    MetaDataGenState  Tag_MetaDataGen;
} ReconfigurableIOUnitState deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(TLog#(NUM_PORTS))  data_input_idx;
    StopToken rank;
    UInt#(32) storage_limit;
    UInt#(TLog#(NUM_PORTS))  token_output_idx;
    UInt#(TLog#(NUM_PORTS))  token_input_idx;
    UInt#(TLog#(NUM_PORTS))  data_output_idx;
} BufferizeConfig deriving (Bits, FShow, Eq);

typedef struct {
    Maybe#(StorageAddr) stored_loc_paused;
    Maybe#(StorageAddr) loaded_loc_paused;
    UInt#(32) token_counter_paused;
    UInt#(32) rank_count;
    UInt#(32) store_tok_paused;
    Bool      store_tok_valid_paused;
    Maybe#(StorageAddr) sb_first_paused;
    UInt#(16) store_origin_x;
    UInt#(16) store_origin_y;
    UInt#(8) rank_paused;  // rank when chain was built; restored on resume for correct load output
    UInt#(8) input_token_st_paused;  // token st when load was paused; restored for neighbor-drain tail
} BufferizeState deriving (Bits, FShow, Eq);
