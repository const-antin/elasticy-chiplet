use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, structures::ContextInfo, types::StaticallySized};

use crate::hwsim::types::ChannelMessage;

use super::instruction_table::{InstructionIdx, PMUAndTargetConfig, PortIdx};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RtConfig {
    pub rank: usize,
    pub transpose: bool,
    pub permute: Vec<usize>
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
    pub body_config: Sender<RtConfig>,
}

impl Context for PmuHead {
    fn run(&mut self) {
        loop {
            match self.data_input.dequeue(&self.time) {
                Ok(ChannelElement { time: _time, data }) => {
                    match data {
                        ChannelMessage::Instruction(instruction) => {
                            println!("PMU HeadUnit: Getting instruction for instruction_id {:?}", instruction.0);
                            self.config_request.enqueue(&self.time, ChannelElement::new(self.time.tick(), instruction.0)).unwrap_or_else(|e| panic!("Failed to send InstructionIdx to config_request channel: {}", e));
                            let mut response = self.config_response.dequeue(&self.time).unwrap_or_else(|e| panic!("Failed to receive PMUAndTargetConfig from config_response channel {}", e)).data;
                            let output_config = response.1.0.remove(&0u8).unwrap();
                            assert!(response.1.0.is_empty(), "PMUAndTargetConfig should not contain any other ports than 0");
                            self.tail_config.enqueue(&self.time, ChannelElement::new(self.time.tick(), output_config)).unwrap_or_else(|e| panic!("Failed to send tail configuration: {}", e));
                            self.body_config.enqueue(&self.time, ChannelElement::new(self.time.tick(), response.0)).unwrap_or_else(|e| panic!("Failed to send body configuration: {}", e));
                        }
                        ChannelMessage::End | ChannelMessage::Data(_, _) => {
                            self.data_output.enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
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
        body_config: Sender<RtConfig>
    ) -> Self {
        let ph = PmuHead {
            data_input,
            data_output,
            config_request,
            config_response,
            tail_config,
            body_config,
            context_info: ContextInfo::default(),
        };
        ph.data_input.attach_receiver(&ph);
        ph.data_output.attach_sender(&ph);
        ph.config_request.attach_sender(&ph);
        ph.config_response.attach_receiver(&ph);
        ph.tail_config.attach_sender(&ph);
        ph.body_config.attach_sender(&ph);
        ph
    }
}

#[context_macro]
pub struct OutputUnit {
    pub data_in: Receiver<ChannelMessage>,
    pub data_out: Sender<ChannelMessage>,
    pub config_in: Receiver<(InstructionIdx, PortIdx)>,
    pub done_out: Sender<()>,
}

impl Context for OutputUnit {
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
                            _ => {
                                self.data_out.enqueue(&self.time, ChannelElement::new(self.time.tick(), data)).unwrap();
                            }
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

impl OutputUnit {
    pub fn new(
        data_in: Receiver<ChannelMessage>, 
        data_out: Sender<ChannelMessage>, 
        config_in: Receiver<(InstructionIdx, PortIdx)>, 
        done_out: Sender<()>) -> Self {
        let ou = OutputUnit {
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