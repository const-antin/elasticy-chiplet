// BankedMemory.bsv  (wrapper)
package BankedMemory;

import Types::*;
import Parameters::*;
import BankedMemoryIfc::*;

`ifdef BDPI_MEM
import BankedMemoryBDPI :: *;
`else
import BankedMemoryBRAM :: *;   // your current mkBankedMemory moved here
`endif

module mkBankedMemory(BankedMemory_IFC);
`ifdef BDPI_MEM
  BankedMemory_IFC m <- mkBankedMemoryBDPI;
`else
  BankedMemory_IFC m <- mkBankedMemoryBRAM;
`endif
  return m;
endmodule

endpackage
