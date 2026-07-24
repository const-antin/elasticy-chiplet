//! Global registry mapping each [`ChannelID`] back to the protobuf operator
//! output that minted it: `(producer_op_id, out_stream_idx)`.
//!
//! Both downstream simulators load the *same* protobuf and create a fresh
//! `ChannelID` per `(producer_op_id, out_stream_idx)` in
//! [`crate::simple_step_perf_parser`]. The raw `ChannelID` value is run-local
//! (a process-global atomic counter, see `dam::channel::ChannelID`), so it
//! cannot be used to correlate the two sims directly. The *origin* tuple,
//! however, is derived purely from protobuf topology and is therefore stable
//! across both pipelines.
//!
//! We record that origin here at channel-creation time and expose a
//! [`corr_key`] string `"{op_id}:{out_idx}"` used as the cross-simulator
//! correlation tag. Because `ChannelID`s are globally unique within a process,
//! this registry can accumulate entries from multiple graph loads without key
//! collisions.
//!
//! Synthetic edges minted by later passes (tree passes, downtiling) call
//! `ChannelID::new()` directly and are *not* recorded here, so [`corr_key`]
//! returns `None` for them — which is exactly correct, since they have no
//! protobuf-level identity and are not comparable across simulators.

use std::collections::HashMap;
use std::sync::{LazyLock, Mutex};

use dam::channel::ChannelID;

/// `ChannelID` -> `(producer_op_id, out_stream_idx)`.
static REGISTRY: LazyLock<Mutex<HashMap<ChannelID, (u32, u32)>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

/// Record the protobuf origin of a freshly minted channel. Idempotent: the
/// first recorded origin for a given `ChannelID` wins (a `ChannelID` is only
/// minted once, so re-records should not normally occur).
pub fn record(cid: ChannelID, op_id: u32, out_idx: u32) {
    if let Ok(mut reg) = REGISTRY.lock() {
        reg.entry(cid).or_insert((op_id, out_idx));
    }
}

/// Look up the `(producer_op_id, out_stream_idx)` origin of a channel, if known.
pub fn lookup(cid: &ChannelID) -> Option<(u32, u32)> {
    REGISTRY.lock().ok().and_then(|reg| reg.get(cid).copied())
}

/// Propagate provenance from a `parent` channel to a `child` channel derived
/// from it (e.g. by the downtiler's parallel replication / scatter-gather
/// adapters, or any later pass that re-mints a channel for the same logical
/// edge). No-op if `parent` has no recorded origin. The `child` keeps its first
/// recorded origin.
///
/// All physical channels derived from one protobuf edge therefore share the
/// same correlation key (the logical edge), so downstream analysis aggregates
/// fan-out / parallel lanes naturally.
pub fn inherit(parent: ChannelID, child: ChannelID) {
    if let Ok(mut reg) = REGISTRY.lock() {
        if let Some(&origin) = reg.get(&parent) {
            reg.entry(child).or_insert(origin);
        }
    }
}

/// The cross-simulator correlation key `"{op_id}:{out_idx}"` for a channel, or
/// `None` for channels with no recorded protobuf origin (synthetic edges).
pub fn corr_key(cid: &ChannelID) -> Option<String> {
    lookup(cid).map(|(op, idx)| format!("{op}:{idx}"))
}
