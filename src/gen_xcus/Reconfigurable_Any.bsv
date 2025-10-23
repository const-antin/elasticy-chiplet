package Reconfigurable_Any;
import Reconfigurable_IO_1META::*;
import Reconfigurable_META_CHAIN_1::*;
import Reconfigurable_PMU_1META::*;
import Reconfigurable_MATMUL_1PRE_0POST::*;
import Reconfigurable_COMPUTE_DIRECT::*;

typedef union tagged {
  ReconfigurableIO_1META_Config Tag_IO_1META;
  ReconfigurableMETA_CHAIN_1_Config Tag_META_CHAIN_1;
  ReconfigurablePMU_1META_Config Tag_PMU_1META;
  ReconfigurableMATMUL_1PRE_0POST_Config Tag_MATMUL_1PRE_0POST;
  ReconfigurableCOMPUTE_DIRECT_Config Tag_COMPUTE_DIRECT;
} AnyReconfigurableConfig deriving (Bits, FShow);
endpackage
