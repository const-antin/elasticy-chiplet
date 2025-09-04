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
  let m <- mkBankedMemoryBDPI;
`else
  let m <- BankedMemoryBRAM::mkBankedMemory;
`endif
  return m;
endmodule

endpackage
