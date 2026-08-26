// Non-flag content split out of DebugFlags.bsv: the `get_time` helper and
// PMU_PERF_COUNTERS_DISPLAY. Kept in ONE header so that a module needing
// `get_time` does not have to depend on all 75 debug flags. See CHECKLIST [T12].
`ifndef __HWSIM_BLUESPEC_DEBUGCOMMON_BSV__
`define __HWSIM_BLUESPEC_DEBUGCOMMON_BSV__ 1

function ActionValue#(UInt#(64)) get_time();
    return actionvalue
        let x <- $time;
        return unpack(pack(x) / 10);
    endactionvalue;
endfunction

`define PMU_PERF_COUNTERS_DISPLAY 0

`endif // __HWSIM_BLUESPEC_DEBUGCOMMON_BSV__
