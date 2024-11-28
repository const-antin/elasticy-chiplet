use dam::{
    channel::{ChannelElement, Receiver, Sender},
    structures::{Time, TimeManager},
};

use super::read_cnt_pipeline::ReadCntPipeline;
use crate::hwsim::{pcu::PCUData, scalar::Scalar};

pub struct ReadCntBundle {
    pub replay_req: Receiver<PCUData>,
    pub gen_data: Vec<Sender<PCUData>>,
    pub bandwidth: usize,
}

impl ReadCntBundle {
    fn handle_batchtransfer(&self, timemanger: &TimeManager, batched_transfer: usize) -> usize {
        if batched_transfer + 1 >= self.bandwidth {
            timemanger.incr_cycles(1);
            return 0;
        }
        return batched_transfer + 1;
    }

    fn send_data(&self, scalar: Scalar, timemanager: &TimeManager) {
        for sender in &self.gen_data {
            let _ = sender.enqueue(
                timemanager,
                ChannelElement::new(timemanager.tick(), PCUData { data: vec![scalar] }),
            );
        }
    }

    fn send_data_at(&self, scalar: Scalar, timemanager: &TimeManager, tick: Time) {
        for sender in &self.gen_data {
            let _ = sender.enqueue(
                timemanager,
                ChannelElement::new(tick, PCUData { data: vec![scalar] }),
            );
        }
    }

    pub fn naive_transpose(&self, pipeline: &ReadCntPipeline) -> bool {
        // TODO: transpose stop tokens too.
        let timemanager = &pipeline.time;
        let bufferstore = &pipeline.bufferstore;
        let buffer_info = &pipeline.buffer_info;
        // Handle split_dims is empty
        let replay_req = self.replay_req.dequeue(timemanager).unwrap().data;
        if replay_req.data[0].is_stop() {
            self.send_data(
                Scalar::StopToken(replay_req.data[0].get_rank()),
                timemanager,
            );

            timemanager.incr_cycles(1);
            return true;
        }
        let buff_id = replay_req.data[0].get_buffer_id();
        let buff_ptr = bufferstore.read(buff_id, timemanager.tick());
        let mut cnt_chain = buffer_info.read(buff_id, timemanager.tick());
        let rank = cnt_chain.len();
        let mut batched_transfer: usize = 0;
        let mut cur_rank: isize = (rank as isize) - 1;

        // Reverse order: iterate from cnt_chain[rank-1] to cnt_chain[0]
        while cnt_chain[0].current < cnt_chain[0].end {
            let mut cur_1d_addr: usize = 0;
            let mut dim: usize = 1;
            for j in 0..rank {
                cur_1d_addr += cnt_chain[j].current * dim;
                dim *= cnt_chain[j].end;
            }

            let addr = cur_1d_addr;
            let cur_time = timemanager.tick();
            let rv = buff_ptr[addr];

            self.send_data_at(rv.into(), timemanager, cur_time);
            batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);

            cnt_chain[rank - 1].current += cnt_chain[rank - 1].step;
            cur_rank = (rank as isize) - 1;

            for j in (0..rank - 1).rev() {
                if cnt_chain[j + 1].current == cnt_chain[j + 1].end {
                    cnt_chain[j + 1].current = cnt_chain[j + 1].start;
                    cnt_chain[j].current += cnt_chain[j].step;
                    cur_rank = j as isize;
                }
            }

            if cur_rank < (rank - 1) as isize {
                // The shape of each dimension is in cnt_chain.end
                // When the last dimension is exhausted, the rank will be promoted
                if cnt_chain[0].current == cnt_chain[rank - 1].end {
                    cur_rank -= 1;
                }

                for ss in 1..(rank as isize - cur_rank) {
                    self.send_data(Scalar::StopToken(ss as usize), timemanager);
                    batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
                }
            }
        }

        if batched_transfer > 0 {
            timemanager.incr_cycles(1);
        }

        false
    }

    pub(crate) fn naive_repeat(&self, pipeline: &ReadCntPipeline) -> bool {
        let timemanager = &pipeline.time;
        let bufferstore = &pipeline.bufferstore;
        let buffer_info = &pipeline.buffer_info;
        // Handle split_dims is empty
        let replay_req = self.replay_req.dequeue(timemanager).unwrap().data;
        if replay_req.data[0].is_stop() {
            self.send_data(
                Scalar::StopToken(replay_req.data[0].get_rank()),
                timemanager,
            );
            println!(
                "Send data: {:?} at {}",
                Scalar::StopToken(replay_req.data[0].get_rank()),
                timemanager.tick()
            );

            timemanager.incr_cycles(1);
            return true;
        }
        let buff_id = replay_req.data[0].get_buffer_id();
        let buff_ptr = bufferstore.read(buff_id, timemanager.tick());
        let mut cnt_chain = buffer_info.read(buff_id, timemanager.tick());
        let rank = cnt_chain.len();
        let mut cur_rank;
        let mut cur_1d_addr: usize = 0;
        let mut batched_transfer: usize = 0;
        let mut rank1_initial_addr: usize = 0;
        let mut rank1_iterated: usize = 0;
        let mut rank2_initial_addr: usize = 0;
        let mut rank2_iterated: usize = 0;

        let mut last_stop_token: i32 = -32;

        while cnt_chain[rank - 1].current < cnt_chain[rank - 1].end {
            if cnt_chain[0].current == (0usize) && rank1_iterated == 0 {
                rank1_initial_addr = cur_1d_addr;
            }
            if cnt_chain[0].current == (0usize)
                && cnt_chain.len() > 1
                && cnt_chain[1].current == (0usize)
                && rank2_iterated == 0
            {
                rank2_initial_addr = cur_1d_addr;
            }
            let addr = cur_1d_addr;
            let cur_time = timemanager.tick();
            let rv = buff_ptr[addr];

            if pipeline.padding.len() > 0 {
                for (idx, sender) in self.gen_data.iter().enumerate() {
                    if idx == pipeline.padding[cnt_chain[2].current] {
                        let _ = sender.enqueue(
                            timemanager,
                            ChannelElement::new(
                                cur_time,
                                PCUData {
                                    data: vec![rv.into()],
                                },
                            ),
                        );
                    } else {
                        let _ = sender.enqueue(
                            timemanager,
                            ChannelElement::new(
                                cur_time,
                                PCUData {
                                    data: vec![Scalar::FP32(0.0)],
                                },
                            ),
                        );
                    }
                }
                batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
            } else if let Some(repeat) = pipeline.repeats.iter().find(|r| r.rank == 0) {
                for _ in 0..repeat.repetitions {
                    self.send_data_at(rv.into(), timemanager, cur_time);
                    batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
                }
            } else {
                // println!("Send data: {:?} at {}", rv, cur_time);
                self.send_data_at(rv.into(), timemanager, cur_time);
                batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
            }
            last_stop_token = -32;

            cnt_chain[0].current += cnt_chain[0].step;
            cur_1d_addr += 1;
            cur_rank = 0;

            if let Some(repeat) = pipeline.repeats.iter().find(|r| r.rank == 1) {
                if repeat.repetitions > 1 {
                    if cnt_chain[0].current == cnt_chain[0].end {
                        if rank1_iterated + 1 >= repeat.repetitions {
                            rank1_iterated = 0;
                        } else {
                            cnt_chain[0].current = 0;
                            cur_1d_addr = rank1_initial_addr;
                            rank1_iterated += 1;
                            continue;
                        }
                    }
                }
            }

            for j in 1..rank {
                if cnt_chain[j - 1].current == cnt_chain[j - 1].end {
                    cnt_chain[j - 1].current = cnt_chain[j - 1].start;
                    cnt_chain[j].current += cnt_chain[j].step;
                    cur_rank = j;
                }
            }

            if cur_rank > 0 {
                // The shape of each dimension is in cnt_chain.end
                // When the last dimension is exhausted, the rank will be promoted
                if cnt_chain[rank - 1].current == cnt_chain[rank - 1].end {
                    cur_rank += 1;
                }

                if let Some(repeat) = pipeline.repeats.iter().find(|r| r.rank == 2) {
                    if repeat.repetitions > 1
                        && cnt_chain[1].current == cnt_chain[1].end
                        && rank2_iterated + 1 >= repeat.repetitions
                    {
                        cur_rank += 1;
                    }
                }

                // if cnt_chain[rank - 1].current < cnt_chain[rank - 1].end {}
                for ss in 1..(cur_rank + 1) {
                    // if last_stop_token >= ss as i32 {
                    //     continue;
                    // }
                    // println!("Send data: {:?} at {}", Scalar::StopToken(ss), cur_time);
                    self.send_data(Scalar::StopToken(ss), timemanager);
                    // println!("Send StopToken: {} at {}", ss, timemanager.tick());
                    last_stop_token = ss as i32;
                    batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
                }
            }

            if let Some(repeat) = pipeline.repeats.iter().find(|r| r.rank == 2) {
                if repeat.repetitions > 1 && cnt_chain[1].current == cnt_chain[1].end {
                    if rank2_iterated + 1 >= repeat.repetitions {
                        rank2_iterated = 0;
                        rank1_iterated = 0;
                    } else {
                        cnt_chain[0].current = 0;
                        cnt_chain[1].current = 0;
                        cur_1d_addr = rank2_initial_addr;
                        rank2_iterated += 1;
                        continue;
                    }
                }
            }
        }
        if batched_transfer > 0 {
            timemanager.incr_cycles(1);
        }

        return false;
    }

    pub(crate) fn naive_partition(&self, pipeline: &ReadCntPipeline) -> bool {
        let timemanager = &pipeline.time;
        let bufferstore = &pipeline.bufferstore;
        let buffer_info = &pipeline.buffer_info;
        // Handle split_dims is empty
        let replay_req = self.replay_req.dequeue(timemanager).unwrap().data;
        if replay_req.data[0].is_stop() {
            self.send_data(
                Scalar::StopToken(replay_req.data[0].get_rank()),
                timemanager,
            );

            timemanager.incr_cycles(1);
            return true;
        }
        let buff_id = replay_req.data[0].get_buffer_id();
        let buff_ptr = bufferstore.read(buff_id, timemanager.tick());
        let mut cnt_chain = buffer_info.read(buff_id, timemanager.tick());
        let rank = cnt_chain.len();
        let mut cur_rank;
        let mut cur_1d_addr: usize = 0;
        let mut batched_transfer: usize = 0;
        let mut rank1_initial_addr: usize = 0;
        let mut rank1_iterated: usize = 0;
        let mut rank2_initial_addr: usize = 0;
        let mut rank2_iterated: usize = 0;

        let mut last_stop_token: i32 = -32;

        while cnt_chain[rank - 1].current < cnt_chain[rank - 1].end {
            if cnt_chain[0].current == (0usize) && rank1_iterated == 0 {
                rank1_initial_addr = cur_1d_addr;
            }
            if cnt_chain[0].current == (0usize)
                && cnt_chain.len() > 1
                && cnt_chain[1].current == (0usize)
                && rank2_iterated == 0
            {
                rank2_initial_addr = cur_1d_addr;
            }
            let addr = cur_1d_addr;
            let cur_time = timemanager.tick();
            let rv = buff_ptr[addr];

            // println!("Send data: {:?} to {} at {}", rv,pipeline.partitions[cnt_chain[1].current], cur_time);

            let _ = self.gen_data[pipeline.partitions[cnt_chain[1].current]].enqueue(
                timemanager,
                ChannelElement::new(
                    cur_time,
                    PCUData {
                        data: vec![rv.into()],
                    },
                ),
            );
            batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);

            last_stop_token = -32;

            cnt_chain[0].current += cnt_chain[0].step;
            cur_1d_addr += 1;
            cur_rank = 0;

            if let Some(repeat) = pipeline.repeats.iter().find(|r| r.rank == 1) {
                if repeat.repetitions > 1 {
                    if cnt_chain[0].current == cnt_chain[0].end {
                        if rank1_iterated + 1 >= repeat.repetitions {
                            rank1_iterated = 0;
                        } else {
                            cnt_chain[0].current = 0;
                            cur_1d_addr = rank1_initial_addr;
                            rank1_iterated += 1;
                            continue;
                        }
                    }
                }
            }
            let target_one_rank = pipeline.partitions[cnt_chain[1].current];

            for j in 1..rank {
                if cnt_chain[j - 1].current == cnt_chain[j - 1].end {
                    cnt_chain[j - 1].current = cnt_chain[j - 1].start;
                    cnt_chain[j].current += cnt_chain[j].step;
                    cur_rank = j;
                }
            }

            if cur_rank > 0 {
                // The shape of each dimension is in cnt_chain.end
                // When the last dimension is exhausted, the rank will be promoted
                if cnt_chain[rank - 1].current == cnt_chain[rank - 1].end {
                    cur_rank += 1;
                }

                if let Some(repeat) = pipeline.repeats.iter().find(|r| r.rank == 2) {
                    if repeat.repetitions > 1
                        && cnt_chain[1].current == cnt_chain[1].end
                        && rank2_iterated + 1 >= repeat.repetitions
                    {
                        cur_rank += 1;
                    }
                }

                // if cnt_chain[rank - 1].current < cnt_chain[rank - 1].end {}
                for ss in 1..(cur_rank + 1) {
                    if ss < 2 {
                        // println!("Send data: {:?} to {} at {}", Scalar::StopToken(ss),target_one_rank, cur_time);
                        let _ = self.gen_data[target_one_rank].enqueue(
                            timemanager,
                            ChannelElement::new(
                                cur_time,
                                PCUData {
                                    data: vec![Scalar::StopToken(ss)],
                                },
                            ),
                        );
                    } else {
                        // println!("Send data: {:?} to all at {}", Scalar::StopToken(ss), cur_time);
                        self.send_data(Scalar::StopToken(ss), timemanager);
                    }

                    batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
                    // println!("Send StopToken: {} at {}", ss, timemanager.tick());
                    last_stop_token = ss as i32;
                }
            }

            if let Some(repeat) = pipeline.repeats.iter().find(|r| r.rank == 2) {
                if repeat.repetitions > 1 && cnt_chain[1].current == cnt_chain[1].end {
                    if rank2_iterated + 1 >= repeat.repetitions {
                        rank2_iterated = 0;
                        rank1_iterated = 0;
                    } else {
                        cnt_chain[0].current = 0;
                        cnt_chain[1].current = 0;
                        cur_1d_addr = rank2_initial_addr;
                        rank2_iterated += 1;
                        continue;
                    }
                }
            }
        }
        if batched_transfer > 0 {
            timemanager.incr_cycles(1);
        }

        return false;
    }

    pub(crate) fn naive_reshape(&self, pipeline: &ReadCntPipeline) -> bool {
        let timemanager = &pipeline.time;
        let bufferstore = &pipeline.bufferstore;
        let buffer_info = &pipeline.buffer_info;

        let replay_req = self.replay_req.dequeue(timemanager).unwrap().data;
        if replay_req.data[0].is_stop() {
            // This does not implement the stop token manipulation (e.g. flatmap)
            let s = replay_req.data[0].get_rank();
            let _ = match pipeline.splits.binary_search_by_key(&s, |split| split.rank) {
                Ok(x) => x,
                Err(x) => x,
            };
            return true;
        }
        let buff_id = replay_req.data[0].get_buffer_id();
        let buff_ptr = bufferstore.read(buff_id, timemanager.tick());
        let mut cnt_chain = buffer_info.read(buff_id, timemanager.tick());
        let rank = cnt_chain.len();
        let mut cur_rank: usize;
        let mut cur_1d_addr: usize = 0;
        let mut batched_transfer: usize = 0;
        // Counter to track the current chunk size
        let mut counters: Vec<usize> = vec![0; pipeline.splits.len()];
        while cnt_chain[rank - 1].current < cnt_chain[rank - 1].end {
            let addr = cur_1d_addr;
            let cur_time = timemanager.tick();

            let rv = buff_ptr[addr];
            self.send_data_at(rv.into(), timemanager, cur_time);
            batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
            counters[0] += 1;

            if counters[0] == pipeline.splits[0].chunk_size {
                counters[0] = 0;
                if cnt_chain[0].current + cnt_chain[0].step < cnt_chain[0].end {
                    self.send_data_at(Scalar::StopToken(1), timemanager, cur_time);
                    batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
                } else if (cnt_chain[0].current + cnt_chain[0].step >= cnt_chain[0].end)
                    && (rank == 1)
                {
                    // TODO: This is a hack to handle the case where the rank is 1
                    self.send_data_at(Scalar::StopToken(1), timemanager, cur_time);
                    self.send_data_at(Scalar::StopToken(2), timemanager, cur_time);
                    batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
                }
            }

            cnt_chain[0].current += cnt_chain[0].step;
            cur_1d_addr += 1;
            cur_rank = 0;
            for j in 1..rank {
                if cnt_chain[j - 1].current == cnt_chain[j - 1].end {
                    cnt_chain[j - 1].current = cnt_chain[j - 1].start;
                    cnt_chain[j].current += cnt_chain[j].step;
                    cur_rank = j;
                }
            }
            if cur_rank > 0 {
                // The shape of each dimension is in cnt_chain.end
                // When the last dimension is exhausted, the rank will be promoted
                if cnt_chain[rank - 1].current == cnt_chain[rank - 1].end {
                    cur_rank += 1;
                }
                let s = cur_rank;
                let add_rank = match pipeline.splits.binary_search_by_key(&s, |split| split.rank) {
                    Ok(x) => x,
                    Err(x) => x,
                };
                for ssss in 1..(s + add_rank + 1) {
                    self.send_data(Scalar::StopToken(ssss), timemanager);
                }

                batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
            }
        }
        if batched_transfer > 0 {
            timemanager.incr_cycles(1);
        }

        return false;
    }

    pub fn naive_reshape_after_repeat(&self, pipeline: &ReadCntPipeline) -> bool {
        // This is a hack to handle the case where the repeat_rank is 1, and the split dimension and repeat dimension are the same.
        let timemanager = &pipeline.time;
        let bufferstore = &pipeline.bufferstore;
        let buffer_info = &pipeline.buffer_info;
        // Handle split_dims is empty
        let replay_req = self.replay_req.dequeue(timemanager).unwrap().data;
        if replay_req.data[0].is_stop() {
            // Do nothing
            return true;
        }
        let buff_id = replay_req.data[0].get_buffer_id();
        let buff_ptr = bufferstore.read(buff_id, timemanager.tick());
        let mut cnt_chain = buffer_info.read(buff_id, timemanager.tick());
        let rank = cnt_chain.len();
        let mut cur_rank: usize;
        let mut cur_1d_addr: usize = 0;
        let mut batched_transfer: usize = 0;
        // Counter to track the current chunk size
        let mut counters: Vec<usize> = vec![0; pipeline.splits.len()];
        let mut cnt_repeats: Vec<usize> = vec![0; pipeline.repeats.len()];

        while cnt_chain[rank - 1].current < cnt_chain[rank - 1].end {
            let addr = cur_1d_addr;
            let cur_time = timemanager.tick();

            let rv = buff_ptr[addr];
            if pipeline.partitions.len() > 0 {
                for (idx, sender) in self.gen_data.iter().enumerate() {
                    // println!("~~~ {:?}",cnt_chain);
                    if idx == pipeline.partitions[cnt_chain[1].current] {
                        let _ = sender.enqueue(
                            timemanager,
                            ChannelElement::new(
                                cur_time,
                                PCUData {
                                    data: vec![rv.into()],
                                },
                            ),
                        );
                    } else {
                        let _ = sender.enqueue(
                            timemanager,
                            ChannelElement::new(
                                cur_time,
                                PCUData {
                                    data: vec![Scalar::FP32(0.0)],
                                },
                            ),
                        );
                    }
                }
                batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
            } else {
                self.send_data_at(rv.into(), timemanager, cur_time);
            }

            batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
            counters[0] += 1;

            cnt_chain[0].current += cnt_chain[0].step;
            cur_1d_addr += 1;
            cur_rank = 0;
            let mut stop_token_rank = 0;
            // TODO: only consider counters with chunk_size > 1
            for j in 1..(rank + counters.len()) {
                if cnt_chain[j - 1].current == cnt_chain[j - 1].end {
                    stop_token_rank = j;
                    cnt_repeats[j - 1] += 1;
                    if cnt_repeats[j - 1] == pipeline.repeats[j - 1].repetitions {
                        if j == rank {
                            stop_token_rank = j + 1;
                            break;
                        }
                        stop_token_rank = j + 1;
                        cnt_chain[j - 1].current = cnt_chain[j - 1].start;
                        if j < rank {
                            cnt_chain[j].current += cnt_chain[j].step;
                        }
                        cur_rank = j;
                        cnt_repeats[j - 1] = 0;
                    } else {
                        cnt_chain[j - 1].current = 0;
                        cur_1d_addr -= cnt_chain[j - 1].end / cnt_chain[j - 1].step;
                    }
                }
            }

            if stop_token_rank > 0 {
                for ssss in 1..(stop_token_rank + 1) {
                    self.send_data(Scalar::StopToken(ssss), timemanager);
                }
                batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
            }
        }
        false
    }
}
