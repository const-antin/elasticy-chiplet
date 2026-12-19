#define TILE_SIZE_C   16
`ifndef PMU_SETS
`define PMU_SETS 128
`endif
#define SETS_C        `PMU_SETS
#define FRPS_C        8
`ifndef SIM_SCALAR_BITS
`define SIM_SCALAR_BITS 4
`endif
#define SCALAR_C `SIM_SCALAR_BITS
#define STOP_TOKEN_C  4
#define OFFCHIP_FRPS_C  8
#define OFFCHIP_SETS_C  1024
`ifndef PMU_BFS_DEPTH
`define PMU_BFS_DEPTH 2
`endif
#define BFS_DEPTH_C     `PMU_BFS_DEPTH
#define OFFCHIP_LATENCY_C  4
`ifdef NODE_LAYOUT
// A design's tile map, compiled per node class (see designs/README.md).
// NodeLayout imports nothing, so importing it here introduces no cycle.
import NodeLayout::*;
`endif

// Local descriptor buffering, independent of fabric size and link tables.
// One compact entry holds a reference, shuffle selector or End, not tile data.
`ifndef PMU_TOKEN_LOOKAHEAD
`define PMU_TOKEN_LOOKAHEAD 64
`endif
typedef `PMU_TOKEN_LOOKAHEAD PMU_TOKEN_LOOKAHEAD_DEPTH;

typedef TILE_SIZE_C TILE_SIZE;
typedef FRPS_C FRAMES_PER_SET;
typedef SETS_C SETS;
`ifdef CHIPLET_SYSTEM
`ifndef CHIPLET_GRID_N
`define CHIPLET_GRID_N 1
`endif
typedef `CHIPLET_GRID_N GRID_N;
`else
typedef 4 GRID_N;
`endif
`ifdef NODE_LAYOUT
// This node's slice of the chip-wide PMU neighbour mesh. An interior node owns
// a sub-rectangle of it, which GRID_N cannot express.
typedef LAYOUT_NUM_PMUS_X NUM_PMUS_X;
typedef LAYOUT_NUM_PMUS_Y NUM_PMUS_Y;
`else
typedef GRID_N NUM_PMUS_X;
typedef TAdd#(TMul#(2, GRID_N), 1) NUM_PMUS_Y;
`endif

// Spill mesh coordinates are separate from standalone PMU resource counts.
// NEIGHBOR_* is this build's grid; CHIP_NEIGHBOR_* the chip-wide grid that
// PMU coordinates address. They differ when DAM nodes split one chip.
`ifdef NODE_LAYOUT
typedef LAYOUT_NEIGHBOR_WIDTH NEIGHBOR_WIDTH;
typedef LAYOUT_NEIGHBOR_HEIGHT NEIGHBOR_HEIGHT;
typedef LAYOUT_CHIP_NEIGHBOR_WIDTH CHIP_NEIGHBOR_WIDTH;
typedef LAYOUT_CHIP_NEIGHBOR_HEIGHT CHIP_NEIGHBOR_HEIGHT;
`else
// One 3x2 cell per PMU column: A B P0 / C P1 . (see designs/neighbor_topology.py).
typedef TMul#(3, NUM_PMUS_X) NEIGHBOR_WIDTH;
typedef NUM_PMUS_Y NEIGHBOR_HEIGHT;
typedef NEIGHBOR_WIDTH CHIP_NEIGHBOR_WIDTH;
typedef NEIGHBOR_HEIGHT CHIP_NEIGHBOR_HEIGHT;
`endif

// Multi-chip arrangement: a CHIPS_X x CHIPS_Y grid of ModernHeteroSystem tiles.
// Each tile keeps the per-chip GRID_N layout; tiles are offset into one large
// absolute coordinate grid (see mkMultiChipSystem).
`ifdef CHIPLET_SYSTEM
`ifndef CHIPLET_GRID_X
`define CHIPLET_GRID_X 2
`endif
`ifndef CHIPLET_GRID_Y
`define CHIPLET_GRID_Y 2
`endif
typedef `CHIPLET_GRID_X CHIPS_X;
typedef `CHIPLET_GRID_Y CHIPS_Y;
`else
typedef 1 CHIPS_X;
typedef 1 CHIPS_Y;
`endif
typedef TMul#(CHIPS_X, CHIPS_Y) NUM_CHIPS;

typedef Int#(SCALAR_C) Scalar;
typedef UInt#(STOP_TOKEN_C) StopToken;
// Logical tile stop token (t_st): closes logical-tile levels, unaffected by
// physical churn (downtiling, scatter, lane merges). Same width as StopToken.
typedef UInt#(STOP_TOKEN_C) TileSt;

typedef 256 ReconfigFragmentBits;

typedef TMul#(TILE_SIZE, TILE_SIZE) TILE_SIZE_SQUARE;
typedef Bit#(TMul#(TILE_SIZE, TMul#(TILE_SIZE, SizeOf#(Scalar)))) Tile;
// Shuffle subtracts this many positions from every incoming expert index, so a
// single PMU's 128 buckets can cover one slice of a larger global expert count.
// The index tile carries the global multihot mask, so the largest usable offset
// is one bit short of the tile width.
typedef UInt#(TLog#(SizeOf#(Tile))) ShuffleOffset;
typedef Bit#(128) Selector;

typedef 128 NUM_PCU_INSTRUCTIONS;
typedef 128 NUM_PMU_INSTRUCTIONS;

// Parallel fields/counts are 16 bits; physical cursor tables hold 256 heads.
// Relative to the 128-head main layout this adds 512 VPStorageLoc metadata
// registers per ordinary PMU (four tables), with unchanged payload storage.
typedef 256 MAX_PARALLEL_HEADS;

typedef 1 NUM_SCALAR_PCUS_X;
typedef 1 NUM_SCALAR_PCUS_Y; 

typedef 1 NUM_IO_X; 
typedef 1 NUM_IO_Y; 

typedef 1 NUM_MMUS_X; 
typedef 1 NUM_MMUS_Y; 

typedef 1 NUM_META_X;
typedef 1 NUM_META_Y;

typedef 4 NUM_INPUTS_PER_STAGE;
typedef 4 NUM_OUTPUTS_PER_STAGE;
typedef 4 NUM_INPUTS_PER_PMU;
typedef 4 NUM_OUTPUTS_PER_PMU;

typedef 4 NUM_SYSTEM_OUTPUTS;
typedef 4 NUM_SYSTEM_INPUTS;

/// PCU Configuration
typedef 4 NUM_INPUTS_PER_PCU;
typedef 4 NUM_OUTPUTS_PER_PCU;

typedef TMax#(NUM_INPUTS_PER_PCU, TMax#(NUM_OUTPUTS_PER_PCU, TMax#(NUM_INPUTS_PER_PMU, NUM_OUTPUTS_PER_PMU))) NUM_PORTS;

typedef 4 NUM_STAGES;


typedef TMax#(1, TLog#(FRAMES_PER_SET)) FRAMES_PER_SET_LOG;
typedef UInt#(FRAMES_PER_SET_LOG) FRAME_INDEX;
typedef UInt#(16) StorageFrame;
typedef TLog#(SETS) SETS_LOG;
typedef UInt#(SETS_LOG) SET_INDEX;
typedef TMul#(FRAMES_PER_SET, SETS) MAX_ENTRIES;
// Logical FIFO page leases only; payload remains in existing PMU SRAMs.
// Power-of-two slots permit circular indexing. This does not allocate tiles.
`ifndef PMU_FIFO_PAGE_SLOTS
`define PMU_FIFO_PAGE_SLOTS 1024
`endif
typedef `PMU_FIFO_PAGE_SLOTS FIFO_PAGE_SLOTS;
typedef TMul#(FIFO_PAGE_SLOTS, FRAMES_PER_SET) FIFO_MAX_ENTRIES;
typedef Bit#(TLog#(MAX_ENTRIES)) TokID;

// The ramulator context does not return requests in order. Therefore, we need a reorder buffer
// 

typedef 4096 RAMULATOR_BITS_PER_REQUEST; // Assuming 8 stacks, HBM2, DDR and Burst-Size 2
typedef 64 RAMULATOR_REORDER_WINDOW_SIZE;
typedef 0 RAMULATOR_PRINT_BUBBLES; // 0: no printing, 1: print bubbles

typedef 1 PRINT_DEBUG_OPERATION; // 0: no printing, 1: print debug operation
typedef 1 PRINT_ENQUEUE; // 0: dont print every enqueue, 1: print every enqueue of each operation

typedef 1 USE_RAMULATOR;

// Endpoint addressing is wider for the dedicated 12-stream communication PSG.
// Operator-local selectors and ordinary PSG interfaces remain four lanes.
typedef 12 COMM_PORTS;
typedef UInt#(TLog#(NUM_PORTS)) LocalPortID;
`ifdef HYBRID_HIERARCHICAL
typedef UInt#(4) PortID;
typedef 12 MaxEndpointPorts;
`else
typedef UInt#(TLog#(NUM_PORTS)) PortID;
typedef NUM_PORTS MaxEndpointPorts;
`endif

typedef enum {
    ComputeType_IO, 
    ComputeType_PMU, 
    ComputeType_MMU, 
    ComputeType_CU,
    ComputeType_MU,
    ComputeType_Stats,
    ComputeType_COMM
} ComputeType deriving (Bits, Eq, FShow);

// StreamID 
typedef struct {
    UInt#(16) id;
    ComputeType compute_type;
} StreamID deriving (Bits, FShow, Eq);


typedef struct {
    StreamID instruction_idx;
    PortID port_idx;
} Instruction_Ptr deriving (Bits, FShow, Eq);

typedef struct {
    StreamID sid;
    PortID pid;
} GlobalPortID deriving (Bits, Eq, FShow);

typedef UInt#(TMax#(1, TLog#(TMax#(NEIGHBOR_WIDTH, NEIGHBOR_HEIGHT)))) CoordType;

typedef struct {
    CoordType x;
    CoordType y;
} Coords deriving(Bits, Eq, FShow);

// IO
typedef struct {
    Int#(TAdd#(TLog#(SETS), 1)) set;
    // Bool is_off_chip;
    StorageFrame frame;
    Coords coords;
} StorageAddr deriving(Bits, Eq, FShow);

// Interconnect Parameters (must cover grid-derived coordinates; see ModernHeteroSystem layout)
// Widened to give headroom for multi-chip absolute coordinates (CHIPS_X/CHIPS_Y tiles
// offset into one grid): a coordinate may be as large as CHIPS_* * (per-chip extent).
// Retain six-bit locations for existing small builds, and derive wider
// locations for larger chiplet fabrics. This does not size local link tables.
`ifdef NODE_LAYOUT
typedef TMax#(64, LAYOUT_GLOBAL_IC_WIDTH) IC_MAX_WIDTH;
typedef TMax#(64, LAYOUT_GLOBAL_IC_HEIGHT) IC_MAX_HEIGHT;
`else
typedef TMax#(64, TMul#(CHIPS_X, TAdd#(TMul#(2, GRID_N), 1))) IC_MAX_WIDTH;
typedef TMax#(64, TMul#(CHIPS_Y, TAdd#(TMul#(2, GRID_N), 2))) IC_MAX_HEIGHT;
`endif

typedef UInt#(TLog#(IC_MAX_WIDTH)) XLoc;
typedef UInt#(TLog#(IC_MAX_HEIGHT)) YLoc;

typedef struct {
    XLoc x;
    YLoc y;
} Location deriving (Bits, Eq, FShow);

// A connection target: the destination GlobalPortID plus its physical location.
// The location is filled in at compile time so the scheduler no longer needs to
// store a sid->location table.
typedef struct {
    GlobalPortID gpid;
    Location location;
} TargetLoc deriving (Bits, Eq, FShow);

`ifdef CHIPLET_SYSTEM
`ifndef CHIPLET_STREAM_SLOTS
// Per-resource configuration slots for temporally folded phases.
`define CHIPLET_STREAM_SLOTS 16
`endif
typedef `CHIPLET_STREAM_SLOTS MAX_STREAM_IDS_PER_TYPE;
`else
typedef 105 MAX_STREAM_IDS_PER_TYPE;
`endif

typedef OFFCHIP_FRPS_C    OFFCHIP_FRPS;
typedef OFFCHIP_SETS_C    OFFCHIP_SETS;
typedef BFS_DEPTH_C       BFS_DEPTH;
typedef OFFCHIP_LATENCY_C OFFCHIP_LATENCY;

typedef Bit#(1) EndToken;
