package Reconfigurable_Any;
import Parameters::*;
import Vector::*;
import Configs::*;

// Centralized configuration structs for all reconfigurable groups
typedef struct {
    Maybe#(ReconfigurableIOUnitConfig) io1;
    Maybe#(ReconfigurableMetaUnitConfig) mu1;
    Maybe#(ReconfigurableMetaUnitConfig) mu2;
    Maybe#(ReconfigurableMetaUnitConfig) mu3;
    StreamID id;
    Bool ready;
    Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets;
} ReconfigurableIO_3META_Config deriving (Bits, FShow, Eq);

typedef struct {
    Maybe#(ReconfigurableMetaUnitConfig) mu1;
    Maybe#(ReconfigurableMetaUnitConfig) mu2;
    Maybe#(ReconfigurableMetaUnitConfig) mu3;
    StreamID id;
    Bool ready;
    Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets;
} ReconfigurableMETA_CHAIN_3_Config deriving (Bits, FShow, Eq);

typedef struct {
    Maybe#(ReconfigurableMemoryUnitConfig) pmu1;
    Maybe#(ReconfigurableMetaUnitConfig) mu1;
    Maybe#(ReconfigurableMetaUnitConfig) mu2;
    Maybe#(ReconfigurableMetaUnitConfig) mu3;
    Maybe#(ReconfigurableComputeUnitConfig) cu1;
    StreamID id;
    Bool ready;
    Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets;
} ReconfigurablePMU_3META_COMPUTE_Config deriving (Bits, FShow, Eq);

typedef struct {
    Maybe#(ReconfigurableMatmulUnitConfig) mmu1;
    Maybe#(ReconfigurableComputeUnitConfig) cu1;
    StreamID id;
    Bool ready;
    Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets;
} ReconfigurableMATMUL_0PRE_0POST_Config deriving (Bits, FShow, Eq);

typedef struct {
    Maybe#(ReconfigurableComputeUnitConfig) cu1;
    Maybe#(ReconfigurableComputeUnitConfig) cu2;
    StreamID id;
    Bool ready;
    Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets;
} ReconfigurableCOMPUTE_DIRECT_Config deriving (Bits, FShow, Eq);

// Centralized state structs for all reconfigurable groups
typedef struct {
    Maybe#(ReconfigurableIOUnitState) io1;
    Maybe#(ReconfigurableMetaUnitState) mu1;
    Maybe#(ReconfigurableMetaUnitState) mu2;
    Maybe#(ReconfigurableMetaUnitState) mu3;
} ReconfigurableIO_3META_State deriving (Bits, FShow, Eq);

typedef struct {
    Maybe#(ReconfigurableMetaUnitState) mu1;
    Maybe#(ReconfigurableMetaUnitState) mu2;
    Maybe#(ReconfigurableMetaUnitState) mu3;
} ReconfigurableMETA_CHAIN_3_State deriving (Bits, FShow, Eq);

typedef struct {
    Maybe#(ReconfigurableMemoryUnitState) pmu1;
    Maybe#(ReconfigurableMetaUnitState) mu1;
    Maybe#(ReconfigurableMetaUnitState) mu2;
    Maybe#(ReconfigurableMetaUnitState) mu3;
    Maybe#(ReconfigurableComputeUnitState) cu1;
} ReconfigurablePMU_3META_COMPUTE_State deriving (Bits, FShow, Eq);

typedef struct {
    Maybe#(ReconfigurableMatmulUnitState) mmu1;
    Maybe#(ReconfigurableComputeUnitState) cu1;
} ReconfigurableMATMUL_0PRE_0POST_State deriving (Bits, FShow, Eq);

typedef struct {
    Maybe#(ReconfigurableComputeUnitState) cu1;
    Maybe#(ReconfigurableComputeUnitState) cu2;
} ReconfigurableCOMPUTE_DIRECT_State deriving (Bits, FShow, Eq);

typedef union tagged {
  ReconfigurableIO_3META_Config Tag_IO_3META;
  ReconfigurableMETA_CHAIN_3_Config Tag_META_CHAIN_3;
  ReconfigurablePMU_3META_COMPUTE_Config Tag_PMU_3META_COMPUTE;
  ReconfigurableMATMUL_0PRE_0POST_Config Tag_MATMUL_0PRE_0POST;
  ReconfigurableCOMPUTE_DIRECT_Config Tag_COMPUTE_DIRECT;
} AnyGroupConfig deriving (Bits, FShow, Eq);

typedef union tagged {
  ReconfigurableIO_3META_State Tag_IO_3META;
  ReconfigurableMETA_CHAIN_3_State Tag_META_CHAIN_3;
  ReconfigurablePMU_3META_COMPUTE_State Tag_PMU_3META_COMPUTE;
  ReconfigurableMATMUL_0PRE_0POST_State Tag_MATMUL_0PRE_0POST;
  ReconfigurableCOMPUTE_DIRECT_State Tag_COMPUTE_DIRECT;
} AnyGroupState deriving (Bits, FShow, Eq);

instance HasStreamID#(AnyGroupConfig);
    function StreamID getStreamID(AnyGroupConfig x);
        case (x) matches
            tagged Tag_IO_3META .cfg: return cfg.id;
            tagged Tag_META_CHAIN_3 .cfg: return cfg.id;
            tagged Tag_PMU_3META_COMPUTE .cfg: return cfg.id;
            tagged Tag_MATMUL_0PRE_0POST .cfg: return cfg.id;
            tagged Tag_COMPUTE_DIRECT .cfg: return cfg.id;
        endcase
    endfunction
endinstance
endpackage