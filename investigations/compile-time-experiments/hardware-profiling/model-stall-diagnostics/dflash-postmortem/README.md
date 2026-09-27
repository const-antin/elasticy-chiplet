# DFlash stalled replay postmortem

Read-only log snapshots over80.38wall seconds found zero new DATA_OUT lines across16chips while most active groups emitted31–32additional256-cycle debug snapshots. The simulation clock progressed but data did not.

A debugger read live endpoint memory using field offsets computed from the exact generated C++headers. No state-mutating expression or library injection was used.

At MMU(1,5), SID1/config106:
- Self-reference sourceport0 CLOSED, generation2, admitted2, closeSent/closeDone/cancelSent all1. Destinationport0 inactive, accountinglive0, received2/closeCount2. The real self-reference closed successfully.
- Data sourceport1 CLOSING, generation2, admitted257, closeSent1, closeDone0, cancelSent0.

Its downstream destination PMC(8,1), port0 was active/private, closeSeen1/closeCount257, received245, occupied24. Twelve admitted flits had not arrived and24received flits had not retired. The close protocol correctly remained pending under downstream backpressure; this is not evidence of a dropped close response.

Following full outputFIFO masks and current SIDs yields a wait cycle:
MMU(7,5)SID0/config85 out2 → PMC(2,3)SID1/config102 out0 → IO(0,1)SID3/config104 out1 → PMC(6,5)SID0/config107 out0 → PMC(7,6)SID0/config110 out0 → MMU(7,5)SID1/config114 input1. Last target cannot activate while same physicalMMU remainsSID0. This establishes a runtime wait cycle. It does not by itself distinguish invalid folding from an intermediate PMU failing to provide the intended materialization/independent input retirement. Config102 includes a Bufferize; directloop normalization is being handled separately by the compiler agent. No transport correction is justified by these observations.

After successful downstream capture, the user-requested stop terminated exact fabricPID57352 and its16verified children withSIGTERM. Post-check found none remaining. Process manifest is retained. All original logs remain under /tmp/dflash-no-phantom/run. Production caches were not modified.

The first capture's stop condition expected8idle calls, but sourceport1idleFalse short-circuited later calls. That debugger was terminated and simulatorcontinuation verified; the second capture stopped after exactly the target destination sample and detached normally. The simulator was subsequently stopped only under the explicit user instruction.
