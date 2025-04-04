use std::{
    collections::{hash_map, HashMap},
    marker::PhantomData,
};

use dam::{
    channel::{Receiver, Sender},
    simulation::ProgramBuilder,
    types::DAMType,
};
use derive_more::Constructor;

use crate::hwsim::types::ScalarVec;

pub enum ChanType {
    Receiver(Receiver<ScalarVec>),
    Sender(Sender<ScalarVec>),
}

pub enum ChannelMapEntry {
    Single(ChanType),
    Broadcast(HashMap<u64, ChanType>),
}

pub fn inspect_sender<T: DAMType>(snd: &Sender<T>, target_id: usize) {
    let target_id = format!("Channel({})", target_id);
    let curr_id = format!("{}", snd.id());
    if target_id == curr_id {
        panic!("{} sender found here", target_id);
    }
}

pub fn inspect_receiver<T: DAMType>(snd: &Receiver<T>, target_id: usize) {
    let target_id = format!("Channel({})", target_id);
    let curr_id = format!("{}", snd.id());
    if target_id == curr_id {
        panic!("{} receiver found here", target_id);
    }
}

#[derive(Default, Constructor)]
pub struct ChannelMap<'a> {
    pub map: Option<HashMap<u64, ChannelMapEntry>>,
    // HashMap between the node id & channel(s) coming out from the node
    // When a channel gets created, either the sender or the receiver side will be
    // consumed, so the map will contain the unconnected side.
    // If the node outputs multiple streams, the ChannelMapEntry will be a map of
    // the unconnected side of each channel.
    _marker: PhantomData<&'a ()>,
}

impl<'a> ChannelMap<'a>
{
    pub fn inspect(&self) {
        match self.map.as_ref() {
            Some(map) => {
                for (idx, chanmapentr) in map.iter() {
                    match chanmapentr {
                        ChannelMapEntry::Single(chan_type) => match chan_type {
                            ChanType::Receiver(_receiver) => {
                                println!("{}: rcv", *idx)
                            }
                            ChanType::Sender(_sender) => {
                                println!("{}: snd", *idx)
                            }
                        },
                        ChannelMapEntry::Broadcast(_hash_map) => {
                            println!("{}: Broadcast", *idx)
                        }
                    }
                }
            }
            None => println!("None"),
        }
    }
    pub fn get_receiver(
        &mut self,
        id: u64,
        idx: Option<u64>,
        builder: &mut ProgramBuilder<'a>,
    ) -> Receiver<ScalarVec> {
        match &mut self.map {
            Some(chan_map) => match idx {
                Some(stream_idx) => match chan_map.get_mut(&id) {
                    // Broadcast
                    Some(ChannelMapEntry::Broadcast(x)) => match x.remove(&stream_idx) {
                        Some(ChanType::Receiver(rcv)) => rcv,
                        None => {
                            let (snd, rcv) = builder.unbounded::<ScalarVec>();
                            //inspect_sender(&snd, 24);
                            x.insert(stream_idx, ChanType::Sender(snd));
                            rcv
                        }
                        _ => panic!("Check whether your id or ChannelMap is correct"),
                    },
                    None => {
                        let (snd, rcv) = builder.unbounded::<ScalarVec>();
                        let mut broadcast_map = HashMap::new();
                        //inspect_sender(&snd, 24);
                        broadcast_map.insert(stream_idx, ChanType::Sender(snd));
                        chan_map.insert(id, ChannelMapEntry::Broadcast(broadcast_map));
                        rcv
                    }
                    _ => panic!("Check whether your id or ChannelMap is correct"),
                },
                None => match chan_map.remove(&id) {
                    // Single
                    Some(ChannelMapEntry::Single(ChanType::Receiver(x))) => x,
                    None => {
                        let (snd, rcv) = builder.unbounded::<ScalarVec>();
                        //inspect_sender(&snd, 24);
                        chan_map.insert(id, ChannelMapEntry::Single(ChanType::Sender(snd)));
                        rcv
                    }
                    _ => panic!("Check whether your id or ChannelMap is correct"),
                },
            },
            None => {
                self.instantiate();
                self.get_receiver(id, idx, builder)
            }
        }
    }

    pub fn get_sender(
        &mut self,
        id: u64,
        idx: Option<u64>,
        builder: &mut ProgramBuilder<'a>,
    ) -> Sender<ScalarVec> {
        match &mut self.map {
            Some(chan_map) => match idx {
                Some(stream_idx) => match chan_map.get_mut(&id) {
                    // Broadcast
                    Some(ChannelMapEntry::Broadcast(x)) => match x.remove(&stream_idx) {
                        Some(ChanType::Sender(snd)) => snd,
                        None => {
                            let (snd, rcv) = builder.unbounded::<ScalarVec>();
                            x.insert(stream_idx, ChanType::Receiver(rcv));
                            snd
                        }
                        _ => panic!("Check whether your id or ChannelMap is correct"),
                    },
                    None => {
                        let (snd, rcv) = builder.unbounded::<ScalarVec>();
                        let mut broadcast_map = HashMap::new();
                        broadcast_map.insert(stream_idx, ChanType::Receiver(rcv));
                        chan_map.insert(id, ChannelMapEntry::Broadcast(broadcast_map));
                        snd
                    }
                    _ => panic!("Check whether your id or ChannelMap is correct"),
                },
                None => match chan_map.remove(&id) {
                    // Single
                    Some(ChannelMapEntry::Single(ChanType::Sender(x))) => x,
                    None => {
                        let (snd, rcv) = builder.unbounded::<ScalarVec>();
                        chan_map.insert(id, ChannelMapEntry::Single(ChanType::Receiver(rcv)));
                        snd
                    }
                    _ => panic!("Check whether your id or ChannelMap is correct"),
                },
            },
            None => {
                self.instantiate();
                self.get_sender(id, idx, builder)
            }
        }
    }

    pub fn instantiate(&mut self) {
        self.map = Some(HashMap::new());
    }
}