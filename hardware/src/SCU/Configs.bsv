import Parameters::*;
import MetaInstructions::*;
import Vector::*;
import PMUTypes::*;

// Stage counts for each group type

typeclass HasStreamID#(type t);
    function StreamID getStreamID(t x);
endtypeclass

typeclass HasPlacement#(type t);
    function Maybe#(Location) getPlacement(t x);
endtypeclass

// One ordered configuration per existing chiplet scheduler slot.
// Keep the legacy non-chiplet encoding unchanged.
`ifdef CHIPLET_SYSTEM
typedef TSub#(MAX_STREAM_IDS_PER_TYPE, 1) MAX_ORDER_LEVEL;
`else
typedef 4 MAX_ORDER_LEVEL;
`endif
typedef UInt#(TLog#(TAdd#(MAX_ORDER_LEVEL, 1))) OrderIndex;

typeclass HasOrderIndex#(type t);
    function OrderIndex getOrderIndex(t x);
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
    StopToken rank;
} ExpandRefConfig deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    StopToken rank;
} FlattenConfig deriving (Bits, FShow, Eq);

typedef 256 MAX_PARTITION;

// Hardware bound on Select's independent scan control contexts (one per
// physical tile of a Scan's carried state). Costs ONE BIT per context
// per Select -- the phase flag -- and every meta unit in the fabric holds a
// Select, so that per-bit cost is what sets the ceiling here. The step index
// and trip count used to be banked per context too, at 32 bits each; they
// are shared now (see `rg_step` in Select.bsv), which is what makes 256
// cheaper than the old 64. Mirrored by `MAX_SCAN_CONTEXTS` in hwsim's
// `elasticy/params.rs` -- keep in sync.
typedef 256 MAX_SCAN_CONTEXTS;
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

typedef struct {
    Vector#(2, UInt#(TLog#(NUM_PORTS))) data_inputs;
    Vector#(2, Maybe#(UInt#(TLog#(NUM_PORTS)))) selector_inputs;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    UInt#(TLog#(NUM_PORTS)) selector_output_idx;
    StopToken merge_rank;
    Vector#(2, UInt#(8)) input_offsets;
} EagerMerge2 deriving (Bits, FShow, Eq);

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
    StopToken hold_rank;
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
    UInt#(16) num_repeats;
} RepeatStaticConfig deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_data;
    UInt#(TLog#(NUM_PORTS)) input_ref;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    StopToken rank;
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
    UInt#(16) chunk_size;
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

// `Tag_FlatMapCounter`: like `Tag_Counter` but the count comes from the input
// tile instead of the config -- `scalar N -> 0 1 .. N-1`, one run per input
// tile. That makes it a *ragged* index source: fed a per-request extent it
// emits exactly that many indices, which a static `CounterConfig.max` cannot
// express. The index side of a ragged-padding mask (GH #3):
//   pos  = FlatMapCounter(per-request padded extent)
//   mask = Leq(pos, real token count)
// Emitted by hwsim codegen already (`MetaCfg::FlatMapCounter`); this is the
// hardware side that was missing.
typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} FlatMapCounterConfig deriving (Bits, FShow, Eq);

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

// N-lane serializing merge (dfsim serialize.rs, "IR Deparallelize"): strict
// round-robin, one tile per lane per round, in input_idx order. Lanes are a
// prefix of Valid entries; the par factor is the number of Valid lanes.
// Only the LAST lane's stop/end tokens are forwarded (the lanes are aligned
// copies of the same loop structure, so the row close lives on the final
// lane); every other lane's tile is emitted with st=0/et=0.
typedef struct {
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} DeparallelizeConfig deriving (Bits, FShow, Eq);

// Parallelize: odometer over the logical tile grid [grid_rows, grid_cols],
// routing tile i to output lane (i % par_factor) — dfsim parallelize.rs.
typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) output_idx;
    UInt#(8)  par_factor;
    UInt#(16) grid_rows;
    UInt#(16) grid_cols;
} ParallelizeConfig deriving (Bits, FShow, Eq);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} FilterLastTileConfig deriving (Bits, FShow, Eq);

// StepParallelize: split one stream into par_factor lanes, holding the
// current lane for switch_cycles[current] qualifying (st >= rank) messages
// before round-robin advancing. Mirrors dfsim hwsim-df/operators/step_parallelize.rs.
typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) output_idx;
    UInt#(8) par_factor;
    StopToken rank;
    Vector#(NUM_PORTS, UInt#(8)) switch_cycles;
} StepParallelizeConfig deriving (Bits, FShow, Eq);

// StepDeparallelize: merge up to NUM_PORTS input lanes into one output,
// locking onto the current lane for switch_cycles[current] qualifying
// (st >= rank) messages before round-robin advancing to the next
// non-ended lane. Mirrors dfsim hwsim-df/operators/step_deparallelize.rs.
typedef struct {
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    UInt#(8) par_factor;
    StopToken rank;
    Vector#(NUM_PORTS, UInt#(8)) switch_cycles;
} StepDeparallelizeConfig deriving (Bits, FShow, Eq);

// RowWiseAppend: splices vector's elements into tensor's row `index` (0-based,
// counted by row boundaries where tensor's own st >= row_rank), forwarding
// tensor unmodified elsewhere. Mirrors dfsim hwsim-df/operators/row_wise_append.rs
// (timing-only stub there; real splice semantics invented for this port).
typedef struct {
    UInt#(TLog#(NUM_PORTS)) tensor_idx;
    UInt#(TLog#(NUM_PORTS)) vector_idx;
    UInt#(TLog#(NUM_PORTS)) index_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    StopToken row_rank;
} RowWiseAppendConfig deriving (Bits, FShow, Eq);

// ColWiseAppend: splices vector's elements into tensor's column `index`
// (0-based; a "column" recurs every num_cols elements of the row-major
// tensor stream). Mirrors dfsim hwsim-df/operators/col_wise_append.rs
// (timing-only stub there; real splice semantics invented for this port).
typedef struct {
    UInt#(TLog#(NUM_PORTS)) tensor_idx;
    UInt#(TLog#(NUM_PORTS)) vector_idx;
    UInt#(TLog#(NUM_PORTS)) index_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    UInt#(16) num_cols;
} ColWiseAppendConfig deriving (Bits, FShow, Eq);
// Scan-loop feedback register: emits a config-baked init tile at step 0
// of every invocation, reading `recv_trigger` (not `recv_feedback`) --
// the same trigger stream that restarts Counter -- to learn, in advance,
// whether this invocation is the last one (its payload is ignored, only
// its end_token is captured and later applied to this invocation's real
// last step). `recv_ctr_max` is read the SAME way, at the same step 0,
// alongside `recv_trigger`: one real tile per invocation carrying that
// invocation's real trip count (real per-invocation metadata, e.g. a
// request's sequence length -- NOT a per-step index stream, and not
// derived from `recv_feedback`'s own payload), so different invocations
// can have different trip counts off the same static config -- see
// Select.bsv's module doc for why this needs no lookahead or holding
// data back. Forwards `recv_feedback`'s real tiles verbatim for steps
// 1..ctr_max-1.
typedef struct {
    UInt#(TLog#(NUM_PORTS)) trigger_input_idx;
    UInt#(TLog#(NUM_PORTS)) ctr_max_input_idx;
    UInt#(TLog#(NUM_PORTS)) feedback_input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    // Every real Scan init is a single uniform value (a fold's seed --
    // e.g. -1e30 for a running max, +1e30 for a running min) broadcast
    // across the tile, never distinct per-lane values, so this only needs
    // scalar width -- 16x smaller than the old full Tile field, and Scan
    // (a Meta node meant to be lightweight) no longer carries a tile-sized
    // register. See GH #9.
    Bool autonomous;
    UInt#(32) invocation_count;
    UInt#(16) trip_count;
    Scalar    init_data;
    StopToken init_st;
    TileSt    init_t_st;
    // Independent control contexts, one per physical tile of the
    // Scan's carried state (downtiling appends the state's fold axes
    // INSIDE the scanned axis, so physical tiles arrive interleaved per step
    // and each is an independent loop carry; messages are dealt to
    // contexts round-robin, arrival_index mod num_contexts). `1` = the
    // original single-loop behaviour. Bounded by MAX_SCAN_CONTEXTS. See
    // docs/scan-multi-physical-tile-state-design.md §6 and Select.bsv.
    UInt#(TLog#(TAdd#(MAX_SCAN_CONTEXTS, 1))) num_contexts;
    // OPTIONAL second output: this step's index along the scanned axis
    // (GH#3 / CHECKLIST [T5] ragged-padding mask). `tagged Invalid` -- what
    // every existing config emits -- routes no second port, so a Scan that
    // needs no mask is unchanged. That opt-in is not cosmetic: EVERY meta
    // unit in the fabric instantiates a `Select`, and with NUM_PORTS = 4 a
    // Select that claims two output lanes leaves only two for whatever the
    // packer wants to co-locate.
    //
    // The value is `rg_step * num_contexts + out_ctx`: under strided dealing
    // the output position IS the global index along the scanned axis, so
    // this needs NO new state -- both registers already exist below.
    Maybe#(UInt#(TLog#(NUM_PORTS))) index_output_idx;
} SelectConfig deriving (Bits, FShow, Eq);

// Scan-loop keep/drop gate: consumes `data`+`ctr` pairwise, keeping `data`
// tiles whose paired `ctr` value satisfies
// (!inclusive && ctr > 0) || (inclusive && ctr < tc - 1). Recomputes its
// own end_token from (inclusive, tc) rather than forwarding data's, since
// the two modes disagree about which raw index is the true last kept one.
typedef struct {
    UInt#(TLog#(NUM_PORTS)) data_input_idx;
    UInt#(TLog#(NUM_PORTS)) ctr_input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    Bool      inclusive;
    UInt#(16) tc;
} FilterConfig deriving (Bits, FShow, Eq);

// Discards every real tile except those making up the last LOGICAL tile of
// the stream. See TakeLast.bsv for why no ctr/tc/inclusive parameters are
// needed (unlike Filter): `rank` plus the incoming stop tokens already
// answer "is this one of the last ones".
//
// `rank` is compared against a message's `t_st`, NOT its `st`, so it lives
// in logical-tile space: downtiling appends physical dims and shifts every
// st-space rank (see Promote's), but leaves this one alone.
typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    TileSt    rank;
} TakeLastConfig deriving (Bits, FShow, Eq);

typedef union tagged {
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
    CounterConfig Tag_Counter;
    FlatMapCounterConfig Tag_FlatMapCounter;
    PrinterConfig Tag_Printer;
    ParallelHelperConfig Tag_ParallelHelper;
    ParallelSyncConfig Tag_ParallelSync;
    ParallelizeConfig Tag_Parallelize;
    DeparallelizeConfig Tag_Deparallelize;
    EagerMerge2 Tag_EagerMerge;
    FilterLastTileConfig Tag_FilterLastTile;
    StepParallelizeConfig Tag_StepParallelize;
    StepDeparallelizeConfig Tag_StepDeparallelize;
    SelectConfig Tag_Select;
    FilterConfig Tag_Filter;
    TakeLastConfig Tag_TakeLast;
    MetaInstruction Tag_MetaInstruction;
} ReconfigurableMetaUnitConfig deriving (Bits, FShow, Eq);

// Universal decode function that extracts input and output indices from any metaunit config
// Returns: (input_indices, output_indices) where each is Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS))))
function Tuple2#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))), Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))))
    decodeMetaUnitIndices(ReconfigurableMetaUnitConfig cfg);

    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) input_indices = replicate(tagged Invalid);
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) output_indices = replicate(tagged Invalid);

    case (cfg) matches
        tagged Tag_MetaInstruction .x: begin
            input_indices = x.inputs; output_indices = x.outputs;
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
        tagged Tag_Counter .x: begin
            input_indices[0] = x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_FlatMapCounter .x: begin
            // UNLIKE Tag_Counter, this one IS triggered: the count arrives in
            // each trigger tile's payload, so the input index has to be routed
            // too. Omitting this case left the unit with neither port
            // connected, so it silently never fired -- the trigger never
            // reached it and its indices never left. The whole mask path went
            // dry and the layer starved (~cycle 9k, every unit idle with
            // `no_space=0`), which looks like a synchronization bug and is not.
            input_indices[0] = tagged Valid x.input_idx;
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
        tagged Tag_Parallelize .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices = x.output_idx;
        end
        tagged Tag_Deparallelize .x: begin
            input_indices = x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_EagerMerge .x: begin
            input_indices[0] = tagged Valid x.data_inputs[0];
            input_indices[1] = tagged Valid x.data_inputs[1];
            for (Integer i = 0; i < 2; i = i + 1)
                if (x.selector_inputs[i] matches tagged Valid .si)
                    input_indices[2 + i] = tagged Valid si;
            output_indices[0] = tagged Valid x.output_idx;
            output_indices[1] = tagged Valid x.selector_output_idx;
        end
        tagged Tag_FilterLastTile .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_StepParallelize .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices = x.output_idx;
        end
        tagged Tag_StepDeparallelize .x: begin
            input_indices = x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_Select .x: begin
            if (!x.autonomous) input_indices[0] = tagged Valid x.trigger_input_idx;
            input_indices[1] = tagged Valid x.feedback_input_idx;
            if (!x.autonomous) input_indices[2] = tagged Valid x.ctr_max_input_idx;
            output_indices[0] = tagged Valid x.output_idx;
            // GH#3: slot 1 is the optional index port. Already a Maybe, so
            // `tagged Invalid` simply leaves the lane unrouted. Omitting
            // this case is the exact failure recorded for FlatMapCounter --
            // the config forwards but neither port connects, the unit
            // silently never fires, and the layer starves ~cycle 9k with
            // every unit idle at `no_space=0`, which reads like a
            // synchronisation bug and is not.
            output_indices[1] = x.index_output_idx;
        end
        tagged Tag_Filter .x: begin
            input_indices[0] = tagged Valid x.data_input_idx;
            input_indices[1] = tagged Valid x.ctr_input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_TakeLast .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
    endcase

    return tuple2(input_indices, output_indices);
endfunction

function Tuple2#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))), Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))))
    decodeIOUnitIndices(ReconfigurableIOUnitConfig cfg);
`ifdef DAM_PHASED_CONFIG
    if (cfg matches tagged Tag_PhasedAddressStream .p) cfg = tagged Tag_AddressStream p.stream;
`endif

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
        tagged Tag_IndexedRangeRead .x: begin
            input_indices[0] = tagged Valid x.idx_in_idx;
            input_indices[1] = tagged Valid x.len_in_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_IndexedRangeWrite .x: begin
            input_indices[0] = tagged Valid x.idx_in_idx;
            input_indices[1] = tagged Valid x.len_in_idx;
            input_indices[2] = tagged Valid x.wdata_in_idx;
        end
`ifndef RTL_FREEZE
        tagged Tag_AR_Const .x: begin
            // AR_Const: no input, 1 output (a config-literal constant)
            output_indices[0] = tagged Valid x.output_idx;
        end
`endif
        tagged Tag_AddressStream .x: begin
            case (x.direction) matches
                tagged Read .r: output_indices[0] = tagged Valid r.output_idx;
                tagged Write .w: input_indices[2] = tagged Valid w.input_idx;
            endcase
            case (x.start) matches
                tagged Pulse .p: input_indices[0] = tagged Valid p.input_idx;
                tagged IndexedPulse .p: input_indices[0] = tagged Valid p.input_idx;
                tagged Address .a: input_indices[0] = tagged Valid a.input_idx;
                tagged IndexedRange .k: begin
                    input_indices[0] = tagged Valid k.idx_in_idx;
                    input_indices[1] = tagged Valid k.len_in_idx;
                end
                default: begin end
            endcase
        end
    endcase


    return tuple2(input_indices, output_indices);
endfunction

function Tuple2#(Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))), Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))))
    decodeComputeUnitIndices(ReconfigurableComputeUnitConfig cfg);

    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) input_indices = replicate(tagged Invalid);
    Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) output_indices = replicate(tagged Invalid);

    case (cfg) matches
        tagged Tag_AccumRetile .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_RowWiseAppend .x: begin
            input_indices[0] = tagged Valid x.tensor_idx;
            input_indices[1] = tagged Valid x.vector_idx;
            input_indices[2] = tagged Valid x.index_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_ColWiseAppend .x: begin
            input_indices[0] = tagged Valid x.tensor_idx;
            input_indices[1] = tagged Valid x.vector_idx;
            input_indices[2] = tagged Valid x.index_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_RetileStreamify .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_UnaryMap .x: begin
            input_indices[0] = tagged Valid x.input_idx;
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_BinaryMap .x: begin
            input_indices[0] = tagged Valid x.input_idx[0];
            input_indices[1] = tagged Valid x.input_idx[1];
            output_indices[0] = tagged Valid x.output_idx;
        end
        tagged Tag_AccumLogicalTile .x: begin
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
    SILU_BF16,
    // Constant-operand variants and reductions emitted by the packed codegen
    // (the bluesim ALU is a dataflow stub, so these are config metadata).
    ADD_CONST_BF16,
    SUB_CONST_BF16,
    MUL_CONST_BF16,
    DIV_CONST_BF16,
    ROWWISE_SUM_BF16,
    ROWWISE_MAX_BF16,
    ISEQUAL_BF16,
    MASK_ROW_BF16,
    RETILE_ROW_BF16,
    // Integer metadata conversions used by Shuffle expert/token routing.
    MULTIHOT_TO_U64,
    U64_TO_MULTIHOT,
    MUL_CONST_U64,
    TO_CONST_U64,
    ADD_U64,
    TOPK_MULTIHOT,
    ISEQUAL_U64,
    SUB_U64,
    COLWISE_SUM_BF16,
    LOG_BF16,
    SOFTPLUS_BF16,
    MASK_COL_BF16,
    UNKNOWN_OP
} Opcode deriving (Bits, FShow, Eq);

typedef struct {
    Opcode opc;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    // bf16 immediate for tensor *_CONST_* opcodes; raw unsigned immediate
    // for MUL_CONST_U64 and TO_CONST_U64 metadata operations.
    // TOPK_MULTIHOT:
    //   bit31==0 (multihot):      [17:9]=width, [8:0]=k; bit27 enables mock file ID [26:18].
    //   bit31==1 (serial stream): [30:28]=phys_rank, [17:16]=min_final_st, [15:0]=k;
    //                             bit27 enables mock file ID [26:18] (one u64 hex per line).
    Bit#(32) constant;
} UnaryMapConfig deriving (Bits, FShow, Eq);

typedef struct {
    Opcode opc;
    Vector#(2, UInt#(TLog#(NUM_PORTS))) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    // When set, skip the st/end_token agreement checks and take the output's
    // st/end_token/t_st from input 1 instead of input 0 -- for folds where
    // input 0 is loop-carried state with no meaningful tokens of its own
    // (e.g. a Scan loop's Select feedback).
    Bool tokens_from_input_1;
    // Skip the agreement check while still taking the output's tokens from
    // input 0. The mirror image of `tokens_from_input_1`, for the case where
    // input 0 is the real per-step source and input 1 is a Scan `next` tap
    // whose tokens carry only the loop's per-step structure, not the level
    // structure of the stream that fed the fold. Needed as its own mode
    // because a non-commutative opcode (SUB_BF16) cannot have its operands
    // swapped to put the trusted source at index 1.
    Bool skip_stop_token_check;
} BinaryMapConfig deriving (Bits, FShow, Eq);

typedef struct {
    Opcode opc;
    StopToken rank;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) partial_input_idx;
    UInt#(TLog#(NUM_PORTS)) partial_output_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} AccumulateLogicalTileConfig deriving (Bits, FShow, Eq);

typedef struct {
    Opcode opc;
    StopToken rank;
    Scalar init;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} AccumulateConfig deriving (Bits, FShow, Eq);

typedef union tagged {
    AccumRetileConfig Tag_AccumRetile;
    RowWiseAppendConfig Tag_RowWiseAppend;
    ColWiseAppendConfig Tag_ColWiseAppend;
    TiledRetileStreamifyConfig Tag_RetileStreamify;
    AccumulateLogicalTileConfig Tag_AccumLogicalTile;
    AccumulateConfig Tag_Accum;
    UnaryMapConfig Tag_UnaryMap;
    BinaryMapConfig Tag_BinaryMap;
} ReconfigurableComputeUnitConfig deriving (Bits, FShow, Eq);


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
    BinaryMapConfig Tag_BinaryMap;
    GemmNodeConfig  Tag_GemmNode;
} ReconfigurableMatmulUnitConfig deriving (Bits, FShow, Eq);

typedef enum {
    Retile_SplitRows,
    Retile_SplitCols,
    Retile_AccumRows,
    Retile_AccumCols,
    Retile_Reblock,
    Retile_Unblock
} RetileOpMode deriving (Bits, Eq, FShow);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) data_input_idx;
    UInt#(TLog#(NUM_PORTS)) data_output_idx;
    RetileOpMode            mode;
    UInt#(5)                in_granularity;
    UInt#(5)                out_granularity;
    StopToken               rank;
    UInt#(5)                block_tiles;
    UInt#(16)               repeat_count;
} RetileTransposeConfig deriving (Bits, Eq, FShow);

typedef union tagged {
    BufferizeConfig Tag_Bufferize;
    ShuffleConfig Tag_Shuffle;
    RetileTransposeConfig Tag_RetileTranspose;
} ReconfigurableMemoryUnitConfig deriving (Bits, FShow, Eq);


// Per-mode cfgs
typedef struct { LocalPortID output_idx;
Vector#(8, UInt#(32)) tensor_shape;
Vector#(8, UInt#(32)) out_shape;
Vector#(8, UInt#(32)) stride;
Bool transposed;
Int#(32) file_path_id;
} AR_LinearCfg deriving (Bits, FShow, Eq);
// Emits `count` copies of a config-literal Tile, followed by an end token.
// Used for compile-time metadata such as a Scan trip count without memory
// requests. Select needs one copy per invocation per control context.
`ifndef RTL_FREEZE
typedef struct { LocalPortID output_idx; Tile value; UInt#(16) count; } AR_ConstCfg deriving (Bits, FShow, Eq);
`endif
typedef struct { LocalPortID output_idx; LocalPortID pulse_in_idx; Vector#(8, UInt#(32)) tensor_shape; Vector#(8, UInt#(32)) out_shape; Vector#(8, UInt#(32)) stride; Bool transposed; Int#(32) file_path_id; StopToken trigger_rank;} AR_DynCfg deriving (Bits, FShow, Eq);
// Must expand address (given in logical terms) to physical address here using scale factors
typedef struct { LocalPortID output_idx; LocalPortID addr_in_idx; Bool transposed; Int#(32) base_addr; Int#(32) file_path_id; Int#(32) scale_row; Int#(32) scale_col; } AR_RandCfg deriving (Bits, FShow, Eq);
typedef struct { LocalPortID input_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) file_path_id;} AW_LinearCfg deriving (Bits, FShow, Eq);
typedef struct { LocalPortID input_data_idx; LocalPortID input_addr_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) base_addr; Int#(32) file_path_id; Int#(32) scale_row; Int#(32) scale_col; } AW_RandCfg deriving (Bits, FShow, Eq);
typedef struct { LocalPortID output_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) file_path_id; } SelectGenCfg deriving (Bits, FShow, Eq);
typedef struct { LocalPortID output_idx; Vector#(8, UInt#(32)) tensor_shape; Int#(32) file_path_id; } MetaDataGenCfg deriving (Bits, FShow, Eq);

typedef struct {
    LocalPortID output_idx;
    LocalPortID idx_in_idx;
    LocalPortID len_in_idx;
    Vector#(8, UInt#(32)) tensor_shape;
    Vector#(8, UInt#(32)) out_shape;
    Vector#(8, UInt#(32)) stride;
    Bool transposed;
    Int#(32) file_path_id;
    StopToken trigger_rank;
    UInt#(64) row_offset;
} IndexedRangeReadCfg deriving (Bits, FShow, Eq);

typedef struct {
    LocalPortID idx_in_idx;
    LocalPortID len_in_idx;
    LocalPortID wdata_in_idx;
    UInt#(64) row_offset;
    UInt#(8) repeat_count;
    Int#(32) file_path_id;
    UInt#(32) base_addr_byte;
    UInt#(32) per_head_stride_byte;
} IndexedRangeWriteCfg deriving (Bits, FShow, Eq);


// Addresses and strides are bytes. Zero shape entries are inactive, including
// an all-zero shape (one scalar beat). Dimension 7 advances fastest.
typedef union tagged {
    struct { LocalPortID output_idx; } Read;
    struct { LocalPortID input_idx; } Write;
} AddressStreamDirection deriving (Bits, FShow, Eq);

typedef union tagged {
    void Self;
    struct { LocalPortID input_idx; StopToken trigger_rank; } Pulse;
    struct { LocalPortID input_idx; UInt#(64) scale; } Address;
    // Indexed invocation: scale the trigger payload into an address while
    // preserving its physical/logical stream boundary like Pulse.
    struct { LocalPortID input_idx; UInt#(64) scale; StopToken trigger_rank; } IndexedPulse;
    // Read: seq_len walks at position_stride spacing. last_only selects just
    // max(seq_len-1,0), for cache append writes. Zero seq_len emits no reads.
    struct { LocalPortID idx_in_idx; LocalPortID len_in_idx;
             UInt#(64) row_stride; UInt#(64) position_stride;
             Bool last_only; StopToken trigger_rank; } IndexedRange;
} AddressStreamStart deriving (Bits, FShow, Eq);

typedef struct {
    AddressStreamDirection direction;
    AddressStreamStart start;
    Vector#(8, UInt#(32)) shape;
    Vector#(8, UInt#(64)) stride;
    UInt#(64) base;
    UInt#(32) bits_per_beat;
    // Scalar control metadata carries physical stops, but no tensor stop.
    Bool scalar_metadata;
    Bool transposed;
    Int#(32) file_path_id;
    Maybe#(StopToken) write_advance_rank;
    // 0 = no explicit quota (only avoid off-chip spill; neighbor spill ok); >0 = exact N tiles.
    UInt#(16) prefetch_quota;
    // Invalid = OOO prefetch off; Valid 0 = inherit prefetch_quota policy (uncapped if prefetch_quota == 0); Valid N (N > 0) = exact N-tile OOO cap.
    Maybe#(UInt#(16)) ooo_prefetch_quota;
} AddressStreamCfg deriving (Bits, FShow, Eq);

function AddressStreamCfg defaultAddressStreamCfg();
    return AddressStreamCfg {direction: tagged Read {output_idx: 0},
        start: tagged Self, shape: replicate(0), stride: replicate(0),
        base: 0, bits_per_beat: fromInteger(valueOf(SizeOf#(Tile))),
        scalar_metadata: False, transposed: False, file_path_id: 0,
        write_advance_rank: tagged Invalid,
        prefetch_quota: 0, ooo_prefetch_quota: tagged Valid 0};
endfunction

function Bool addressStreamReads(AddressStreamCfg cfg);
    return case (cfg.direction) matches
        tagged Read .*: True;
        default: False;
    endcase;
endfunction

function Maybe#(Vector#(8, UInt#(64))) addressStreamDenseStride(Vector#(8, UInt#(32)) shape, UInt#(64) bytes);
    Vector#(8, UInt#(64)) strides = replicate(0);
    UInt#(64) s = bytes;
    Bool overflow = False;
    Bool valid = True;
    for (Integer d=7; d>=0; d=d-1) if (shape[d] != 0) begin
        // Every stored stride must be representable. The final product is
        // the total span, not another stored stride; request addresses have
        // their own checked accumulation in the engine.
        valid = valid && !overflow;
        strides[d] = s;
        UInt#(96) next = zeroExtend(s) * zeroExtend(shape[d]);
        overflow = overflow || next > zeroExtend(UInt#(64)'(maxBound));
        s = truncate(next);
    end
    return valid ? tagged Valid strides : tagged Invalid;
endfunction

// The two innermost active axes are physical tiles of one logical tile.
// Retain the full product until the caller has validated the address width.
function UInt#(128) addressStreamLogicalTileBytes(Vector#(8, UInt#(32)) shape);
    UInt#(128) bytes = fromInteger(valueOf(SizeOf#(Tile))/8);
    UInt#(2) axes = 0;
    for (Integer d=7; d>=0; d=d-1) if (shape[d] != 0 && axes < 2) begin
        bytes = bytes * zeroExtend(shape[d]); axes = axes+1;
    end
    return bytes;
endfunction

`ifdef DAM_PHASED_CONFIG
typedef struct { Bit#(8) phase; AddressStreamCfg stream; } PhasedAddressStreamCfg deriving (Bits, Eq, FShow);
`endif
typedef union tagged {
    AR_LinearCfg    Tag_AR_Linear;
    AR_DynCfg       Tag_AR_Dynamic;
    AR_RandCfg      Tag_AR_Random;
    AW_LinearCfg    Tag_AW_Linear;
    AW_RandCfg      Tag_AW_Random;
    SelectGenCfg    Tag_SelectGen;
    MetaDataGenCfg  Tag_MetaDataGen;
    IndexedRangeReadCfg       Tag_IndexedRangeRead;
    IndexedRangeWriteCfg      Tag_IndexedRangeWrite;
`ifndef RTL_FREEZE
    AR_ConstCfg     Tag_AR_Const;
`endif
    AddressStreamCfg Tag_AddressStream;
`ifdef DAM_PHASED_CONFIG
    PhasedAddressStreamCfg Tag_PhasedAddressStream;
`endif
} ReconfigurableIOUnitConfig deriving (Bits, FShow, Eq);

// Legacy reader strides count physical beats; random bases and explicit
// *_byte fields are bytes. KV row/position offsets count logical tiles.
// Ragged flags retain the default [1..64]
// table; callers must preload ragged_extents for a legacy ragged_file_path_id.
// Invalid is reserved for AR_Const and invalid legacy dimensions/counts or
// unrepresentable byte offsets. Callers must reject failed normalization.
function Maybe#(AddressStreamCfg) normalizeAddressStreamCfg(ReconfigurableIOUnitConfig oldCfg);
    AddressStreamCfg c = defaultAddressStreamCfg();
    Bool supported = True;
    UInt#(64) bytes = fromInteger(valueOf(SizeOf#(Tile))/8);
    case (oldCfg) matches
        tagged Tag_AddressStream .x: c = x;
`ifdef DAM_PHASED_CONFIG
        tagged Tag_PhasedAddressStream .p: c = p.stream;
`endif
        tagged Tag_AR_Linear .x: begin
            c.direction = tagged Read {output_idx: x.output_idx}; c.shape = x.out_shape;
            for (Integer d=0; d<8; d=d+1) begin
                c.stride[d] = zeroExtend(x.stride[d])*bytes;
            end
            c.transposed = x.transposed; c.file_path_id = x.file_path_id;
        end
        tagged Tag_AR_Dynamic .x: begin
            c.direction = tagged Read {output_idx: x.output_idx}; c.shape = x.out_shape;
            c.start = tagged Pulse {input_idx: x.pulse_in_idx, trigger_rank: x.trigger_rank};
            for (Integer d=0; d<8; d=d+1) c.stride[d] = zeroExtend(x.stride[d])*bytes;
            c.transposed = x.transposed; c.file_path_id = x.file_path_id;
        end
        tagged Tag_AW_Linear .x: begin
            c.direction = tagged Write {input_idx: x.input_idx}; c.shape = x.tensor_shape;
            let strides = addressStreamDenseStride(c.shape, bytes);
            supported = isValid(strides); c.stride = fromMaybe(replicate(0),strides); c.file_path_id = x.file_path_id;
        end
        tagged Tag_SelectGen .x: begin
            c.direction = tagged Read {output_idx: x.output_idx}; c.shape = x.tensor_shape;
            c.bits_per_beat = 128; c.scalar_metadata = True;
            let strides = addressStreamDenseStride(c.shape, 16);
            supported = isValid(strides); c.stride = fromMaybe(replicate(0),strides); c.file_path_id = x.file_path_id;
        end
        tagged Tag_MetaDataGen .x: begin
            c.direction = tagged Read {output_idx: x.output_idx};
            // Verified legacy metadata walks a flat table and stamps 2/3,
            // independently of the input shape's rank. Generic AddressStream
            // metadata retains its explicitly supplied shape instead.
            UInt#(32) entries = 1;
            Bool overflow = False;
            for (Integer d=0; d<8; d=d+1) if (x.tensor_shape[d] != 0) begin
                UInt#(64) next = zeroExtend(entries)*zeroExtend(x.tensor_shape[d]);
                overflow = overflow || next > zeroExtend(UInt#(32)'(maxBound));
                entries = truncate(next);
            end
            c.shape = replicate(0); c.shape[5] = entries; c.shape[6] = 1; c.shape[7] = 1;
            c.bits_per_beat = 32; c.scalar_metadata = True;
            let strides = addressStreamDenseStride(c.shape, 4);
            supported = !overflow && isValid(strides); c.stride = fromMaybe(replicate(0),strides); c.file_path_id = x.file_path_id;
        end
        tagged Tag_AR_Random .x: begin
            c.direction = tagged Read {output_idx: x.output_idx};
            UInt#(32) rows = unpack(pack(x.scale_row)); UInt#(32) cols = unpack(pack(x.scale_col));
            c.shape[6] = rows; c.shape[7] = cols;
            c.stride[6] = zeroExtend(cols)*bytes; c.stride[7] = bytes;
            UInt#(128) blockBytes = zeroExtend(rows)*zeroExtend(cols)*zeroExtend(bytes);
            c.start = tagged Address {input_idx: x.addr_in_idx, scale: truncate(blockBytes)};
            c.base = zeroExtend(unpack(pack(x.base_addr)));
            if (x.transposed) begin c.stride[6] = bytes; c.stride[7] = zeroExtend(cols)*bytes; end
            c.file_path_id = x.file_path_id;
            supported = x.scale_row > 0 && x.scale_col > 0 && blockBytes <= zeroExtend(UInt#(64)'(maxBound));
        end
        tagged Tag_AW_Random .x: begin
            c.direction = tagged Write {input_idx: x.input_data_idx};
            UInt#(32) rows = unpack(pack(x.scale_row)); UInt#(32) cols = unpack(pack(x.scale_col));
            c.shape[6] = rows; c.shape[7] = cols;
            c.stride[6] = zeroExtend(cols)*bytes; c.stride[7] = bytes;
            UInt#(128) blockBytes = zeroExtend(rows)*zeroExtend(cols)*zeroExtend(bytes);
            c.start = tagged Address {input_idx: x.input_addr_idx, scale: truncate(blockBytes)};
            c.base = zeroExtend(unpack(pack(x.base_addr))); c.file_path_id = x.file_path_id;
            supported = x.scale_row > 0 && x.scale_col > 0 && blockBytes <= zeroExtend(UInt#(64)'(maxBound));
        end
        tagged Tag_IndexedRangeRead .x: begin
            c.direction = tagged Read {output_idx: x.output_idx}; c.shape = x.out_shape;
            for (Integer d=0; d<8; d=d+1) c.stride[d] = zeroExtend(x.stride[d])*bytes;
            UInt#(128) logicalBytes = addressStreamLogicalTileBytes(x.out_shape);
            UInt#(192) rowBytes = zeroExtend(x.row_offset)*zeroExtend(logicalBytes);
            supported = logicalBytes <= zeroExtend(UInt#(64)'(maxBound)) && rowBytes <= zeroExtend(UInt#(64)'(maxBound));
            c.start = tagged IndexedRange {idx_in_idx: x.idx_in_idx, len_in_idx: x.len_in_idx,
                row_stride: truncate(rowBytes), position_stride: truncate(logicalBytes), last_only: False, trigger_rank: x.trigger_rank};
            c.transposed = x.transposed; c.file_path_id = x.file_path_id;
        end
        tagged Tag_IndexedRangeWrite .x: begin
            // Legacy config omits physical tile shape: row/position spacing
            // assumes ONE physical beat per logical tile. Multi-beat heads
            // still advance on st>=2 with contiguous beat offsets. Exact
            // cache layouts must use Tag_AddressStream from the compiler.
            c.direction = tagged Write {input_idx: x.wdata_in_idx};
            c.shape[7] = zeroExtend(x.repeat_count); c.stride[7] = zeroExtend(x.per_head_stride_byte);
            c.write_advance_rank = tagged Valid 2;
            c.base = zeroExtend(x.base_addr_byte); c.file_path_id = x.file_path_id;
            UInt#(128) rowBytes = zeroExtend(x.row_offset)*zeroExtend(bytes);
            c.start = tagged IndexedRange {idx_in_idx: x.idx_in_idx, len_in_idx: x.len_in_idx,
                row_stride: truncate(rowBytes), position_stride: bytes, last_only: True, trigger_rank: 0};
            supported = x.repeat_count != 0 && rowBytes <= zeroExtend(UInt#(64)'(maxBound));
        end
        default: supported = False;
    endcase
    return supported ? tagged Valid c : tagged Invalid;
endfunction

typedef enum {
    Linear_To_Blocked,
    Blocked_To_Linear
} ParallelMode deriving (Bits, Eq, FShow);

typedef struct {
    UInt#(16)     n;
    UInt#(16)     m;
    UInt#(16)     rows_per_mgroup;   // = rows/m, pre-computed by compiler
    UInt#(16)     cols_per_chunk;    // = cols/n, pre-computed by compiler
    ParallelMode mode;
} ParallelConfig deriving (Bits, Eq, FShow);

typedef struct {
    UInt#(16) count;
    StopToken rank;
    Bool      promotes;
} RepeatConfig deriving (Bits, Eq, FShow);

typedef struct {
    UInt#(TLog#(NUM_PORTS))  data_input_idx;
    StopToken rank;
    // storage_limit counts whole live streams. A stream reserves on its first
    // stored tile and keeps its slot through its stop, so it is never
    // capacity-stalled mid-stream. Ordinary streams return the slot at their
    // final deallocating storage read, never at reference acceptance, so
    // equal-length streams of N tiles retain at most storage_limit * N tiles
    // in storage plus up to one set of read-out tail in the PMU output buffer.
    // Parallel (retile) units have a fixed length, so they are admitted only
    // when a whole unit fits and return tiles as final-pass reads leave
    // storage. They use at most one unit beyond their atomic group, which
    // already overlaps store and read fully. Parallel accumulation releases
    // at matrix retirement.
    // Passthrough and external-loop accumulation (repeat count 0) ignore
    // storage_limit: their output may be retained arbitrarily long.
    // Eligible short pools retain max(storage_limit, bounded pipeline allowance).
    // Transport FIFOs, empty allocations, hosted pages and frees in transit are
    // separate resources; this is not a bound on physical allocator occupancy.
    UInt#(32) storage_limit;
    UInt#(16) size_hint;
    Maybe#(UInt#(TLog#(NUM_PORTS))) token_output_idx;
    Maybe#(UInt#(TLog#(NUM_PORTS))) token_input_idx;
    UInt#(TLog#(NUM_PORTS))  data_output_idx;
    Maybe#(UInt#(8)) evict_priority;
    Maybe#(StopToken) accum_rank;
    RepeatConfig repeat_cfg;
    Maybe#(ParallelConfig) parallel;
    // t_st (logical tile stop) behavior, mirroring dfsim BufferNode flags.
    Bool accum_reduces_t_st_level;
    Bool token_promotes_t_st_level;
    // Passthrough (cut-through streaming) mode: the bufferize forwards data to its
    // target as fast as the output accepts, using the unbounded spill hierarchy only
    // as overflow so it never backpressures its producer (credit-less cross-chip use).
    // storage_limit is ignored except the opt-in encoding 0x8000_NNNN:
    // NNNN (1..65535) caps stored tiles, refunding on data drain. Without 0x8000_NNNN
    // (and prefetch_quota == 0), IO prefetching scales unboundedly across physical local + neighbor SRAM.
    // Original stop levels are preserved;
    // repeat/parallel/accum transforms are disabled in this mode.
    // See CrossChipCompilerRequirements.md.
    Bool passthrough;
} BufferizeConfig deriving (Bits, FShow, Eq);

// Source compatibility for previously emitted PackedConfigs with numeric lanes.
// New codegen emits explicit Valid/Invalid. No integer means "absent".
instance Literal#(Maybe#(UInt#(TLog#(NUM_PORTS))));
    function Maybe#(UInt#(TLog#(NUM_PORTS))) fromInteger(Integer lane);
        return tagged Valid fromInteger(lane);
    endfunction
    function Bool inLiteralRange(Maybe#(UInt#(TLog#(NUM_PORTS))) unused, Integer lane);
        return lane >= 0 && lane < 2 ** valueOf(TLog#(NUM_PORTS));
    endfunction
endinstance

// Shuffle consumes global multihot masks and emits a local one-hot mask per bucket.
// Local bucket b represents global index index_offset + b. Global indices outside
// [index_offset, index_offset + 128) are ignored; remaining mask bits must fit
// num_buckets. A zero local mask drops its item. rank includes physical tile
// dimensions; logical_rank is the original rank before downtiling.
typedef struct {
    UInt#(TLog#(NUM_PORTS)) data_input_idx;
    UInt#(TLog#(NUM_PORTS)) index_input_idx;
    UInt#(TLog#(NUM_PORTS)) data_output_idx;
    UInt#(TLog#(NUM_PORTS)) index_output_idx;
    UInt#(8) num_buckets;
    StopToken rank;
    StopToken logical_rank;
    ShuffleOffset index_offset;
    Maybe#(UInt#(8)) evict_priority;
} ShuffleConfig deriving (Bits, FShow, Eq);

// Blocking bufferize (GH issue #8): a bufferize configured with the maximum
// representable rank (maxBound of the StopToken field) buffers the ENTIRE
// input stream as a single chunk -- ignoring all stop-token boundaries; tiles
// keep their natural stop levels through the buffer -- and releases it only
// when the data-input end token arrives, i.e. bufferize(r=inf) semantics.
// Plain bufferize only: not supported in combination with
// accum/parallel/repeat/passthrough.
function Bool isReleaseOnEndTokenRank(StopToken r) = (r == maxBound);

// Freeze rejects arithmetic for which no implementation is delivered.
function Bool supportedCUBinaryOpcode(Opcode op);
 return op == ADD_BF16 || op == SUB_BF16 || op == MUL_BF16 || op == DIV_BF16 || op == ADD_U64 || op == SUB_U64 || op == ISEQUAL_U64;
endfunction
function Bool supportedCUUnaryOpcode(Opcode op);
 return op == ROWWISE_SUM_BF16 || op == COLWISE_SUM_BF16 || op == ID || op == MULTIHOT_TO_U64 || op == U64_TO_MULTIHOT || op == MUL_CONST_U64 || op == TO_CONST_U64;
endfunction
function Bool supportedCUConfig(Maybe#(ReconfigurableComputeUnitConfig) cfg);
 case (cfg) matches
  tagged Valid (tagged Tag_UnaryMap .v): return supportedCUUnaryOpcode(v.opc);
  tagged Valid (tagged Tag_BinaryMap .v): return supportedCUBinaryOpcode(v.opc);
  // Accum is a first-input fold; its legacy init field is not applied.
  tagged Valid (tagged Tag_Accum .v): return supportedCUBinaryOpcode(v.opc) && v.init == 0;
  tagged Valid (tagged Tag_AccumLogicalTile .v): return supportedCUBinaryOpcode(v.opc);
  default: return True;
 endcase
endfunction
function Bool supportedMMUConfig(Maybe#(ReconfigurableMatmulUnitConfig) cfg);
 case (cfg) matches
  tagged Invalid: return True;
  tagged Valid (tagged Tag_BinaryMap .v): return v.opc == MATMUL_BF16 || v.opc == MATMUL_T_BF16;
  default: return False;
 endcase
endfunction
