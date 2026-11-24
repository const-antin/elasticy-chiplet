package Reconfigurable_Any;
import Parameters::*;
import Vector::*;
import Configs::*;

`ifdef PMU_SCAN
// Fifteen fixed stages, four lanes, external one-tile recurrence feedback.
// Same Memory capacity; eight Meta and six Compute units.
typedef struct {
    Maybe#(ReconfigurableMetaUnitConfig) mu4;
    Maybe#(ReconfigurableMetaUnitConfig) mu5;
    Maybe#(ReconfigurableMetaUnitConfig) mu6;
    Maybe#(ReconfigurableMetaUnitConfig) mu7;
    Maybe#(ReconfigurableMetaUnitConfig) mu8;
    Maybe#(ReconfigurableComputeUnitConfig) cu2;
    Maybe#(ReconfigurableComputeUnitConfig) cu3;
    Maybe#(ReconfigurableComputeUnitConfig) cu4;
    Maybe#(ReconfigurableComputeUnitConfig) cu5;
    Maybe#(ReconfigurableComputeUnitConfig) cu6;
} ScanPMUConfig deriving(Bits,FShow,Eq);
`endif
// Centralized configuration structs for all reconfigurable groups
typedef struct {
    Maybe#(ReconfigurableIOUnitConfig) io1;
    Maybe#(ReconfigurableMetaUnitConfig) mu1;
    Maybe#(ReconfigurableMetaUnitConfig) mu2;
    Maybe#(ReconfigurableMetaUnitConfig) mu3;
    StreamID id;
    Bool ready;
    Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets;
    Maybe#(Location) placement;
    OrderIndex order_index;
} ReconfigurableIO_3META_Config deriving (Bits, FShow, Eq);

typedef struct {
    Maybe#(ReconfigurableIOUnitConfig) io1;
    Maybe#(ReconfigurableMetaUnitConfig) mu1;
    Maybe#(ReconfigurableMetaUnitConfig) mu2;
    Maybe#(ReconfigurableMetaUnitConfig) mu3;
    Maybe#(ReconfigurableMemoryUnitConfig) pmu1;
    StreamID id;
    Bool ready;
    Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets;
    Maybe#(Location) placement;
    OrderIndex order_index;
} ReconfigurableIO_3META_PMU_Config deriving (Bits, FShow, Eq);

typedef struct {
    Maybe#(ReconfigurableMetaUnitConfig) mu1;
    Maybe#(ReconfigurableMetaUnitConfig) mu2;
    Maybe#(ReconfigurableMetaUnitConfig) mu3;
    StreamID id;
    Bool ready;
    Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets;
    Maybe#(Location) placement;
    OrderIndex order_index;
} ReconfigurableMETA_CHAIN_3_Config deriving (Bits, FShow, Eq);

typedef struct {
`ifdef PMU_SCAN
    Maybe#(ScanPMUConfig) scan;
`endif
    Maybe#(ReconfigurableMemoryUnitConfig) pmu1;
    Maybe#(ReconfigurableMetaUnitConfig) mu1;
    Maybe#(ReconfigurableMetaUnitConfig) mu2;
    Maybe#(ReconfigurableMetaUnitConfig) mu3;
    Maybe#(ReconfigurableComputeUnitConfig) cu1;
    StreamID id;
    Bool ready;
    Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets;
    Maybe#(Location) placement;
    OrderIndex order_index;
} ReconfigurablePMU_3META_COMPUTE_Config deriving (Bits, FShow, Eq);

typedef struct {
    Maybe#(ReconfigurableMemoryUnitConfig) pmu1;
    Maybe#(ReconfigurableMemoryUnitConfig) pmu2;
    Maybe#(ReconfigurableMatmulUnitConfig) mmu1;
    Maybe#(ReconfigurableComputeUnitConfig) cu1;
    Maybe#(ReconfigurableMemoryUnitConfig) pmu3;
    StreamID id;
    Bool ready;
    Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets;
    Maybe#(Location) placement;
    OrderIndex order_index;
} ReconfigurableMATMUL_2BUF_1BUF_Config deriving (Bits, FShow, Eq);

typedef struct {
    Maybe#(ReconfigurableComputeUnitConfig) cu1;
    Maybe#(ReconfigurableComputeUnitConfig) cu2;
    Maybe#(ReconfigurableMetaUnitConfig) mu1;
    StreamID id;
    Bool ready;
    Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets;
    Maybe#(Location) placement;
    OrderIndex order_index;
} ReconfigurableCOMPUTE_DIRECT_Config deriving (Bits, FShow, Eq);


// Source/sink numbering: external lanes 0..11; slot k lane p = 12+4*k+p.
// Ten metadata slots followed by two arithmetic slots. Routes are point-to-point;
// multicast is explicit in a configured Broadcast operator, never implicit copies.
typedef UInt#(6) CommRouteIndex;
typedef struct {
    Vector#(10,Maybe#(ReconfigurableMetaUnitConfig)) metadata;
    Vector#(2,Maybe#(ReconfigurableComputeUnitConfig)) arithmetic;
    Vector#(60,Maybe#(CommRouteIndex)) routes;
    StreamID id;
    Bool ready;
    Vector#(COMM_PORTS,Maybe#(TargetLoc)) targets;
    Maybe#(Location) placement;
    OrderIndex order_index;
} ReconfigurableCOMM_Config deriving(Bits,FShow,Eq);

typedef union tagged {
  ReconfigurableCOMM_Config Tag_COMM;
  ReconfigurableIO_3META_Config Tag_IO_3META;
  ReconfigurableMETA_CHAIN_3_Config Tag_META_CHAIN_3;
  ReconfigurablePMU_3META_COMPUTE_Config Tag_PMU_3META_COMPUTE;
  ReconfigurableMATMUL_2BUF_1BUF_Config Tag_MATMUL_2BUF_1BUF;
  ReconfigurableCOMPUTE_DIRECT_Config Tag_COMPUTE_DIRECT;
  ReconfigurableIO_3META_PMU_Config Tag_IO_3META_PMU;
} AnyGroupConfig deriving (Bits, FShow, Eq);

typedef AnyGroupConfig Reconfigurable_Any_Config;

typeclass ToReconfigurableAnyConfig#(type t);
    function Reconfigurable_Any_Config toReconfigurableAnyConfig(t x);
endtypeclass

instance HasStreamID#(AnyGroupConfig);
    function StreamID getStreamID(AnyGroupConfig x);
        case (x) matches
            tagged Tag_IO_3META .cfg: return cfg.id;
            tagged Tag_IO_3META_PMU .cfg: return cfg.id;
            tagged Tag_META_CHAIN_3 .cfg: return cfg.id;
            tagged Tag_PMU_3META_COMPUTE .cfg: return cfg.id;
            tagged Tag_MATMUL_2BUF_1BUF .cfg: return cfg.id;
            tagged Tag_COMPUTE_DIRECT .cfg: return cfg.id;
            tagged Tag_COMM .cfg: return cfg.id;
        endcase
    endfunction
endinstance

instance HasPlacement#(AnyGroupConfig);
    function Maybe#(Location) getPlacement(AnyGroupConfig x);
        case (x) matches
            tagged Tag_IO_3META .cfg: return cfg.placement;
            tagged Tag_IO_3META_PMU .cfg: return cfg.placement;
            tagged Tag_META_CHAIN_3 .cfg: return cfg.placement;
            tagged Tag_PMU_3META_COMPUTE .cfg: return cfg.placement;
            tagged Tag_MATMUL_2BUF_1BUF .cfg: return cfg.placement;
            tagged Tag_COMPUTE_DIRECT .cfg: return cfg.placement;
            tagged Tag_COMM .cfg: return cfg.placement;
        endcase
    endfunction
endinstance

instance HasStreamID#(ReconfigurableMETA_CHAIN_3_Config);
    function StreamID getStreamID(ReconfigurableMETA_CHAIN_3_Config x) = x.id;
endinstance

instance HasStreamID#(ReconfigurableIO_3META_Config);
    function StreamID getStreamID(ReconfigurableIO_3META_Config x) = x.id;
endinstance

instance HasStreamID#(ReconfigurableIO_3META_PMU_Config);
    function StreamID getStreamID(ReconfigurableIO_3META_PMU_Config x) = x.id;
endinstance

instance HasStreamID#(ReconfigurablePMU_3META_COMPUTE_Config);
    function StreamID getStreamID(ReconfigurablePMU_3META_COMPUTE_Config x) = x.id;
endinstance

instance HasStreamID#(ReconfigurableMATMUL_2BUF_1BUF_Config);
    function StreamID getStreamID(ReconfigurableMATMUL_2BUF_1BUF_Config x) = x.id;
endinstance

instance HasPlacement#(ReconfigurableMETA_CHAIN_3_Config);
    function Maybe#(Location) getPlacement(ReconfigurableMETA_CHAIN_3_Config x) = x.placement;
endinstance

instance HasPlacement#(ReconfigurableIO_3META_Config);
    function Maybe#(Location) getPlacement(ReconfigurableIO_3META_Config x) = x.placement;
endinstance

instance HasPlacement#(ReconfigurableIO_3META_PMU_Config);
    function Maybe#(Location) getPlacement(ReconfigurableIO_3META_PMU_Config x) = x.placement;
endinstance

instance HasPlacement#(ReconfigurablePMU_3META_COMPUTE_Config);
    function Maybe#(Location) getPlacement(ReconfigurablePMU_3META_COMPUTE_Config x) = x.placement;
endinstance

instance HasPlacement#(ReconfigurableMATMUL_2BUF_1BUF_Config);
    function Maybe#(Location) getPlacement(ReconfigurableMATMUL_2BUF_1BUF_Config x) = x.placement;
endinstance

instance HasPlacement#(ReconfigurableCOMPUTE_DIRECT_Config);
    function Maybe#(Location) getPlacement(ReconfigurableCOMPUTE_DIRECT_Config x) = x.placement;
endinstance

instance HasOrderIndex#(ReconfigurableIO_3META_Config);
    function OrderIndex getOrderIndex(ReconfigurableIO_3META_Config x) = x.order_index;
endinstance

instance HasOrderIndex#(ReconfigurableIO_3META_PMU_Config);
    function OrderIndex getOrderIndex(ReconfigurableIO_3META_PMU_Config x) = x.order_index;
endinstance

instance HasOrderIndex#(ReconfigurableMETA_CHAIN_3_Config);
    function OrderIndex getOrderIndex(ReconfigurableMETA_CHAIN_3_Config x) = x.order_index;
endinstance

instance HasOrderIndex#(ReconfigurablePMU_3META_COMPUTE_Config);
    function OrderIndex getOrderIndex(ReconfigurablePMU_3META_COMPUTE_Config x) = x.order_index;
endinstance

instance HasOrderIndex#(ReconfigurableMATMUL_2BUF_1BUF_Config);
    function OrderIndex getOrderIndex(ReconfigurableMATMUL_2BUF_1BUF_Config x) = x.order_index;
endinstance

instance HasOrderIndex#(ReconfigurableCOMPUTE_DIRECT_Config);
    function OrderIndex getOrderIndex(ReconfigurableCOMPUTE_DIRECT_Config x) = x.order_index;
endinstance

instance HasOrderIndex#(AnyGroupConfig);
    function OrderIndex getOrderIndex(AnyGroupConfig x);
        case (x) matches
            tagged Tag_IO_3META .cfg: return cfg.order_index;
            tagged Tag_IO_3META_PMU .cfg: return cfg.order_index;
            tagged Tag_META_CHAIN_3 .cfg: return cfg.order_index;
            tagged Tag_PMU_3META_COMPUTE .cfg: return cfg.order_index;
            tagged Tag_MATMUL_2BUF_1BUF .cfg: return cfg.order_index;
            tagged Tag_COMPUTE_DIRECT .cfg: return cfg.order_index;
            tagged Tag_COMM .cfg: return cfg.order_index;
        endcase
    endfunction
endinstance

instance ToReconfigurableAnyConfig#(ReconfigurableMETA_CHAIN_3_Config);
    function Reconfigurable_Any_Config toReconfigurableAnyConfig(ReconfigurableMETA_CHAIN_3_Config x);
        return tagged Tag_META_CHAIN_3 x;
    endfunction
endinstance

instance ToReconfigurableAnyConfig#(ReconfigurableIO_3META_Config);
    function Reconfigurable_Any_Config toReconfigurableAnyConfig(ReconfigurableIO_3META_Config x);
        return tagged Tag_IO_3META x;
    endfunction
endinstance

instance ToReconfigurableAnyConfig#(ReconfigurableIO_3META_PMU_Config);
    function Reconfigurable_Any_Config toReconfigurableAnyConfig(ReconfigurableIO_3META_PMU_Config x);
        return tagged Tag_IO_3META_PMU x;
    endfunction
endinstance

instance ToReconfigurableAnyConfig#(ReconfigurablePMU_3META_COMPUTE_Config);
    function Reconfigurable_Any_Config toReconfigurableAnyConfig(ReconfigurablePMU_3META_COMPUTE_Config x);
        return tagged Tag_PMU_3META_COMPUTE x;
    endfunction
endinstance

instance ToReconfigurableAnyConfig#(ReconfigurableMATMUL_2BUF_1BUF_Config);
    function Reconfigurable_Any_Config toReconfigurableAnyConfig(ReconfigurableMATMUL_2BUF_1BUF_Config x);
        return tagged Tag_MATMUL_2BUF_1BUF x;
    endfunction
endinstance

instance ToReconfigurableAnyConfig#(ReconfigurableCOMPUTE_DIRECT_Config);
    function Reconfigurable_Any_Config toReconfigurableAnyConfig(ReconfigurableCOMPUTE_DIRECT_Config x);
        return tagged Tag_COMPUTE_DIRECT x;
    endfunction
endinstance

instance HasStreamID#(ReconfigurableCOMPUTE_DIRECT_Config);
    function StreamID getStreamID(ReconfigurableCOMPUTE_DIRECT_Config x) = x.id;
endinstance 


// Legacy IO programs bypass the added PMU on a chiplet build.
function ReconfigurableIO_3META_PMU_Config withIOPMU(ReconfigurableIO_3META_Config c);
    return ReconfigurableIO_3META_PMU_Config {
        io1: c.io1, mu1: c.mu1, mu2: c.mu2, mu3: c.mu3, pmu1: tagged Invalid,
        id: c.id, ready: c.ready, targets: c.targets, placement: c.placement,
        order_index: c.order_index };
endfunction

instance HasStreamID#(ReconfigurableCOMM_Config);
    function StreamID getStreamID(ReconfigurableCOMM_Config x)=x.id;
endinstance
instance HasPlacement#(ReconfigurableCOMM_Config);
    function Maybe#(Location) getPlacement(ReconfigurableCOMM_Config x)=x.placement;
endinstance
instance HasOrderIndex#(ReconfigurableCOMM_Config);
    function OrderIndex getOrderIndex(ReconfigurableCOMM_Config x)=x.order_index;
endinstance
instance ToReconfigurableAnyConfig#(ReconfigurableCOMM_Config);
    function Reconfigurable_Any_Config toReconfigurableAnyConfig(ReconfigurableCOMM_Config x);
        return tagged Tag_COMM x;
    endfunction
endinstance
endpackage
