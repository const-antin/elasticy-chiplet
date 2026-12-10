//! Stable, multi-hot bucket shuffle. Selectors describe rank-(R-1) items.
use super::helpers::enqueue_now;
use crate::compiler::df::data::{Message, TaggedTile, Tile};
use dam::{
    channel::{Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

fn shuffle_group(
    storage: &[(TaggedTile, u128, u128)],
    rank: u8,
    logical_rank: u8,
    num_buckets: usize,
    group_stop: u8,
    group_t_stop: u8,
) -> Vec<(TaggedTile, Vec<TaggedTile>)> {
    assert!(group_stop < 15, "Shuffle stop overflow");
    let mut buckets = std::collections::BTreeMap::<usize, Vec<TaggedTile>>::new();
    for &(mut tile, mask_lo, mask_hi) in storage {
        if num_buckets <= 128 {
            // Match BSV_PMU.bsv: validate the 128-bit local window (`mask_lo`)
            // against `num_buckets`; bits outside the local 128-bit window
            // (e.g. bit 128 drop sentinel / another shuffle's offset window) are ignored.
            assert!(
                num_buckets == 128 || mask_lo >> num_buckets == 0,
                "Shuffle mask exceeds bucket count"
            );
        } else if num_buckets < 256 {
            assert!(
                mask_hi >> (num_buckets - 128) == 0,
                "Shuffle mask exceeds bucket count"
            );
        }
        tile.st = tile.st.min(rank - 1);
        tile.t_st = tile.t_st.min(logical_rank - 1);
        for bucket in 0..num_buckets {
            let bit_set = if bucket < 128 {
                mask_lo & (1u128 << bucket) != 0
            } else {
                mask_hi & (1u128 << (bucket - 128)) != 0
            };
            if bit_set {
                buckets.entry(bucket).or_default().push(tile);
            }
        }
    }
    let last_bucket = *buckets
        .keys()
        .next_back()
        .expect("Shuffle: entirely empty shuffle groups are unsupported");
    buckets
        .into_iter()
        .map(|(bucket, mut tiles)| {
            let physical_dims = rank - logical_rank;
            let final_logical_start = tiles[..tiles.len() - 1]
                .iter()
                .rposition(|t| t.st >= physical_dims)
                .map_or(0, |i| i + 1);
            let final_t_st = if bucket == last_bucket {
                group_t_stop.checked_add(1).expect("Shuffle t_st overflow")
            } else {
                logical_rank
            };
            for tile in &mut tiles[final_logical_start..] {
                tile.t_st = final_t_st;
            }
            let last = tiles.last_mut().unwrap();
            last.st = if bucket == last_bucket {
                group_stop.checked_add(1).expect("Shuffle stop overflow")
            } else {
                rank
            };
            // Physical data stop has R-r additional levels; selector is already logical.
            let mut mask_tile = Tile::default();
            mask_tile.select(bucket);
            let mask = TaggedTile {
                tile: mask_tile,
                st: if bucket == last_bucket {
                    group_stop - (rank - 1)
                } else {
                    0
                },
                t_st: if bucket == last_bucket {
                    group_t_stop - (logical_rank - 1)
                } else {
                    0
                },
            };
            (mask, tiles)
        })
        .collect()
}

#[context_macro]
pub struct Shuffle {
    data: Receiver<Message>,
    index: Receiver<Message>,
    output: Sender<Message>,
    index_output: Sender<Message>,
    rank: u8,
    logical_rank: u8,
    num_buckets: usize,
}
impl Shuffle {
    pub fn new(
        data: Receiver<Message>,
        index: Receiver<Message>,
        output: Sender<Message>,
        index_output: Sender<Message>,
        rank: u8,
        logical_rank: u8,
        num_buckets: usize,
    ) -> Self {
        assert!(logical_rank > 0 && rank >= logical_rank && rank < u8::MAX);
        assert!((1..=256).contains(&num_buckets));
        let s = Self {
            data,
            index,
            output,
            index_output,
            rank,
            logical_rank,
            num_buckets,
            context_info: ContextInfo::default(),
        };
        s.data.attach_receiver(&s);
        s.index.attach_receiver(&s);
        s.output.attach_sender(&s);
        s.index_output.attach_sender(&s);
        s
    }
}
impl Context for Shuffle {
    fn init(&mut self) {}
    fn run(&mut self) {
        let mut storage = Vec::new();
        let mut group_open = false;
        loop {
            let index = self
                .index
                .dequeue(&self.time)
                .expect("Shuffle missing index End")
                .data;
            let index = match index {
                Message::End => {
                    assert!(!group_open, "Shuffle index ended before a group boundary");
                    assert_eq!(
                        self.data.dequeue(&self.time).unwrap().data,
                        Message::End,
                        "Shuffle data outlived index"
                    );
                    enqueue_now(&self.time, &self.output, Message::End);
                    enqueue_now(&self.time, &self.index_output, Message::End);
                    return;
                }
                Message::Tile(t) => t,
                _ => panic!("Shuffle index must be a multi-hot Tile"),
            };
            group_open = true;
            let (stop, logical_stop) = loop {
                let data = self
                    .data
                    .dequeue(&self.time)
                    .expect("Shuffle incomplete item")
                    .data;
                let tile = match data {
                    Message::Tile(t) => t,
                    _ => panic!("Shuffle incomplete tile item"),
                };
                // A dropped item is consumed but incurs no storage write.
                let mask_hi = if self.num_buckets > 128 { index.tile.upper } else { 0 };
                if index.tile.data != 0 || mask_hi != 0 {
                    storage.push((tile, index.tile.data, mask_hi));
                    self.time.incr_cycles(1);
                }
                if tile.st >= self.rank - 1 {
                    // The closing item may be dropped, so its logical boundary
                    // must not be recovered from the last retained payload.
                    break (tile.st, tile.t_st);
                }
            };
            assert_eq!(
                Some(stop),
                index.st.checked_add(self.rank - 1),
                "Shuffle input and index stop levels do not match"
            );
            if stop >= self.rank {
                for (mask, tiles) in shuffle_group(
                    &storage,
                    self.rank,
                    self.logical_rank,
                    self.num_buckets,
                    stop,
                    logical_stop,
                ) {
                    enqueue_now(&self.time, &self.index_output, Message::Tile(mask));
                    for tile in tiles {
                        enqueue_now(&self.time, &self.output, Message::Tile(tile));
                        self.time.incr_cycles(1);
                    }
                }
                storage.clear();
                group_open = false;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::compiler::df::data::{TaggedTile, Tile};
    fn tile(data: u128, st: u8, t_st: u8) -> TaggedTile {
        TaggedTile {
            tile: Tile { data , ..Default::default() },
            st,
            t_st,
        }
    }
    fn run_ready_streams(
        data: Vec<TaggedTile>,
        masks: Vec<TaggedTile>,
        rank: u8,
        logical_rank: u8,
    ) -> (bool, Vec<(u64, Message)>, Vec<(u64, Message)>) {
        use dam::{
            simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions},
            utility_contexts::FunctionContext,
        };
        use std::sync::{Arc, Mutex};
        let mut pb = ProgramBuilder::default();
        let (ds, dr) = pb.unbounded();
        let (is, ir) = pb.unbounded();
        let (os, or) = pb.unbounded();
        let (ms, mr) = pb.unbounded();
        // Supply every beat at time zero so producer pacing cannot conceal a
        // spurious storage-write cycle for a dropped beat.
        for (sender, values) in [(ds, data), (is, masks)] {
            let mut source = FunctionContext::new();
            sender.attach_sender(&source);
            source.set_run(move |time| {
                for value in values
                    .into_iter()
                    .map(Message::Tile)
                    .chain(std::iter::once(Message::End))
                {
                    enqueue_now(time, &sender, value);
                }
            });
            pb.add_child(source);
        }
        let output = Arc::new(Mutex::new(Vec::new()));
        let mask_output = Arc::new(Mutex::new(Vec::new()));
        for (receiver, values) in [(or, output.clone()), (mr, mask_output.clone())] {
            let mut sink = FunctionContext::new();
            receiver.attach_receiver(&sink);
            sink.set_run(move |time| {
                while let Ok(value) = receiver.dequeue(time) {
                    values.lock().unwrap().push((value.time.time(), value.data));
                }
            });
            pb.add_child(sink);
        }
        pb.add_child(Shuffle::new(dr, ir, os, ms, rank, logical_rank, 2));
        let executed = pb
            .initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
        let data = output.lock().unwrap().clone();
        let masks = mask_output.lock().unwrap().clone();
        (executed.passed(), data, masks)
    }

    #[test]
    fn shuffle_zero_tail_preserves_group_stops_without_write_cycles() {
        let run = |dropped_pieces| {
            let mut data = vec![tile(10, 1, 1), tile(11, 3, 1)];
            data.extend((0..dropped_pieces).map(|_| tile(99, 1, 3)));
            data.push(tile(99, 5, 3));
            run_ready_streams(data, vec![tile(1, 0, 0), tile(0, 2, 2)], 4, 2)
        };
        let (base_ok, base_data, base_masks) = run_ready_streams(
            vec![tile(10, 1, 3), tile(11, 5, 3)],
            vec![tile(1, 2, 2)],
            4,
            2,
        );
        let (short_ok, short_data, short_masks) = run(0);
        let (long_ok, long_data, long_masks) = run(8);
        assert!(base_ok && short_ok && long_ok);
        assert_eq!(
            short_data
                .iter()
                .map(|(_, value)| *value)
                .collect::<Vec<_>>(),
            vec![
                Message::Tile(tile(10, 1, 4)),
                Message::Tile(tile(11, 6, 4)),
                Message::End
            ]
        );
        assert_eq!(
            short_masks
                .iter()
                .map(|(_, value)| *value)
                .collect::<Vec<_>>(),
            vec![Message::Tile(tile(1, 2, 2)), Message::End]
        );
        assert_eq!(
            short_data, base_data,
            "even the closing dropped beat must incur no write cycle"
        );
        assert_eq!(short_masks, base_masks);
        assert_eq!(
            long_data, short_data,
            "dropped beats must incur no storage-write cycles"
        );
        assert_eq!(long_masks, short_masks);
    }

    #[test]
    fn shuffle_context_rejects_entirely_dropped_group() {
        let (passed, data, masks) =
            run_ready_streams(vec![tile(99, 3, 1)], vec![tile(0, 1, 1)], 3, 1);
        assert!(!passed);
        assert!(data.is_empty() && masks.is_empty());
    }

    #[test]
    fn shuffle_stable_multihot_zero_drop_and_bucket_masks() {
        let groups = shuffle_group(
            &[
                (tile(10, 0, 0), 2),
                (tile(20, 0, 0), 3),
                (tile(99, 0, 0), 0),
                (tile(30, 2, 2), 1),
            ],
            2,
            2,
            2,
            2,
            2,
        );
        assert_eq!(
            groups.iter().map(|g| g.0).collect::<Vec<_>>(),
            vec![tile(1, 0, 0), tile(2, 1, 1)]
        );
        assert_eq!(groups[0].1, vec![tile(20, 0, 0), tile(30, 2, 2)]);
        assert_eq!(groups[1].1, vec![tile(10, 0, 0), tile(20, 3, 3)]);
    }
    #[test]
    fn shuffle_promotes_every_piece_of_final_logical_tile() {
        let groups = shuffle_group(&[(tile(10, 1, 2), 1), (tile(11, 4, 2), 1)], 4, 2, 1, 4, 2);
        assert_eq!(groups[0].0, tile(1, 1, 1));
        assert_eq!(groups[0].1, vec![tile(10, 1, 3), tile(11, 5, 3)]);
    }
    #[test]
    fn shuffle_context_holds_selector_across_physical_pieces_and_flushes_twice() {
        use crate::compiler::df::test_utils::test_utils::Collector;
        use dam::{
            simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions},
            utility_contexts::GeneratorContext,
        };
        use std::sync::{Arc, Mutex};
        let mut pb = ProgramBuilder::default();
        let (ds, dr) = pb.unbounded();
        let (is, ir) = pb.unbounded();
        let (os, or) = pb.unbounded();
        let (ms, mr) = pb.unbounded();
        let data = vec![
            tile(10, 1, 0),
            tile(11, 2, 0),
            tile(20, 1, 1),
            tile(21, 3, 1),
            tile(30, 1, 2),
            tile(31, 4, 2),
        ];
        let masks = vec![tile(2, 0, 0), tile(1, 1, 0), tile(3, 2, 0)];
        pb.add_child(GeneratorContext::new(
            move || {
                Box::new(
                    data.clone()
                        .into_iter()
                        .map(Message::Tile)
                        .chain(std::iter::once(Message::End)),
                )
            },
            ds,
        ));
        pb.add_child(GeneratorContext::new(
            move || {
                Box::new(
                    masks
                        .clone()
                        .into_iter()
                        .map(Message::Tile)
                        .chain(std::iter::once(Message::End)),
                )
            },
            is,
        ));
        let output = Arc::new(Mutex::new(Vec::new()));
        let mask_output = Arc::new(Mutex::new(Vec::new()));
        pb.add_child(Collector::new(or, output.clone()));
        pb.add_child(Collector::new(mr, mask_output.clone()));
        pb.add_child(Shuffle::new(dr, ir, os, ms, 3, 1, 2));
        pb.initialize(InitializationOptionsBuilder::default().build().unwrap())
            .unwrap()
            .run(RunOptions::default());
        let expected = vec![
            tile(20, 1, 1),
            tile(21, 3, 1),
            tile(10, 1, 2),
            tile(11, 4, 2),
            tile(30, 1, 1),
            tile(31, 3, 1),
            tile(30, 1, 3),
            tile(31, 5, 3),
        ];
        assert_eq!(
            *output.lock().unwrap(),
            expected
                .into_iter()
                .map(Message::Tile)
                .chain(std::iter::once(Message::End))
                .collect::<Vec<_>>()
        );
        assert_eq!(
            *mask_output.lock().unwrap(),
            vec![
                Message::Tile(tile(1, 0, 0)),
                Message::Tile(tile(2, 1, 1)),
                Message::Tile(tile(1, 0, 0)),
                Message::Tile(tile(2, 2, 2)),
                Message::End
            ]
        );
    }

    #[test]
    #[should_panic(expected = "entirely empty")]
    fn shuffle_rejects_empty_group() {
        shuffle_group(&[(tile(99, 1, 1), 0)], 1, 1, 1, 1, 1);
    }
}
