# Live DFlash replay supervision

The three frozen hardware trials were initially launched with5,400-second
wall-clock guards. A99.594-second timed sample measured only1,851/2,468/1,851
simulated cycles per minute for Q4/Q4KV4/OW2, so healthy concurrent runs risked
being killed before completion. This wall-clock measurement is not model
execution performance.

To preserve in-progress simulations, an independent macOS process monitor
registered kernel exit-status events for the three existing drivers, then
paused only their idle Python timeout wrappers. Driver/worker processes,
instructions, hardware binaries and memory credit settings were unchanged.
The monitor permits six more hours, records the actual driver exit status,
and resumes each original wrapper after driver exit for normal log merging
and cleanup. On its own deadline it terminates the isolated driver group.

The mechanism was first verified on a disposable child: the child completed
with exit7 after its wrapper's original deadline, the independent kernel
monitor captured raw status1792/exit7, and the resumed wrapper successfully
reaped the child. Live process checks then confirmed only wrappers were
stopped and all16 nodes of each simulation continued advancing.

Operational evidence: `/tmp/model-performance/watchdog-extension.json`,
`extend_replay_watchdogs.py`, `test_watchdog_extension.py`, and
`progress-{a,b,after-extension}.json` in the same directory. The active
supervisor is root tool session76814. Do not resume an old timeout wrapper
while its driver is still running after the original deadline; let the
supervisor resume it at exit. These IDs are session-local, not reproduction
inputs. The ordinary reproduction runner accepts `--hardware-timeout` so a
new run can start with a sufficient limit without this live transfer.
