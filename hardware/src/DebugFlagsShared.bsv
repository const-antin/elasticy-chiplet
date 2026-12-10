// The only debug flags referenced by MORE THAN ONE file. Everything else is
// declared inline in the single file that uses it (see CHECKLIST [T12]), so a
// flag flip rebuilds just that file and its importers instead of all ~61
// modules. These few live in a shared header only to stop duplicate definitions
// drifting apart; the blast radius is 2-3 files.
`ifndef __HWSIM_DEBUGFLAGS_SHARED_BSV__
`define __HWSIM_DEBUGFLAGS_SHARED_BSV__ 1
`define DEBUG_COMMITTOFIFO 0
`define DEBUG_INTERCONNECT 1
`define DEBUG_PROMOTE_OUTER 0
`endif
