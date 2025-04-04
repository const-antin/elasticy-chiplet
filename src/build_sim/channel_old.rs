use std::{
    collections::HashMap,
    default, primitive,
    sync::{Arc, LazyLock, RwLock},
};

use crate::primitives::elem::Elem;
use dam::simulation::ProgramBuilder;
use derive_more::Constructor;

use crate::{
    compiler::{
        names::fqn,
        symbol::{Def, SymbolID, SymbolRef},
        types::{PrimitiveType, StreamType, Type},
    },
    step::{self, types::F64, OperandTypes},
};

use super::sim_types::{ChanType, ChannelEnum};

#[derive(Clone)]
pub enum ChanDepth {
    Bounded(usize),
    UnBounded,
}

pub static EDGE_LIST: LazyLock<Arc<RwLock<HashMap<SymbolID, HashMap<SymbolID, ChanDepth>>>>> =
    LazyLock::new(|| Arc::new(RwLock::new(HashMap::new())));

// pub static CHANNEL_MAP: LazyLock<Arc<RwLock<ChannelMap>>> =
//     LazyLock::new(|| Arc::new(RwLock::new(ChannelMap::new(HashMap::default()))));

pub enum ChannelMapEntry {
    Single(ChannelEnum),
    Broadcast(HashMap<SymbolID, ChannelEnum>),
}

#[derive(Default, Constructor)]
pub struct ChannelMap {
    map: HashMap<u64, ChannelMapEntry>,
    // HashMap between the node id & channel(s) coming out from the node
    // When a channel gets created, either the sender or the receiver side will be
    // consumed, so the map will contain the unconnected side.
    // If the node outputs multiple streams, the ChannelMapEntry will be a map of
    // the unconnected side of each channel.
}

pub struct ChannelMapCollection {
    f32: 
}
impl ChannelMap {
    pub fn get_sender(id: u64, sim: &mut ProgramBuilder<'a>)
}

pub fn get_receiver<'a>(id: u64, sim: &mut ProgramBuilder<'a>) -> Option<ChannelEnum> {
    match sym.def() {
        crate::compiler::symbol::Def::Op(op) => {
            if op.name() == fqn(type_name::<step::ops::map::Map>()) {
                let operands = op.operands();
                let input_sym = operands
                    .iter()
                    .filter(|(name, _)| {
                        let stream: String = OperandTypes::InStream.into();
                        name == &stream
                    })
                    .map(|(_, symref)| symref)
                    .collect::<Vec<&SymbolRef>>()[0];
                let input_sym_id = input_sym.id();

                let mut map = CHANNEL_MAP.write().unwrap();
                match map.map.contains_key(&input_sym_id) {
                    true => map.remove(&input_sym_id, &sym.id()),
                    false => map.create_get_receiver(&input_sym_id, sym, sim),
                }
            } else {
                None
            }
        }
        _ => None,
    }
}

pub fn get_sender<'a>(sym: &SymbolRef, sim: &mut ProgramBuilder<'a>) -> Option<ChannelEnum> {
    todo!()
}
