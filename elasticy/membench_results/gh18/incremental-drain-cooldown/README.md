Retained incremental change: skip the post-accumulator-drain cooldown only
when no NEXT_NONE metadata is pending; preserve parallel behavior. Small-fabric
validation: 26/26 payload checks plus a 128-input/64-sum backpressure check pass;
no target-throughput regressions across the 26 comparisons. N2 accumulation
store: 0.351648 -> 0.520325 at both limits. Ordinary baseline unchanged.
The separate short-tail metadata optimization was rejected for larger-case
regressions and archived under incremental-short-tail. Active source has been
restored to the retained drain-only increment.
Full-fabric verification is running: build/gh18-short-chunks/verify_retained_full.py,
exec session 78286. Status: membench_results/gh18/incremental-drain-cooldown/full-progress.json.
26 full cases follow one build; no new optimization during validation.
Original 104-case checkpoint and full-fabric PDF remain unchanged.


Patch: change.patch. Source snapshot: source.tar.gz. Full results: full/.
