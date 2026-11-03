Attention and phase skew investigation — 2026-11-02

Scope
8x8 chiplets, grid_n=4, ISL=131072 full/global attention, C=8, HP8/SP8,
TP64/EP1, batch 2/4/8/16, baseline and overlapping merge. Same regular-PMU,
scalar_bits=1 BSV timing/control/address runs as batch-overlap-20261029.
These are not numerical BF16 throughput measurements or sliding-window layers.

Results
results/attention-skew/chiplet-timings.csv: 64 engines x 8 runs. First/last,
10/50/90-percent read milestones, accepted KV tiles, and tiles/cycle.
results/phase-skew/phase-chiplet-timings.csv: every active chiplet/phase.
results/phase-skew/phase-skew-summary.csv: min/max, spreads and normalization.
Rows absent from a phase have no observed data on that phase's configured inputs;
this is not a zero-cycle computation. The residual phase is located on one chiplet.

Measurement definitions
- KV first/last: accepted external K or V reads, relative to execution start.
  Prefetch can precede useful computation. Last read is not compute completion.
- Phase first_data/last_data/last_end: physical unit INPUT arrival timestamps,
  assigned by the exact native stream ID, unit type and coordinates to the
  configured placement phase. These include carried buffers and early prefetch.
  They are not compute issue or retirement timestamps. Per-input End means the
  recorded terminal token; output retirement is not established by that event.
- start_skew=max(first)-min(first); end_skew=max(last)-min(last).
- duration_skew_pct=100*(max duration-min duration)/median duration.
  Phase durations include prefetch and unequal ownership; do not interpret this
  number as compute imbalance for a reduction root versus a relay.
- KV windows have equal read counts across chiplets and support an equal-work
  throughput comparison. Do not make engines slower just to equalize windows.

Evidence
BS16 baseline: every chiplet reads 131072 KV tiles. First read range 7..3311;
last read range 134994..266589. Window throughput 0.4917..0.9870 tiles/cycle.
Local phase input data finish range 135993..268388; final input End at268390.
Slow chiplet52 starts KV at7, ends266589 (266583-cycle window), while chiplet12
starts2458, ends135260 (132803-cycle window). This is not mainly startup skew.
The slow chiplet's local directed edge (42,65)->(43,65) carries four streams
of65537 tiles/Ends plus129 transfers:262277 total, close to its266583-cycle
read window. The five streams are detailed by explain_hot_link.py.
Same-chiplet native-to-native XY traffic pressure correlates with read-window
duration at0.906 (BS16 baseline),0.910 (BS8 baseline),0.852 (BS16 overlap).
This omits carried/cross-chiplet routes, arbitration and temporal overlap; it is
strong diagnostic evidence, not an unconditional service-time certificate.
BS16 baseline has62 distinct per-chiplet native template-count signatures.
MMU groups5..14; PMU groups24..33. Heterogeneity itself is not a failure.

Experiments
An isolated compiler source is at Lagos validation/skew-compiler/hwsim.
The original frozen source and pnr binary remain preserved. compiler.patch and
source-sha256.json record the port of the feedback-aware pass, exact placement
replay, measured group traffic objective, and any replay-order fixes.
Targeted scan-placement tests:17 passed. No full-suite pass is claimed.
The control must pass exact packing and coordinate checks and reproduce the
baseline PackedConfigs before a placement-only timing comparison is accepted.
Feedback-only and trace-weighted congestion variants keep packing, held phase
boundaries, chiplet ownership, kernel and hardware fixed. All native-link,
output-completion and bounded/read-once attention audits remain enabled.
20 connections per physical link and existing depth20 hardware are unchanged.

The measured acceptance target is <=5% max-minus-min KV-window duration divided
by median duration for equal-work engines, plus improved latency. This is NOT
currently achieved or guaranteed. Placement-time predicted demand bounds do not
by themselves guarantee runtime skew under arbitrary backpressure or arrivals.
Common layouts are optional; heterogeneous layouts with low contention qualify.

Reproduction
Scripts use the recorded Lagos root /home/hossfeld/codex-runs/chiplet-batch-overlap-20261029.
Compile phase_ports.cpp with g++ -O3 -std=c++17; run analyze_batch_skew.py,
analyze_phase_skew.py, analyze_skew_pressure.py, plot_phase_skew.py. NumPy and
Matplotlib are required on the analysis host. No hardware rerun is required for
these trace-derived results. The status helper selects the authoritative8runs.
Large trace files remain on Lagos; summary CSV/JSON and plots are saved here.
New-run status and outcomes must be read from the current experiment queue;
preparation attempts stopped by identity checks are not simulation results.

Verified dispatch update
The strict saved packing and exact-coordinate replay control passed after
restoring dependency-preserving sibling-buffer ordering. The regenerated native
PackedConfigs SHA256 is exactly the measured baseline's:
2beab025abb0474b661fc5006150c22a7865d8d5151345070d2125f060a11286.
The native neighbor-route audit passed. The renderer's carried-anchor ownership
labels are filled from the verified baseline only after checking identical pinned
coordinates; no route or program is changed by this metadata repair.

Authoritative queue: example/out/skew_ablation_20261102_v6/status.json.
Launcher: scripts/run_skew_ablations_v8.py (the version suffix names the wrapper;
its output directory remains v6). Feedback-only placement has started; congestion
placement, encoding and the two full hardware runs follow automatically. No new
hardware timing result or <=5% skew success is claimed by this saved snapshot.
watch_skew_ablations.py extracts results automatically. A 15-minute thread
heartbeat named watch-attention-placement-skew-ablations checks meaningful
progress/failures. It follows the same queue and does not duplicate live runs.
The matching old BS16 baseline took59976seconds (16.7hours) in simulation.

The earlier preparation directories are retained. They stopped before hardware:
v2/v3 strict raw identities differed; v4 used a later-updated hint and the final
packing guard rejected it; v5 exposed the old annealer's unsupported fixed-anchor
entry; v6's initial wrapper exposed missing owner labels/unsupported CLI flags.
The final wrapper uses strict original snapshot replay and an exact native-program
control, not a weakened identity comparison. Original source and native models
remain unchanged; only the isolated compiler and new experiment outputs differ.
