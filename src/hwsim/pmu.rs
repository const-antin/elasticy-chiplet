//! Buffstores are not real contexts, but can be used to compose more advanced constructs.

use std::{
    cmp::min,
    collections::{HashMap, HashSet},
    fmt,
    fs::File,
    io::{BufRead, BufReader},
    str::FromStr,
    sync::{Arc, RwLock},
};

use dam::{
    channel::{
        utils::{EventTime, Peekable},
        ChannelID,
    },
    context::{self, Context, ContextSummary, ProxyContext},
    context_tools::*,
    logging::{copy_log, initialize_log},
    macro_support::{Identifier, TimeView},
    structures::{Identifiable, ParentView, Time, TimeManager, TimeViewable, VerboseIdentifier},
    types::Cleanable,
};

use super::scalar::Scalar;
use crate::hwsim::pcu::PCUData;

#[derive(Debug, Clone, Copy)]
pub struct RepeatConfig {
    pub rank: usize,
    pub repetitions: usize,
}

#[derive(Debug, Clone, Copy)]
pub enum StorageScalar {
    Int32(i32),
    Float32(f32),
}

impl Default for StorageScalar {
    fn default() -> Self {
        StorageScalar::Int32(0)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct ParseScalarError;

impl fmt::Display for ParseScalarError {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        write!(f, "invalid scalar value")
    }
}

impl FromStr for StorageScalar {
    type Err = ParseScalarError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        match s.parse::<i32>() {
            Ok(val) => Ok(StorageScalar::Int32(val)),
            Err(_) => match s.parse::<f32>() {
                Ok(val) => Ok(StorageScalar::Float32(val)),
                Err(_) => Err(ParseScalarError),
            },
        }
    }
}

impl Into<Scalar> for StorageScalar {
    fn into(self) -> Scalar {
        match self {
            StorageScalar::Int32(val) => Scalar::I32(val),
            StorageScalar::Float32(val) => Scalar::FP32(val),
        }
    }
}

impl Into<StorageScalar> for Scalar {
    fn into(self) -> StorageScalar {
        match self {
            Scalar::Bit(_) => todo!(),
            Scalar::I32(val) => StorageScalar::Int32(val),
            Scalar::FP32(val) => StorageScalar::Float32(val),
            _ => todo!(),
        }
    }
}

#[derive(Debug, Clone, Eq, Hash, PartialEq, Copy)]
pub struct BuffId {
    pub id: usize,
}

#[derive(Debug, Clone, Copy)]
pub enum ScalarRef {
    Buffer(BuffId),
}

#[macro_export]
macro_rules! scalar_ref {
    (Buffer;$id:expr) => {
        crate::hwsim::pcu::PCUData { data: vec![Scalar::Ref($id)] }
    };
}

#[macro_export]
macro_rules! scalar_val {
    (i32;$val: expr) => {
        crate::hwsim::pcu::PCUData { data: vec![Scalar::I32($val)] }
    };
    (f32;$val: expr) => {
        crate::hwsim::pcu::PCUData { data: vec![Scalar::FP32($val)] }
    };
}

#[derive(Clone, Copy, Debug)]
struct StoreElement<T> {
    data: T,
    time: Time,
}

/// Options for specifying the behavior of a datastore
#[derive(Debug, Clone, Copy)]
pub struct Behavior {
    /// Should the address wrap around on overflow
    pub mod_address: bool,

    /// Should the datastore use the default value for datatypes
    pub use_default_value: bool,
}

/// A Buffstore is a time-travelling construct which allows the write side to operate arbitrarily far into the future w.r.t. the read side.
/// It achieves this by recording a history of all writes to the datastore, thereby allowing readers to read arbitrarily far in the past.
#[derive(Debug)]
pub struct Buffstore<T> {
    capacity: usize,
    behavior: Behavior,
    underlying: Vec<RwLock<Vec<StoreElement<T>>>>,
}

impl<T: Default + Clone> Buffstore<T> {
    /// Constructs a datastore with a fixed capacity and a predefined behavior.
    pub fn new(capacity: usize, behavior: Behavior) -> Buffstore<T> {
        let mut ds = Buffstore {
            capacity,
            behavior,
            underlying: Vec::new(),
        };
        ds.underlying
            .resize_with(capacity, || RwLock::new(Vec::new()));
        ds
    }

    fn safe_addr(&self, addr: usize) -> usize {
        if addr >= self.capacity {
            if self.behavior.mod_address {
                addr % self.capacity
            } else {
                panic!("Out of bounds read at address {addr}");
            }
        } else {
            addr
        }
    }

    /// Writes to the datastore at a particular address. The write time of each entry must be monotonically increasing.
    pub fn write(&self, addr: usize, data: T, time: Time) {
        let history = self.underlying.get(self.safe_addr(addr)).unwrap();
        let mut hist = history.write().unwrap();
        let entry = StoreElement { time, data };
        match hist.last() {
            Some(last) if last.time >= time => {
                panic!(
                    "Attempting to write a new element in the past! ({:?} >= {:?})",
                    last.time, time
                );
            }
            _ => hist.push(entry),
        }
    }

    /// Reads from the datastore. In order to avoid reading a stale value, the reader should first synchronize with the writers (i.e. via [dam::view::ContextView::wait_until])
    pub fn read(&self, addr: usize, time: Time) -> T {
        let history = self.underlying.get(self.safe_addr(addr)).unwrap();
        let reader = history.read().unwrap();
        // next_pos holds the location of the first element after the read time.
        let next_pos = reader.iter().position(|elem| elem.time > time);
        match next_pos {
            Some(0) | None => match reader.last() {
                None => {
                    if self.behavior.use_default_value {
                        T::default()
                    } else {
                        panic!("Attempting to read a value before anything was written!")
                    }
                }
                Some(last_val) => last_val.data.clone(),
            },

            Some(x) => reader.get(x - 1).unwrap().data.clone(),
        }
    }

    /// Returns the addr that has not been touched before time
    pub fn untouched_idx(&self, time: Time) -> Option<usize> {
        for (idx, history) in self.underlying.iter().enumerate() {
            let reader = history.read().unwrap();
            let next_pos = reader.iter().position(|elem| elem.time > time);
            if next_pos.is_none() {
                return Some(idx);
            }
        }
        panic!("No untouched index found");
    }
}

impl Default for Behavior {
    fn default() -> Self {
        Behavior {
            mod_address: false,
            use_default_value: false,
        }
    }
}

#[derive(Debug, Clone)]
pub struct AccessRange {
    pub start: usize,
    pub end: usize,
    pub step: usize,
    pub current: usize,
}

impl Default for AccessRange {
    fn default() -> Self {
        AccessRange {
            start: 0,
            end: 0,
            step: 1,
            current: 0,
        }
    }
}

impl AccessRange {
    pub fn new(start: usize, end: usize, step: usize, current: usize) -> AccessRange {
        AccessRange {
            start,
            end,
            step,
            current,
        }
    }

    pub fn next(&mut self) -> Option<usize> {
        if self.current < self.end {
            let val = self.current;
            self.current += self.step;
            Some(val)
        } else {
            None
        }
    }
}

type BufferStoreElement = Vec<StorageScalar>;
type BufferInfoElement = Vec<AccessRange>;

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
}

#[context_macro]
struct FillCntPipeline {
    counters: Vec<FillCntBundle>,
    buffer_info: Arc<Buffstore<BufferInfoElement>>,
    bufferstore: Arc<Buffstore<BufferStoreElement>>,
}

impl FillCntPipeline
where
    FillCntPipeline: context::Context,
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

            loop {
                match deq_counter.data.dequeue(&self.time) {
                    Ok(ChannelElement {
                        time: _,
                        data: token,
                    }) => {
                        let cur_time: Time = self.time.tick();
                        if token.data[0].is_stop() {
                            let i = token.data[0].get_rank();
                            for j in 1..min(i + 1, bufferize_rank) {
                                range_vec[j].current += 1;
                            }
                            for j in 0..min(i, bufferize_rank) {
                                range_vec[j].end = range_vec[j].current;
                                range_vec[j].current = 0;
                            }
                            if i >= bufferize_rank {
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
                                        let _ = deq_counter.gen_buff_id.enqueue(
                                            &self.time,
                                            ChannelElement::new(cur_time, 
                                                
                                                PCUData{data: vec![Scalar::StopToken(j)]}),
                                        );
                                    }
                                }
                                if deq_counter.preserve {
                                    let _ = deq_counter.gen_buff_id.enqueue(
                                        &self.time,
                                        ChannelElement::new(
                                            cur_time,
                                            PCUData{data: vec![Scalar::StopToken(token.data[0].get_rank())]},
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
                            return;
                        }
                        err_batched_transfer += 1;
                    }
                }
            }
        }
    }
}

// Configuration for splitting a dimension into chunks
#[derive(Debug, Clone)]
struct SplitConfig {
    rank: usize,       // dimension to split
    chunk_size: usize, // size of each chunk
}
pub struct ReadCntBundle {
    pub replay_req: Receiver<PCUData>,
    pub gen_data: Vec<Sender<PCUData>>,
    pub bandwidth: usize,
}

#[context_macro]
struct ReadCntPipeline {
    counters: Vec<ReadCntBundle>,
    buffer_info: Arc<Buffstore<BufferInfoElement>>,
    bufferstore: Arc<Buffstore<BufferStoreElement>>,
    fill_cnt_view: Option<TimeView>,
    repeats: Vec<RepeatConfig>,
    splits: Vec<SplitConfig>,
}

impl ReadCntPipeline
where
    ReadCntPipeline: context::Context,
{
    pub fn add_counter(&mut self, counter: ReadCntBundle) {
        let rd = counter;
        rd.replay_req.attach_receiver(self);
        for sender in &rd.gen_data {
            sender.attach_sender(self);
        }
        self.counters.push(rd);
    }

    fn await_filler(&mut self) -> Time {
        self.fill_cnt_view
            .as_ref()
            .unwrap()
            .wait_until(self.time.tick())
    }
}

impl Context for ReadCntPipeline {
    fn init(&mut self) {}

    fn run(&mut self) {
        loop {
            let next_events: Vec<EventTime> = self
                .counters
                .iter_mut()
                .map(|counter| counter.replay_req.next_event())
                .collect();
            let next_event = next_events.iter().enumerate().min_by_key(|(_, val)| *val);
            let (event_ind, event_time) = match next_event {
                None | Some((_, EventTime::Closed)) => {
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
            let _ = self.await_filler();

            let deq_counter = self.counters.get(event_ind).unwrap();
            if self.splits.is_empty() {
                let _ = deq_counter.naive_repeat(&self);
            } else {
                let _ = deq_counter.naive_reshape(&self);
            }
        }
    }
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
            let _ = sender.enqueue(timemanager, ChannelElement::new(timemanager.tick(), PCUData{ data: vec![scalar]}));
        }
    }

    fn send_data_at(&self, scalar: Scalar, timemanager: &TimeManager, tick: Time) {
        for sender in &self.gen_data {
            let _ = sender.enqueue(timemanager, ChannelElement::new(tick, PCUData{ data: vec![scalar]}));
        }
    }

    fn naive_repeat(&self, pipeline: &ReadCntPipeline) -> bool {
        let timemanager = &pipeline.time;
        let bufferstore = &pipeline.bufferstore;
        let buffer_info = &pipeline.buffer_info;
        // Handle split_dims is empty
        let replay_req = self.replay_req.dequeue(timemanager).unwrap().data;
        if replay_req.data[0].is_stop() {
            self.send_data(Scalar::StopToken(replay_req.data[0].get_rank()), timemanager);

            timemanager.incr_cycles(1);
            return true;
        }
        let buff_id = replay_req.data[0].get_buffer_id();
        let buff_ptr = bufferstore.read(buff_id, timemanager.tick());
        let mut cnt_chain = buffer_info.read(buff_id, timemanager.tick());
        let rank = cnt_chain.len();
        let mut cur_rank: usize = 0;
        let mut cur_1d_addr: usize = 0;
        let mut batched_transfer: usize = 0;
        let mut rank1_initial_addr: usize = 0;
        let mut rank1_iterated: usize = 0;
        let mut rank2_initial_addr: usize = 0;
        let mut rank2_iterated: usize = 0;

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

            if let Some(repeat) = pipeline.repeats.iter().find(|r| r.rank == 0) {
                for _ in 0..repeat.repetitions {
                    self.send_data_at(rv.into(), timemanager, cur_time);
                    batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
                }
            } else {
                self.send_data_at(rv.into(), timemanager, cur_time);
                batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
            }

            // if pipeline.repeats.len() > 0 && pipeline.repeats[0].0 == 0 {
            //     for _ in 0..pipeline.repeats[0].1 {
            //         self.send_data_at(rv.into(), timemanager, cur_time);
            //         batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
            //     }
            // } else {
            //     self.send_data_at(rv.into(), timemanager, cur_time);
            //     batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
            // }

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
                self.send_data(Scalar::StopToken(cur_rank), timemanager);
                batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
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

    fn naive_reshape(&self, pipeline: &ReadCntPipeline) -> bool {
        let timemanager = &pipeline.time;
        let bufferstore = &pipeline.bufferstore;
        let buffer_info = &pipeline.buffer_info;

        let replay_req = self.replay_req.dequeue(timemanager).unwrap().data;
        if replay_req.data[0].is_stop() {
            // This does not implement the stop token manipulation (e.g. flatmap)
            let s = replay_req.data[0].get_rank();
            let add_rank = match pipeline.splits.binary_search_by_key(&s, |split| split.rank) {
                Ok(x) => x,
                Err(x) => x,
            };
            self.send_data(Scalar::StopToken(s + add_rank), timemanager);

            timemanager.incr_cycles(1);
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
                self.send_data(Scalar::StopToken(s + add_rank), timemanager);

                batched_transfer = self.handle_batchtransfer(timemanager, batched_transfer);
            }
        }
        if batched_transfer > 0 {
            timemanager.incr_cycles(1);
        }

        return false;
    }
}

pub struct PMU {
    pub configuration: PMUConfig,
    fill_cnt_chain: ProxyContext<FillCntPipeline>,
    read_cnt_chain: ProxyContext<ReadCntPipeline>,
    // pub reader: ProxyContext<ReadPipeline<DT, BT, ST>>,
    // pub writer: ProxyContext<WritePipeline<DT, BT, AT, ST>>,
    pub identifier: Identifier,
    pub time: TimeManager,
}

impl Identifiable for PMU {
    fn id(&self) -> Identifier {
        self.identifier
    }

    fn name(&self) -> String {
        format!("PMU_{}", self.id())
    }
}

impl TimeViewable for PMU {
    fn view(&self) -> TimeView {
        (ParentView {
            child_views: vec![self.fill_cnt_chain.view(), self.read_cnt_chain.view()],
        })
        .into()
    }
}

impl Context for PMU {
    fn init(&mut self) {
        self.fill_cnt_chain.init();
        self.read_cnt_chain.init();
    }

    fn run(&mut self) {
        // Initialize the buffers that have data before execution
        for (buff_id, path) in self.configuration.init_buffer_paths.iter() {
            // The path is a csv file of format "data\n"
            let file = File::open(path).unwrap();
            let reader = BufReader::new(file);
            let mut data_vec = Vec::<StorageScalar>::new();
            for line in reader.lines() {
                let data = line.unwrap().parse::<StorageScalar>().unwrap();
                data_vec.push(data);
            }
            self.fill_cnt_chain
                .bufferstore
                .write(buff_id.id, data_vec, self.time.tick());
        }
        // Initialize the buffer_info
        for (buff_id, range_vec) in self.configuration.init_buffer_info.iter() {
            self.fill_cnt_chain
                .buffer_info
                .write(buff_id.id, range_vec.clone(), self.time.tick());
        }

        let fill_log = copy_log();
        let read_log = copy_log();
        dam::shim::scope(|s| {
            dam::shim::spawn!(s, || {
                if let Some(mut logger) = fill_log {
                    logger.id = self.fill_cnt_chain.id();
                    initialize_log(logger);
                }
                self.fill_cnt_chain.run();
                self.fill_cnt_chain.cleanup();
            })
            .unwrap();
            dam::shim::spawn!(s, || {
                if let Some(mut logger) = read_log {
                    logger.id = self.read_cnt_chain.id();
                    initialize_log(logger);
                }
                self.read_cnt_chain.run();
                self.read_cnt_chain.cleanup();
            })
            .unwrap();
        });
    }

    fn ids(&self) -> HashMap<VerboseIdentifier, HashSet<VerboseIdentifier>> {
        let mut base: HashMap<_, _> = [(
            self.verbose(),
            [self.read_cnt_chain.verbose(), self.fill_cnt_chain.verbose()].into(),
        )]
        .into();
        base.extend(self.read_cnt_chain.ids());
        base.extend(self.fill_cnt_chain.ids());
        base
    }

    fn edge_connections(&self) -> Option<context::ExplicitConnections> {
        let mut result =
            HashMap::<Identifier, Vec<(HashSet<ChannelID>, HashSet<ChannelID>)>>::new();
        for bundle in &self.fill_cnt_chain.counters {
            let srcs = [bundle.data.id()];
            let dsts = [bundle.gen_buff_id.id()];
            result.insert(self.fill_cnt_chain.id(), vec![(srcs.into(), dsts.into())]);
        }
        for bundle in &self.read_cnt_chain.counters {
            let srcs = [bundle.replay_req.id()];
            let dsts = [bundle.gen_data[0].id()];
            result.insert(self.read_cnt_chain.id(), vec![(srcs.into(), dsts.into())]);
        }
        Some(result)
    }

    fn summarize(&self) -> ContextSummary {
        ContextSummary {
            id: self.verbose(),
            time: self.view(),
            children: vec![
                self.fill_cnt_chain.summarize(),
                self.read_cnt_chain.summarize(),
            ],
        }
    }
}

impl PMU {
    pub fn add_repeat(&mut self, repeats: Vec<RepeatConfig>) {
        for repeat in repeats {
            self.read_cnt_chain.repeats.push(repeat);
        }
    }

    // Add multiple split configurations at once
    pub fn add_split(&mut self, splits: Vec<SplitConfig>) {
        self.read_cnt_chain.splits.extend(splits);
    }
}

#[derive(Clone)]
pub struct PMUConfig {
    pub buffer_info_capacity: usize,
    pub buffer_info_behavior: Behavior,
    pub init_buffer_info: HashMap<BuffId, Vec<AccessRange>>,
    pub buffer_capacity: usize,
    pub buffer_behavior: Behavior,
    pub init_buffer_paths: HashMap<BuffId, String>,
}

/// TODO: Implement the new() function for MNode by creating new BufferStores
/// Implement the add_read_cnts() function for MNode by loading buffer_info to the local?

impl PMU {
    pub fn new(configuration: PMUConfig) -> PMU {
        let buffer_info = Arc::new(Buffstore::new(
            configuration.buffer_info_capacity,
            configuration.buffer_info_behavior,
        ));
        let bufferstore = Arc::new(Buffstore::new(
            configuration.buffer_capacity,
            configuration.buffer_behavior,
        ));
        let mut PMU = PMU {
            configuration,
            read_cnt_chain: ReadCntPipeline {
                counters: Vec::new(),
                buffer_info: buffer_info.clone(),
                bufferstore: bufferstore.clone(),
                fill_cnt_view: None,
                context_info: Default::default(),
                repeats: vec![],
                splits: Vec::new(),
            }
            .into(),
            fill_cnt_chain: FillCntPipeline {
                counters: Vec::new(),
                buffer_info,
                bufferstore,
                context_info: Default::default(),
            }
            .into(),
            identifier: Identifier::new(),
            time: TimeManager::new(),
        };

        PMU.read_cnt_chain.fill_cnt_view = Some(PMU.fill_cnt_chain.view());
        PMU
    }

    pub fn add_fill_cnt(&mut self, counter: FillCntBundle) {
        self.fill_cnt_chain.add_counter(counter);
    }

    pub fn add_read_cnt(&mut self, counter: ReadCntBundle) {
        self.read_cnt_chain.add_counter(counter);
    }
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;

    use dam::{simulation::ProgramBuilder, utility_contexts::*};

    use super::{
        AccessRange, Behavior, BuffId, FillCntBundle, PMU, PMUConfig, ReadCntBundle,
        SplitConfig,
    };
    use crate::{scalar_ref, scalar_val,hwsim::{pmu::RepeatConfig, scalar::Scalar, pcu::PCUData}};
    

    #[test]
    fn nop_in_pmu() {
        const BUFFER_INFO_CAP: usize = 2;
        const BUFFER_CAP: usize = 2;
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 32;
        let buffer_info_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let buffer_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let (rd_addr_send, rd_addr_recv) = parent.bounded(CHAN_SIZE);
        let (rd_data_send, rd_data_recv) = parent.bounded(CHAN_SIZE);

        let mut init_buffer_info = HashMap::<BuffId, Vec<AccessRange>>::new();
        init_buffer_info.insert(
            BuffId { id: 0 },
            vec![AccessRange::new(0, 3, 1, 0), AccessRange::new(0, 2, 1, 0)],
        ); // The AccessRange is the inverse order of the pytorch shape
        let mut init_buffer_paths = HashMap::<BuffId, String>::new();
        init_buffer_paths.insert(BuffId { id: 0 }, "data/tensor.txt".to_string());
        let request_gen = GeneratorContext::new(
            move || [scalar_ref!(Buffer;0), PCUData{ data: vec![Scalar::StopToken(3)]}].into_iter(),
            // move || [scalar_ref!(Buffer;0),PCUData{ data: vec![Scalar::StopToken(3)]}].into_iter(),
            rd_addr_send,
        );

        let config = PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info,
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths,
        };
        let mut PMU = PMU::new(config.clone());

        let read_bundle = ReadCntBundle {
            replay_req: rd_addr_recv,
            gen_data: vec![rd_data_send],
            bandwidth: 1,
        };

        PMU.add_read_cnt(read_bundle);

        parent.add_child(PMU);
        parent.add_child(request_gen);

        parent.add_child(PrinterContext::new(rd_data_recv));

        parent
            .initialize(Default::default())
            .unwrap()
            .run(Default::default());
    }

    #[test]
    fn repeat_in_pmu() {
        const BUFFER_INFO_CAP: usize = 2;
        const BUFFER_CAP: usize = 2;
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 32;
        let buffer_info_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let buffer_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let (rd_addr_send, rd_addr_recv) = parent.bounded(CHAN_SIZE);
        let (rd_data_send, rd_data_recv) = parent.bounded(CHAN_SIZE);

        let mut init_buffer_info = HashMap::<BuffId, Vec<AccessRange>>::new();
        init_buffer_info.insert(
            BuffId { id: 1 },
            vec![AccessRange::new(0, 4, 1, 0), AccessRange::new(0, 4, 1, 0)],
        ); // The AccessRange is the inverse order of the pytorch shape
        let mut init_buffer_paths = HashMap::<BuffId, String>::new();
        init_buffer_paths.insert(BuffId { id: 1 }, "data/tensor_v.txt".to_string());
        let request_gen = GeneratorContext::new(
            move || [scalar_ref!(Buffer;1)].into_iter(),
            // move || [scalar_ref!(Buffer;0),PCUData{ data: vec![Scalar::StopToken(3)]}].into_iter(),
            rd_addr_send,
        );

        let config = PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info,
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths,
        };
        let mut PMU = PMU::new(config.clone());

        let read_bundle = ReadCntBundle {
            replay_req: rd_addr_recv,
            gen_data: vec![rd_data_send],
            bandwidth: 1,
        };

        PMU.add_read_cnt(read_bundle);

        PMU.add_repeat(vec![
            RepeatConfig {
                rank: 0,
                repetitions: 1,
            },
            RepeatConfig {
                rank: 1,
                repetitions: 1,
            },
            RepeatConfig {
                rank: 2,
                repetitions: 4,
            },
        ]);
        parent.add_child(PMU);
        parent.add_child(request_gen);

        parent.add_child(PrinterContext::new(rd_data_recv));

        parent
            .initialize(Default::default())
            .unwrap()
            .run(Default::default());
    }

    #[test]
    fn reshape_in_pmu() {
        const BUFFER_INFO_CAP: usize = 2;
        const BUFFER_CAP: usize = 2;
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 32;
        let buffer_info_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let buffer_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let (rd_addr_send, rd_addr_recv) = parent.bounded(CHAN_SIZE);
        let (rd_data_send, rd_data_recv) = parent.bounded(CHAN_SIZE);

        let mut init_buffer_info = HashMap::<BuffId, Vec<AccessRange>>::new();
        init_buffer_info.insert(
            BuffId { id: 0 },
            vec![AccessRange::new(0, 4, 1, 0), AccessRange::new(0, 4, 1, 0)],
        ); // The AccessRange is the inverse order of the pytorch shape
        let mut init_buffer_paths = HashMap::<BuffId, String>::new();
        init_buffer_paths.insert(BuffId { id: 0 }, "data/tensor_v.txt".to_string());
        let request_gen =
            GeneratorContext::new(move || [scalar_ref!(Buffer;0)].into_iter(), rd_addr_send);

        let config = PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info,
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths,
        };
        let mut PMU = PMU::new(config.clone());

        let read_bundle = ReadCntBundle {
            replay_req: rd_addr_recv,
            gen_data: vec![rd_data_send],
            bandwidth: 1,
        };

        PMU.add_read_cnt(read_bundle);
        PMU.add_split(vec![SplitConfig {
            rank: 0,
            chunk_size: 2,
        }]);
        parent.add_child(PMU);
        parent.add_child(request_gen);

        parent.add_child(PrinterContext::new(rd_data_recv));

        parent
            .initialize(Default::default())
            .unwrap()
            .run(Default::default());
    }

    #[test]
    fn create_read_test() {
        const BUFFER_INFO_CAP: usize = 2;
        const BUFFER_CAP: usize = 2;
        let mut parent = ProgramBuilder::default();
        const CHAN_SIZE: usize = 8;
        let buffer_info_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let buffer_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let mut init_buffer_info = HashMap::<BuffId, Vec<AccessRange>>::new();
        init_buffer_info.insert(
            BuffId { id: 0 },
            vec![AccessRange::new(0, 3, 1, 0), AccessRange::new(0, 2, 1, 0)],
        ); // The AccessRange is the inverse order of the pytorch shape
        init_buffer_info.insert(
            BuffId { id: 1 },
            vec![AccessRange::new(0, 3, 1, 0), AccessRange::new(0, 2, 1, 0)],
        );
        let mut init_buffer_paths = HashMap::<BuffId, String>::new();
        init_buffer_paths.insert(
            BuffId { id: 0 },
            "/Users/jungwkim/gits/HAL/data/tensor.txt".to_string(),
        );
        init_buffer_paths.insert(
            BuffId { id: 1 },
            "/Users/jungwkim/gits/HAL/data/tensor.txt".to_string(),
        );
        let config = PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info,
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths,
        };
        let mut PMU = PMU::new(config);
        let (rd_addr_send, rd_addr_recv) = parent.bounded(CHAN_SIZE);
        let (rd_data_send, rd_data_recv) = parent.bounded(CHAN_SIZE);
        let read_bundle = ReadCntBundle {
            replay_req: rd_addr_recv,
            gen_data: vec![rd_data_send],
            bandwidth: 1,
        };
        let request_gen = GeneratorContext::new(
            move || [scalar_ref!(Buffer;0), PCUData{ data: vec![Scalar::StopToken(3)]}].into_iter(),
            rd_addr_send,
        );
        let (rd_addr_send_1, rd_addr_recv_1) = parent.bounded(CHAN_SIZE);
        let (rd_data_send_1, rd_data_recv_1) = parent.bounded(CHAN_SIZE);
        let read_bundle_1 = ReadCntBundle {
            replay_req: rd_addr_recv_1,
            gen_data: vec![rd_data_send_1],
            bandwidth: 1,
        };
        let request_gen_1 = GeneratorContext::new(
            move || [scalar_ref!(Buffer;0), PCUData{ data: vec![Scalar::StopToken(3)]}].into_iter(),
            rd_addr_send_1,
        );
        let print_data = PrinterContext::new(rd_data_recv);
        let print_data_1 = PrinterContext::new(rd_data_recv_1);
        PMU.add_read_cnt(read_bundle);
        PMU.add_read_cnt(read_bundle_1);
        parent.add_child(PMU);
        parent.add_child(request_gen);
        parent.add_child(request_gen_1);
        parent.add_child(print_data);
        parent.add_child(print_data_1);

        let initialized = parent.initialize(Default::default()).unwrap();
        let summary = initialized.run(Default::default());
        dbg!(summary.elapsed_cycles());
    }

    #[test]
    fn fill_read_test() {
        const CHAN_SIZE: usize = 8;
        const BUFFER_INFO_CAP: usize = 2;
        const BUFFER_CAP: usize = 2;
        let mut parent = ProgramBuilder::default();
        let buffer_info_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let buffer_behavior = Behavior {
            mod_address: false,
            use_default_value: false,
        };
        let config = PMUConfig {
            buffer_info_capacity: BUFFER_INFO_CAP,
            buffer_info_behavior,
            init_buffer_info: HashMap::<BuffId, Vec<AccessRange>>::new(),
            buffer_capacity: BUFFER_CAP,
            buffer_behavior,
            init_buffer_paths: HashMap::<BuffId, String>::new(),
        };
        let mut PMU = PMU::new(config);
        let (fill_data_send, fill_data_recv) = parent.bounded(CHAN_SIZE);
        let (gen_buff_id_send, gen_buff_id_recv) = parent.bounded(CHAN_SIZE);
        let (read_data_send, read_data_recv) = parent.bounded(CHAN_SIZE);
        let fill_bundle = FillCntBundle {
            data: fill_data_recv,
            gen_buff_id: gen_buff_id_send,
            rank: 2,
            bandwidth: 1,
            preserve: false,
        };
        PMU.add_fill_cnt(fill_bundle);
        let data_gen = GeneratorContext::new(
            move || {
                [
                    scalar_val!(f32;0.1),
                    scalar_val!(f32;0.2),
                    scalar_val!(f32;0.3),
                    PCUData{ data: vec![Scalar::StopToken(1)]},
                    scalar_val!(f32;0.4),
                    scalar_val!(f32;0.5),
                    scalar_val!(f32;0.6),
                    PCUData{ data: vec![Scalar::StopToken(2)]},
                    scalar_val!(f32;0.1),
                    scalar_val!(f32;0.2),
                    scalar_val!(f32;0.3),
                    PCUData{ data: vec![Scalar::StopToken(1)]},
                    scalar_val!(f32;0.4),
                    scalar_val!(f32;0.5),
                    scalar_val!(f32;0.6),
                    PCUData{ data: vec![Scalar::StopToken(3)]},
                ]
                .into_iter()
            },
            fill_data_send,
        );
        let read_bundle = ReadCntBundle {
            replay_req: gen_buff_id_recv,
            gen_data: vec![read_data_send],
            bandwidth: 1,
        };
        PMU.add_read_cnt(read_bundle);
        let print_data = PrinterContext::new(read_data_recv);
        parent.add_child(PMU);
        parent.add_child(data_gen);
        parent.add_child(print_data);

        let initialized = parent.initialize(Default::default()).unwrap();
        let summary = initialized.run(Default::default());
        dbg!(summary.elapsed_cycles());
    }
}
