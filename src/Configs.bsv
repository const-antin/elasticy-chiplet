import Types::*;
import Parameters::*;
import Vector::*;

// Stage counts for each group type

typeclass HasStreamID#(type t);
    function StreamID getStreamID(t x);
endtypeclass

// Definition of Meta-Node Configs
typedef struct {
    StopToken rank;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} AccumRetileConfig deriving (Bits, FShow);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) output_idx;
} BroadcastConfig deriving (Bits, FShow);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    StopToken rank;
} FlattenConfig deriving (Bits, FShow);

typedef 128 MAX_PARTITION;
typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) sel_idx;
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) output_idx;
    UInt#(TLog#(MAX_PARTITION)) min_sel_idx;
} PartitionConfig deriving (Bits, FShow);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    StopToken rank;
} PromoteConfig deriving (Bits, FShow);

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
} ReassembleConfig deriving (Bits, FShow);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    UInt#(8) num_repeats;
} RepeatStaticConfig deriving (Bits, FShow);

typedef struct {
    UInt#(8) chunk_size;
    UInt#(8) num_cols;
    UInt#(8) num_rows;
    Maybe#(Scalar) pad_value;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} TiledReshapeConfig deriving (Bits, FShow);

typedef struct {
    Bool filter_mask;
    Bool split_row;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} TiledRetileStreamifyConfig deriving (Bits, FShow);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) output_idx;
    UInt#(16) max;
} CounterConfig deriving (Bits, FShow);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
} PrinterConfig deriving (Bits, FShow);

typedef union tagged {
    AccumRetileConfig Tag_AccumRetile;
    BroadcastConfig Tag_Broadcast;
    FlattenConfig Tag_Flatten;
    PartitionConfig Tag_Partition;
    PromoteConfig Tag_Promote;
    ReassembleConfig Tag_Reassemble;
    RepeatStaticConfig Tag_RepeatStatic;
    TiledReshapeConfig Tag_TiledReshape;
    TiledRetileStreamifyConfig Tag_RetileStreamify;
    CounterConfig Tag_Counter;

    PrinterConfig Tag_Printer;
} ReconfigurableMetaUnitConfig deriving (Bits, FShow);

// Definition of Meta-Node State 
typedef struct {
    Tile acc;
    UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1)) col_ptr;
} AccumRetileState deriving (Bits, FShow);

typedef struct {} BroadcastState deriving (Bits, FShow);

typedef struct {} FlattenState deriving (Bits, FShow);

typedef struct {} PartitionState deriving (Bits, FShow);

typedef struct {} PromoteState deriving (Bits, FShow);

typedef struct {} ReassembleState deriving (Bits, FShow);

typedef struct {} PrinterState deriving (Bits, FShow);

typedef struct {UInt#(16) cur;} CounterState deriving (Bits, FShow);

typedef struct {
    UInt#(8) count;
} RepeatStaticState deriving (Bits, FShow);

typedef struct {
    UInt#(8) col_this_rank;
    UInt#(8) count_this_rank;
    UInt#(8) row_this_rank;
    Bool started_padding;
} TiledReshapeState deriving (Bits, FShow);

typedef struct {
    UInt#(TAdd#(TLog#(TILE_SIZE), 1)) col_idx;
} TiledRetileStreamifyState deriving (Bits, FShow);

typedef union tagged {
    AccumRetileState Tag_AccumRetile;
    BroadcastState Tag_Broadcast;
    FlattenState Tag_Flatten;
    PartitionState Tag_Partition;
    PromoteState Tag_Promote;
    ReassembleState Tag_Reassemble;
    RepeatStaticState Tag_RepeatStatic;
    TiledReshapeState Tag_TiledReshape;
    TiledRetileStreamifyState Tag_RetileStreamify;
    CounterState Tag_Counter;

    PrinterState Tag_Printer;
} ReconfigurableMetaUnitState deriving (Bits, FShow);

// All data required to preempt/resume a meta-node
typedef Tuple2#(Maybe#(ReconfigurableMetaUnitConfig), Maybe#(ReconfigurableMetaUnitState)) ReconfigurableMetaUnitSnapshot;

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
} Opcode deriving (Bits, Eq, FShow);

typedef struct {
    Opcode opc;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} UnaryMapConfig deriving (Bits, Eq, FShow);

typedef struct {
    Opcode opc;
    Vector#(2, UInt#(TLog#(NUM_PORTS))) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} BinaryMapConfig deriving (Bits, Eq, FShow);

typedef struct {
    Opcode opc;
    StopToken rank;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) partial_input_idx;
    UInt#(TLog#(NUM_PORTS)) partial_output_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} AccumulateBigTileConfig deriving (Bits, Eq, FShow);

typedef struct {
    Opcode opc;
    StopToken rank;
    Scalar init;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} AccumulateConfig deriving (Bits, Eq, FShow);

typedef union tagged {
    AccumulateBigTileConfig Tag_AccumBigTile;
    AccumulateConfig Tag_Accum;
    UnaryMapConfig Tag_UnaryMap;
    BinaryMapConfig Tag_BinaryMap;
} ReconfigurableComputeUnitConfig deriving (Bits, Eq, FShow);

typedef struct {
} BinaryMapState deriving (Bits, Eq, FShow);

typedef struct {
} UnaryMapState deriving (Bits, Eq, FShow);

typedef enum {
    AccumBigTile_Fill,
    AccumBigTile_Accum,
    AccumBigTile_Drain
} AccumBigTileState deriving (Bits, Eq, FShow);

typedef struct {
    Maybe#(Tile) acc;
} AccumulateState deriving (Bits, Eq, FShow);

typedef union tagged {
    AccumBigTileState Tag_AccumBigTile;
    AccumulateState Tag_Accum;
    UnaryMapState Tag_UnaryMap;
    BinaryMapState Tag_BinaryMap;
} ReconfigurableComputeUnitState deriving (Bits, Eq, FShow);

// All data required to preempt/resume a compute-node
typedef Tuple2#(Maybe#(ReconfigurableComputeUnitConfig), Maybe#(ReconfigurableComputeUnitState)) ReconfigurableComputeUnitSnapshot;

typedef BinaryMapConfig ReconfigurableMatmulUnitConfig;
typedef BinaryMapState ReconfigurableMatmulUnitState;
typedef Tuple2#(Maybe#(BinaryMapConfig), Maybe#(BinaryMapState)) ReconfigurableMatmulUnitSnapshot;

typedef union tagged {
    BufferizeConfig Tag_Bufferize;
} ReconfigurableMemoryUnitConfig deriving (Bits, FShow);

typedef struct { } ReconfigurableMemoryUnitState deriving (Bits, FShow);

typedef Tuple2#(Maybe#(ReconfigurableMemoryUnitConfig), Maybe#(ReconfigurableMemoryUnitState))
    ReconfigurableMemoryUnitSnapshot;

// Per-mode cfgs
typedef struct { PortID output_idx; Vector#(8, UInt#(32)) tensor_shape; Vector#(8, UInt#(32)) out_shape; Vector#(8, UInt#(32)) stride; Bool transposed; Int#(32) file_path_id;} AR_LinearCfg deriving (Bits, FShow);
typedef struct { PortID output_idx; PortID pulse_in_idx; Vector#(8, UInt#(32)) tensor_shape; Vector#(8, UInt#(32)) out_shape; Vector#(8, UInt#(32)) stride; Bool transposed; Int#(32) file_path_id;} AR_DynCfg deriving (Bits, FShow);
// Must expand address (given in logical terms) to physical address here using scale factors
typedef struct { PortID output_idx; PortID addr_in_idx; Bool transposed; Int#(32) base_addr; Int#(32) file_path_id; Int#(32) scale_row; Int#(32) scale_col; } AR_RandCfg deriving (Bits, FShow);
typedef struct { PortID input_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) file_path_id;} AW_LinearCfg deriving (Bits, FShow);
typedef struct { PortID input_data_idx; PortID input_addr_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) base_addr; Int#(32) file_path_id; Int#(32) scale_row; Int#(32) scale_col; } AW_RandCfg deriving (Bits, FShow);
typedef struct { PortID output_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) file_path_id; } SelectGenCfg deriving (Bits, FShow);
typedef struct { PortID output_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) file_path_id; } MetaDataGenCfg deriving (Bits, FShow);

// Per-mode States
typedef struct { Vector#(8, UInt#(32)) extent; Vector#(8, Bool) activeReg; Vector#(8, UInt#(32)) idxV; UInt#(4) lastDim; } AR_LinearState deriving (Bits, FShow);
typedef struct { Vector#(8, UInt#(32)) extent; Vector#(8, Bool) activeReg; Vector#(8, UInt#(32)) idxV; UInt#(4) lastDim; } AR_DynState deriving (Bits, FShow);
typedef struct { UInt#(32) r; UInt#(32) c; } AR_RandState deriving (Bits, FShow);
typedef struct { UInt#(32) seen; } AW_LinearState deriving (Bits, FShow);
typedef struct { UInt#(32) seen; UInt#(32) curAddr; } AW_RandState deriving (Bits, FShow);
typedef struct { Int#(32) nextIdx; } SelectGenState deriving (Bits, FShow);
typedef struct { Int#(32) nextIdx; } MetaDataGenState deriving (Bits, FShow);

typedef union tagged {
    AR_LinearCfg    Tag_AR_Linear;
    AR_DynCfg       Tag_AR_Dynamic;
    AR_RandCfg      Tag_AR_Random;
    AW_LinearCfg    Tag_AW_Linear;
    AW_RandCfg      Tag_AW_Random;
    SelectGenCfg    Tag_SelectGen;
    MetaDataGenCfg  Tag_MetaDataGen;
} ReconfigurableIOUnitConfig deriving (Bits, FShow);

typedef union tagged {
    AR_LinearState    Tag_AR_Linear;
    AR_DynState       Tag_AR_Dynamic;
    AR_RandState      Tag_AR_Random;
    AW_LinearState    Tag_AW_Linear;
    AW_RandState      Tag_AW_Random;
    SelectGenState    Tag_SelectGen;
    MetaDataGenState  Tag_MetaDataGen;
} ReconfigurableIOUnitState deriving (Bits, FShow);

// TILE UNIT
typedef struct {
    Maybe#(ReconfigurableComputeUnitConfig) cu1;
    Maybe#(ReconfigurableMetaUnitConfig) mu2;
    Maybe#(ReconfigurableMetaUnitConfig) mu3;
    Maybe#(ReconfigurableComputeUnitConfig) cu4;
    Maybe#(ReconfigurableMetaUnitConfig) mu5;
    Maybe#(ReconfigurableMetaUnitConfig) mu6;
    StreamID id;
    Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets;
    Bool ready; // This indicates that the instruction is ready without an initial pulse
} ReconfigurableScalarGroupConfig deriving (Bits, FShow);

typedef 5 NUM_SCALAR_GROUP_STAGES;
typedef struct {
    Maybe#(ReconfigurableComputeUnitState) cu1;
    Maybe#(ReconfigurableMetaUnitState) mu2;
    Maybe#(ReconfigurableMetaUnitState) mu3;
    Maybe#(ReconfigurableComputeUnitState) cu4;
    Maybe#(ReconfigurableMetaUnitState) mu5;
    Maybe#(ReconfigurableMetaUnitState) mu6;
    Vector#(NUM_SCALAR_GROUP_STAGES, Vector#(NUM_PORTS, Maybe#(ChannelMessage))) fifo_state;
    Vector#(NUM_PORTS, MessageCtr) input_counters;
    Vector#(NUM_PORTS, MessageCtr) output_counters;
} ReconfigurableScalarGroupState deriving (Bits, FShow);

instance HasStreamID#(ReconfigurableScalarGroupConfig);
    function StreamID getStreamID(ReconfigurableScalarGroupConfig x) = x.id;
endinstance

typedef Tuple2#(ReconfigurableScalarGroupConfig, ReconfigurableScalarGroupState) ReconfigurableScalarGroupSnapshot;

typedef struct {
    UInt#(32) rank;
    Int#(32)  data_input_idx;
    Int#(32)  token_output_idx;
    Int#(32)  token_input_idx;
    Int#(32)  data_output_idx;
    Maybe#(StorageAddr) prevLocation;
} BufferizeConfig deriving (Bits, FShow);

// MATMUL UNIT
typedef struct {
    Maybe#(ReconfigurableMatmulUnitConfig) cu1;
    Maybe#(ReconfigurableMetaUnitConfig) mu2;
    Maybe#(ReconfigurableComputeUnitConfig) cu3;
    StreamID id;
    Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets;
    Bool ready; // This indicates that the instruction is ready without an initial pulse
} ReconfigurableMatmulGroupConfig deriving (Bits, FShow);

instance HasStreamID#(ReconfigurableMatmulGroupConfig);
    function StreamID getStreamID(ReconfigurableMatmulGroupConfig x) = x.id;
endinstance

typedef 2 NUM_MATMUL_GROUP_STAGES;
typedef struct {
    Maybe#(ReconfigurableMatmulUnitState) cu1;
    Maybe#(ReconfigurableMetaUnitState) mu2;
    Maybe#(ReconfigurableComputeUnitState) cu3;
    Vector#(NUM_MATMUL_GROUP_STAGES, Vector#(NUM_PORTS, Maybe#(ChannelMessage))) fifo_state;
    Vector#(NUM_PORTS, MessageCtr) input_counters;
    Vector#(NUM_PORTS, MessageCtr) output_counters;
} ReconfigurableMatmulGroupState deriving (Bits, FShow);

typedef Tuple2#(ReconfigurableMatmulGroupConfig, ReconfigurableMatmulGroupState) ReconfigurableMatmulGroupSnapshot;


// MEMORY UNIT
typedef struct {
    Maybe#(ReconfigurableMemoryUnitConfig) memu1;
    Maybe#(ReconfigurableMetaUnitConfig) metau2;
    Maybe#(ReconfigurableMetaUnitConfig) metau3;
    StreamID id;
    Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets;
    Bool ready; // This indicates that the instruction is ready without an initial pulse
} ReconfigurableMemoryGroupConfig deriving (Bits, FShow);

instance HasStreamID#(ReconfigurableMemoryGroupConfig);
    function StreamID getStreamID(ReconfigurableMemoryGroupConfig x) = x.id;
endinstance

function ReconfigurableMemoryGroupConfig createEmptyReconfigurableMemoryGroupConfig(StreamID id);
    return ReconfigurableMemoryGroupConfig {
        memu1: tagged Invalid,
        metau2: tagged Invalid,
        metau3: tagged Invalid,
        id: id,
        ready: False,
        targets: replicate(tagged Invalid)
    };
endfunction

typedef 2 NUM_MEMORY_GROUP_STAGES;
typedef struct {
    Maybe#(ReconfigurableMemoryUnitState) memu1;
    Maybe#(ReconfigurableMetaUnitState) metau2;
    Maybe#(ReconfigurableMetaUnitState) metau3;
    Vector#(NUM_MEMORY_GROUP_STAGES, Vector#(NUM_PORTS, Maybe#(ChannelMessage))) fifo_state;
    Vector#(NUM_PORTS, MessageCtr) input_counters;
    Vector#(NUM_PORTS, MessageCtr) output_counters;
} ReconfigurableMemoryGroupState deriving (Bits, FShow);

typedef Tuple2#(ReconfigurableMemoryGroupConfig, ReconfigurableMemoryGroupState) ReconfigurableMemoryGroupSnapshot;


// META UNIT
typedef struct {
    Maybe#(ReconfigurableMetaUnitConfig) mu1;
    Maybe#(ReconfigurableMetaUnitConfig) mu2;
    Maybe#(ReconfigurableMetaUnitConfig) mu3;
    Maybe#(ReconfigurableMetaUnitConfig) mu4;
    StreamID id;
    Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets;
    Bool ready; // This indicates that the instruction is ready without an initial pulse
} ReconfigurableMetaGroupConfig deriving (Bits, FShow);

instance HasStreamID#(ReconfigurableMetaGroupConfig);
    function StreamID getStreamID(ReconfigurableMetaGroupConfig x) = x.id;
endinstance

typedef 3 NUM_META_GROUP_STAGES;
typedef struct {
    Maybe#(ReconfigurableMetaUnitState) mu1;
    Maybe#(ReconfigurableMetaUnitState) mu2;
    Maybe#(ReconfigurableMetaUnitState) mu3;
    Maybe#(ReconfigurableMetaUnitState) mu4;
    Vector#(NUM_META_GROUP_STAGES, Vector#(NUM_PORTS, Maybe#(ChannelMessage))) fifo_state;
    Vector#(NUM_PORTS, MessageCtr) input_counters;
    Vector#(NUM_PORTS, MessageCtr) output_counters;
} ReconfigurableMetaGroupState deriving (Bits, FShow);

typedef Tuple2#(ReconfigurableMetaGroupConfig, ReconfigurableMetaGroupState) ReconfigurableMetaGroupSnapshot;

function ReconfigurableMetaGroupConfig createEmptyReconfigurableMetaGroupConfig(StreamID id);
    return ReconfigurableMetaGroupConfig {
        mu1: tagged Invalid,
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        mu4: tagged Invalid,
        id: id,
        targets: replicate(tagged Invalid),
        ready: False
    };
endfunction

// IO GROUP
typedef struct {
    Maybe#(ReconfigurableIOUnitConfig) iou1;
    Maybe#(ReconfigurableMetaUnitConfig) mu2;
    Maybe#(ReconfigurableMetaUnitConfig) mu3;
    StreamID id;
    Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets;
    Bool ready; // This indicates that the instruction is ready without an initial pulse
} ReconfigurableIOGroupConfig deriving (Bits, FShow);

instance HasStreamID#(ReconfigurableIOGroupConfig);
    function StreamID getStreamID(ReconfigurableIOGroupConfig x) = x.id;
endinstance

typedef 2 NUM_IO_GROUP_STAGES;
typedef struct {
    Maybe#(ReconfigurableIOUnitState) iou1;
    Maybe#(ReconfigurableMetaUnitState) mu2;
    Maybe#(ReconfigurableMetaUnitState) mu3;
    Vector#(NUM_IO_GROUP_STAGES, Vector#(NUM_PORTS, Maybe#(ChannelMessage))) fifo_state;
    Vector#(NUM_PORTS, MessageCtr) input_counters;
    Vector#(NUM_PORTS, MessageCtr) output_counters;
} ReconfigurableIOGroupState deriving (Bits, FShow);

typedef Tuple2#(ReconfigurableIOGroupConfig, ReconfigurableIOGroupState) ReconfigurableIOGroupSnapshot;

// Union type for all group configs
typedef union tagged {
    ReconfigurableScalarGroupConfig Tag_ScalarGroup;
    ReconfigurableMatmulGroupConfig Tag_MatmulGroup;
    ReconfigurableMemoryGroupConfig Tag_MemoryGroup;
    ReconfigurableIOGroupConfig Tag_IOGroup;
    ReconfigurableMetaGroupConfig Tag_MetaGroup;
} AnyGroupConfig deriving (Bits, FShow);

instance HasStreamID#(AnyGroupConfig);
    function StreamID getStreamID(AnyGroupConfig x);
        case (x) matches
            tagged Tag_ScalarGroup .cfg: return cfg.id;
            tagged Tag_MatmulGroup .cfg: return cfg.id;
            tagged Tag_MemoryGroup .cfg: return cfg.id;
            tagged Tag_IOGroup .cfg: return cfg.id;
            tagged Tag_MetaGroup .cfg: return cfg.id;
        endcase
    endfunction
endinstance