package Reconfigurable_Any;
import Reconfigurable_IO_3META::*;
import Reconfigurable_META_CHAIN_3::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Reconfigurable_MATMUL_0PRE_0POST::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import Configs::*;
import Types::*;

typedef union tagged {
  ReconfigurableIO_3META_Config Tag_IO_3META;
  ReconfigurableMETA_CHAIN_3_Config Tag_META_CHAIN_3;
  ReconfigurablePMU_3META_COMPUTE_Config Tag_PMU_3META_COMPUTE;
  ReconfigurableMATMUL_0PRE_0POST_Config Tag_MATMUL_0PRE_0POST;
  ReconfigurableCOMPUTE_DIRECT_Config Tag_COMPUTE_DIRECT;
} AnyGroupConfig deriving (Bits, FShow);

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