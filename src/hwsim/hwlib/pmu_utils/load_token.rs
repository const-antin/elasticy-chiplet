use std::{collections::VecDeque, sync::atomic::Ordering};

use crate::{hwsim::{hwlib::{pmu_utils::{config::NUM_INPUTS, enums::{PMURepeatConfig, StorageLocations}}, ppmu::VPMU}, scalar::Scalar, types::{ChannelMessage, Data}}, route_message};

impl VPMU {

    fn saw_end_in_token_input(&mut self) {
        self.token_input_end = true;
        if self.token_input_end {
            self.deallocate_all();   
            println!("All tokens sent by pmu {} at cycle: {}", self.coords, self.time.tick().time());                  
            NUM_INPUTS.fetch_add(1, Ordering::SeqCst);
            self.ppmu.memory.store_to_dram = false;
        }
        self.store_state.repeat_count = None; // don't want to repeat the end tokens
        route_message!(self, ChannelMessage::End, self.v_channels.data_output_to_pcu.as_ref().unwrap(), 1);
    }

    fn token_available(&self) -> bool {
        if self.data_available(&self.v_channels.token_input.as_ref().unwrap()).is_ok_and(|x| x) {
            return true;
        }
        false
    }

    pub fn queue_token_for_output(&mut self, token: ChannelMessage, deallocate_after_load: bool) {
        match token {
            ChannelMessage::Data(ref data, stop_token) => {
                match data {
                    Data::Tile(_tile) => {
                        panic!("Received tile in VPMU::try_load, this should not happen, tiles should be sent to store");                                 
                    }
                    Data::Ref(reference) => {

                        // Check if there are pending Ramulator requests
                        if !self.ppmu.pending_ramulator_loads.is_empty() {
                            // Store the token for later processing
                            self.ppmu.pending_token = Some((token, deallocate_after_load));
                            return;
                        }

                        self.ppmu.buffers.load_queue = self.data.get(reference)
                            .unwrap()
                            .clone()
                            .into_iter()
                            .map(|entry| (entry, stop_token, deallocate_after_load))
                            .collect::<VecDeque<_>>();
                        self.ppmu.buffers.data_requested_in_flight = false;
                    }
                    Data::Scalar(_) => panic!("Received scalar in VPMU::try_load, VPMU does not support scalars."),
                }
            }
            ChannelMessage::End => {
                if !self.ppmu.pending_ramulator_loads.is_empty() || !self.ppmu.buffers.data_out.is_empty() {
                    self.ppmu.pending_token = Some((token, deallocate_after_load));
                } else {
                    self.saw_end_in_token_input();
                }
            }
            ChannelMessage::Instruction(_) => {},
            ChannelMessage::StopSim => {},
        }
    }
    fn look_for_end(&mut self, token: ChannelMessage) {
        match token {
            ChannelMessage::End => {self.saw_end_in_token_input();}
            _ => {},
        }
    }

    fn handle_standard(&mut self, token: ChannelMessage, deallocate_after_load: bool) {
        self.queue_token_for_output(token, deallocate_after_load);
    }

    fn handle_fifo(&mut self, prev_token: Data, prev_stop: usize, deallocate_after_load: bool) {
        let prev_token = self.get_ref(prev_token.clone());
        let data = self.data.get(&prev_token);
        let len = data.unwrap().len();
        let remaining_data = Some(data.unwrap()[self.ppmu.transforms.fifo_repeat_index..].to_vec());
        if deallocate_after_load {
            self.data.insert(prev_token, Vec::new());
        } else {
            self.ppmu.transforms.fifo_repeat_index = len;
        }
        self.process_fifo_data(remaining_data.clone(), prev_stop, deallocate_after_load);
    }

    fn repeat_given_token(&mut self, x: usize, deallocate_after_load: bool) {
        if let Some(mut repeated) = self.store_state.repeat_count {
            let token = self.store_state.repeat_value.clone();
            repeated += 1;
            if repeated == x {
                self.store_state.repeat_count = None;
            } else {
                self.store_state.repeat_count = Some(repeated);
            }
            self.handle_standard(token, deallocate_after_load);
        }
    }

    fn first_token(&mut self, x: usize) {
        let token = self.v_channels.token_input.as_ref().unwrap().dequeue(&self.time).unwrap().data;
        self.store_state.repeat_value = token.clone();
        if x == 0 {
            self.store_state.repeat_count = None;
            self.look_for_end(token.clone()); // consume token
        } else if x == 1 {
            self.store_state.repeat_count = None;
        } else {
            self.store_state.repeat_count = Some(1);
        }
        self.store_state.repeat_target = x;
        if x != 0 {
            self.handle_standard(token.clone(), false);
        }
    }

    fn process_fifo_data(&mut self, data: Option<Vec<StorageLocations>>, stop: usize, deallocate_after_load: bool) {
        if let Some(data_vec) = data {
            for d in data_vec {
                match d {
                    StorageLocations::End => {
                        self.ppmu.transforms.fifo_load_token = None;
                        self.ppmu.transforms.fifo_repeat_index = 0;
                        break;
                    }, 
                    _ => {
                        self.ppmu.buffers.load_queue.push_back((d, stop, deallocate_after_load));
                    }
                }
            }
        }
    }

    pub fn token_helper(&mut self) -> bool {
        if self.ppmu.buffers.load_queue.is_empty() && self.ppmu.buffers.data_out.len() == 0 && self.ppmu.buffers.data_requested_in_flight == false {
            let token_available = self.token_available();

            if self.ppmu.transforms.fifo {
                match self.ppmu.transforms.repeat_config {
                    PMURepeatConfig::NoRepeat => {
                        if let Some((prev_token, prev_stop)) = &self.ppmu.transforms.fifo_load_token {
                            self.handle_fifo(prev_token.clone(), *prev_stop, true);
                        } else {
                            if token_available {
                                let token = self.v_channels.token_input.as_ref().unwrap().dequeue(&self.time).unwrap().data;
                                match token {
                                    ChannelMessage::Data(data, stop) => {
                                        self.ppmu.transforms.fifo_load_token = Some((data.clone(), stop));
                                        // self.handle_fifo(data.clone(), stop, true); // TODO: I think this should exist but it crashes when it does
                                    }, 
                                    ChannelMessage::End => {
                                        self.saw_end_in_token_input();
                                    },
                                    _ => {panic!("Invalid data type in fifo repeat");}
                                }
                            } 
                            return false;
                        }
                    }
                    PMURepeatConfig::Repeat(x) => {
                        // return self.handle_fifo_repeat(x, channel_idx, token_available);
                        if let Some((prev_token, prev_stop)) = &self.ppmu.transforms.fifo_load_token {   
                            if x == 1 {
                                self.handle_fifo(prev_token.clone(), *prev_stop, true);
                            } else {
                                self.handle_fifo(prev_token.clone(), *prev_stop, false);
                            }
                        } else if self.store_state.repeat_count.is_some() {
                            let deallocate_after_load = self.store_state.repeat_count == Some(x - 1);
                            self.repeat_given_token(x, deallocate_after_load);
                        } else if token_available {
                            let token = self.v_channels.token_input.as_ref().unwrap().dequeue(&self.time).unwrap().data;
                            self.store_state.repeat_value = token.clone();
                            if x == 0 {
                                self.store_state.repeat_count = None;
                                self.look_for_end(token.clone()); // consume token
                            } else if x == 1 {
                                self.store_state.repeat_count = None;
                            } else {
                                self.store_state.repeat_count = Some(1);
                            }
                            self.store_state.repeat_target = x;
                            if x != 0 {
                                match token {
                                    ChannelMessage::Data(data, stop) => {
                                        self.ppmu.transforms.fifo_load_token = Some((data.clone(), stop));
                                        // self.handle_fifo(data.clone(), stop, deallocate_after_load); // TODO: I think this should be here but it crashes when it does
                                    }, 
                                    ChannelMessage::End => {
                                        self.saw_end_in_token_input();
                                    },
                                    _ => {panic!("Invalid data type in fifo repeat");}
                                }
                            }
                        } else {
                            return false;
                        }
                    }
                    PMURepeatConfig::RepeatN => {
                        if let Some((prev_token, prev_stop)) = &self.ppmu.transforms.fifo_load_token {   
                            if self.store_state.repeat_target == 1 {
                                self.handle_fifo(prev_token.clone(), *prev_stop, true);
                            } else {
                                self.handle_fifo(prev_token.clone(), *prev_stop, false);
                            }
                        } else if self.store_state.repeat_count.is_some() {
                            let deallocate_after_load = self.store_state.repeat_count == Some(self.store_state.repeat_target - 1);
                            self.repeat_given_token(self.store_state.repeat_target, deallocate_after_load);
                        } else if token_available && self.data_available(&self.v_channels.repeat_input.as_ref().unwrap()).is_ok_and(|x| x) {
                            let x = self.unwrap_repeat_input();
                            let token = self.v_channels.token_input.as_ref().unwrap().dequeue(&self.time).unwrap().data;                                
                            self.store_state.repeat_value = token.clone();
                            if x == 0 {
                                self.store_state.repeat_count = None;
                                self.look_for_end(token.clone()); // consume token
                            } else if x == 1 {
                                self.store_state.repeat_count = None;
                            } else {
                                self.store_state.repeat_count = Some(1);
                            }
                            self.store_state.repeat_target = x;
                            if x != 0 {
                                match token {
                                    ChannelMessage::Data(data, stop) => {
                                        self.ppmu.transforms.fifo_load_token = Some((data.clone(), stop));
                                        // self.handle_fifo(data.clone(), stop, deallocate_after_load); // TODO: I think this should be here but it crashes when it does
                                    }, 
                                    ChannelMessage::End => {
                                        self.saw_end_in_token_input();
                                    },
                                    _ => {panic!("Invalid data type in fifo repeat");}
                                }
                            }
                        } else {
                            return false;
                        }
                    }
                    PMURepeatConfig::RepeatRef(_rank) => {}
                }
            } else {
                match self.ppmu.transforms.repeat_config {
                    PMURepeatConfig::NoRepeat => {
                        if token_available {
                            let token = self.v_channels.token_input.as_ref().unwrap().dequeue(&self.time).unwrap().data;
                            self.handle_standard(token, false);
                        } else {
                            return false;
                        }
                    }
                    PMURepeatConfig::Repeat(x) => {
                        if self.store_state.repeat_count.is_some() {
                            self.repeat_given_token(x, false);
                        } else if token_available {
                            self.first_token(x);
                        } else {
                            return false;
                        }
                    }
                    PMURepeatConfig::RepeatN => {
                        if self.store_state.repeat_count.is_some() {
                            self.repeat_given_token(self.store_state.repeat_target, false);
                        } else if token_available && self.data_available(&self.v_channels.repeat_input.as_ref().unwrap()).is_ok_and(|x| x) {
                            let x = self.unwrap_repeat_input();   
                            self.first_token(x);
                        } else {
                            return false;
                        }
                    }
                    PMURepeatConfig::RepeatRef(_rank) => {}
                }
            }
            return true;
        }
        return false;
    }

    fn get_ref(&self, data: Data) -> usize {
        match data {
            Data::Ref(reference) => reference,
            _ => panic!("Expected ref data, got {:?}", data),
        }
    }

    fn unwrap_repeat_input(&mut self) -> usize {
        let d_in_data = self.v_channels.repeat_input.as_ref().unwrap().dequeue(&self.time).unwrap().data;
        match d_in_data {
            ChannelMessage::Data(repeat_target, _) => {
                match repeat_target {
                    Data::Scalar(rep) => {
                        match rep {
                            Scalar::U32(x) => {
                                self.store_state.repeat_target = x as usize;
                                x as usize
                            }
                            _ => panic!("Expected unsigned scalar for repeat count, got {:?}", repeat_target),
                        }
                    }
                    _ => panic!("Expected scalar for repeat count, got {:?}", repeat_target),
                }
            }
            ChannelMessage::End => {
                self.store_state.repeat_target = 0;
                self.store_state.repeat_count = None;
                0
            }
            _ => panic!("Expected data or end message for repeat input, got {:?}", d_in_data),
        }
    }

}