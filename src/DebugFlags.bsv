`ifndef __HWSIM_BLUESPEC_DEBUGFLAGS_BSV__
`define __HWSIM_BLUESPEC_DEBUGFLAGS_BSV__ 1

// Centralized debug-enable flags.
// Toggle prints by commenting/uncommenting the corresponding `define below.

function ActionValue#(UInt#(64)) get_time();
    return actionvalue
        let x <- $time;
        return unpack(pack(x) / 10);
    endactionvalue;
endfunction

`define DEBUG_TILEDRETILESTREAMIFY 0
`define DEBUG_ACCUMRETILE 0
`define DEBUG_ACCUM 0
`define DEBUG_SMU_PMU 1
`define DEBUG_RECONFIGURABLEMETAUNIT 0
`define DEBUG_RECONFIGURABLEIOUNIT 0
`define DEBUG_RECONFIGURABLEMEMORYUNIT 1
`define DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE 1
`define DEBUG_RECONFIGURABLE_MATMUL_0PRE_0POST 1
`define DEBUG_RECONFIGURABLE_IO_3META 1
`define DEBUG_RECONFIGURABLE_COMPUTE_DIRECT 1
`define DEBUG_BINARYMAP 0
`define DEBUG_SELECT 0
`define DEBUG_FLATTEN 0
`define DEBUG_TILEDRESHAPE 0
`define DEBUG_PARTITION 0
`define DEBUG_SCAN 0
`define DEBUG_IOHELPER 0
`define DEBUG_METADATA_GEN_HELPER 0
`define DEBUG_SELECTGENHELPER 0
`define DEBUG_TRANSPOSE_TILE 0
`define DEBUG_RAMULATORARBITER 0
`define DEBUG_RAMULATORFIFO 0
// Per-flit sublane trace in mkVCRouter4 (from fix/interconnect-lane-binding):
// which of the two per-VC mesh sublanes a flit occupies at each hop.
`define DEBUG_IC_ORDER 0
`define DEBUG_INTERCONNECT 1
`define DEBUG_FABRIC 0
`define DEBUG_FIFONTO1 0
`define DEBUG_RAMULATORINTERFACE 0
`define DEBUG_FILEREADER 0
`define DEBUG_OPERATION 0
`define DEBUG_COMMITTOFIFO 0
`define DEBUG_ROUTING 0
`define DEBUG_SERDESINSTRUCTION 0
`define DEBUG_DEBUG 0
`define DEBUG_UNARYMAP 0
`define DEBUG_REASSEMBLE 0
`define DEBUG_HWSIMCOUNTER 0
`define DEBUG_REPEATSTATIC 0
`define DEBUG_PROMOTE 0
`define DEBUG_PRINTER 1
`define DEBUG_BROADCAST 0
`define DEBUG_OUTPUTUNIT 0
`define DEBUG_HANDSHAKEOUTPUT 0
`define DEBUG_HANDSHAKEINPUT 1
`define DEBUG_STACK 0
`define DEBUG_SCHEDULER 1
`define DEBUG_META_CHAIN_3 0
`define DEBUG_ACCUMBIGTILE 0
`define DEBUG_REPEATREF 0
`define DEBUG_PARALLELHELPER 0
`define DEBUG_PARALLELSYNC 0
`define DEBUG_PARALLELIZE 0
`define DEBUG_DEPARALLELIZE 0
`define DEBUG_THRESHOLD 0
`define DEBUG_EagerMerge 0
`define DEBUG_IC_STATS 0
`define DEBUG_AW_TRACE 0
`define DEBUG_PMU_L1 1
`define DEBUG_PMU_L2 1
`define DEBUG_PMU_STATS 1
`define DEBUG_PMU_WATCH 1
`define DEBUG_GEMMNODE 0
`define DEBUG_PROMOTE_OUTER 0
`define DEBUG_ROTATE 0
`define DEBUG_RMU 1
`define PMU_PERF_COUNTERS_DISPLAY 0

// Previously absent from this file entirely: their use sites tested
// definedness via `ifdef, so they were off. Declared as 0 to keep that
// behaviour now that the sites are value-tested.
`define DEBUG_COLWISEAPPEND 0
`define DEBUG_EXPANDREF 0
`define DEBUG_FILTER 0
`define DEBUG_FILTERLASTTILE 0
`define DEBUG_RECONFIGURABLEMATMULUNIT 0
`define DEBUG_RECONFIGURABLESCALARUNIT 0
`define DEBUG_RESHAPE 0
`define DEBUG_ROWWISEAPPEND 0
`define DEBUG_STEPDEPARALLELIZE 0
`define DEBUG_STEPPARALLELIZE 0
`define DEBUG_TAKE_LAST 0

`endif // __HWSIM_BLUESPEC_DEBUGFLAGS_BSV__
