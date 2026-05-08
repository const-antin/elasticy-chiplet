package Reconfigurable_Any;
import Reconfigurable_IO_3META::*;
import Reconfigurable_PMU_3META_COMPUTE::*;

typedef union tagged {
  ReconfigurableIO_3META_Config Tag_IO_3META;
  ReconfigurablePMU_3META_COMPUTE_Config Tag_PMU_3META_COMPUTE;
} AnyReconfigurableConfig deriving (Bits, FShow);
endpackage
