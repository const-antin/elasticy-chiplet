use std::sync::Arc;

use dam::{channel::utils::{EventTime, Peekable}, context::Context, dam_macros::context_macro, structures::{ContextView, Time, TimeView}};

use super::{buffstore::{BufferInfoElement, BufferStoreElement, Buffstore}, read_cnt_bundle::ReadCntBundle, repeat_config::RepeatConfig, split_config::SplitConfig};

#[context_macro]
pub(crate) struct ReadCntPipeline {
    pub(crate) counters: Vec<ReadCntBundle>,
    pub(crate) buffer_info: Arc<Buffstore<BufferInfoElement>>,
    pub(crate) bufferstore: Arc<Buffstore<BufferStoreElement>>,
    pub(crate) fill_cnt_view: Option<TimeView>,
    pub(crate) repeats: Vec<RepeatConfig>,
    pub(crate) splits: Vec<SplitConfig>,
    pub(crate) partitions: Vec<usize>,
    pub(crate) transpose: bool,
}

impl ReadCntPipeline {
    pub fn new(_counters: Vec<ReadCntBundle>, 
        buffer_info: Arc<Buffstore<BufferInfoElement>>,
        bufferstore: Arc<Buffstore<BufferStoreElement>>,
        _fill_cnt_view: Option<TimeView>,
        _repeats: Vec<RepeatConfig>,
        _splits: Vec<SplitConfig>) -> Self {
        Self {
            counters: Vec::new(),
            buffer_info,
            bufferstore,
            fill_cnt_view: None,
            repeats: Vec::new(),
            splits: Vec::new(),
            partitions: Vec::new(),
            context_info: Default::default(),
            transpose: false,
        }
    }
}

impl ReadCntPipeline
where
    ReadCntPipeline: Context,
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
            if self.transpose {
                let _ = deq_counter.naive_transpose(&self);
            } else if !self.partitions.is_empty() {
                let _ = deq_counter.naive_partition(&self);
            } else if self.splits.is_empty() {
                let _ = deq_counter.naive_repeat(&self);
            } else if self.repeats.is_empty() {
                let _ = deq_counter.naive_reshape(&self);
            } else {
                let _ = deq_counter.naive_reshape_after_repeat(&self);
            }
        }
    }
}
