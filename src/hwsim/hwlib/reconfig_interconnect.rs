use std::collections::{HashMap, HashSet};

use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro, structures::ContextInfo};

use crate::{hwsim::{analyses::logger::Logger, types::ChannelMessage}, log};

use super::instruction_table::{InstructionIdx, ComponentIdx, PortIdx};

/* Let's look into a model for a reconfigurable interconnect. 
 * Per PCU, we've got [n_inputs] and [n_outputs] channels.
 * Then, each output is a target address, then data, and then an end token
 * The data has to be forwarded until the end token is received, the end token
 * is still forwarded and then this connection is closed.
 * 
 * This here is a n:1:n interconnect, and is used just for testing purposes
 * and as a proof of concept.
 */


pub struct HwConfig {
    pub n_inputs: usize,
    pub n_outputs: usize,
}

struct ReconfigurableInterconnectRuntimeData {
    data_inputs: Vec<Vec<Receiver<ChannelMessage>>>,
    data_outputs: Vec<Vec<Sender<ChannelMessage>>>,
    address_request: Sender<InstructionIdx>,
    address_response: Receiver<ComponentIdx>,
    external_inputs_done_snd: Sender<()>,
    end_simulation_rcv: Receiver<()>,
}

#[context_macro]
pub struct ReconfigurableInterconnect {
    #[allow(dead_code)]
    hw_config: HwConfig,
    rt_data: ReconfigurableInterconnectRuntimeData
}

impl ReconfigurableInterconnect {
    pub fn new(
        hw_config: HwConfig,
        data_inputs: Vec<Vec<Receiver<ChannelMessage>>>,
        data_outputs: Vec<Vec<Sender<ChannelMessage>>>,
        address_request: Sender<InstructionIdx>,
        address_response: Receiver<ComponentIdx>,
        external_inputs_done_snd: Sender<()>,
        end_simulation_rcv: Receiver<()>,
    ) -> Self {
        let rt_data = ReconfigurableInterconnectRuntimeData {
            data_inputs, data_outputs, address_request, address_response, external_inputs_done_snd, end_simulation_rcv
        };
        let new = Self { hw_config, rt_data, context_info: ContextInfo::default() };
        new.rt_data.data_inputs.iter().flatten().for_each(|c| {
            c.attach_receiver(&new);
        });
        new.rt_data.data_outputs.iter().flatten().for_each(|c| {
            c.attach_sender(&new);
        });
        new.rt_data.address_request.attach_sender(&new);
        new.rt_data.address_response.attach_receiver(&new);
        new.rt_data.external_inputs_done_snd.attach_sender(&new);
        new.rt_data.end_simulation_rcv.attach_receiver(&new);

        new
    }
}

impl Context for ReconfigurableInterconnect {
    fn run(&mut self) {
        let mut logger = Logger::new("ReconfigurableInterconnect.log");
        
        let mut channel_assignment = HashMap::new();
        let mut time_incr ;
        let mut closed_channels = HashSet::new();
        let mut all_closed_sent = false; // This is to only send the all closed signal once

        loop {
            time_incr = u64::MAX;

            self.rt_data.data_inputs.iter().enumerate().for_each(|(i, c)| c.iter().enumerate().for_each(|(j, c)| {
                match c.peek() {
                    dam::channel::PeekResult::Something(el) => {
                        let this_time_incr = if self.time.tick().time() > el.time.time() {
                            0
                        } else {
                            el.time.time() - self.time.tick().time()
                        };
                        time_incr = *[time_incr, this_time_incr].iter().min().unwrap();

                        let data_in = c.dequeue(&self.time).unwrap();

                        match data_in.data {
                            ChannelMessage::Data(_, _) => {
                                log!(logger, "Received data_in: {:?} on input [{i}][{j}]", data_in);
                                let assignment: &(usize, u8) = channel_assignment.get(&c.id()).unwrap_or_else(
                                    || panic!("No assignment found for channel with id: {}. Was the stream not prefixed by an instruction? (Got {:?})", c.id(), data_in.data)
                                );
                                log!(logger, "Routing data_in: {:?} to Output[{}][{}]", data_in, assignment.0, assignment.1);
                                self.rt_data.data_outputs[assignment.0][assignment.1 as usize].enqueue(&self.time, data_in).unwrap();
                            },
                            ChannelMessage::Instruction(i) => {
                                self.rt_data.address_request.enqueue(&self.time, ChannelElement::new(self.time.tick(), i.0)).unwrap();
                                let new_assignment: (ComponentIdx, PortIdx) = (self.rt_data.address_response.dequeue(&self.time).unwrap().data, i.1);
                                channel_assignment.insert(c.id(), new_assignment);

                                log!(logger, "Routing data_in: {:?} to Output[{}][{}]", data_in, new_assignment.0, new_assignment.1);
                                self.rt_data.data_outputs[new_assignment.0][new_assignment.1 as usize].enqueue(&self.time, data_in).unwrap();
                            },
                            ChannelMessage::End => {
                                let assignment: (ComponentIdx, PortIdx) = channel_assignment.remove(&c.id()).unwrap();

                                log!(logger, "Routing data_in: {:?} to Output[{}][{}]", data_in, assignment.0, assignment.1);
                                self.rt_data.data_outputs[assignment.0][assignment.1 as usize].enqueue(&self.time, data_in).unwrap();
                            },
                            ChannelMessage::StopSim => {
                                log!(logger, "Received StopSim signal, closing all channels.");
                                self.rt_data.data_outputs.iter().flatten().for_each(|o| {
                                    o.enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::StopSim)).unwrap();
                                });
                                return;
                            },
                        }
                    },
                    dam::channel::PeekResult::Nothing(time) => {
                        time_incr = *[time_incr, time.time() - self.time.tick().time()].iter().min().unwrap();
                    },
                    dam::channel::PeekResult::Closed => {
                        closed_channels.insert(c.id());
                    },
                }
            }));

            if closed_channels.len() == self.rt_data.data_inputs.iter().map(|v| v.len()).sum::<usize>() {
                log!(logger, "Interconnect closed.");
                return;
            }

            let all_closed = self.rt_data.data_inputs[0].iter().all(|i| matches!(i.peek(), dam::channel::PeekResult::Closed));
            if all_closed && !all_closed_sent {
                self.rt_data.external_inputs_done_snd.enqueue(&self.time, ChannelElement::new(self.time.tick(), ())).unwrap();
                all_closed_sent = true;
            }

            if let dam::channel::PeekResult::Something(t) = self.rt_data.end_simulation_rcv.peek() {
                if t.time <= self.time.tick() {
                    let done = self.rt_data.data_inputs.iter().flatten().all(|c| match c.peek() {
                        dam::channel::PeekResult::Something(_) => false,
                        dam::channel::PeekResult::Nothing(time) if time.time() <= self.time.tick().time() => false,
                        _ => true,
                    });

                    if done {
                        self.rt_data.end_simulation_rcv.dequeue(&self.time).unwrap();
                        for o in self.rt_data.data_outputs.iter().flatten() {
                            o.enqueue(&self.time, ChannelElement::new(self.time.tick(), ChannelMessage::StopSim)).unwrap();
                        }
                        log!(logger, "End simulation signal received.");
                        return;
                    }
                }
            }

            time_incr = *[time_incr, 1].iter().max().unwrap();
            self.time.incr_cycles(time_incr);
        }
    }
}

#[cfg(test)]
mod test {
    use dam::{simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions}, utility_contexts::{CheckerContext, ConsumerContext, GeneratorContext}};

    use crate::hwsim::{scalar::Scalar, types::ChannelMessage};

    use super::{ReconfigurableInterconnect, HwConfig};

    
    #[test]
    fn one_to_n_route_test() {
        let mut pgm = ProgramBuilder::default();

        let (data_in_send, data_in_recv) = pgm.unbounded();
        let (data_out_send_0, data_out_recv_0) = pgm.unbounded();
        let (data_out_send_1, data_out_recv_1) = pgm.unbounded();

        let (address_request_snd, address_request_rcv) = pgm.unbounded();
        let (address_response_snd, address_response_rcv) = pgm.unbounded();

        let hw_cfg = HwConfig {
            n_inputs: 1,
            n_outputs: 2,
        };

        let (inputs_finished_snd, inputs_finished_rcv) = pgm.unbounded();
        let (end_simulation_snd, end_simulation_rcv) = pgm.unbounded();

        let interconnect = ReconfigurableInterconnect::new(
            hw_cfg, 
            vec![vec![data_in_recv]], vec![vec![data_out_send_0], vec![data_out_send_1]], 
            address_request_snd, address_response_rcv,
            inputs_finished_snd, end_simulation_rcv
        );
        pgm.add_child(interconnect);

        pgm.add_child(GeneratorContext::new(
            || [
                ChannelMessage::Instruction((0, 0)),
                ChannelMessage::from_scalar(Scalar::U32(0), 0),
                ChannelMessage::End,

                ChannelMessage::Instruction((1, 0)),
                ChannelMessage::from_scalar(Scalar::U32(1), 0),
                ChannelMessage::End,

                ChannelMessage::Instruction((0, 0)),
                ChannelMessage::from_scalar(Scalar::U32(2), 0),
                ChannelMessage::End,
            ].into_iter(), data_in_send
        ));

        pgm.add_child(GeneratorContext::new(
            || [
                0, 1, 0
            ].into_iter(), 
            address_response_snd
        ));

        pgm.add_child(CheckerContext::new(
            || vec![
                0, 1, 0
            ].into_iter(), 
            address_request_rcv
        ));
 
        pgm.add_child(CheckerContext::new(
            || vec![
                ChannelMessage::Instruction((0, 0)),
                ChannelMessage::from_scalar(Scalar::U32(0), 0),
                ChannelMessage::End,
                ChannelMessage::Instruction((0, 0)),
                ChannelMessage::from_scalar(Scalar::U32(2), 0),
                ChannelMessage::End,
            ].into_iter(), 
            data_out_recv_0
        ));

        pgm.add_child(ConsumerContext::new(
            inputs_finished_rcv
        ));

        pgm.add_child(GeneratorContext::new( // Shouldn't be required here to end the simulation
            std::iter::empty,
            end_simulation_snd
        ));
 
        pgm.add_child(CheckerContext::new(
            || vec![
                ChannelMessage::Instruction((1, 0)),
                ChannelMessage::from_scalar(Scalar::U32(1), 0),
                ChannelMessage::End,
            ].into_iter(), 
            data_out_recv_1
        ));

        let executed = pgm
            .initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap()
            .run(RunOptions::default());
        print!("Failures: "); executed.dump_failures();

        executed.elapsed_cycles().unwrap();
    }
}