#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::{
    graph::tile::SymTileDim,
    hwsim_df::{
        data::{Message, Ref, TaggedTile, Tile},
        operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
    },
    scalar::Scalar,
};

// --- KvCacheRead (2 inputs: idx, seq_len) --------------------------------

#[context_macro]
pub struct KvCacheRead {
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

impl KvCacheRead {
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

impl Context for KvCacheRead {
    fn init(&mut self) {}

    fn run(&mut self) {
        let tag = self.label.as_deref().unwrap_or("KvCacheRead");
        loop {
            match (self.idx.peek(), self.seq_len.peek()) {
                (PeekResult::Closed, _) | (_, PeekResult::Closed) => {
                    panic!("KvCacheRead: input channel closed without Message::End");
                }
                (PeekResult::Nothing(ta), _) => advance_on_nothing(&self.time, ta),
                (_, PeekResult::Nothing(tb)) => advance_on_nothing(&self.time, tb),
                (PeekResult::Something(ea), PeekResult::Something(eb)) => {
                    let tmax = ea.time.max(eb.time);
                    wait_until(&self.time, tmax);
                    let a = self.idx.dequeue(&self.time).unwrap().data;
                    let b = self.seq_len.dequeue(&self.time).unwrap().data;

                    eprintln!("[hwsim-df {tag}] idx: {:?}", a);
                    eprintln!("[hwsim-df {tag}] seq_len: {:?}", b);

                    let a_end = matches!(a, Message::End);
                    let b_end = matches!(b, Message::End);

                    if a_end && b_end {
                        enqueue_now(&self.time, &self.output, Message::End);
                        self.time.incr_cycles(1);
                        return;
                    } else if a_end || b_end {
                        panic!("KvCacheRead: streams desynchronised at End");
                    }

                    self.time.incr_cycles(1);
                }
            }
        }
    }
}

// --- KvCacheWrite (3 inputs: idx, seq_len, wdata) -------------------------

#[context_macro]
pub struct KvCacheWrite {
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

impl KvCacheWrite {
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

impl Context for KvCacheWrite {
    fn init(&mut self) {}

    fn run(&mut self) {
        let tag = self.label.as_deref().unwrap_or("KvCacheWrite");
        loop {
            match (self.idx.peek(), self.seq_len.peek(), self.wdata.peek()) {
                (PeekResult::Closed, _, _)
                | (_, PeekResult::Closed, _)
                | (_, _, PeekResult::Closed) => {
                    panic!("KvCacheWrite: input channel closed without Message::End");
                }
                (PeekResult::Nothing(ta), _, _) => advance_on_nothing(&self.time, ta),
                (_, PeekResult::Nothing(tb), _) => advance_on_nothing(&self.time, tb),
                (_, _, PeekResult::Nothing(tc)) => advance_on_nothing(&self.time, tc),
                (PeekResult::Something(ea), PeekResult::Something(eb), PeekResult::Something(ec)) => {
                    let tmax = ea.time.max(eb.time).max(ec.time);
                    wait_until(&self.time, tmax);

                    let a = self.idx.dequeue(&self.time).unwrap().data;
                    let b = self.seq_len.dequeue(&self.time).unwrap().data;
                    let c = self.wdata.dequeue(&self.time).unwrap().data;

                    eprintln!("[hwsim-df {tag}] idx: {:?}", a);
                    eprintln!("[hwsim-df {tag}] seq_len: {:?}", b);
                    eprintln!("[hwsim-df {tag}] wdata: {:?}", c);

                    let a_end = matches!(a, Message::End);
                    let b_end = matches!(b, Message::End);
                    let c_end = matches!(c, Message::End);

                    if a_end && b_end && c_end {
                        self.time.incr_cycles(1);
                        return;
                    } else if a_end || b_end || c_end {
                        panic!("KvCacheWrite: streams desynchronised at End");
                    }

                    self.time.incr_cycles(1);
                }
            }
        }
    }
}
