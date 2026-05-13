package Reconfigurable_Any;
import Reconfigurable_IO_3META::*;
import Reconfigurable_COMPUTE_DIRECT::*;

typedef union tagged {
  ReconfigurableIO_3META_Config Tag_IO_3META;
  ReconfigurableCOMPUTE_DIRECT_Config Tag_COMPUTE_DIRECT;
} AnyReconfigurableConfig deriving (Bits, FShow);
endpackage
