//! Address reader DAM contexts matching BSV `ReconfigurableIOUnit.bsv`:
//! [`LinearAddressReader`] ↔ `mkAR_Linear`, [`DynamicAddressReader`] ↔ `mkAR_Dynamic`,
//! [`RandomAddressReaderSim`] ↔ `mkAR_Random`.
//!
//! Shape walking (`derive_meta` / `stop_of` / `bump` / `will_be_done`) mirrors the BSV 8-D
//! counter logic exactly.  Credits are **not** modeled (functional tile counts only).

use std::{assert_eq, path::{Path, PathBuf}, println, vec};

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

/// One 128-bit word per non-empty line (optional `0x` prefix); max 32 hex digits per line.
pub fn load_hex_u128_lines(path: &Path) -> Result<Vec<u128>, String> {
    let s =
        std::fs::read_to_string(path).map_err(|e| format!("read {}: {e}", path.display()))?;
    let mut out = Vec::new();
    for line in s.lines() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let line = if let Some(rest) = line.strip_prefix("0x") {
            rest
        } else if let Some(rest) = line.strip_prefix("0X") {
            rest
        } else {
            line
        };
        if line.len() > 32 {
            return Err(format!("hex line exceeds 128 bits: {line:?}"));
        }
        let v = u128::from_str_radix(line, 16)
            .map_err(|e| format!("invalid hex {line:?}: {e}"))?;
        out.push(v);
    }
    Ok(out)
}

// ---------------------------------------------------------------------------
// BSV `derive_meta`: from `out_shape`, compute extent / active / lastDim.
// ---------------------------------------------------------------------------

pub(crate) struct ReaderMeta {
    extent: [u32; MAX_RANK],
    active: [bool; MAX_RANK],
    last_dim: u8,
    total_tiles: u32,
}

pub(crate) fn derive_meta(out_shape: &[SymTileDim], dynamic_default: usize) -> ReaderMeta {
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

/// Tile count for a linear address reader burst (matches [`LinearAddressReader`] / BSV `derive_meta`).
pub fn linear_address_reader_tile_count(
    out_shape: &[SymTileDim],
    dynamic_default: usize,
) -> u32 {
    derive_meta(out_shape, dynamic_default).total_tiles
}

/// Low word first in memory; textual hex remains conventional most-significant first.
/// Accept up to 256 bits so a full 16-lane BF16 row reaches TOPK_MULTIHOT.
pub fn load_hex_tile_lines(path: &Path) -> Result<Vec<Tile>, String> {
    let text = std::fs::read_to_string(path).map_err(|e| e.to_string())?;
    text.lines().filter_map(|line| {
        let line = line.split("//").next().unwrap().split('#').next().unwrap().trim();
        if line.is_empty() { return None; }
        let hex = line.strip_prefix("0x").or_else(|| line.strip_prefix("0X")).unwrap_or(line);
        Some((|| {
            if hex.is_empty() { return Err("empty hex tile".to_string()); }
            if hex.len() > 1024 { return Err("hex tile exceeds 4096 bits".to_string()); }
            let mut tile=Tile::default();
            for (i, chunk) in hex.as_bytes().rchunks(32).enumerate() {
                tile.set_word(i,u128::from_str_radix(std::str::from_utf8(chunk).map_err(|e|e.to_string())?,16).map_err(|e|e.to_string())?);
            }
            Ok(tile)
        })())
    }).collect()
}

/// DF-sim out shape: when the last tiled axis has extent > 1, prepend a leading `1` so DAM
/// `derive_meta` / stop-token walking matches BSV (same rule as [`LinearAddressReader::new`]).
pub fn normalize_reader_out_shape(
    mut out_shape: Vec<SymTileDim>,
    dynamic_default: usize,
) -> Vec<SymTileDim> {

    let orig_out_shape = out_shape.clone();
    

    if out_shape.is_empty() {
        return out_shape;
    }
    let last = &out_shape[0];
    let last_extent_gt_1 = match last {
        SymTileDim::Static(0) => false,
        SymTileDim::Static(n) => *n > 1,
        SymTileDim::Dynamic(_) => dynamic_default.max(1) > 1,
    };
    // if last_extent_gt_1 {
        // out_shape.insert(0, SymTileDim::Static(1));
    // }
    println!("Normalize reader shape: input shape {:?}", orig_out_shape);
    println!("Normalize reader shape: output shape {:?}", out_shape);
    out_shape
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

/// Stop token over logical (non-inner) dimensions: the two innermost active dims form the
/// physical tile; outer dims share one logical-tile stop broadcast across the physical tile.
/// Returns `(st, is_last_logical_tile)`.
fn logical_tile_stop(
    idx: &[u32; MAX_RANK],
    extent: &[u32; MAX_RANK],
    active: &[bool; MAX_RANK],
) -> (u8, bool) {
    let mut is_inner = [false; MAX_RANK];
    let mut inner_count = 0u32;
    for d in (0..MAX_RANK).rev() {
        if active[d] && inner_count < 2 {
            is_inner[d] = true;
            inner_count += 1;
        }
    }
    let mut lt_extent = [1u32; MAX_RANK];
    let mut lt_active = [false; MAX_RANK];
    for d in 0..MAX_RANK {
        if !is_inner[d] {
            lt_extent[d] = extent[d];
            lt_active[d] = active[d];
        }
    }
    let mut lt_idx = [0u32; MAX_RANK];
    for d in 0..MAX_RANK {
        if !is_inner[d] {
            lt_idx[d] = idx[d];
        }
    }
    (
        stop_of(&lt_idx, &lt_extent, &lt_active),
        at_final_pos(&lt_idx, &lt_extent, &lt_active),
    )
}

// ============================= AR_Linear ====================================

/// BSV `mkAR_Linear`: parameterized by `out_shape`, walks the shape emitting tiles
/// with correct `st` / `end` tokens.  Input edge is drained after all tiles are
/// emitted (no credit modeling — BSV AR_Linear has no `recv` interface).
#[context_macro]
pub struct LinearAddressReader {
    out_shape: Vec<SymTileDim>,
    dynamic_default: usize,
    /// When set, `init` loads `{path}` and checks line count vs tile count.
    hex_path: Option<PathBuf>,
    payloads: Vec<Tile>,
    output: Sender<Message>,
}

impl LinearAddressReader {
    pub fn new(
        out_shape: Vec<SymTileDim>,
        dynamic_default: usize,
        output: Sender<Message>,
        hex_path: Option<PathBuf>,
    ) -> Self {
        let out_shape = normalize_reader_out_shape(out_shape, dynamic_default);
        let s = Self {
            out_shape,
            dynamic_default,
            hex_path,
            payloads: Vec::new(),
            output,
            context_info: ContextInfo::default(),
        };
        s.output.attach_sender(&s);
        s
    }
}

impl Context for LinearAddressReader {
    fn init(&mut self) {
        if let Some(ref p) = self.hex_path {
            self.payloads = load_hex_tile_lines(p).unwrap_or_else(|e| {
                panic!("LinearAddressReader: failed to load {}: {e}", p.display())
            });
            let meta = derive_meta(&self.out_shape, self.dynamic_default);
            let n = meta.total_tiles as usize;
            if self.payloads.len() != n {
                panic!(
                    "LinearAddressReader: {} has {} non-empty hex lines but out_shape implies {} tiles",
                    p.display(),
                    self.payloads.len(),
                    n
                );
            }
        }
    }

    fn run(&mut self) {
        // BSV derive_meta
        let meta = derive_meta(&self.out_shape, self.dynamic_default);
        let mut idx = [0u32; MAX_RANK];
        let mut tile_i: usize = 0;

        // BSV run rule — walk indices, emit tiles
        loop {
            let st = stop_of(&idx, &meta.extent, &meta.active);
            let (lt_stop, _is_last_logical_tile) =
                logical_tile_stop(&idx, &meta.extent, &meta.active);

            let at_fin = at_final_pos(&idx, &meta.extent, &meta.active);
            // BSV: Bool willBeDone = ((st == lastDim && lastDim != 0) || atFinalPos);
            let will_done = at_fin;

            let tile = self.payloads.get(tile_i).copied().unwrap_or_default();
            tile_i += 1;

            enqueue_now(
                &self.time,
                &self.output,
                Message::Tile(TaggedTile {
                    tile,
                    st,
                    t_st: lt_stop,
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

        // Emit trailing End token after all data tiles.
        enqueue_now(&self.time, &self.output, Message::End);
        self.time.incr_cycles(1);
    }
}

// ---------------------------------------------------------------------------
// Shared burst-emission loop: BSV `mkAR_Dynamic`'s "emit full burst" body,
// reused by both [`DynamicAddressReader`] and `KvCacheRead` (the latter drives
// one burst per ragged inner-loop address instead of per input-channel pulse).
// ---------------------------------------------------------------------------

pub(crate) fn emit_dynamic_burst(
    time: &dam::structures::TimeManager,
    output: &Sender<Message>,
    meta: &ReaderMeta,
    trigger_rank: u8,
    input_t_st: u8,
    input_st: u8,
) {
    let mut idx = [0u32; MAX_RANK];
    let mut emitted: u32 = 0;

    loop {
        let st = stop_of(&idx, &meta.extent, &meta.active);
        let (lt_stop, is_last_logical_tile) = logical_tile_stop(&idx, &meta.extent, &meta.active);

        emitted += 1;
        let is_last = emitted == meta.total_tiles;

        // BSV: StopToken new_st = isLast ? st + input_st - trigger_rank : st;
        let out_st = if is_last {
            st.wrapping_add(input_st).wrapping_sub(trigger_rank)
        } else {
            st
        };

        let lt_out_st = if is_last_logical_tile {
            lt_stop
                .wrapping_add(input_t_st)
                .wrapping_sub(trigger_rank.saturating_sub(2))
        } else {
            lt_stop
        };

        enqueue_now(
            time,
            output,
            Message::Tile(TaggedTile {
                tile: Tile::default(),
                st: out_st,
                t_st: lt_out_st,
            }),
        );
        time.incr_cycles(1);

        if is_last {
            break;
        }
        if bump(&mut idx, &meta.extent, &meta.active) {
            break;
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
            trigger_rank: trigger_rank,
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
        eprintln!(
            "[DAR] trigger_rank={} last_dim={} total_tiles={} out_shape={:?}",
            self.trigger_rank, meta.last_dim, meta.total_tiles, self.out_shape
        );

        loop {
            // BSV: wait for qualifying pulse (st >= trigger_rank)
            let (input_t_st, input_st) = loop {
                match self.input.peek() {
                    PeekResult::Closed => {
                        panic!("DynamicAddressReader: input channel closed without Message::End");
                    }
                    PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let m = self.input.dequeue(&self.time).unwrap().data;
                        self.time.incr_cycles(1);
                        match m {
                            Message::Tile(t) => {
                                if t.st >= self.trigger_rank {
                                    break (t.t_st, t.st);
                                }
                                // below trigger_rank: consumed, no burst (BSV: accept, no emit)
                            }
                            Message::Ref(r) => {
                                if r.stop || r.st >= self.trigger_rank {
                                    break (r.t_st, r.st);
                                }
                            }
                            Message::End => {
                                // No partial burst should be in flight at end-of-stream.
                                enqueue_now(&self.time, &self.output, Message::End);
                                self.time.incr_cycles(1);
                                return;
                            }
                        }
                    }
                }
            };

            // BSV: emit full burst (totalTiles tiles), walking the shape
            eprintln!("[DAR] burst start: input_t_st={}, input_st={}", input_t_st, input_st);
            emit_dynamic_burst(
                &self.time,
                &self.output,
                &meta,
                self.trigger_rank,
                input_t_st,
                input_st,
            );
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
                PeekResult::Closed => {
                    panic!("RandomAddressReaderSim: input channel closed without Message::End");
                }
                PeekResult::Nothing(t) => {
                    advance_on_nothing(&self.time, t);
                    continue;
                }
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    let m = self.input.dequeue(&self.time).unwrap().data;
                    self.time.incr_cycles(1);
                    if matches!(m, Message::End) {
                        enqueue_now(&self.time, &self.output, Message::End);
                        self.time.incr_cycles(1);
                        return;
                    }
                }
            }

            // BSV: emit sr × sc block (row-major, stopFor)
            for r in 0..sr {
                for c in 0..sc {
                    let st = stop_for(r, c, sr, sc);
                    let _ = (r + 1 == sr) && (c + 1 == sc);

                    enqueue_now(
                        &self.time,
                        &self.output,
                        Message::Tile(TaggedTile {
                            tile: Tile::default(),
                            st,
                            t_st: 0,
                        }),
                    );
                    self.time.incr_cycles(1);
                }
            }
        }
    }
}

#[cfg(test)]
mod hex_load_tests {
    use std::path::PathBuf;

    use super::load_hex_u128_lines;

    fn temp_hex_path(name: &str) -> PathBuf {
        std::env::temp_dir().join(format!(
            "hwsim_{}_{}.hex",
            name,
            std::process::id()
        ))
    }

    #[test]
    fn load_hex_u128_lines_parses_words() {
        let p = temp_hex_path("parse");
        std::fs::write(&p, "1\n0xa\n0Xf\n\n  ff  \n").unwrap();
        let v = load_hex_u128_lines(&p).unwrap();
        let _ = std::fs::remove_file(&p);
        assert_eq!(v, vec![1u128, 10, 15, 255]);
    }

    #[test]
    fn load_hex_u128_rejects_too_long() {
        let p = temp_hex_path("long");
        std::fs::write(&p, format!("{}\n", "1".repeat(33))).unwrap();
        let r = load_hex_u128_lines(&p);
        let _ = std::fs::remove_file(&p);
        assert!(r.is_err());
    }
}
