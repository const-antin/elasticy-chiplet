# Remaining short-chunk gaps (small fabric only)

Analysis of the retained, payload-passing candidate logs is in small-gap-analysis.json; regenerate with analyze_small_gaps.py. This analysis does not change the source under full validation and is not included in the full-fabric PDF.

At N=2, limit2, reads spend 137 cycles for64data flits (0.467153). There are74idle cycles:73 between chunks and1 within a chunk. Reaching0.5 requires removing9cycles from this measured window; exceeding0.5 requires10. Most inter-flit gaps are1cycle (42), with10 gaps of4cycles and9 of5cycles. Investigate late next-token admission and chunk handoff, rather than accelerating the already adjacent tile pair.

Store input at the same point spends145cycles (0.441379). Of82idle cycles,71 lie between the two tiles inside a chunk and11 between chunks. The dedicated first-tile overlap has moved admission earlier, while the second tile still encounters other gating. This is a useful distinction for the next controlled experiment: physical first-slot prefetch alone does not explain the second-tile stalls. This positional evidence does not prove which rule caused the stalls; correlate rank-credit/admission and PMU acceptance before changing logic.

At limit20,N2 the candidate already reaches0.571429store/0.533333read. There are no within-chunk idle cycles. Preserve this case and N1/4/8/16, repeat and accumulation controls in any next experiment. The direct same-cycle credit-refund bypass was previously rejected for a compiler scheduling cycle, so do not reapply that exact change.
