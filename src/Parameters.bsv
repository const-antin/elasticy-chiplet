package Parameters;

typedef 128 NUM_PCU_INSTRUCTIONS;
typedef 128 NUM_PMU_INSTRUCTIONS;
typedef 1 NUM_PCUS;
typedef 1 NUM_PMUS; // This is side of a square -> really NUM_PMUS^2 = NUM_PMUS

typedef 2 NUM_INPUTS_PER_STAGE;
typedef 2 NUM_OUTPUTS_PER_STAGE;
typedef 2 NUM_INPUTS_PER_PMU;
typedef 2 NUM_OUTPUTS_PER_PMU;

typedef 4 NUM_SYSTEM_OUTPUTS;
typedef 4 NUM_SYSTEM_INPUTS;

/// PCU Configuration
typedef 4 NUM_INPUTS_PER_PCU;
typedef 4 NUM_OUTPUTS_PER_PCU;

typedef TAdd#(TAdd#(TMul#(NUM_PCUS, NUM_OUTPUTS_PER_PCU), TMul#(NUM_PMUS, NUM_OUTPUTS_PER_PMU)), NUM_SYSTEM_INPUTS) NUM_CONNECTIONS_INTO_INTERCONNECT;
typedef TAdd#(TAdd#(TMul#(NUM_PCUS, NUM_INPUTS_PER_PCU), TMul#(NUM_PMUS, NUM_INPUTS_PER_PMU)), NUM_SYSTEM_OUTPUTS) NUM_CONNECTIONS_OUT_OF_INTERCONNECT;

typedef TMax#(NUM_INPUTS_PER_PCU, TMax#(NUM_OUTPUTS_PER_PCU, TMax#(NUM_INPUTS_PER_PMU, NUM_OUTPUTS_PER_PMU))) NUM_PORTS;

typedef 4 NUM_STAGES;

typedef 2 FRAMES_PER_SET;
typedef TMax#(1, TLog#(FRAMES_PER_SET)) FRAMES_PER_SET_LOG;
typedef UInt#(FRAMES_PER_SET_LOG) FRAME_INDEX;
typedef 4 SETS;
typedef TLog#(SETS) SETS_LOG;
typedef UInt#(SETS_LOG) SET_INDEX;
typedef TMul#(FRAMES_PER_SET, SETS) MAX_ENTRIES;
typedef Bit#(TLog#(MAX_ENTRIES)) TokID;

// The ramulator context does not return requests in order. Therefore, we need a reorder buffer
// 

typedef 4096 RAMULATOR_BITS_PER_REQUEST; // Assuming 8 stacks, HBM2, DDR and Burst-Size 2
typedef 64 RAMULATOR_REORDER_WINDOW_SIZE;
typedef 0 RAMULATOR_PRINT_BUBBLES; // 0: no printing, 1: print bubbles

typedef 1 PRINT_DEBUG_OPERATION; // 0: no printing, 1: print debug operation
typedef 1 PRINT_ENQUEUE; // 0: dont print every enqueue, 1: print every enqueue of each operation

typedef 1 USE_RAMULATOR;

endpackage
