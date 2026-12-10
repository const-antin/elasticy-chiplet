#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::compiler::{
    graph::tile::SymTileDim,
    df::{
        data::{Message, Ref, TaggedTile, Tile},
        operators::{
            address_readers::{derive_meta, emit_dynamic_burst},
            helpers::{advance_on_nothing, enqueue_now, wait_until},
        },
    },
    scalar::Scalar,
};

// --- IndexedRangeReader (2 inputs: idx, seq_len) --------------------------------

#[context_macro]
pub struct IndexedRangeReader {
    label: Option<String>,
    idx: Receiver<Message>,
    seq_len: Receiver<Message>,
    output: Sender<Message>,
    row_offset: u64,
    file_path_id: usize,
    tile_size: Option<[SymTileDim; 2]>,
    transposed_read: bool,
    tensor_shape_tiled: Vec<SymTileDim>,
    out_shape_tiled: Vec<SymTileDim>,
    stride_tiled: Vec<SymTileDim>,
    dtype: Scalar,
    trigger_rank: usize,
    par_offset: usize,
}

impl IndexedRangeReader {
    pub fn new(
        idx: Receiver<Message>,
        seq_len: Receiver<Message>,
        output: Sender<Message>,
        row_offset: u64,
        file_path_id: usize,
        tile_size: Option<[SymTileDim; 2]>,
        transposed_read: bool,
        tensor_shape_tiled: Vec<SymTileDim>,
        out_shape_tiled: Vec<SymTileDim>,
        stride_tiled: Vec<SymTileDim>,
        dtype: Scalar,
        trigger_rank: usize,
        par_offset: usize,
    ) -> Self {
        Self::new_labeled(
            idx,
            seq_len,
            output,
            row_offset,
            file_path_id,
            tile_size,
            transposed_read,
            tensor_shape_tiled,
            out_shape_tiled,
            stride_tiled,
            dtype,
            trigger_rank,
            par_offset,
            None,
        )
    }

    pub fn new_labeled(
        idx: Receiver<Message>,
        seq_len: Receiver<Message>,
        output: Sender<Message>,
        row_offset: u64,
        file_path_id: usize,
        tile_size: Option<[SymTileDim; 2]>,
        transposed_read: bool,
        tensor_shape_tiled: Vec<SymTileDim>,
        out_shape_tiled: Vec<SymTileDim>,
        stride_tiled: Vec<SymTileDim>,
        dtype: Scalar,
        trigger_rank: usize,
        par_offset: usize,
        label: Option<String>,
    ) -> Self {
        let s = Self {
            label,
            idx,
            seq_len,
            output,
            row_offset,
            file_path_id,
            tile_size,
            transposed_read,
            tensor_shape_tiled,
            out_shape_tiled,
            stride_tiled,
            dtype,
            trigger_rank,
            par_offset,
            context_info: ContextInfo::default(),
        };
        s.idx.attach_receiver(&s);
        s.seq_len.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}

impl Context for IndexedRangeReader {
    fn init(&mut self) {}

    fn run(&mut self) {
        let tag = self.label.as_deref().unwrap_or("IndexedRangeReader");
        // KV-cache tile shapes are always statically known, so the `Dynamic` fallback
        // extent is never exercised; see `AddressReaderRef`'s dfsim mapping for the
        // config-driven version used by non-fused readers.
        let meta = derive_meta(&self.out_shape_tiled, 1);
        let trigger_rank = self.trigger_rank.min(255) as u8;

        loop {
            match (self.idx.peek(), self.seq_len.peek()) {
                (PeekResult::Closed, _) | (_, PeekResult::Closed) => {
                    panic!("{tag}: input channel closed without Message::End");
                }
                (PeekResult::Nothing(t), _) => advance_on_nothing(&self.time, t),
                (_, PeekResult::Nothing(t)) => advance_on_nothing(&self.time, t),
                (PeekResult::Something(ea), PeekResult::Something(eb)) => {
                    wait_until(&self.time, ea.time.max(eb.time));

                    let idx_msg = self.idx.dequeue(&self.time).unwrap().data;
                    let seq_msg = self.seq_len.dequeue(&self.time).unwrap().data;
                    self.time.incr_cycles(1);

                    match (idx_msg, seq_msg) {
                        (Message::End, Message::End) => {
                            enqueue_now(&self.time, &self.output, Message::End);
                            self.time.incr_cycles(1);
                            return;
                        }
                        (Message::End, _) | (_, Message::End) => {
                            panic!("{tag}: idx/seq_len streams desynchronised at End");
                        }
                        (Message::Tile(idx_t), Message::Tile(seq_t)) => {
                            assert_eq!(
                                idx_t.st, seq_t.st,
                                "{tag}: idx and seq_len must carry matching stop rank"
                            );
                            assert_eq!(
                                idx_t.t_st, seq_t.t_st,
                                "{tag}: idx and seq_len must carry matching logical-tile stop rank"
                            );

                            // idx's actual value only feeds real address arithmetic
                            // (unmodeled off-chip memory here); seq_len's value drives
                            // the ragged inner loop of address-reader-ref bursts.
                            let seq_len_val = seq_t.tile.data as usize;
                            eprintln!(
                                "[{tag}] request: idx={:?} seq_len={}",
                                idx_t.tile.data, seq_len_val
                            );

                            for i in 0..seq_len_val {
                                let is_last = i + 1 == seq_len_val;
                                // Only the final ragged address folds the request's own
                                // stop rank into the triggered burst (BSV `CacheReadAddrGen`:
                                // last address bumps stop_level by one; earlier ones don't).
                                let (input_st, input_t_st) = if is_last {
                                    (idx_t.st + 1, idx_t.t_st + 1)
                                } else {
                                    (0, 0)
                                };
                                emit_dynamic_burst(
                                    &self.time,
                                    &self.output,
                                    &meta,
                                    trigger_rank,
                                    input_t_st,
                                    input_st,
                                );
                            }
                        }
                        (a, b) => panic!(
                            "{tag}: unsupported idx/seq_len message pair: {:?} / {:?}",
                            a, b
                        ),
                    }
                }
            }
        }
    }
}

// --- IndexedRangeWriter (3 inputs: idx, seq_len, wdata) -------------------------

#[context_macro]
pub struct IndexedRangeWriter {
    label: Option<String>,
    idx: Receiver<Message>,
    seq_len: Receiver<Message>,
    wdata: Receiver<Message>,
    row_offset: u64,
    repeat_count: usize,
    file_path_id: usize,
    tile_size: Option<[SymTileDim; 2]>,
    tensor_shape_tiled: Vec<SymTileDim>,
    base_addr_byte: usize,
    dtype: Scalar,
    scale_row: Option<usize>,
    scale_col: Option<usize>,
}

impl IndexedRangeWriter {
    pub fn new(
        idx: Receiver<Message>,
        seq_len: Receiver<Message>,
        wdata: Receiver<Message>,
        row_offset: u64,
        repeat_count: usize,
        file_path_id: usize,
        tile_size: Option<[SymTileDim; 2]>,
        tensor_shape_tiled: Vec<SymTileDim>,
        base_addr_byte: usize,
        dtype: Scalar,
        scale_row: Option<usize>,
        scale_col: Option<usize>,
    ) -> Self {
        Self::new_labeled(
            idx,
            seq_len,
            wdata,
            row_offset,
            repeat_count,
            file_path_id,
            tile_size,
            tensor_shape_tiled,
            base_addr_byte,
            dtype,
            scale_row,
            scale_col,
            None,
        )
    }

    pub fn new_labeled(
        idx: Receiver<Message>,
        seq_len: Receiver<Message>,
        wdata: Receiver<Message>,
        row_offset: u64,
        repeat_count: usize,
        file_path_id: usize,
        tile_size: Option<[SymTileDim; 2]>,
        tensor_shape_tiled: Vec<SymTileDim>,
        base_addr_byte: usize,
        dtype: Scalar,
        scale_row: Option<usize>,
        scale_col: Option<usize>,
        label: Option<String>,
    ) -> Self {
        let s = Self {
            label,
            idx,
            seq_len,
            wdata,
            row_offset,
            repeat_count,
            file_path_id,
            tile_size,
            tensor_shape_tiled,
            base_addr_byte,
            dtype,
            scale_row,
            scale_col,
            context_info: ContextInfo::default(),
        };
        s.idx.attach_receiver(&s);
        s.seq_len.attach_receiver(&s);
        s.wdata.attach_receiver(&s);
        s
    }
}

impl Context for IndexedRangeWriter {
    fn init(&mut self) {}

    fn run(&mut self) {
        // TEMPORARY: the desync assertion below is disabled so we can observe
        // the raw idx/seq_len/wdata streams even when they don't End in lockstep.
        // Each stream is drained independently (whichever has data is dequeued,
        // in no fixed order) and we quit once every stream has produced its own End.
        let tag = self.label.as_deref().unwrap_or("IndexedRangeWriter");
        let mut idx_done = false;
        let mut seq_len_done = false;
        let mut wdata_done = false;

        while !idx_done || !seq_len_done || !wdata_done {
            let mut progressed = false;
            let mut nothing_until = None;

            if !idx_done {
                match self.idx.peek() {
                    PeekResult::Closed => {
                        eprintln!("[hwsim-df {tag}] idx: Closed (no End seen)");
                        idx_done = true;
                        progressed = true;
                    }
                    PeekResult::Nothing(t) => {
                        nothing_until = Some(match nothing_until {
                            Some(m) if m < t => m,
                            _ => t,
                        });
                    }
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let msg = self.idx.dequeue(&self.time).unwrap().data;
                        eprintln!("[hwsim-df {tag}] idx: {:?}", msg);
                        idx_done = matches!(msg, Message::End);
                        progressed = true;
                    }
                }
            }

            if !seq_len_done {
                match self.seq_len.peek() {
                    PeekResult::Closed => {
                        eprintln!("[hwsim-df {tag}] seq_len: Closed (no End seen)");
                        seq_len_done = true;
                        progressed = true;
                    }
                    PeekResult::Nothing(t) => {
                        nothing_until = Some(match nothing_until {
                            Some(m) if m < t => m,
                            _ => t,
                        });
                    }
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let msg = self.seq_len.dequeue(&self.time).unwrap().data;
                        eprintln!("[hwsim-df {tag}] seq_len: {:?}", msg);
                        seq_len_done = matches!(msg, Message::End);
                        progressed = true;
                    }
                }
            }

            if !wdata_done {
                match self.wdata.peek() {
                    PeekResult::Closed => {
                        eprintln!("[hwsim-df {tag}] wdata: Closed (no End seen)");
                        wdata_done = true;
                        progressed = true;
                    }
                    PeekResult::Nothing(t) => {
                        nothing_until = Some(match nothing_until {
                            Some(m) if m < t => m,
                            _ => t,
                        });
                    }
                    PeekResult::Something(el) => {
                        wait_until(&self.time, el.time);
                        let msg = self.wdata.dequeue(&self.time).unwrap().data;
                        eprintln!("[hwsim-df {tag}] wdata: {:?}", msg);
                        wdata_done = matches!(msg, Message::End);
                        progressed = true;
                    }
                }
            }

            if progressed {
                self.time.incr_cycles(1);
            } else if let Some(t) = nothing_until {
                advance_on_nothing(&self.time, t);
            }
        }
    }
}
