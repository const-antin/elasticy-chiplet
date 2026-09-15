# Self-loop capture bypass experiment

Attempt 1 is rejected at compilation (exit 2, G0033): transparent capture
feeds token_out through the combined attach_inputs rule back into data_in,
making PMU store rules depend on their own firing. No simulation was run.
The source and full compiler log are retained here. The experiment also
contained an unintended change of output-end acknowledgement CReg ports;
therefore it is not a clean isolated performance comparison.

Attempt 2 splits data/token input presentation and is compiling in the private
build directory. Review found that a broad repair also changed reset-side
acknowledgement ports; restore those before accepting any validation result.
Production sources have not been changed by either attempt.

Attempt 3 restores unrelated acknowledgement ports. Build succeeds, but the
focused simulation FAILS: sent=24, output=0. Compiler schedule lists
`dequeue_and_pass` as a blocker of `attach_token_input`; active self-loop state
alone keeps the forwarding rule eligible even when it has no output work.
Attempt 4 removes that eligibility term (retirement already has its own rule).
Build is running; neither correctness nor throughput is established.
A remaining review concern is simultaneous data/token input when configured
port indices coincide. The existing focused test uses distinct input ports.

Attempt 4 compiles but stalls at sent=48/output=24 (zero mismatches).
Attempt 5 additionally excludes a pending token that cannot be captured and
inputs that cannot be forwarded from the work predicate. Ordinary retirement
now PASS: 128 outputs, zero mismatches, and End. Backpressure/repeat suite is
running in session44233.

The successful ordinary-test schedule STILL makes dequeue_and_pass block
attach_token_input. Because dequeue_and_pass captures the token, this version
cannot capture and present it in the same cycle. Therefore the intended bypass
is not established, even if all correctness tests pass. Do not promote it or
spend a full-fabric build on it as a demonstrated optimization. The next source
change would need to separate internal capture from FIFO forwarding, or pursue
PMU-side load preparation instead.

Final focused suite: session44233 TERMINAL exit0. All three cases PASS:
ordinary128, backpressure128, repeat4+backpressure512; zero payload mismatches
and expected End in each. This proves these focused retirement cases only.
No throughput run was launched because the compiler schedule rules out the
specific same-cycle capture/presentation objective of this experiment.
No jobs remain active. The production candidate remains unchanged.

Attempt 6 separates internal capture from forwarding. Build85597 succeeds;
ordinary test fails sent40/output0. Diagnostic build99534 succeeds and shows
capture and TOKEN_IN both at7090, first ISSUE7100, first LOAD RSP7110.
Thus transparent capture works, but forwarding is starved: its schedule lists
attach_token_input as a blocker, and that rule was unconditionally enabled.
Attempt7 guards token presentation on actual internal/external token work.
Focused suite63730 is running. Production unchanged. If this still stalls
while an active future token awaits acceptance, remove external FIFO method
access from internal token presentation (separate rules or classified wires)
rather than adding speculative conflict-free assertions.
