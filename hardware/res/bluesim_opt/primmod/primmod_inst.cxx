#define BS_PRIM_MOD_INSTANTIATE

#include "bluesim_types.h"
#include "bs_wide_data.h"
#include "bs_prim_mod_reg.h"
#include "bs_prim_mod_wire.h"
#include "bs_prim_mod_fifo.h"
#include "bs_prim_mod_regfile.h"
#include "bs_prim_mod_bram.h"

// Explicit -O3 instantiations for all standard Bluesim primitive modules.
// Linked into patched libbsprim.a so -O0 generated MOD_*.cxx files call
// -O3 -march=native primitive implementations and shrink .o size by ~6x.

// MOD_Reg / MOD_RegAligned / MOD_ConfigReg / MOD_RegTwo / MOD_CReg
template class MOD_Reg<tUInt8>;
template class MOD_Reg<tUInt32>;
template class MOD_Reg<tUInt64>;
template class MOD_Reg<tUWide>;

template class MOD_RegAligned<tUInt8>;
template class MOD_RegAligned<tUInt32>;
template class MOD_RegAligned<tUInt64>;
template class MOD_RegAligned<tUWide>;

template class MOD_ConfigReg<tUInt8>;
template class MOD_ConfigReg<tUInt32>;
template class MOD_ConfigReg<tUInt64>;
template class MOD_ConfigReg<tUWide>;

template class MOD_RegTwo<tUInt8>;
template class MOD_RegTwo<tUInt32>;
template class MOD_RegTwo<tUInt64>;
template class MOD_RegTwo<tUWide>;

template class MOD_CReg<tUInt8>;
template class MOD_CReg<tUInt32>;
template class MOD_CReg<tUInt64>;
template class MOD_CReg<tUWide>;

// MOD_Wire
template class MOD_Wire<tUInt8>;
template class MOD_Wire<tUInt32>;
template class MOD_Wire<tUInt64>;
template class MOD_Wire<tUWide>;

// MOD_Fifo
template class MOD_Fifo<tUInt8>;
template class MOD_Fifo<tUInt32>;
template class MOD_Fifo<tUInt64>;
template class MOD_Fifo<tUWide>;
template const unsigned int* index_fn_fifo<tUInt8>(void*, tUInt64);
template const unsigned int* index_fn_fifo<tUInt32>(void*, tUInt64);
template const unsigned int* index_fn_fifo<tUInt64>(void*, tUInt64);
template const unsigned int* index_fn_fifo<tUWide>(void*, tUInt64);

// MOD_RegFile
template class MOD_RegFile<tUInt8, tUInt8>;
template class MOD_RegFile<tUInt8, tUInt32>;
template class MOD_RegFile<tUInt8, tUInt64>;
template class MOD_RegFile<tUInt8, tUWide>;
template class MOD_RegFile<tUInt32, tUInt8>;
template class MOD_RegFile<tUInt32, tUInt32>;
template class MOD_RegFile<tUInt32, tUInt64>;
template class MOD_RegFile<tUInt32, tUWide>;
template class MOD_RegFile<tUInt64, tUInt8>;
template class MOD_RegFile<tUInt64, tUInt32>;
template class MOD_RegFile<tUInt64, tUInt64>;
template class MOD_RegFile<tUInt64, tUWide>;
template const unsigned int* index_rf_fn<tUInt8, tUInt8>(void*, tUInt64);
template const unsigned int* index_rf_fn<tUInt8, tUInt32>(void*, tUInt64);
template const unsigned int* index_rf_fn<tUInt8, tUInt64>(void*, tUInt64);
template const unsigned int* index_rf_fn<tUInt8, tUWide>(void*, tUInt64);
template const unsigned int* index_rf_fn<tUInt32, tUInt8>(void*, tUInt64);
template const unsigned int* index_rf_fn<tUInt32, tUInt32>(void*, tUInt64);
template const unsigned int* index_rf_fn<tUInt32, tUInt64>(void*, tUInt64);
template const unsigned int* index_rf_fn<tUInt32, tUWide>(void*, tUInt64);
template const unsigned int* index_rf_fn<tUInt64, tUInt8>(void*, tUInt64);
template const unsigned int* index_rf_fn<tUInt64, tUInt32>(void*, tUInt64);
template const unsigned int* index_rf_fn<tUInt64, tUInt64>(void*, tUInt64);
template const unsigned int* index_rf_fn<tUInt64, tUWide>(void*, tUInt64);

// MOD_BRAM
#define BS_INST_BRAM_AT_DT(AT, DT) \
  template class MOD_BRAM<AT, DT, tUInt8>; \
  template class MOD_BRAM<AT, DT, tUInt32>; \
  template class MOD_BRAM<AT, DT, tUInt64>; \
  template const unsigned int* index_bram_fn<AT, DT, tUInt8>(void*, tUInt64); \
  template const unsigned int* index_bram_fn<AT, DT, tUInt32>(void*, tUInt64); \
  template const unsigned int* index_bram_fn<AT, DT, tUInt64>(void*, tUInt64);

BS_INST_BRAM_AT_DT(tUInt8, tUInt8)
BS_INST_BRAM_AT_DT(tUInt8, tUInt32)
BS_INST_BRAM_AT_DT(tUInt8, tUInt64)
BS_INST_BRAM_AT_DT(tUInt8, tUWide)
BS_INST_BRAM_AT_DT(tUInt32, tUInt8)
BS_INST_BRAM_AT_DT(tUInt32, tUInt32)
BS_INST_BRAM_AT_DT(tUInt32, tUInt64)
BS_INST_BRAM_AT_DT(tUInt32, tUWide)
BS_INST_BRAM_AT_DT(tUInt64, tUInt8)
BS_INST_BRAM_AT_DT(tUInt64, tUInt32)
BS_INST_BRAM_AT_DT(tUInt64, tUInt64)
BS_INST_BRAM_AT_DT(tUInt64, tUWide)

#undef BS_INST_BRAM_AT_DT
