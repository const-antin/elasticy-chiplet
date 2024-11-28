//! Buffstores are not real contexts, but can be used to compose more advanced constructs.
use std::{collections::{HashMap, HashSet}, fs::File, io::{BufRead, BufReader}, sync::Arc};

use dam::{
    channel::ChannelID,
    dam_macros::context_macro,
    context::{self, Context, ContextSummary, ProxyContext},
    logging::{copy_log, initialize_log},
    macro_support::Identifier,
    structures::{Identifiable, TimeManager, TimeViewable, VerboseIdentifier},
    types::Cleanable,
};
use super::pmu_utils::{access_range::AccessRange, behavior::Behavior, buffstore::Buffstore, fill_cnt_pipeline::{BuffId, FillCntBundle}, read_cnt_bundle::ReadCntBundle, read_cnt_pipeline::ReadCntPipeline, repeat_config::RepeatConfig, split_config::SplitConfig, storage_scalar::StorageScalar};
use super::pmu_utils::fill_cnt_pipeline::FillCntPipeline;

#[context_macro]
pub struct PMU {
    pub configuration: PMUConfig,
    fill_cnt_chain: ProxyContext<FillCntPipeline>,
    read_cnt_chain: ProxyContext<ReadCntPipeline>,
    // pub reader: ProxyContext<ReadPipeline<DT, BT, ST>>,
    // pub writer: ProxyContext<WritePipeline<DT, BT, AT, ST>>,
    pub identifier: Identifier,
    pub time: TimeManager,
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
    pub fn add_transpose(&mut self) {
        self.read_cnt_chain.transpose = true;
    }
    
    pub fn add_repeat(&mut self, repeats: Vec<RepeatConfig>) {
        for repeat in repeats {
            self.read_cnt_chain.repeats.push(repeat);
        }
    }

    // Add multiple split configurations at once
    pub fn add_split(&mut self, splits: Vec<SplitConfig>) {
        self.read_cnt_chain.splits.extend(splits);
    }

    pub fn add_partition(&mut self, partitions: &Vec<usize>) {
        self.read_cnt_chain.partitions.extend(partitions);
    }

    pub fn add_padding(&mut self, padding: &Vec<usize>) {
        self.read_cnt_chain.padding.extend(padding);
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
        let mut pmu = PMU {
            configuration,
            read_cnt_chain: ReadCntPipeline::new(
                Vec::new(),
                buffer_info.clone(),
                bufferstore.clone(),
                None,
                vec![],
                Vec::new(),
            )
            .into(),
            fill_cnt_chain: FillCntPipeline::new(
                Vec::new(),
                buffer_info,
                bufferstore
            )
            .into(),
            identifier: Identifier::new(),
            time: TimeManager::new(),
            context_info: Default::default(),
        };

        pmu.read_cnt_chain.fill_cnt_view = Some(pmu.fill_cnt_chain.view());
        pmu
    }

    pub fn add_fill_cnt(&mut self, counter: FillCntBundle) {
        self.fill_cnt_chain.add_counter(counter);
    }

    pub fn add_read_cnt(&mut self, counter: ReadCntBundle) {
        self.read_cnt_chain.add_counter(counter);
    }
}
