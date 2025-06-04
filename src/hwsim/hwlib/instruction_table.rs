use std::collections::{HashMap, HashSet};

use dam::{channel::{ChannelElement, PeekResult, Receiver, Sender}, context::Context, dam_macros::context_macro, types::DAMType};
use itertools::Either;

use crate::{hwsim::analyses::logger::Logger, log};

use super::{pcu, pmu};

pub type InstructionIdx = u16;

/*
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ComponentIdx(Option<u16>); 
impl StaticallySized for ComponentIdx {
    const SIZE: usize = std::mem::size_of::<Option<u16>>();
}
*/

pub type ComponentIdx = usize;
pub type PortIdx = u8;

// We reserve the Index 0 for Input/Output streams
pub const OUTPUT_INSTRUCTION: u16 = 0;
pub const INPUT_INSTRUCTION: u16 = 0;


#[derive(Clone, Debug, Default, PartialEq)]
pub struct ComponentTarget(pub HashMap<PortIdx, (InstructionIdx, PortIdx)>);

#[derive(Clone, Debug, Default, PartialEq)]
pub struct PCUAndTargetConfig(pub pcu::RtConfig, pub ComponentTarget);

impl DAMType for PCUAndTargetConfig {
    fn dam_size(&self) -> usize {
        std::mem::size_of::<PCUAndTargetConfig>()
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct PMUAndTargetConfig(pub pmu::RtConfig, pub ComponentTarget);

impl DAMType for PMUAndTargetConfig {
    fn dam_size(&self) -> usize {
        std::mem::size_of::<PMUAndTargetConfig>()
    }
}

#[derive(Clone, Debug, PartialEq)]
enum ComputeType {
    Output,
    PCU,
    PMU,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct InstructionTable {
    pub instruction_table: Vec<Either<pcu::RtConfig, pmu::RtConfig>>,
    pub next_instruction: HashMap<InstructionIdx, HashMap<PortIdx, (InstructionIdx, PortIdx)>>,

    pub pcu_allocation: HashMap<InstructionIdx, ComponentIdx>,
    pub pmu_allocation: HashMap<InstructionIdx, ComponentIdx>,

    pub total_pcus: usize,
    pub total_pmus: usize,
}

macro_rules! free_component_fn {
    ($name:ident, $alloc_map:ident, $component_type:expr) => {
        pub fn $name(&mut self, instruction: InstructionIdx) {
            if instruction == 0 {
                panic!(
                    "Instruction 0 is reserved for input/output streams. Deallocation should never be requested for it."
                );
            }

            // Remove the entry with the given value (component index) instead of the key (instruction)
            let to_remove = self.$alloc_map.iter()
                .find_map(|(k, &v)| if v == instruction as usize - 1 { Some(*k) } else { None });

            if let Some(key) = to_remove {
                self.$alloc_map.remove(&key);
                // Successfully removed
            } else {
                panic!(
                    "Failed to free {} behind instruction {}. It's not allocated! Allocated are {:?}",
                    $component_type,
                    instruction,
                    self.$alloc_map.iter().collect::<Vec<(_, _)>>()
                );
            }
        }
    };
}

impl InstructionTable {
    pub fn new(total_pcus: usize, total_pmus: usize) -> Self {
        Self {
            instruction_table: Vec::new(),
            next_instruction: HashMap::new(),
            pcu_allocation: HashMap::new(),
            pmu_allocation: HashMap::new(),
            total_pcus,
            total_pmus,
        }
    }

    pub fn add_pcu_instruction(&mut self, instruction: pcu::RtConfig) -> InstructionIdx {
        let idx = self.instruction_table.len() as u16 + 1;
        self.instruction_table.push(Either::Left(instruction));
        idx
    }

    pub fn add_pmu_instruction(&mut self, instruction: pmu::RtConfig) -> InstructionIdx {
        let idx = self.instruction_table.len() as u16 + 1;
        self.instruction_table.push(Either::Right(instruction));
        idx
    }

    pub fn add_instruction_output(&mut self, instruction: InstructionIdx, output_port_idx: PortIdx, output: (InstructionIdx, PortIdx)) {
        self.next_instruction
            .entry(instruction)
            .or_insert_with(|| HashMap::new())
            .insert(output_port_idx, output);
    }

    // Returns instructions for current index, and target index for output.
    pub fn get_pcu_config(&self, instruction: InstructionIdx) -> PCUAndTargetConfig {
        if instruction == 0 {
            panic!("Instruction 0 is reserved for input/output streams. Config should never be requested for it.");
        }

        PCUAndTargetConfig(
            self.instruction_table.get(instruction as usize - 1).unwrap_or_else(
                || panic!("PCU Instruction {} not found in the table {:#?}", instruction, self.instruction_table)
            ).as_ref().left().cloned().unwrap_or_else(|| panic!("Instruction {} {:?} is a PMU instruction but requested by PCU, Instruction Table: {:#?}", instruction, self.instruction_table[instruction as usize - 1], self.instruction_table)),
            ComponentTarget(self.next_instruction.get(&instruction).cloned().unwrap())
        )
    }

    pub fn get_pmu_config(&self, instruction: InstructionIdx) -> PMUAndTargetConfig {
        if instruction == 0 {
            panic!("Instruction 0 is reserved for input/output streams. Config should never be requested for it.");
        }

        PMUAndTargetConfig(
            self.instruction_table.get(instruction as usize - 1).unwrap_or_else(
                || panic!("PMU Instruction {} not found in the table {:#?}", instruction, self.instruction_table)
            ).as_ref().right().cloned().unwrap_or_else(|| panic!("Instruction {} {:?} is a PCU instruction but requested by PMU, Instruction Table: {:#?}", instruction, self.instruction_table[instruction as usize - 1], self.instruction_table)),
            ComponentTarget(self.next_instruction.get(&instruction).cloned().unwrap())
        )
    }

    fn get_alloc_component(&mut self, instruction: InstructionIdx) -> Option<(ComputeType, ComponentIdx)> {
        if instruction == 0 {
            return Some((ComputeType::Output, 0));
        }

        let instruction_type = self.instruction_table.get(instruction as usize - 1);
        match instruction_type {
            Some(Either::Left(_pcu_config)) => {
                let ret: Option<(ComputeType, usize)> = self.pcu_allocation.get(&instruction).and_then(|i| Some((ComputeType::PCU, i.clone()))).or_else(|| {
                    let free = (0..self.total_pcus).find(|i| !self.pcu_allocation.values().any(|&v| v == *i));
                    if let Some(i) = free {
                        self.pcu_allocation.insert(instruction, i);
                        Some((ComputeType::PCU, i))
                    } else {
                        None
                    }
                });
                println!("PCU allocation for instruction {}: {:?}", instruction, ret);
                ret
            }
            Some(Either::Right(_pmu_config)) => {
                let ret = self.pmu_allocation.get(&instruction).and_then(|i| Some((ComputeType::PMU, i.clone()))).or_else(|| {
                    let free = (0..self.total_pmus).find(|i| !self.pmu_allocation.values().any(|&v| v == *i));
                    if let Some(i) = free {
                        self.pmu_allocation.insert(instruction, i);
                        Some((ComputeType::PMU, i))
                    } else {
                        None
                    }
                });
                println!("PMU allocation for instruction {}: {:?}", instruction, ret);
                ret
            }
            None => {
                panic!("Instruction {} not found in the table", instruction);
            }
        }

        
        
    }

    free_component_fn!(free_pcu, pcu_allocation, "PCU");
    free_component_fn!(free_pmu, pmu_allocation, "PMU");
}

pub type ConfigRequestReceiver = Receiver<InstructionIdx>;
pub type PCUConfigResponseSender = Sender<PCUAndTargetConfig>;
pub type PMUConfigResponseSender = Sender<PMUAndTargetConfig>;
pub type DoneReceiver = Receiver<()>;

#[context_macro]
pub struct InstructionContext {
    table: InstructionTable,
    pcu_config_requests: Vec<ConfigRequestReceiver>,
    pcu_config_response: Vec<PCUConfigResponseSender>,
    deallocate_pcu: Vec<DoneReceiver>,
    deallocate_pmu: Vec<DoneReceiver>,

    pmu_config_requests: Vec<ConfigRequestReceiver>,
    pmu_config_response: Vec<PMUConfigResponseSender>,

    address_request: Vec<Receiver<InstructionIdx>>,
    address_response: Vec<Sender<ComponentIdx>>,

    inputs_finished: Receiver<()>,
    all_done: Sender<()>,

    num_pcus: usize,
    num_pmus: usize,
}

impl InstructionContext {
    pub fn new(
        table: InstructionTable, 
        pcu_config_requests: Vec<ConfigRequestReceiver>, 
        pcu_config_response: Vec<PCUConfigResponseSender>, 
        pmu_config_requests: Vec<ConfigRequestReceiver>,
        pmu_config_response: Vec<PMUConfigResponseSender>,
        address_request: Vec<Receiver<InstructionIdx>>, 
        address_response: Vec<Sender<ComponentIdx>>, 
        deallocate_pcu: Vec<DoneReceiver>,
        deallocate_pmu: Vec<DoneReceiver>,
        inputs_finished: Receiver<()>,
        all_done: Sender<()>,
        num_pcus: usize, // Number of PCUs in the system
        num_pmus: usize, // Number of PMUs in the system
    ) -> Self {
        let i_ctx = InstructionContext {
            table,
            pcu_config_requests,
            pcu_config_response,
            deallocate_pcu,
            deallocate_pmu,
            pmu_config_requests,
            pmu_config_response,
            address_request,
            address_response,
            inputs_finished,
            all_done,
            num_pcus,
            num_pmus,
            context_info: Default::default(),
        };

        i_ctx.pcu_config_requests.iter().for_each(|input| {
            input.attach_receiver(&i_ctx);
        });

        i_ctx.pcu_config_response.iter().for_each(|output| {
            output.attach_sender(&i_ctx);
        });

        i_ctx.address_request.iter().for_each(|input| {
            input.attach_receiver(&i_ctx);
        });

        i_ctx.address_response.iter().for_each(|output| {
            output.attach_sender(&i_ctx);
        });

        i_ctx.deallocate_pcu.iter().for_each(|input| {
            input.attach_receiver(&i_ctx);
        });

        i_ctx.deallocate_pmu.iter().for_each(|input| {
            input.attach_receiver(&i_ctx);
        });

        i_ctx.pmu_config_requests.iter().for_each(|input| {
            input.attach_receiver(&i_ctx);
        });

        i_ctx.pmu_config_response.iter().for_each(|output| {
            output.attach_sender(&i_ctx);
        });

        i_ctx.inputs_finished.attach_receiver(&i_ctx);
        i_ctx.all_done.attach_sender(&i_ctx);

        i_ctx
    }
}

impl Context for InstructionContext {
    fn run(&mut self) {
        let mut logger = Logger::new("InstructionContext.log");
        // log!(logger, "Instruction Context started");
        let mut closed_pcu_config_requests = HashSet::new();
        let mut closed_pmu_config_requests = HashSet::new();
        let mut closed_address_requests = HashSet::new();
        let mut closed_pcu_deallocate = HashSet::new();
        let mut closed_pmu_deallocate = HashSet::new();

        let mut inputs_finished = false; // Are the external inputs into our program finished?

        loop {
            macro_rules! handle_config_requests {
                ($requests:ident, $responses:ident, $get_config:ident, $closed_set:ident, $log_msg:expr) => {
                    for (config_request, config_response) in self.$requests.iter().zip(self.$responses.iter()) {
                        match config_request.peek() {
                            PeekResult::Nothing(_) => {}
                            PeekResult::Closed => {
                                $closed_set.insert(config_request.id());
                            }
                            PeekResult::Something(channel_element) => {
                                if channel_element.time <= self.time.tick() {
                                    let instruction = channel_element.data;
                                    let response_data = self.table.$get_config(instruction);
                                    config_response.enqueue(&self.time, ChannelElement::new(self.time.tick(), response_data)).unwrap();
                                    config_request.dequeue(&self.time).unwrap();
                                }
                            }
                        }
                    }
                    if $closed_set.len() == self.$requests.len() && self.$requests.len() > 0 {
                        log!(logger, $log_msg, self.time.tick());
                        self.$requests.clear();
                    }
                };
            }

            // Handle PCU config requests
            handle_config_requests!(
                pcu_config_requests,
                pcu_config_response,
                get_pcu_config,
                closed_pcu_config_requests,
                "All PCU config requests closed at: {:?}"
            );

            // Handle PMU config requests
            handle_config_requests!(
                pmu_config_requests,
                pmu_config_response,
                get_pmu_config,
                closed_pmu_config_requests,
                "All PMU config requests closed at: {:?}"
            );

            for (address_request, address_response) in self.address_request.iter().zip(self.address_response.iter()) {
                match address_request.peek() {
                    PeekResult::Nothing(_) => {}
                    PeekResult::Closed => {
                        closed_address_requests.insert(address_request.id());
                    }
                    PeekResult::Something(channel_element) => {
                        // log!(logger, "Address request: {:?}", address_request.peek());
                        if channel_element.time <= self.time.tick() {
                            let instruction = channel_element.data;
                            let cu = self.table.get_alloc_component(instruction);
                            if let Some(cu) = cu {
                                let idx = match cu {
                                    (ComputeType::PCU, idx) => {
                                        if idx > self.num_pcus {
                                            panic!("PCU index {} is out of bounds for total PCUs: {}", idx, self.num_pcus);
                                        }
                                        idx + 1 // Offset of 1 because the external outputs are index 0
                                    }
                                    (ComputeType::PMU, idx) => {
                                        if idx > self.num_pmus {
                                            panic!("PMU index {} is out of bounds for total PMUs: {}", idx, self.num_pmus);
                                        }
                                        idx + self.num_pcus + 1 // Offset of 1 + self.num_pcus because PMUs are indexed after PCUs
                                    }
                                    (ComputeType::Output, _) => 0,
                                };
                                address_response.enqueue(&self.time, ChannelElement::new(self.time.tick(), idx)).unwrap();
                            } else {
                                panic!("No free PCU available for instruction: {}", instruction);
                            }
                            address_request.dequeue(&self.time).unwrap();
                        }
                    }
                }
            }
            if closed_address_requests.len() == self.address_request.len() && self.address_request.len() > 0 {
                log!(logger, "All address requests closed at: {:?}", self.time.tick());
                self.address_request.clear();
            }

            macro_rules! handle_deallocate {
                ($deallocate_vec:ident, $free_fn:ident, $alloc_map:ident, $log_alloc:expr, $log_all_closed:expr, $dealloc_closed:expr) => {
                    for (idx, recv) in self.$deallocate_vec.iter().enumerate() {
                        match recv.peek() {
                            PeekResult::Nothing(_) => {
                                // log!(logger, concat!("Deallocate ", $log_alloc, ": Nothing {:?} at {:?}"), recv.peek(), self.time.tick());
                            }
                            PeekResult::Closed => {
                                $dealloc_closed.insert(recv.id());
                            }
                            PeekResult::Something(channel_element) => {
                                if channel_element.time <= self.time.tick() {
                                    log!(logger, concat!("Deallocate ", $log_alloc, ": {:?}"), idx as u16 + 1);
                                    self.table.$free_fn(idx as u16 + 1);
                                    log!(logger, concat!("Allocated ", $log_alloc, "s: {:?}"), self.table.$alloc_map);
                                    recv.dequeue(&self.time).unwrap();
                                }
                            }
                        }
                    }
                    if $dealloc_closed.len() == self.$deallocate_vec.len() && $dealloc_closed.len() > 0 {
                        log!(logger, concat!("All deallocate ", $log_all_closed, " requests closed at: {:?}"), self.time.tick());
                        self.$deallocate_vec.clear();
                    }
                };
            }

            handle_deallocate!(deallocate_pcu, free_pcu, pcu_allocation, "PCU", "PCU", closed_pcu_deallocate);
            handle_deallocate!(deallocate_pmu, free_pmu, pmu_allocation, "PMU", "PMU", closed_pmu_deallocate);

            if self.pcu_config_requests.is_empty() &&
                self.pmu_config_requests.is_empty() && 
                self.address_request.is_empty() &&
                 self.deallocate_pcu.is_empty() && 
                 self.deallocate_pmu.is_empty() {
                if !self.table.pcu_allocation.is_empty() || !self.table.pmu_allocation.is_empty() {
                    log!(logger, "Warning: Instruction Context finished but not all PEs are deallocated: {:?}, {:?}", self.table.pcu_allocation, self.table.pmu_allocation);
                }
                log!(logger, "Instruction Context finished at: {:?}", self.time.tick());
                return;
            } else {
                // log!(logger, "{}, {}, {}", self.config_requests.len(), self.address_request.len(), self.deallocate.len());
            }

            if !inputs_finished {
                if let PeekResult::Something(t) = self.inputs_finished.peek() {
                    if t.time <= self.time.tick() {
                        log!(logger, "Inputs finished at: {:?}", self.time.tick());
                        inputs_finished = true;
                        self.inputs_finished.dequeue(&self.time).unwrap();
                    }
                }
            }

            if inputs_finished && self.table.pcu_allocation.is_empty() && self.table.pmu_allocation.is_empty() {
                log!(logger, "All compute deallocated at: {:?}", self.time.tick());
                self.all_done.enqueue(&self.time, ChannelElement::new(self.time.tick(), ())).unwrap();
                return;
            }
            
            self.time.incr_cycles(1);
        }
    }
}

#[cfg(test)] 
mod test {
    use std::{collections::{HashMap, HashSet}, vec};

    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{CheckerContext, ConsumerContext, GeneratorContext, PrinterContext}};

    use crate::hwsim::hwlib::{pcu::RtConfig, stage::{StageRtConfig, StageRtOp}};

    use super::{InstructionContext, InstructionTable, PCUAndTargetConfig, ComponentTarget};

    #[test]
    fn test_instruction_context() {
        const PRINT: bool = true;

        let rt_cfg_1 = RtConfig::default();
        let rt_cfg_2 = RtConfig {
            stage_configs: vec![StageRtConfig(StageRtOp::PROMOTE{ input: 0, output: 1, rank: 0 }); 2],
            dequeue_from_inputs: HashSet::from([0]),
            enqueue_to_outputs: HashSet::from([0]),
            debug_id: 1, // Just for debugging purposes
        };

        let mut instruction_table = InstructionTable::new(2, 0);
        let instruction_1 = instruction_table.add_pcu_instruction(rt_cfg_1.clone());
        instruction_table.add_instruction_output(instruction_1, 0, (0, 0));
        let instruction_2 = instruction_table.add_pcu_instruction(rt_cfg_2.clone());
        instruction_table.add_instruction_output(instruction_2, 0, (1, 0));

        let mut pgm = ProgramBuilder::default();

        let (config_request_send, config_request_recv) = pgm.unbounded();
        let (config_response_send, config_response_recv) = pgm.unbounded();
        let (address_request_send, address_request_recv) = pgm.unbounded();
        let (address_response_send, address_response_recv) = pgm.unbounded();
        let (deallocate_send, deallocate_recv) = pgm.unbounded();

        let (inputs_finished_send, inputs_finished_recv) = pgm.unbounded();
        let (all_done_send, all_done_recv) = pgm.unbounded();

        let instruction_ctx = InstructionContext::new(
            instruction_table,
            vec![config_request_recv],
            vec![config_response_send],
            vec![],
            vec![],
            vec![address_request_recv],
            vec![address_response_send],
            vec![deallocate_recv],
            vec![],
            inputs_finished_recv,
            all_done_send,
            1,
            0
        );

        pgm.add_child(GeneratorContext::new(
            std::iter::empty,
            inputs_finished_send,
        ));

        pgm.add_child(ConsumerContext::new(all_done_recv));

        pgm.add_child(instruction_ctx);

        pgm.add_child(GeneratorContext::new(
            || vec![instruction_1, instruction_2].into_iter(),
            config_request_send,
        ));

        pgm.add_child(GeneratorContext::new(
            || vec![(), ()].into_iter(),
            deallocate_send,
        ));

        if PRINT {
            pgm.add_child(PrinterContext::new(config_response_recv));
        } else {
            let target_1 = [
                (0, (0, 0))
            ].into_iter().collect::<HashMap<_, _>>();

            let target_2 = target_1.clone();

            pgm.add_child(CheckerContext::new(
                || vec![
                    PCUAndTargetConfig(rt_cfg_1.clone(), ComponentTarget(target_1)),
                    PCUAndTargetConfig(rt_cfg_2.clone(), ComponentTarget(target_2)),
                ].into_iter(),
                config_response_recv,
            ));
        }
        
        pgm.add_child(GeneratorContext::new(
            || std::iter::empty(),
            address_request_send,
        ));

        if PRINT {
            pgm.add_child(PrinterContext::new(address_response_recv));
        } else {
            pgm.add_child(CheckerContext::new(
                || std::iter::empty(),
                address_response_recv,
            ));
        }
        
        let executed = pgm
        .initialize(InitializationOptionsBuilder::default().build().unwrap())
        .unwrap()
        .run(RunOptions::default());
        executed.dump_failures();
        executed.elapsed_cycles().unwrap();
    }
}