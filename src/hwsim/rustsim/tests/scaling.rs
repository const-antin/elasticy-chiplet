//! Creditless cross-chip scaling test suite, organized by difficulty tier
//! (see `tests/scaling/` -- each `tierN_*` module is self-contained and
//! ordered easy -> hard; a failure in an earlier tier should be fixed before
//! trusting any later one, since later tiers build on the same wiring
//! helpers in `common`).

#[path = "scaling/common.rs"]
mod common;

#[path = "scaling/tier1_topology_connectivity.rs"]
mod tier1_topology_connectivity;

#[path = "scaling/tier2_link_stress.rs"]
mod tier2_link_stress;

#[path = "scaling/tier3_hierarchical_topology.rs"]
mod tier3_hierarchical_topology;

#[path = "scaling/tier4_cross_chip_compute.rs"]
mod tier4_cross_chip_compute;

#[path = "scaling/tier5_reconfig_and_convergence.rs"]
mod tier5_reconfig_and_convergence;

#[path = "scaling/tier6_adversarial_and_utilization.rs"]
mod tier6_adversarial_and_utilization;
