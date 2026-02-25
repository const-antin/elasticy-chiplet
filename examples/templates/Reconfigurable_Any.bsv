package Reconfigurable_Any;
import Reconfigurable_IO_3META::*;
import Reconfigurable_META_CHAIN_3::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Reconfigurable_MATMUL_0PRE_0POST::*;
import Reconfigurable_COMPUTE_DIRECT::*;

typedef union tagged {
  ReconfigurableIO_3META_Config Tag_IO_3META;
  ReconfigurableMETA_CHAIN_3_Config Tag_META_CHAIN_3;
  ReconfigurablePMU_3META_COMPUTE_Config Tag_PMU_3META_COMPUTE;
  ReconfigurableMATMUL_0PRE_0POST_Config Tag_MATMUL_0PRE_0POST;
  ReconfigurableCOMPUTE_DIRECT_Config Tag_COMPUTE_DIRECT;
} AnyReconfigurableConfig deriving (Bits, FShow);
endpackage
