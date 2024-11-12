use std::{cmp::min, sync::Arc};

use dam::{
    channel::{
        utils::{EventTime, Peekable},
        ChannelElement, Receiver, Sender,
    },
    context::Context,
    dam_macros::context_macro,
    structures::Time,
};

use crate::{
    hwsim::{pcu::PCUData, scalar::Scalar},
    scalar_ref,
};

use super::{
    access_range::AccessRange,
    buffstore::{BufferInfoElement, BufferStoreElement, Buffstore},
    storage_scalar::StorageScalar,
};

#[derive(Debug, Clone, Eq, Hash, PartialEq, Copy)]
pub struct BuffId {
    pub id: usize,
}

// TODO: PCUData in PMU is currently assumed to be a vector of size one. This should be generalized.
pub struct FillCntBundle {
    /// The receiver for the data to be filled
    pub data: Receiver<PCUData>,
    /// The sender for the generated buffer id
    pub gen_buff_id: Sender<PCUData>,
    /// The rank of bufferize
    pub rank: usize,
    /// The number of available data transfers in a cylce,
    pub bandwidth: usize,
    /// Preserve the stop token
    pub preserve: bool,
    /// The maximum rank of input stream
    pub max_rank: usize,
}

#[context_macro]
pub(crate) struct FillCntPipeline {
    pub(crate) counters: Vec<FillCntBundle>,
    pub(crate) buffer_info: Arc<Buffstore<BufferInfoElement>>,
    pub(crate) bufferstore: Arc<Buffstore<BufferStoreElement>>,
}

impl FillCntPipeline {
    pub fn new(
        counters: Vec<FillCntBundle>,
        buffer_info: Arc<Buffstore<BufferInfoElement>>,
        bufferstore: Arc<Buffstore<BufferStoreElement>>,
    ) -> Self {
        Self {
            counters: Vec::new(),
            buffer_info,
            bufferstore,
            context_info: Default::default(),
        }
    }
}

impl FillCntPipeline
where
    FillCntPipeline: Context,
{
    pub fn add_counter(&mut self, counter: FillCntBundle) {
        let fc = counter;
        fc.data.attach_receiver(self);
        fc.gen_buff_id.attach_sender(self);
        self.counters.push(fc);
    }
}

impl Context for FillCntPipeline {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            let next_events: Vec<EventTime> = self
                .counters
                .iter_mut()
                .map(|writer| writer.data.next_event())
                .collect();
            let next_event = next_events
                .iter()
                .enumerate()
                .min_by_key(|(_, index)| *index);
            let (event_ind, event_time) = match next_event {
                None | Some((_, EventTime::Closed)) => {
                    // No more events!
                    return;
                }
                Some((ind, time)) => (ind, time),
            };

            match event_time {
                EventTime::Ready(time) => self.time.advance(*time),
                EventTime::Nothing(time) => {
                    self.time.advance(*time + 1);
                    continue;
                }
                EventTime::Closed => unreachable!(),
            }

            let deq_counter = self.counters.get(event_ind).unwrap();
            // The next BuffId = current max BuffId in bufferstore + 1
            let bufferize_rank = deq_counter.rank;

            let mut range_vec: Vec<AccessRange> = Vec::new();
            let mut cur_datastore: Vec<StorageScalar> = Vec::new();
            let mut cur_buff_id = BuffId {
                id: self.bufferstore.untouched_idx(self.time.tick()).unwrap(),
            };
            let mut batched_transfer: usize = 0;
            let mut err_batched_transfer: usize = 0;

            for _ in 0..bufferize_rank {
                range_vec.push(AccessRange::default());
            }

            let mut stop_token_handled = 0;

            loop {
                match deq_counter.data.dequeue(&self.time) {
                    Ok(ChannelElement {
                        time: _,
                        data: token,
                    }) => {
                        let cur_time: Time = self.time.tick();
                        if token.data[0].is_stop() {
                            let i = token.data[0].get_rank();
                            // println!("--> @@ {} {} {:?}", i, cur_time, range_vec);
                            // println!("--> @@ {} {}", i, cur_time);

                            for j in 1..min(i + 1, bufferize_rank) {
                                if j != i {
                                    continue;
                                }

                                range_vec[j].current += 1;
                            }
                            for j in 0..min(i, bufferize_rank) {
                                if j + 1 != i {
                                    continue;
                                }
                                range_vec[j].end = range_vec[j].current;
                                range_vec[j].current = 0;
                            }
                            stop_token_handled = i;

                            if i >= bufferize_rank {
                                // println!("--> {:?} {:?}", range_vec.clone(),cur_datastore.clone());
                                self.buffer_info
                                    .write(cur_buff_id.id, range_vec.clone(), cur_time);
                                self.bufferstore.write(
                                    cur_buff_id.id,
                                    cur_datastore.clone(),
                                    cur_time,
                                );
                                let _ = deq_counter.gen_buff_id.enqueue(
                                    &self.time,
                                    ChannelElement::new(
                                        cur_time,
                                        scalar_ref!(Buffer;cur_buff_id.id),
                                    ),
                                );
                                if i > bufferize_rank
                                    || (deq_counter.preserve && i >= bufferize_rank)
                                {
                                    for j in 1..(i - bufferize_rank) {
                                        println!("$$ stop {}", j);
                                        let _ = deq_counter.gen_buff_id.enqueue(
                                            &self.time,
                                            ChannelElement::new(
                                                cur_time,
                                                PCUData {
                                                    data: vec![Scalar::StopToken(j)],
                                                },
                                            ),
                                        );
                                    }
                                }
                                if deq_counter.preserve && false {
                                    // println!("$$$$ stop {}",token.data[0].get_rank()+1);
                                    let _ = deq_counter.gen_buff_id.enqueue(
                                        &self.time,
                                        ChannelElement::new(
                                            cur_time,
                                            PCUData {
                                                data: vec![Scalar::StopToken(
                                                    token.data[0].get_rank() + 1,
                                                    // iii,
                                                )],
                                            },
                                        ),
                                    );
                                }

                                cur_buff_id = BuffId {
                                    id: self.bufferstore.untouched_idx(self.time.tick()).unwrap(),
                                };
                                range_vec.clear();
                                for _ in 0..bufferize_rank {
                                    range_vec.push(AccessRange::default());
                                }
                            }
                        } else {
                            cur_datastore.push(token.data[0].into());
                            range_vec[0].current += 1;
                            stop_token_handled = 0;
                        }
                        // self.time.incr_cycles(1);
                        err_batched_transfer = 0;
                        batched_transfer += 1;
                        if batched_transfer >= deq_counter.bandwidth {
                            self.time.incr_cycles(1);
                            batched_transfer = 0;
                        }
                    }
                    Err(_) => {
                        if err_batched_transfer > 0 {
                            // What if we want to bufferize whole stream?
                            if deq_counter.rank == deq_counter.max_rank {
                                let _ = deq_counter.gen_buff_id.enqueue(
                                    &self.time,
                                    ChannelElement::new(
                                        self.time.tick(),
                                        PCUData {
                                            data: vec![Scalar::StopToken(1)],
                                        },
                                    ),
                                );
                                // println!("Put stop(1) {}", self.time.tick());
                                self.time.incr_cycles(1);
                            }
                            return;
                        }
                        err_batched_transfer += 1;
                    }
                }
            }
        }
    }
}
