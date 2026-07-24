use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, structures::ContextInfo, types::StaticallySized};

use crate::hwsim::{graph::nodes::NodeID, hwlib::pmu_utils::enums::PMURepeatConfig, types::ChannelMessage};

use super::instruction_table::{InstructionIdx, PMUAndTargetConfig, PortIdx};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RtConfig {
    pub rank: usize,
    pub transpose: bool,
    pub permute: Vec<usize>,
    pub fifo: bool,
    pub repeat: PMURepeatConfig,
    pub debug_id: NodeID, // This is just for debugging purposes, to identify the RT in logs
}

impl Default for RtConfig {
    fn default() -> Self {
        panic!("Default RtConfig should not be used, please provide a valid configuration");
    }
}

impl StaticallySized for RtConfig {
    const SIZE: usize = std::mem::size_of::<RtConfig>();
}

pub struct HwConfig {
    pub num_data_inputs: usize,
    pub num_data_outputs: usize,
    pub num_token_inputs: usize,
    pub num_token_outputs: usize,
}

#[context_macro]
pub struct PmuHead {
    pub data_input: Receiver<ChannelMessage>,
    pub data_output: Sender<ChannelMessage>,
    pub config_request: Sender<InstructionIdx>,
    pub config_response: Receiver<PMUAndTargetConfig>,
    pub tail_config: Sender<(InstructionIdx, PortIdx)>,
    pub token_config: Sender<(InstructionIdx, PortIdx)>,
    pub body_config: Sender<RtConfig>,
}

impl Context for PmuHead {
    fn run(&mut self) {
        loop {
            match self.data_input.dequeue(&self.time) {
                Ok(ChannelElement { time: _time, data }) => {
                    match data {
                        ChannelMessage::Instruction(instruction) => {
                            // println!("PMU HeadUnit: Getting instruction for instruction_id {:?}", instruction.0);
                            self.config_request.enqueue(&self.time, ChannelElement::new(self.time.tick(), instruction.0)).unwrap_or_else(|e| panic!("Failed to send InstructionIdx to config_request channel: {}", e));
                            let mut response = self.config_response.dequeue(&self.time).unwrap_or_else(|e| panic!("Failed to receive PMUAndTargetConfig from config_response channel {}", e)).data;
                            let data_output_config = response.1.0.remove(&0u8).unwrap_or_else(|| 
                                panic!("PMUAndTargetConfig (Instruction {instruction:?}) should contain a data output port (0) but it was not found in the response: {:?}", response.1.0)
                            );
                            let token_output_config = response.1.0.remove(&1u8).unwrap_or_else(|| 
                                panic!("PMUAndTargetConfig (Instruction {instruction:?}) should contain a token output port (1) but it was not found in the response: {:?}", response.1.0)
                            );
                            assert!(response.1.0.is_empty(), "PMUAndTargetConfig should not contain any other ports than 0, 1 if it only has two data-ins");
                            self.tail_config.enqueue(&self.time, ChannelElement::new(self.time.tick(), data_output_config)).unwrap_or_else(|e| panic!("Failed to send tail configuration: {}", e));
                            self.token_config.enqueue(&self.time, ChannelElement::new(self.time.tick(), token_output_config)).unwrap_or_else(|e| panic!("Failed to send token configuration: {}", e));
                            self.body_config.enqueue(&self.time, ChannelElement::new(self.time.tick(), response.0)).unwrap_or_else(|e| panic!("Failed to send body configuration: {}", e));
                        }
                        ChannelMessage::End | ChannelMessage::Data(_, _) => {
                            self.data_output.enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                        }, 
                        ChannelMessage::StopSim => {
                            self.data_output.enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                            // println!("PMU HeadUnit: Received StopSim, exiting.");
                            return;
                        }
                    }
                }
                Err(_) => {
                    break;
                }
            }
            self.time.incr_cycles(1);
        }       
    }
}

impl PmuHead {
    pub fn new(
        data_input: Receiver<ChannelMessage>, 
        data_output: Sender<ChannelMessage>, 
        config_request: Sender<InstructionIdx>, 
        config_response: Receiver<PMUAndTargetConfig>,
        tail_config: Sender<(InstructionIdx, PortIdx)>,
        token_config: Sender<(InstructionIdx, PortIdx)>,
        body_config: Sender<RtConfig>
    ) -> Self {
        let ph = PmuHead {
            data_input,
            data_output,
            config_request,
            config_response,
            tail_config,
            token_config,
            body_config,
            context_info: ContextInfo::default(),
        };
        ph.data_input.attach_receiver(&ph);
        ph.data_output.attach_sender(&ph);
        ph.config_request.attach_sender(&ph);
        ph.config_response.attach_receiver(&ph);
        ph.tail_config.attach_sender(&ph);
        ph.token_config.attach_sender(&ph);
        ph.body_config.attach_sender(&ph);
        ph
    }
}

#[context_macro]
pub struct TokenOutputUnit {
    pub token_in: Receiver<ChannelMessage>,
    pub token_out: Sender<ChannelMessage>,
    pub config_in: Receiver<(InstructionIdx, PortIdx)>,
}

impl Context for TokenOutputUnit {
    fn run(&mut self) {
        loop {
            match self.config_in.dequeue(&self.time) {
                Ok(ChannelElement { time: _time, data }) => {
                    let prefix = ChannelMessage::Instruction(data);
                    self.token_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), prefix)).unwrap();
                    self.time.incr_cycles(1);
                    loop {
                        let data =  self.token_in.dequeue(&self.time).unwrap().data;
                        match data {
                            ChannelMessage::End => {
                                self.token_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                                break;
                            },
                            ChannelMessage::Data(_, _) | ChannelMessage::Instruction(_) => {
                                self.token_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                            }
                            ChannelMessage::StopSim => {
                                self.token_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                                // println!("TokenOutputUnit: Received StopSim, exiting.");
                                return;
                            },
                        }
                    }
                }
                Err(_) => {
                    break;
                }
            }
            self.time.incr_cycles(1);
        }       
    }
}

impl TokenOutputUnit {
    pub fn new(token_in: Receiver<ChannelMessage>, token_out: Sender<ChannelMessage>, config_in: Receiver<(InstructionIdx, PortIdx)>) -> Self {
        let tou = TokenOutputUnit {
            token_in,
            token_out,
            config_in,
            context_info: ContextInfo::default(),
        };
        tou.token_in.attach_receiver(&tou);
        tou.token_out.attach_sender(&tou);
        tou.config_in.attach_receiver(&tou);
        tou
    }
}

#[context_macro]
pub struct DataOutputUnit {
    pub data_in: Receiver<ChannelMessage>,
    pub data_out: Sender<ChannelMessage>,
    pub config_in: Receiver<(InstructionIdx, PortIdx)>,
    pub done_out: Sender<()>,
}

impl Context for DataOutputUnit {
    fn run(&mut self) {
        loop {
            match self.config_in.dequeue(&self.time) {
                Ok(ChannelElement { time: _time, data }) => {
                    let prefix = ChannelMessage::Instruction(data);
                    self.data_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), prefix)).unwrap();
                    self.time.incr_cycles(1);
                    loop {
                        let data =  self.data_in.dequeue(&self.time).unwrap().data;
                        match data {
                            ChannelMessage::End => {
                                self.done_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), ())).unwrap();
                                self.data_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                                break;
                            },
                            ChannelMessage::Data(_, _) | ChannelMessage::Instruction(_) => {
                                self.data_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                            }
                            ChannelMessage::StopSim => {
                                self.data_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                                // println!("DataOutputUnit: Received StopSim, exiting.");
                                return;
                            },
                        }
                    }
                }
                Err(_) => {
                    break;
                }
            }
            self.time.incr_cycles(1);
        }       
    }
}

impl DataOutputUnit {
    pub fn new(
        data_in: Receiver<ChannelMessage>, 
        data_out: Sender<ChannelMessage>, 
        config_in: Receiver<(InstructionIdx, PortIdx)>, 
        done_out: Sender<()>) -> Self {
        let ou = DataOutputUnit {
            data_in,
            data_out,
            config_in,
            done_out,
            context_info: ContextInfo::default(),
        };
        ou.data_in.attach_receiver(&ou);
        ou.data_out.attach_sender(&ou);
        ou.config_in.attach_receiver(&ou);
        ou.done_out.attach_sender(&ou);
        ou
    }
}