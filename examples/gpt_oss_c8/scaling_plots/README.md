# Fixed-workload chiplet scaling

Reproduce from the repository root with Python and matplotlib:

```sh
python scripts/plot_neighbor_scaling.py \
  --data examples/gpt_oss_c8/saved_demand_neighbor_sweep/final_summary/roofline-data.json \
  --output examples/gpt_oss_c8/scaling_plots
```

Uses the twelve audited bandwidth points, not the separately provisioned latency series. No new simulations. One full-attention GPT-OSS layer, BS1, ISL131072; synthetic-payload regular-PMU BSV timing. Local memory stays one tile/cycle/chiplet; the four curves vary directed-side inter-chiplet bandwidth. Hop latency stays one cycle.

Speedup uses each bandwidth's own four-chiplet baseline. Scaling efficiency divides speedup by the chiplet-count ratio. Useful BF16 read roofline attainment uses unpadded analytical useful read bytes over 512 bytes × chiplets × observed execution cycles; it excludes writes and differs from measured read-port utilization. Execution excludes configuration.

Each 4→16 or 16→64 step adds 4× chiplets. At BW1, the steps return 2.967× and 2.797× speedup (74.2% and 69.9% of ideal step scaling). At BW0.128 they return 2.840× and 2.327× (71.0% and 58.2%). All measured configurations improve latency. Performance per chiplet declines, so an economic cutoff requires an explicit cost/energy or latency target; these data do not establish a saturation point beyond 64 chiplets. Aggregate local memory bandwidth also grows with chiplet count; this is not a constant-total-memory-bandwidth experiment.
