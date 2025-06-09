use dam::channel::ChannelID;

use crate::hwsim::{graph::{function::{BaseOp, Operation, TypelessFunction, Value, ValueType}, nodes::{Accum, Broadcast, Bufferize, Map, Node, RepeatRef, Streamify, RepeatStatic}}, scalar::Scalar, types::{ChannelMessage, Data, Tile}};

pub struct TestbenchConstructor {
    pub nodes: Vec<Box<dyn Node>>,
}

impl TestbenchConstructor {
    pub fn acc_add(
        &mut self,
        in_channel: ChannelID,
        rank: usize,
    ) -> ChannelID {
        let o = ChannelID::new();
        let n = Accum::new(vec![in_channel], o, 
        TypelessFunction { operations: vec![
            (Operation::Add(BaseOp::Variable(0, ValueType::Int), BaseOp::Variable(1, ValueType::Int)), vec![0])], n_inputs: 2, n_outputs: 1 }, 
        vec![Value::Int(0)], rank
        );
        self.nodes.push(Box::new(n));
        o
    }

    pub fn matmul(
        &mut self,
        in_a: ChannelID,
        in_b: ChannelID,
    ) -> ChannelID {
        let o = ChannelID::new();
        let n0 = Map::new(
            vec![in_a, in_b],
            o,
            TypelessFunction {
                operations: vec![(
                    Operation::Matmul(BaseOp::Variable(0, ValueType::Int), BaseOp::Variable(1, ValueType::Int)), vec![0]
                )],
                n_inputs: 2,
                n_outputs: 1,
            }
        );
        self.nodes.push(Box::new(n0));
        o
    }

    pub fn bufferize(
        &mut self,
        in_channel: ChannelID,
        rank: usize,
    ) -> ChannelID {
        let o = ChannelID::new();
        let n = Bufferize::new(in_channel, o, rank);
        self.nodes.push(Box::new(n));
        o
    }

    pub fn streamify(
        &mut self,
        in_channel: ChannelID,
    ) -> ChannelID {
        let o = ChannelID::new();
        let n = Streamify::new(in_channel, o);
        self.nodes.push(Box::new(n));
        o
    }

    pub fn repeat_ref(
        &mut self,
        in_channel: ChannelID,
        ref_channel: ChannelID,
        rank: usize,
    ) -> ChannelID {
        let o = ChannelID::new();
        let n = RepeatRef::new(in_channel, ref_channel, o, rank);
        self.nodes.push(Box::new(n));
        o
    }

    pub fn broadcast(
        &mut self,
        in_channel: ChannelID,
        outputs: usize,
    ) -> Vec<ChannelID> {
        let os = (0..outputs)
            .map(|_| ChannelID::new())
            .collect::<Vec<_>>();
        let n = Broadcast::new(in_channel, os.clone());
        self.nodes.push(Box::new(n));
        os
    }

    pub fn repeat_static(
        &mut self,
        in_channel: ChannelID,
        count: usize,
    ) -> ChannelID {
        let o = ChannelID::new();
        let n = RepeatStatic::new(
            in_channel, count, o
        );
        self.nodes.push(Box::new(n));
        o
    }
}

pub fn gen_tiled_matrix(
    tile_size: usize,
    start_value: i32,
    tiles_x: usize,
    tiles_y: usize,
) -> impl Iterator<Item = ChannelMessage> {
    (0..tiles_x).flat_map(move |i| {
        (0..tiles_y).map(move |j| {
            let tile = (0..tile_size)
                .map(|x| (0..tile_size)
                    .map(|y| Scalar::I32(
                        start_value
                            + (i as i32) * (tiles_x * tiles_y * tile_size) as i32
                            + (j as i32) * (tiles_x * tile_size) as i32
                            + (x as i32) * (tile_size as i32)
                            + (y as i32)
                    ))
                    .collect::<Vec<Scalar>>())
                .collect::<Vec<Vec<Scalar>>>();
            let tile = Tile::new(tile);
            let rank = if i == tiles_x - 1 && j == tiles_y - 1 {
                2
            } else if j == tiles_y - 1 {
                1
            } else {
                0
            };
            ChannelMessage::Data(Data::Tile(tile), rank)
        })
    })
}
