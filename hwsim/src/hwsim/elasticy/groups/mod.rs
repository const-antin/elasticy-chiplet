//! Composed SCU tile configurations (`src/SCU/Groups/`).

pub mod adapters;
pub mod compute_direct;
pub mod egress_forwarder;
pub mod io_3meta;
pub mod io_3meta_pmu;
pub mod matmul_0pre_0post;
pub mod meta_chain_3;
pub mod pmu_3meta_compute;

pub use compute_direct::{ComputeDirect, ComputeDirectConfig};
pub use egress_forwarder::{EgressForwarder, EgressForwarderConfig, EgressTarget};
pub use io_3meta::{Io3Meta, Io3MetaConfig};
pub use io_3meta_pmu::{Io3MetaPmu, Io3MetaPmuConfig};
pub use matmul_0pre_0post::{Matmul0Pre0Post, Matmul0Pre0PostConfig};
pub use meta_chain_3::{MetaChain3, MetaChain3Config};
pub use pmu_3meta_compute::{Pmu3MetaCompute, Pmu3MetaComputeConfig, ScanPmuConfig};
