//! Address reader DAM contexts matching BSV `ReconfigurableIOUnit.bsv`:
//! [`LinearAddressReader`] ↔ `mkAR_Linear`, [`DynamicAddressReader`] ↔ `mkAR_Dynamic`,
//! [`RandomAddressReaderSim`] ↔ `mkAR_Random`.
//!
//! Shape walking (`derive_meta` / `stop_of` / `bump` / `will_be_done`) mirrors the BSV 8-D
//! counter logic exactly.  Credits are **not** modeled (functional tile counts only).

use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::{
    graph::tile::SymTileDim,
    hwsim_df::{
        data::{Message, TaggedTile, Tile},
        operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
    },
};

// BSV MAX_RANK = 8
const MAX_RANK: usize = 8;

// ---------------------------------------------------------------------------
// BSV `derive_meta`: from `out_shape`, compute extent / active / lastDim.
// ---------------------------------------------------------------------------

struct ReaderMeta {
    extent: [u32; MAX_RANK],
    active: [bool; MAX_RANK],
    last_dim: u8,
    total_tiles: u32,
}

fn derive_meta(out_shape: &[SymTileDim], dynamic_default: usize) -> ReaderMeta {
    let mut extent = [1u32; MAX_RANK];
    let mut active = [false; MAX_RANK];
    let mut last_dim: u8 = 0;
    let mut total_tiles: u32 = 1;

    for d in 0..out_shape.len().min(MAX_RANK) {
        // BSV: Bool a = (osh != 0); ext[d] = a ? osh : 1;
        let (a, e) = match &out_shape[d] {
            SymTileDim::Static(0) => (false, 1u32),
            SymTileDim::Static(n) => (true, (*n).max(1) as u32),
            SymTileDim::Dynamic(_) => (true, dynamic_default.max(1) as u32),
        };
        active[d] = a;
        extent[d] = e;
        if a {
            last_dim += 1;
            total_tiles = total_tiles.saturating_mul(e);
        }
    }

    ReaderMeta { extent, active, last_dim, total_tiles }
}

// ---------------------------------------------------------------------------
// BSV `stopOf` — dim MAX_RANK-1 fastest (PyTorch order).
// ---------------------------------------------------------------------------

fn stop_of(
    idx: &[u32; MAX_RANK],
    ext: &[u32; MAX_RANK],
    active: &[bool; MAX_RANK],
) -> u8 {
    let mut st: u8 = 0;
    let mut carry = true;
    let mut active_dims_seen: u8 = 0;
    for d in (0..MAX_RANK).rev() {
        if active[d] {
            active_dims_seen += 1;
            let end_d = idx[d] + 1 == ext[d];
            if carry && end_d {
                st = active_dims_seen;
            }
            carry = carry && end_d;
        }
    }
    st
}

// ---------------------------------------------------------------------------
// BSV `atFinalPos`
// ---------------------------------------------------------------------------

fn at_final_pos(
    idx: &[u32; MAX_RANK],
    ext: &[u32; MAX_RANK],
    active: &[bool; MAX_RANK],
) -> bool {
    let mut at_final = true;
    for d in 0..MAX_RANK {
        if active[d] {
            at_final = at_final && (idx[d] + 1 == ext[d]);
        }
    }
    at_final
}

// ---------------------------------------------------------------------------
// BSV `bump` — N-D counter, dim MAX_RANK-1 fastest.
// Returns `true` when the counter wrapped around (all indices back to 0).
// ---------------------------------------------------------------------------

fn bump(
    idx: &mut [u32; MAX_RANK],
    ext: &[u32; MAX_RANK],
    active: &[bool; MAX_RANK],
) -> bool {
    for d in (0..MAX_RANK).rev() {
        if active[d] {
            if idx[d] + 1 < ext[d] {
                idx[d] += 1;
                return false;
            }
            idx[d] = 0;
        }
    }
    true
}

// ---------------------------------------------------------------------------
// BSV `stopFor` (AR_Random)
// ---------------------------------------------------------------------------

fn stop_for(r: u32, c: u32, sr: u32, sc: u32) -> u8 {
    let end_c = c + 1 == sc;
    let end_r = r + 1 == sr;
    if end_c && end_r { 2 }
    else if end_c { 1 }
    else { 0 }
}

// ============================= AR_Linear ====================================

/// BSV `mkAR_Linear`: parameterized by `out_shape`, walks the shape emitting tiles
/// with correct `st` / `end` tokens.  Input edge is drained after all tiles are
/// emitted (no credit modeling — BSV AR_Linear has no `recv` interface).
#[context_macro]
pub struct LinearAddressReader {
    out_shape: Vec<SymTileDim>,
    dynamic_default: usize,
    input: Receiver<Message>,
    output: Sender<Message>,
}

impl LinearAddressReader {
    pub fn new(
        out_shape: Vec<SymTileDim>,
        dynamic_default: usize,
        input: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            out_shape,
            dynamic_default,
            input,
            output,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for LinearAddressReader {
    fn init(&mut self) {}

    fn run(&mut self) {
        // BSV derive_meta
        let meta = derive_meta(&self.out_shape, self.dynamic_default);
        let mut idx = [0u32; MAX_RANK];

        // BSV run rule — walk indices, emit tiles
        loop {
            let st = stop_of(&idx, &meta.extent, &meta.active);
            let at_fin = at_final_pos(&idx, &meta.extent, &meta.active);
            // BSV: Bool willBeDone = ((st == lastDim && lastDim != 0) || atFinalPos);
            let will_done = (meta.last_dim != 0 && st == meta.last_dim) || at_fin;

            enqueue_now(
                &self.time,
                &self.output,
                Message::Tile(TaggedTile {
                    tile: Tile::default(),
                    st,
                    end: will_done,
                }),
            );
            self.time.incr_cycles(1);

            if will_done {
                break;
            }
            if bump(&mut idx, &meta.extent, &meta.active) {
                break;
            }
        }

        // Drain input so the upstream sender does not deadlock (see module doc).
        loop {
            match self.input.peek() {
                PeekResult::Closed => break,
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let _ = self.input.dequeue(&self.time);
                    self.time.incr_cycles(1);
                }
            }
        }
    }
}

// ============================ AR_Dynamic ====================================

/// BSV `mkAR_Dynamic`: on each qualifying input pulse (`st >= trigger_rank`),
/// emits the full shape walk as a burst.  Last tile's stop/end are modified per BSV:
///
/// ```text
/// StopToken new_st = isLast ? st + input_st - trigger_rank : st;
/// EndToken end_token = (isLast && input_end) ? 1 : 0;
/// ```
///
/// Non-qualifying inputs (`st < trigger_rank`) are consumed and discarded (BSV
/// `accept` returns `True` for `below_rank` messages).
#[context_macro]
pub struct DynamicAddressReader {
    out_shape: Vec<SymTileDim>,
    dynamic_default: usize,
    trigger_rank: u8,
    input: Receiver<Message>,
    output: Sender<Message>,
}

impl DynamicAddressReader {
    pub fn new(
        out_shape: Vec<SymTileDim>,
        dynamic_default: usize,
        trigger_rank: u8,
        input: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            out_shape,
            dynamic_default,
            trigger_rank,
            input,
            output,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for DynamicAddressReader {
    fn init(&mut self) {}

    fn run(&mut self) {
        let meta = derive_meta(&self.out_shape, self.dynamic_default);

        loop {
            // BSV: wait for qualifying pulse (st >= trigger_rank)
            let (input_st, input_end) = loop {
                match self.input.peek() {
                    PeekResult::Closed => return,
                    PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let m = self.input.dequeue(&self.time).unwrap().data;
                        self.time.incr_cycles(1);
                        match m {
                            Message::Tile(t) => {
                                if t.st >= self.trigger_rank {
                                    break (t.st, t.end);
                                }
                                // below trigger_rank: consumed, no burst (BSV: accept, no emit)
                            }
                            Message::Ref(r) => {
                                if r.stop || r.st >= self.trigger_rank {
                                    break (r.st, r.end);
                                }
                            }
                        }
                    }
                }
            };

            // BSV: emit full burst (totalTiles tiles), walking the shape
            let mut idx = [0u32; MAX_RANK];
            let mut emitted: u32 = 0;

            loop {
                let st = stop_of(&idx, &meta.extent, &meta.active);
                emitted += 1;
                let is_last = emitted == meta.total_tiles;

                // BSV: StopToken new_st = isLast ? st + input_st - trigger_rank : st;
                let out_st = if is_last {
                    st.wrapping_add(input_st).wrapping_sub(self.trigger_rank)
                } else {
                    st
                };

                // BSV: EndToken end_token = (isLast && tpl_4(inner_tuple) == 1) ? 1 : 0;
                let out_end = is_last && input_end;

                enqueue_now(
                    &self.time,
                    &self.output,
                    Message::Tile(TaggedTile {
                        tile: Tile::default(),
                        st: out_st,
                        end: out_end,
                    }),
                );
                self.time.incr_cycles(1);

                if is_last {
                    break;
                }
                if bump(&mut idx, &meta.extent, &meta.active) {
                    break;
                }
            }
        }
    }
}

// ============================ AR_Random =====================================

/// BSV `mkAR_Random`: each input address triggers emission of a `scale_row × scale_col`
/// block with BSV `stopFor` stop-token semantics.
#[context_macro]
pub struct RandomAddressReaderSim {
    scale_row: u32,
    scale_col: u32,
    input: Receiver<Message>,
    output: Sender<Message>,
}

impl RandomAddressReaderSim {
    pub fn new(
        scale_row: u32,
        scale_col: u32,
        input: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        let s = Self {
            scale_row,
            scale_col,
            input,
            output,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for RandomAddressReaderSim {
    fn init(&mut self) {}

    fn run(&mut self) {
        let sr = self.scale_row;
        let sc = self.scale_col;

        loop {
            // BSV: wait for address input
            match self.input.peek() {
                PeekResult::Closed => return,
                PeekResult::Nothing(t) => {
                    advance_on_nothing(&self.time, t);
                    continue;
                }
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let _ = self.input.dequeue(&self.time);
                    self.time.incr_cycles(1);
                }
            }

            // BSV: emit sr × sc block (row-major, stopFor)
            for r in 0..sr {
                for c in 0..sc {
                    let st = stop_for(r, c, sr, sc);
                    let is_last = (r + 1 == sr) && (c + 1 == sc);

                    enqueue_now(
                        &self.time,
                        &self.output,
                        Message::Tile(TaggedTile {
                            tile: Tile::default(),
                            st,
                            end: is_last,
                        }),
                    );
                    self.time.incr_cycles(1);
                }
            }
        }
    }
}
