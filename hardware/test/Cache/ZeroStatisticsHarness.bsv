package ZeroStatisticsHarness;
import L1Cache::*;
import L2Cache::*;
import OffChipMemory::*;
import CacheTypes::*;
import GetPut::*;
import ClientServer::*;
import AXI4_Types::*;
import Semi_FIFOF::*;
import "BDPI" function Bit#(32) cache_stats_stimulus();
(* synthesize *)
module mkZeroStatisticsHarness(Empty);
`ifdef TEST_CACHE_L1
    L1Cache#(8,1,4) cache <- mkL1Cache;
`elsif TEST_CACHE_BYPASS
    L2Cache#(8,8,1,4,1) cache <- mkL2CacheBypass;
`elsif TEST_CACHE_LEGACY
    L2Cache#(8,8,1,4,1) cache <- mkL2Cache;
`else
    OffChipMemory#(65536,8,8,4194304) memory <- mkOffChipMemory;
`endif
    Reg#(UInt#(16)) cycle <- mkReg(0);
    rule tick; cycle <= cycle + 1; endrule
    // Runtime BDPI zero prevents static constant folding of the access counters.
    rule potential_read;
        if (cache_stats_stimulus() != 0) begin
`ifdef TEST_CACHE_L1
            cache.read.request.put(L1ReadReq{addr:unpack(0),markDead:False});
`elsif TEST_CACHE_L2
            cache.fromL1[0].request.put(unpack(0));
`else
            memory.axi_data.i_AR.enq(unpack(0));
            memory.axi_meta.i_AR.enq(unpack(0));
`endif
        end
    endrule
    rule statistics(cycle == 64);
`ifdef TEST_CACHE_L1
        cache.displayStats(0);
`elsif TEST_CACHE_L2
        cache.displayStats;
`else
        memory.displayStats;
`endif
        $display("CACHE_ZERO_STATISTICS_PASS");
        $finish(0);
    endrule
endmodule
endpackage
