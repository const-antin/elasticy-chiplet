# Native-only model stall diagnostics

Six exact production-cache copies are under `/tmp/model-stall-diagnostics`, mapped in model-map.json. All six passed ABI probes and production hashes were unchanged. No BSV rebuild or optimization patch was used.

`instrument_one.py SOURCE_CACHE DEST` copies the cache and augments only generated scheduler C++ print sites; it recompiles available PMU/MMU/IO/CU scheduler objects and relinks existing copied objects. `groups_one.py DEST` adds current group ID, effective transport-idle and pipeline occupancy at existing DONE_DBG sites, then recompiles those group objects/relinks. `abi.py DEST` verifies the compiled descriptor and updates only the diagnostic artifact hashes. `all_classes.py` applies these sequentially to the exact six production models from the recorded Mamba runtime. Existing destinations are never overwritten. ABI probes require local Unix-socket permission.

SCHED_STATE logs mappedValid/mappedSID/mappedOrder, resourceOrder, raw flush state, delivery/request FIFO nonempty/nonfull, ready SID/order. FIFO first is read only when nonempty. SCHED_NEXT identifies each next_config dispatch by effective location and SID/order. GROUP_STATE logs packed myIdRaw, transport wire presence and effective idle (absent means true), configured/doneSent, and both CReg port0/port1 occupancy views. Mask bit is stage*4+port. These are read-only observations at existing debug sites; no schedules or hardware state updates are changed. Extra printing adds wall-clock overhead.

The first interior-class attempt failed because that class has no IO module. The copier was corrected to skip absent modules and a fresh copy was made; the failed copy is retained separately in scratch.
