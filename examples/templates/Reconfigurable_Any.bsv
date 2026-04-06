package Reconfigurable_Any;
import Reconfigurable_IO_3META::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Reconfigurable_MATMUL_0PRE_0POST::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import Reconfigurable_ElementWise::*;
import Reconfigurable_PMU::*;

typedef union tagged {
  ReconfigurableIO_3META_Config Tag_IO_3META;
  ReconfigurablePMU_3META_COMPUTE_Config Tag_PMU_3META_COMPUTE;
  ReconfigurableMATMUL_0PRE_0POST_Config Tag_MATMUL_0PRE_0POST;
  ReconfigurableCOMPUTE_DIRECT_Config Tag_COMPUTE_DIRECT;
  ReconfigurableElementWise_Config Tag_ElementWise;
  ReconfigurablePMU_Config Tag_PMU;
} AnyReconfigurableConfig deriving (Bits, FShow);
endpackage
