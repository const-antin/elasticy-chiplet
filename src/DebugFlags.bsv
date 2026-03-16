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

`define DEBUG_PREEMPTIONTABLE 0
`define DEBUG_TILEDRETILESTREAMIFY 0
`define DEBUG_ACCUMRETILE 0
`define DEBUG_ACCUM 0
`define DEBUG_TESTPMU 0
`define DEBUG_SMU_PMU 0
`define DEBUG_CPMUGRID 0
`define DEBUG_RECONFIGURABLEMETAUNIT 0
`define DEBUG_RECONFIGURABLEIOUNIT 0
`define DEBUG_RECONFIGURABLEMEMORYUNIT 0
`define DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE 0
`define DEBUG_RECONFIGURABLE_MATMUL_0PRE_0POST 0
`define DEBUG_RECONFIGURABLE_IO_3META 0
`define DEBUG_RECONFIGURABLE_COMPUTE_DIRECT 0
`define DEBUG_BINARYMAP 0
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
`define DEBUG_HANDSHAKEINPUT 0
`define DEBUG_STACK 0
`define DEBUG_SCHEDULER 0
`define DEBUG_META_CHAIN_3 0
`define DEBUG_ACCUMBIGTILE 0
`define DEBUG_REPEATREF 0
`define DEBUG_PARALLELHELPER 0
`define DEBUG_PARALLELSYNC 0
`define DEBUG_DEPARALLELIZE 0
`define DEBUG_THRESHOLD 0

// PMU debug levels: define L1 for bare minimum, L2 for verbose
// Level 0 (both undefined): no PMU prints
// Level 1 (L1 defined): data in, storing, token out, token in, loading, data out
// Level 2 (L1+L2 defined): everything
`define DEBUG_PMU_L1 1
// `define DEBUG_PMU_L2 1

`endif // __HWSIM_BLUESPEC_DEBUGFLAGS_BSV__
