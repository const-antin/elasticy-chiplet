use std::collections::{HashMap, HashSet};

use dam::{channel::{ChannelElement, PeekResult, Receiver, Sender}, context::Context, dam_macros::context_macro, types::DAMType};

use crate::{hwsim::analyses::logger::Logger, log};

use super::pcu::RtConfig;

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
pub struct PCUAndTargetConfig(pub RtConfig, pub ComponentTarget);

impl DAMType for PCUAndTargetConfig {
    fn dam_size(&self) -> usize {
        std::mem::size_of::<PCUAndTargetConfig>()
    }
}

pub struct InstructionTable {
    pub instruction_table: Vec<RtConfig>,
    pub next_instruction: HashMap<InstructionIdx, HashMap<PortIdx, (InstructionIdx, PortIdx)>>,

    pub allocation: HashMap<InstructionIdx, ComponentIdx>,

    pub total_pcus: usize,
}

impl InstructionTable {
    pub fn new(total_pcus: usize) -> Self {
        Self {
            instruction_table: Vec::new(),
            next_instruction: HashMap::new(),
            allocation: HashMap::new(),
            total_pcus
        }
    }

    pub fn add_instruction(&mut self, instruction: RtConfig) -> InstructionIdx {
        let idx = self.instruction_table.len() as u16 + 1;
        self.instruction_table.push(instruction);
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
            self.instruction_table.get(instruction as usize - 1).unwrap().clone(), 
            ComponentTarget(self.next_instruction.get(&instruction).cloned().unwrap()))
    }

    pub fn get_alloc_component(&mut self, instruction: InstructionIdx) -> Option<ComponentIdx> {
        if instruction == 0 { // Input or Output stream
            return Some(0);
        }

        // Either the component is already allocated.. (return it)
        let allocated_idx = self.allocation.get(&instruction);
        if allocated_idx.is_some() {
            return allocated_idx.cloned()
        }

        // Or we can find a free PCU (allocate & return it)
        if let Some(i) = (1..=self.total_pcus).find(|i| {
            !self.allocation.values().any(|&v| (v as usize) == *i)
        }) {
            self.allocation.insert(instruction, i);
            return Some(i);
        }

        // Or we've run out of PCUs
        None
    }

    pub fn free_component(&mut self, instruction: InstructionIdx) {
        if instruction == 0 {
            panic!("Instruction 0 is reserved for input/output streams. Deallocation should never be requested for it.");
        }

        if let Some(_comp) = self.allocation.remove(&instruction) {
            
        } else {
            panic!("Failed to free Component behind instruction: {}. It's not allocated! Allocated are {:?}", instruction, self.allocation.keys().collect::<Vec<_>>());
        }
    }
}

pub type ConfigRequestReceiver = Receiver<InstructionIdx>;
pub type ConfigResponseSender = Sender<PCUAndTargetConfig>;
pub type DoneReceiver = Receiver<()>;

#[context_macro]
pub struct InstructionContext {
    table: InstructionTable,
    config_requests: Vec<ConfigRequestReceiver>,
    config_response: Vec<ConfigResponseSender>,
    address_request: Vec<Receiver<InstructionIdx>>,
    address_response: Vec<Sender<ComponentIdx>>,
    deallocate: Vec<DoneReceiver>,
    inputs_finished: Receiver<()>,
    all_done: Sender<()>,
}

impl InstructionContext {
    pub fn new(
        table: InstructionTable, 
        config_requests: Vec<Receiver<InstructionIdx>>, 
        config_response: Vec<Sender<PCUAndTargetConfig>>, 
        address_request: Vec<Receiver<InstructionIdx>>, 
        address_response: Vec<Sender<ComponentIdx>>, 
        deallocate: Vec<Receiver<()>>,
        inputs_finished: Receiver<()>,
        all_done: Sender<()>,
    ) -> Self {
        let i_ctx = InstructionContext {
            table,
            config_requests,
            config_response,
            address_request,
            address_response,
            deallocate,
            inputs_finished,
            all_done,
            context_info: Default::default(),
        };

        i_ctx.config_requests.iter().for_each(|input| {
            input.attach_receiver(&i_ctx);
        });

        i_ctx.config_response.iter().for_each(|output| {
            output.attach_sender(&i_ctx);
        });

        i_ctx.address_request.iter().for_each(|input| {
            input.attach_receiver(&i_ctx);
        });

        i_ctx.address_response.iter().for_each(|output| {
            output.attach_sender(&i_ctx);
        });

        i_ctx.deallocate.iter().for_each(|input| {
            input.attach_receiver(&i_ctx);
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
        let mut closed_config_requests = HashSet::new();
        let mut closed_address_requests = HashSet::new();
        let mut closed_deallocate = HashSet::new();

        let mut inputs_finished = false; // Are the external inputs into our program finished?

        loop {
            // if all input channels are closed... 
            for (config_request, config_response) in self.config_requests.iter().zip(self.config_response.iter()) {
                match config_request.peek() {
                    PeekResult::Nothing(_) => {}
                    PeekResult::Closed => {
                        // log!(logger, "Config request {:?}, closed at: {:?}", config_request.id(), self.time.tick());
                        closed_config_requests.insert(config_request.id());
                    }
                    PeekResult::Something(channel_element) => {
                        // log!(logger, "Config request {:?} on Channel {:?}", config_request.peek(), config_request.id());
                        if channel_element.time <= self.time.tick() {
                            let instruction = channel_element.data;
                            let response_data = self.table.get_pcu_config(instruction);
                            config_response.enqueue(&self.time, ChannelElement::new(self.time.tick(), response_data)).unwrap();
                            config_request.dequeue(&self.time).unwrap();
                        }
                    }
                }
            }
            if closed_config_requests.len() == self.config_requests.len() && self.config_requests.len() > 0 {
                log!(logger, "All config requests closed at: {:?}", self.time.tick());
                self.config_requests.clear();
            }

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
                            let pcu = self.table.get_alloc_component(instruction);
                            if let Some(pcu) = pcu {
                                address_response.enqueue(&self.time, ChannelElement::new(self.time.tick(), pcu)).unwrap();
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

            for (idx, recv) in self.deallocate.iter().enumerate() {
                match recv.peek() {
                    PeekResult::Nothing(_) => {
                        // log!(logger, "Deallocate: Nothing {:?} at {:?}", recv.peek(), self.time.tick());
                    }
                    PeekResult::Closed => {
                        closed_deallocate.insert(recv.id());
                    }
                    PeekResult::Something(channel_element) => {
                        if channel_element.time <= self.time.tick() {
                            log!(logger, "Deallocate: {:?}", idx as u16 + 1);
                            self.table.free_component(idx as u16 + 1);
                            log!(logger, "Allocated PCUs: {:?}", self.table.allocation);
                            recv.dequeue(&self.time).unwrap();
                        }
                    }
                }
            }
            if closed_deallocate.len() == self.deallocate.len() && closed_deallocate.len() > 0 {
                log!(logger, "All deallocate requests closed at: {:?}", self.time.tick());
                self.deallocate.clear();
            }

            if self.config_requests.is_empty() && self.address_request.is_empty() && self.deallocate.is_empty() {
                if !self.table.allocation.is_empty() {
                    log!(logger, "Warning: Instruction Context finished but not all PCUs are deallocated: {:?}", self.table.allocation);
                }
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

            if inputs_finished && self.table.allocation.is_empty() {
                log!(logger, "All PCUs deallocated at: {:?}", self.time.tick());
                self.all_done.enqueue(&self.time, ChannelElement::new(self.time.tick(), ())).unwrap();
                return;
            }
        
            self.time.incr_cycles(1);
        }
    }
}

#[cfg(test)] 
mod test {
    use std::collections::{HashMap, HashSet};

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
        };

        let mut instruction_table = InstructionTable::new(2);
        let instruction_1 = instruction_table.add_instruction(rt_cfg_1.clone());
        instruction_table.add_instruction_output(instruction_1, 0, (0, 0));
        let instruction_2 = instruction_table.add_instruction(rt_cfg_2.clone());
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
            vec![address_request_recv],
            vec![address_response_send],
            vec![deallocate_recv],
            inputs_finished_recv,
            all_done_send,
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