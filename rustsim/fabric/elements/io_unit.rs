//! `ReconfigurableIOUnit` (`src/SCU/elements/ReconfigurableIOUnit.bsv`) —
//! off-chip DMA address generation/consumption. All 7 BSV sub-units are
//! ported, selected via [`super::super::configs::ReconfigurableIoUnitConfig`]:
//!
//! - `AR_Linear` walks up to 8 loop dimensions (dim 0 slowest), emitting one
//!   `sum(idx[d] * stride[d])` element per cycle with a stop token counting
//!   how many trailing active dimensions are simultaneously on their last
//!   index. `AW_Linear` is the dual: drain exactly `Π(tensor_shape)`
//!   elements, then report done.
//! - `AR_Dynamic` is `AR_Linear` gated behind a "pulse": it waits for an
//!   incoming message on its own input port whose stop token reaches
//!   `trigger_rank`, then bursts through one full loop pass before waiting
//!   for the next pulse (no ragged support).
//! - `AR_Random` reads one logical address per request and expands it into a
//!   `scale_row` x `scale_col` block of addresses; `AW_Random` is the dual
//!   sink, draining one block of data per address.
//! - `SelectGen` each stream a pre-loaded table of values, one
//!   per cycle, with BSV's fixed (not loop-derived) stop-token scheme.
//!
//! Off-chip bandwidth gating reuses [`super::super::scheduler::CreditArbiter`]
//! unchanged via [`OffchipCredit`]'s request/grant protocol, rather than
//! reimplementing credit accounting here.

use super::super::configs::ReconfigurableIoUnitConfig;
use super::super::params::NUM_PORTS;
use super::super::types::{ChannelMessage, ChannelMessageBody, Data, GlobalPortID, Tile, TileSt};
use bsv_runtime::{Fifo, Module, Reg};
use std::cell::RefCell;
use std::rc::Rc;

/// Off-chip credit wiring shared with a [`super::super::scheduler::CreditArbiter`]:
/// `requests` carries this unit's `requester_id` when it wants a credit;
/// `grants` carries it back once one is available.
pub struct OffchipCredit {
    pub requester_id: u32,
    pub requests: Rc<Fifo<u32>>,
    pub grants: Rc<Fifo<u32>>,
}

pub struct IoUnit {
    cfg: RefCell<Option<ReconfigurableIoUnitConfig>>,
    /// `AR_Linear`/`AR_Dynamic`'s current 8-D loop index (also used for
    /// `AR_Random`/`AW_Random`'s `(row, col)` block position via `idx[0..2]`).
    idx: Rc<Reg<[u32; 8]>>,
    /// `AW_Linear`/`AW_Random`'s consumed-element count; `SelectGen`'s table index.
    seen: Rc<Reg<u32>>,
    /// `AR_Random`/`AW_Random`'s currently-held logical address.
    latched: Rc<Reg<i64>>,
    /// Generic single-bit state: `AR_Dynamic`'s "currently bursting" /
    /// `AR_Random`/`AW_Random`'s "holding an address" flag.
    flag: Rc<Reg<bool>>,
    /// `AR_Dynamic`'s latched `(stop_token, end_token)` from the triggering pulse.
    pulse_tokens: Rc<Reg<(u8, u8, u8)>>,
    end_seen: Rc<Reg<bool>>,
    started: RefCell<bool>,
    offchip: Option<OffchipCredit>,
    holding_grant: RefCell<bool>,
    requested: RefCell<bool>,
    id: RefCell<GlobalPortID>,
    inputs: Vec<Rc<Fifo<ChannelMessage>>>,
    outputs: Vec<Rc<Fifo<ChannelMessage>>>,
}

impl IoUnit {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        idx: Rc<Reg<[u32; 8]>>,
        seen: Rc<Reg<u32>>,
        latched: Rc<Reg<i64>>,
        flag: Rc<Reg<bool>>,
        pulse_tokens: Rc<Reg<(u8, u8, u8)>>,
        end_seen: Rc<Reg<bool>>,
        id: GlobalPortID,
        offchip: Option<OffchipCredit>,
        inputs: Vec<Rc<Fifo<ChannelMessage>>>,
        outputs: Vec<Rc<Fifo<ChannelMessage>>>,
    ) -> Self {
        IoUnit {
            cfg: RefCell::new(None),
            idx,
            seen,
            latched,
            flag,
            pulse_tokens,
            end_seen,
            started: RefCell::new(false),
            offchip,
            holding_grant: RefCell::new(false),
            requested: RefCell::new(false),
            id: RefCell::new(id),
            inputs,
            outputs,
        }
    }

    /// Retag which `GlobalPortID` this unit's own emitted messages carry --
    /// mirrors `MetaUnit::set_id`. Must be called on every reconfigure (like
    /// `Io3Meta::set_config` does), since `Egress::eval`'s `matches_id` gate
    /// drops any output whose `msg.id.sid` doesn't match the group's
    /// currently-configured `StreamID`.
    pub fn set_id(&self, id: GlobalPortID) {
        *self.id.borrow_mut() = id;
    }

    pub fn reconfigure(&self, cfg: Option<ReconfigurableIoUnitConfig>) {
        let selected = cfg.is_some();
        *self.cfg.borrow_mut() = cfg;
        self.idx.force([0; 8]);
        self.seen.force(0);
        self.latched.force(0);
        self.flag.force(false);
        self.pulse_tokens.force((0, 0, 0));
        self.end_seen.force(!selected);
        *self.started.borrow_mut() = false;
        *self.holding_grant.borrow_mut() = false;
        *self.requested.borrow_mut() = false;
    }

    pub fn all_outputs_end_token_dequeued(&self) -> bool {
        match self.cfg.borrow().as_ref() {
            None => true,
            // `ArConst` (see its `eval` arm's doc) now emits a real end
            // token after its one real value, exactly like every other
            // finite `IoUnit` source, so the generic check applies directly.
            Some(_) => *self.started.borrow() && self.end_seen.read(),
        }
    }

    /// True if this unit may proceed this cycle (no off-chip gating
    /// configured, or a credit has been granted). Submits a request if none
    /// is already pending.
    fn want_credit(&self) -> bool {
        let oc = match &self.offchip {
            None => return true,
            Some(oc) => oc,
        };
        if *self.holding_grant.borrow() {
            return true;
        }
        if oc.grants.not_empty() && oc.grants.first() == oc.requester_id {
            oc.grants.deq();
            *self.holding_grant.borrow_mut() = true;
            return true;
        }
        if !*self.requested.borrow() && oc.requests.not_full() {
            oc.requests.enq(oc.requester_id);
            *self.requested.borrow_mut() = true;
        }
        false
    }

    fn consume_credit(&self) {
        if self.offchip.is_some() {
            *self.holding_grant.borrow_mut() = false;
            *self.requested.borrow_mut() = false;
        }
    }

    fn emit(&self, out_idx: usize, msg: ChannelMessage) {
        if let ChannelMessageBody::Inner((_, _, 1, _)) = &msg.body {
            self.end_seen.write(true);
        }
        self.outputs[out_idx].enq(msg);
    }

    /// Stream the table in row-major shape order, counting trailing closed
    /// dimensions for st. The reader emits scalar control values with t_st=0.
    /// `as_mask`: emit each table entry as [`Data::Mask128`] rather than a
    /// [`Data::Tile`]. `SelectGen` feeds a `Partition`'s selector port, and
    /// `MetaUnit`'s `Cfg::Partition` only matches `Data::Mask128` — it
    /// `continue`s on anything else, so a `Tile` selector is silently skipped
    /// forever and the partition starves.
    fn run_table_stream(&self, output_idx: usize, table: &[i64], shape: &[u32], as_mask: bool) {
        if table.is_empty() || self.end_seen.read() {
            return;
        }
        let out = &self.outputs[output_idx];
        if !out.not_full() || !self.want_credit() {
            return;
        }
        let i = self.seen.read() as usize;
        if i >= table.len() {
            return;
        }
        let is_last = i + 1 == table.len();
        let mut remaining = (i + 1) as u32;
        let mut st = 0;
        for &extent in shape.iter().rev().filter(|&&n| n != 0) {
            if remaining % extent != 0 { break; }
            st += 1;
            remaining /= extent;
        }
        let end = u8::from(is_last);
        self.emit(
            output_idx,
            ChannelMessage::inner(
                if as_mask {
                    Data::Mask128(table[i] as u128)
                } else {
                    Data::Tile(Tile::from_scalar(table[i]))
                },
                st,
                end,
                0,
                *self.id.borrow(),
            ),
        );
        self.consume_credit();
        *self.started.borrow_mut() = true;
        self.seen.write(i as u32 + 1);
    }
}

/// `logicalTileStop` (`ReconfigurableIOUnit.bsv`): the same "how many
/// trailing active dims just closed" computation as the regular stop token
/// (see `nd_loop_step`), but with the innermost two active dims -- which form
/// the physical tile -- masked out, so it only counts closures of the outer,
/// logical-tensor dims. Ragged extents are ignored here, mirroring BSV
/// (`logicalTileStop` always passes an all-False ragged vector).
fn logical_tile_stop(idx: [u32; 8], out_shape: &[u32; 8]) -> TileSt {
    let active: Vec<usize> = (0..8).filter(|&d| out_shape[d] > 0).collect();
    if active.len() <= 2 {
        return 0;
    }
    let outer = &active[..active.len() - 2];
    let mut st: TileSt = 0;
    for &d in outer.iter().rev() {
        if idx[d] + 1 >= out_shape[d] {
            st += 1;
        } else {
            break;
        }
    }
    st
}

/// Shared N-D nested-loop step for `AR_Linear`/`AR_Dynamic`: given the
/// current index, returns `(addr, stop_token, end_token, next_idx)` for the
/// element at that position, or `None` if no dimension is active. Doesn't
/// touch credit/emission state — callers decide that.
fn nd_loop_step(
    idx: [u32; 8],
    out_shape: &[u32; 8],
    stride: &[i64; 8],
    ragged: Option<(&[bool; 8], &[Option<Vec<u32>>; 8])>,
) -> Option<(i64, u8, u8, [u32; 8])> {
    let active: Vec<usize> = (0..8).filter(|&d| out_shape[d] > 0).collect();
    if active.is_empty() {
        return None;
    }
    let extent_at = |pos: usize| -> u32 {
        let d = active[pos];
        if let Some((ragged, ragged_extents)) = ragged {
            if ragged[d] && pos > 0 {
                let parent_idx = idx[active[pos - 1]] as usize;
                if let Some(v) = ragged_extents[d]
                    .as_ref()
                    .and_then(|t| t.get(parent_idx).copied())
                {
                    return v;
                }
            }
        }
        out_shape[d]
    };
    let addr: i64 = (0..8).map(|d| idx[d] as i64 * stride[d]).sum();
    let mut st = 0u8;
    for pos in (0..active.len()).rev() {
        if idx[active[pos]] + 1 >= extent_at(pos) {
            st += 1;
        } else {
            break;
        }
    }
    let end = u8::from(st as usize == active.len());
    let mut next = idx;
    for pos in (0..active.len()).rev() {
        let d = active[pos];
        let bound = extent_at(pos);
        next[d] += 1;
        if next[d] < bound {
            break;
        }
        next[d] = 0;
    }
    Some((addr, st, end, next))
}

/// Physical ports the currently-selected operator actually claims, mirroring
/// `super::super::elements::meta::claimed_ports`. Every other port -- including
/// every port when `cfg` is `None` -- is free for [`IoUnit::eval`]'s generic
/// passthrough below.
fn claimed_ports(cfg: &ReconfigurableIoUnitConfig) -> [bool; NUM_PORTS] {
    let mut claimed = [false; NUM_PORTS];
    let mut mark = |i: usize| {
        if i < NUM_PORTS {
            claimed[i] = true;
        }
    };
    match cfg {
        ReconfigurableIoUnitConfig::ArLinear(c) => mark(c.output_idx),
        ReconfigurableIoUnitConfig::AwLinear(c) => mark(c.input_idx),
        ReconfigurableIoUnitConfig::ArDynamic(c) => {
            mark(c.input_idx);
            mark(c.output_idx);
        }
        ReconfigurableIoUnitConfig::ArRandom(c) => {
            mark(c.addr_input_idx);
            mark(c.output_idx);
        }
        ReconfigurableIoUnitConfig::AwRandom(c) => {
            mark(c.addr_input_idx);
            mark(c.data_input_idx);
        }
        ReconfigurableIoUnitConfig::SelectGen(c) => mark(c.output_idx),
        ReconfigurableIoUnitConfig::ArConst(c) => mark(c.output_idx),
    }
    claimed
}

impl Module for IoUnit {
    fn eval(&self) {
        let cfg_opt = self.cfg.borrow().clone();

        // Passthrough: physical ports the active operator doesn't claim (or
        // every port when unconfigured) forward unchanged, mirroring
        // `MetaUnit::eval`'s `claimed_ports` passthrough -- otherwise a
        // group that chains a `MetaUnit` stage after this one on a port
        // this `IoUnit` doesn't touch (e.g. `packed_configs.rs`'s
        // `config_14`, whose `io1` is `None` entirely while its `Printer`
        // reads physical port 0) stalls that port's traffic forever.
        let claimed = match &cfg_opt {
            Some(c) => claimed_ports(c),
            None => [false; NUM_PORTS],
        };
        for i in 0..NUM_PORTS {
            if claimed[i] || i >= self.inputs.len() || i >= self.outputs.len() {
                continue;
            }
            let src = &self.inputs[i];
            let dst = &self.outputs[i];
            if !src.not_empty() || !dst.not_full() {
                continue;
            }
            dst.enq(src.first());
            src.deq();
        }

        let cfg = match cfg_opt {
            Some(c) => c,
            None => return,
        };
        match cfg {
            ReconfigurableIoUnitConfig::ArLinear(c) => {
                let out = &self.outputs[c.output_idx];
                if !out.not_full() || self.end_seen.read() || !self.want_credit() {
                    return;
                }
                let idx = self.idx.read();
                let Some((addr, st, end, next)) = nd_loop_step(
                    idx,
                    &c.out_shape,
                    &c.stride,
                    Some((&c.ragged, &c.ragged_extents)),
                ) else {
                    return;
                };
                let t_st = logical_tile_stop(idx, &c.out_shape);
                self.emit(
                    c.output_idx,
                    ChannelMessage::inner(
                        Data::Tile(Tile::from_scalar(addr)),
                        st,
                        end,
                        t_st,
                        *self.id.borrow(),
                    ),
                );
                self.consume_credit();
                *self.started.borrow_mut() = true;
                self.idx.write(next);
            }
            ReconfigurableIoUnitConfig::AwLinear(c) => {
                let inp = &self.inputs[c.input_idx];
                if !inp.not_empty() || self.end_seen.read() || !self.want_credit() {
                    return;
                }
                inp.deq();
                self.consume_credit();
                *self.started.borrow_mut() = true;
                let seen = self.seen.read() + 1;
                self.seen.write(seen);
                let total: u32 = c
                    .tensor_shape
                    .iter()
                    .copied()
                    .filter(|&x| x > 0)
                    .product::<u32>()
                    .max(1);
                if seen >= total {
                    self.end_seen.write(true);
                }
            }
            ReconfigurableIoUnitConfig::ArDynamic(c) => {
                if !self.flag.read() {
                    // Idle: wait for a pulse -- an incoming message whose
                    // stop token reaches `trigger_rank`. Anything weaker is
                    // dropped (this unit isn't interested in it).
                    let inp = &self.inputs[c.input_idx];
                    if !inp.not_empty() {
                        return;
                    }
                    let msg = inp.first();
                    if let ChannelMessageBody::Inner((_, st, end, t_st)) = &msg.body {
                        if *st >= c.trigger_rank {
                            self.pulse_tokens.write((*st, *end, *t_st));
                            self.flag.write(true);
                            self.idx.write([0; 8]);
                        }
                    }
                    inp.deq();
                    return;
                }
                // Bursting: emit one element of the N-D loop per cycle.
                let out = &self.outputs[c.output_idx];
                if !out.not_full() || !self.want_credit() {
                    return;
                }
                let idx = self.idx.read();
                let Some((addr, st, end, next)) = nd_loop_step(idx, &c.out_shape, &c.stride, None)
                else {
                    self.flag.write(false);
                    return;
                };
                let lt_stop = logical_tile_stop(idx, &c.out_shape);
                let is_last = end == 1;
                let (final_st, final_end, final_t_st) = if is_last {
                    let (pulse_st, pulse_end, pulse_t_st) = self.pulse_tokens.read();
                    let adj = pulse_st.saturating_sub(c.trigger_rank.saturating_sub(2));
                    // Last logical tile of the burst lifts the trigger's t_st
                    // onto it: `lt_stop + pulse_t_st - adj` (same `adj` as the
                    // physical stop token; `ReconfigurableIOUnit.bsv`'s
                    // `AR_Dynamic` `run` rule).
                    let t_st_adj = lt_stop.saturating_add(pulse_t_st).saturating_sub(adj);
                    (st.saturating_add(adj), pulse_end, t_st_adj)
                } else {
                    (st, 0, lt_stop)
                };
                self.emit(
                    c.output_idx,
                    ChannelMessage::inner(
                        Data::Tile(Tile::from_scalar(addr)),
                        final_st,
                        final_end,
                        final_t_st,
                        *self.id.borrow(),
                    ),
                );
                self.consume_credit();
                *self.started.borrow_mut() = true;
                self.idx.write(next);
                if is_last {
                    self.flag.write(false);
                }
            }
            ReconfigurableIoUnitConfig::ArRandom(c) => {
                if !self.flag.read() {
                    // Idle: wait for the next logical address.
                    let inp = &self.inputs[c.addr_input_idx];
                    if !inp.not_empty() {
                        return;
                    }
                    let msg = inp.first();
                    if let ChannelMessageBody::Inner((Data::Tile(t), _, _, _)) = &msg.body {
                        self.latched.write(t.vals[0]);
                        self.flag.write(true);
                        self.idx.write([0; 8]); // idx[0]=row, idx[1]=col
                    }
                    inp.deq();
                    return;
                }
                let out = &self.outputs[c.output_idx];
                if !out.not_full() || !self.want_credit() {
                    return;
                }
                let idx = self.idx.read();
                let (row, col) = (idx[0], idx[1]);
                let logical = self.latched.read();
                let block = c.scale_row as i64 * c.scale_col as i64;
                let addr =
                    c.base_addr + logical * block + row as i64 * c.scale_col as i64 + col as i64;
                let col_closing = col + 1 >= c.scale_col;
                let row_closing = row + 1 >= c.scale_row;
                let st = if col_closing && row_closing {
                    2
                } else if col_closing {
                    1
                } else {
                    0
                };
                let end = u8::from(col_closing && row_closing);
                // dfsim AR_Random emits t_st = 0 on every tile.
                self.emit(
                    c.output_idx,
                    ChannelMessage::inner(
                        Data::Tile(Tile::from_scalar(addr)),
                        st,
                        end,
                        0,
                        *self.id.borrow(),
                    ),
                );
                self.consume_credit();
                *self.started.borrow_mut() = true;
                let mut next = idx;
                if col_closing {
                    next[1] = 0;
                    if row_closing {
                        next[0] = 0;
                        self.flag.write(false);
                    } else {
                        next[0] += 1;
                    }
                } else {
                    next[1] += 1;
                }
                self.idx.write(next);
            }
            ReconfigurableIoUnitConfig::AwRandom(c) => {
                if !self.flag.read() {
                    let inp = &self.inputs[c.addr_input_idx];
                    if !inp.not_empty() {
                        return;
                    }
                    inp.deq();
                    self.flag.write(true);
                    self.idx.write([0; 8]); // idx[0] = position within block
                    return;
                }
                let data = &self.inputs[c.data_input_idx];
                if !data.not_empty() || self.end_seen.read() || !self.want_credit() {
                    return;
                }
                data.deq();
                self.consume_credit();
                *self.started.borrow_mut() = true;
                let block = c.scale_row * c.scale_col;
                let pos = self.idx.read()[0] + 1;
                let seen = self.seen.read() + 1;
                self.seen.write(seen);
                let total: u32 = c
                    .tensor_shape
                    .iter()
                    .copied()
                    .filter(|&x| x > 0)
                    .product::<u32>()
                    .max(1)
                    * block.max(1);
                if pos >= block {
                    self.flag.write(false);
                    self.idx.write([0; 8]);
                } else {
                    let mut next = [0u32; 8];
                    next[0] = pos;
                    self.idx.write(next);
                }
                if seen >= total {
                    self.end_seen.write(true);
                }
            }
            ReconfigurableIoUnitConfig::SelectGen(c) => {
                self.run_table_stream(c.output_idx, &c.table, &c.tensor_shape, !c.is_meta)
            }
            // `mkAR_Const` (`codegen_config.rs`'s `IOCfg::ARConst` doc): a
            // source that emits its config-literal value `c.count` times then
            // an end token. Both `value` and `count` are
            // *compile-time-known* constants (a `Scan`'s `ctr_max` from
            // `nodes::Scan.rank`, and its invocation count from
            // `nodes::Literal::count` -- the product of the `Scan`'s stream
            // axes outside the scanned one), not runtime ones, so there's no
            // ambiguity about "how many values" here: exactly `count`, one
            // per loop invocation, then stop for good.
            //
            // Emitting all `count` from this one unit (rather than one
            // per re-`reconfigure` of the hosting group) is deliberate: a
            // multi-invocation `Scan` runs every invocation under a single
            // dispatch of its group, and its `Select` needs a fresh `ctr_max`
            // for each -- the matching trigger `Counter` (`meta.rs`'s
            // `Cfg::Counter`, `max = invocations`) is the other half of that
            // pair, and `Select` blocks forever if the two run to different
            // lengths. It must nonetheless stay strictly finite. An earlier
            // version of this arm made it free-running (never stopping,
            // refilling whenever downstream had room) on the theory that "no
            // compile-time-knowable count of invocations" meant it couldn't
            // safely stop -- but that's exactly backwards: the count *is*
            // knowable, and that's what `count` now carries. Left genuinely
            // free-running, this unit instead floods its target's
            // `group_skew_depth()`-sized recv buffer (16384 deep, sized for
            // reconvergent-join skew elsewhere -- see
            // `params::GROUP_SKEW_DEPTH`) with thousands of copies nobody
            // will ever consume once its one real reader is done reading,
            // saturating shared mesh bandwidth/buffers for long enough to
            // head-of-line-block unrelated real traffic routed through the
            // same nodes -- a genuine deadlock, not mere waste (see
            // `full_stitched_flashattn.rs`'s regression test).
            ReconfigurableIoUnitConfig::ArConst(c) => {
                if self.end_seen.read() {
                    return;
                }
                let total = c.count.max(1) as u32;
                let seen = self.seen.read();
                if seen >= total {
                    return;
                }
                let out = &self.outputs[c.output_idx];
                if !out.not_full() || !self.want_credit() {
                    return;
                }
                // Stop tokens: `Select` reads `ctr_max` purely as a value and
                // ignores st/end on this port entirely (see `meta.rs`'s
                // `Cfg::Select`), so this keeps the flat st=0 form the
                // single-value case has always used and only marks the real
                // end on the last copy (which is what `emit` turns into
                // `end_seen`, and hence into this unit's drained state).
                let end = if seen + 1 >= total { 1u8 } else { 0 };
                self.emit(
                    c.output_idx,
                    ChannelMessage::inner(
                        Data::Tile(Tile::from_scalar(c.value as i64)),
                        0,
                        end,
                        0,
                        *self.id.borrow(),
                    ),
                );
                self.seen.write(seen + 1);
                self.consume_credit();
                *self.started.borrow_mut() = true;
            }
        }
    }

    fn name(&self) -> &str {
        "IoUnit"
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::elasticy::configs::{ArLinearConfig, AwLinearConfig};
    use crate::compiler::elasticy::params::NUM_PORTS;
    use crate::compiler::elasticy::types::{ComputeType, StreamID};
    use bsv_runtime::{Commit, Simulation};

    fn gid() -> GlobalPortID {
        GlobalPortID {
            sid: StreamID {
                id: 0,
                compute_type: ComputeType::IO,
            },
            pid: 0,
        }
    }

    #[allow(clippy::type_complexity)]
    fn build(
        sim: &mut Simulation,
    ) -> (
        Rc<IoUnit>,
        Vec<Rc<Fifo<ChannelMessage>>>,
        Vec<Rc<Fifo<ChannelMessage>>>,
    ) {
        let inputs: Vec<_> = (0..NUM_PORTS).map(|_| sim.fifo()).collect();
        let outputs: Vec<_> = (0..NUM_PORTS).map(|_| sim.fifo()).collect();
        let unit = Rc::new(IoUnit::new(
            sim.reg([0u32; 8]),
            sim.reg(0u32),
            sim.reg(0i64),
            sim.reg(false),
            sim.reg((0u8, 0u8, 0u8)),
            sim.reg(true),
            gid(),
            None,
            inputs.clone(),
            outputs.clone(),
        ));
        sim.add_module(unit.clone());
        (unit, inputs, outputs)
    }

    fn shape(dims: &[u32]) -> [u32; 8] {
        let mut s = [0u32; 8];
        s[..dims.len()].copy_from_slice(dims);
        s
    }
    fn strides(s: &[i64]) -> [i64; 8] {
        let mut out = [0i64; 8];
        out[..s.len()].copy_from_slice(s);
        out
    }

    #[test]
    fn ar_linear_emits_nested_loop_addresses_with_stop_tokens() {
        let mut sim = Simulation::new();
        let (unit, _inputs, outputs) = build(&mut sim);
        unit.reconfigure(Some(ReconfigurableIoUnitConfig::ArLinear(ArLinearConfig {
            output_idx: 0,
            out_shape: shape(&[2, 3]), // 2x3 = 6 elements
            stride: strides(&[10, 1]),
            ragged: [false; 8],
            ragged_extents: Default::default(),
        })));

        let mut got = Vec::new();
        for _ in 0..6 {
            sim.run_until(10, || outputs[0].not_empty());
            let msg = outputs[0].first();
            outputs[0].deq();
            outputs[0].commit();
            if let ChannelMessageBody::Inner((Data::Tile(t), st, end, _)) = msg.body {
                got.push((t.vals[0], st, end));
            } else {
                panic!("unexpected body");
            }
        }

        // Row-major 2x3: addr = i*10 + j*1 for i in 0..2, j in 0..3. Stop
        // token counts trailing dims (innermost j first) on their last index:
        // st=1 when j hits 2 (closing); st=2 when i also hits 1 (closing both).
        assert_eq!(
            got,
            vec![
                (0, 0, 0),
                (1, 0, 0),
                (2, 1, 0),
                (10, 0, 0),
                (11, 0, 0),
                (12, 2, 1),
            ]
        );
        assert!(unit.all_outputs_end_token_dequeued());
    }

    #[test]
    fn aw_linear_counts_down_to_tensor_shape_then_done() {
        let mut sim = Simulation::new();
        let (unit, inputs, _outputs) = build(&mut sim);
        unit.reconfigure(Some(ReconfigurableIoUnitConfig::AwLinear(AwLinearConfig {
            input_idx: 0,
            tensor_shape: shape(&[2, 2]), // 4 elements
        })));

        for i in 0..4u8 {
            inputs[0].enq(ChannelMessage::inner(
                Data::Tile(Tile::from_scalar(i as i64)),
                0,
                0,
                0,
                gid(),
            ));
            inputs[0].commit();
            sim.run(2);
            assert_eq!(
                unit.all_outputs_end_token_dequeued(),
                i == 3,
                "done only after the 4th element"
            );
        }
    }

    #[test]
    fn ragged_dimension_overrides_inner_extent_per_outer_index() {
        let mut sim = Simulation::new();
        let (unit, _inputs, outputs) = build(&mut sim);
        let mut ragged_extents: [Option<Vec<u32>>; 8] = Default::default();
        ragged_extents[1] = Some(vec![1, 3]); // outer idx 0 -> inner extent 1; outer idx 1 -> inner extent 3
        let mut ragged = [false; 8];
        ragged[1] = true;
        unit.reconfigure(Some(ReconfigurableIoUnitConfig::ArLinear(ArLinearConfig {
            output_idx: 0,
            out_shape: shape(&[2, 3]), // static bound 3, overridden per outer idx
            stride: strides(&[10, 1]),
            ragged,
            ragged_extents,
        })));

        let mut got = Vec::new();
        for _ in 0..4 {
            sim.run_until(10, || outputs[0].not_empty());
            let msg = outputs[0].first();
            outputs[0].deq();
            outputs[0].commit();
            if let ChannelMessageBody::Inner((Data::Tile(t), st, end, _)) = msg.body {
                got.push((t.vals[0], st, end));
            }
        }
        // Outer idx 0: only 1 inner element (ragged extent 1, closing both
        // dims at once -> st=1, not 2, since dim0's own extent is 2 and it
        // hasn't closed). Outer idx 1: 3 inner elements, last one closes both.
        assert_eq!(got, vec![(0, 1, 0), (10, 0, 0), (11, 0, 0), (12, 2, 1)]);
    }

    fn drain(
        outputs: &[Rc<Fifo<ChannelMessage>>],
        port: usize,
        sim: &mut Simulation,
        n: usize,
    ) -> Vec<(i64, u8, u8)> {
        let mut got = Vec::new();
        for _ in 0..n {
            sim.run_until(20, || outputs[port].not_empty());
            let msg = outputs[port].first();
            outputs[port].deq();
            outputs[port].commit();
            if let ChannelMessageBody::Inner((Data::Tile(t), st, end, _)) = msg.body {
                got.push((t.vals[0], st, end));
            }
        }
        got
    }

    #[test]
    fn ar_dynamic_waits_for_a_pulse_then_bursts() {
        use crate::compiler::elasticy::configs::ArDynamicConfig;
        let mut sim = Simulation::new();
        let (unit, inputs, outputs) = build(&mut sim);
        unit.reconfigure(Some(ReconfigurableIoUnitConfig::ArDynamic(
            ArDynamicConfig {
                output_idx: 0,
                input_idx: 1,
                out_shape: shape(&[2]),
                stride: strides(&[1]),
                trigger_rank: 2,
            },
        )));

        // A weak pulse (below trigger_rank) is dropped; no burst starts.
        inputs[1].enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(0)),
            1,
            0,
            0,
            gid(),
        ));
        inputs[1].commit();
        sim.run(3);
        assert!(
            !outputs[0].not_empty(),
            "weak pulse must not trigger a burst"
        );

        // A real pulse (st >= trigger_rank) starts a 2-element burst.
        inputs[1].enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(0)),
            2,
            1,
            0,
            gid(),
        ));
        inputs[1].commit();
        let got = drain(&outputs, 0, &mut sim, 2);
        // Last element's stop token is bumped by pulse_st - max(trigger_rank-2,0) = 2-0=2,
        // and its end token takes the pulse's own end token (1).
        assert_eq!(got, vec![(0, 0, 0), (1, 3, 1)]);
        assert!(unit.all_outputs_end_token_dequeued());
    }

    #[test]
    fn ar_random_expands_one_address_into_a_row_major_block() {
        use crate::compiler::elasticy::configs::ArRandomConfig;
        let mut sim = Simulation::new();
        let (unit, inputs, outputs) = build(&mut sim);
        unit.reconfigure(Some(ReconfigurableIoUnitConfig::ArRandom(ArRandomConfig {
            output_idx: 0,
            addr_input_idx: 1,
            base_addr: 100,
            scale_row: 2,
            scale_col: 2,
        })));

        inputs[1].enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(0)),
            0,
            0,
            0,
            gid(),
        ));
        inputs[1].commit();
        let got = drain(&outputs, 0, &mut sim, 4);
        assert_eq!(
            got,
            vec![(100, 0, 0), (101, 1, 0), (102, 0, 0), (103, 2, 1)]
        );
        assert!(unit.all_outputs_end_token_dequeued());
    }

    #[test]
    fn aw_random_drains_one_block_per_address() {
        use crate::compiler::elasticy::configs::AwRandomConfig;
        let mut sim = Simulation::new();
        let (unit, inputs, _outputs) = build(&mut sim);
        unit.reconfigure(Some(ReconfigurableIoUnitConfig::AwRandom(AwRandomConfig {
            data_input_idx: 0,
            addr_input_idx: 1,
            tensor_shape: shape(&[1]),
            scale_row: 2,
            scale_col: 2,
        })));

        inputs[1].enq(ChannelMessage::inner(
            Data::Tile(Tile::from_scalar(0)),
            0,
            0,
            0,
            gid(),
        ));
        inputs[1].commit();
        sim.run(2);
        for i in 0..4u8 {
            inputs[0].enq(ChannelMessage::inner(
                Data::Tile(Tile::from_scalar(i as i64)),
                0,
                0,
                0,
                gid(),
            ));
            inputs[0].commit();
            sim.run(2);
            assert_eq!(
                unit.all_outputs_end_token_dequeued(),
                i == 3,
                "done only after the 4th tile of the block"
            );
        }
    }


    #[test]
    fn unified_reader_walks_scalar_and_multidimensional_shapes() {
        use crate::compiler::elasticy::configs::SelectGenConfig;
        for (shape, expected) in [
            (vec![1, 6], vec![0, 0, 0, 0, 0, 2]),
            (vec![2, 3], vec![0, 0, 1, 0, 0, 2]),
            (vec![6, 1, 1], vec![2, 2, 2, 2, 2, 3]),
        ] {
            let mut sim = Simulation::new();
            let (unit, _, outputs) = build(&mut sim);
            unit.reconfigure(Some(ReconfigurableIoUnitConfig::SelectGen(SelectGenConfig {
                output_idx: 0, table: vec![6; 6], tensor_shape: shape, is_meta: true,
            })));
            for (i, expected_st) in expected.into_iter().enumerate() {
                sim.run_until(20, || outputs[0].not_empty());
                let msg = outputs[0].first();
                outputs[0].deq();
                outputs[0].commit();
                let ChannelMessageBody::Inner((_, st, end, t_st)) = msg.body else { panic!("expected data") };
                assert_eq!((st, end, t_st), (expected_st, u8::from(i == 5), 0));
            }
            assert!(unit.all_outputs_end_token_dequeued());
        }
    }

    #[test]
    fn unified_reader_preserves_metadata_values_and_selector_payload_types() {
        use crate::compiler::elasticy::configs::SelectGenConfig;
        for is_meta in [false, true] {
            let mut sim = Simulation::new();
            let (unit, _, outputs) = build(&mut sim);
            unit.reconfigure(Some(ReconfigurableIoUnitConfig::SelectGen(SelectGenConfig {
                output_idx: 0, table: vec![6, 7, 14], tensor_shape: vec![3, 1, 1], is_meta,
            })));
            for (i, expected) in [6, 7, 14].into_iter().enumerate() {
                sim.run_until(20, || outputs[0].not_empty());
                let msg = outputs[0].first();
                outputs[0].deq();
                outputs[0].commit();
                let ChannelMessageBody::Inner((data, st, end, t_st)) = msg.body else {
                    panic!("expected reader data");
                };
                match (is_meta, data) {
                    (true, Data::Tile(tile)) => assert_eq!(tile.vals[0], expected),
                    (false, Data::Mask128(mask)) => assert_eq!(mask, expected as u128),
                    other => panic!("wrong unified-reader payload: {other:?}"),
                }
                assert_eq!((st, end, t_st), if i == 2 { (3, 1, 0) } else { (2, 0, 0) });
            }
            assert!(unit.all_outputs_end_token_dequeued());
        }
    }
}
