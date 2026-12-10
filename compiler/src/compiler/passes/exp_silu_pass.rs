use dam::channel::ChannelID;
use crate::compiler::{self, graph::{
    function::{BaseOp, Operation, TypelessFunction, ValueType}, nodes::{Broadcast, Map, Node, NodeMeta}, tile::SymTileDim
}};

pub struct SiluToExpPass {}

impl SiluToExpPass {
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut new_nodes = Vec::new();

        for node in nodes {
            if let Some(m) = node.as_any().downcast_ref::<Map>() {
                match &m.func.operations[0].0 {
                    _operation @ crate::compiler::graph::function::Operation::Silu(_) => {
                        let tree = SiluToExpPass::make_exp(m);
                        new_nodes.extend(tree);
                    }
                    _ => {new_nodes.push(node);}
                }
            } else {
                new_nodes.push(node);
            }
        }
        new_nodes
    }

    fn make_exp(node: &Map) -> Vec<Box<dyn Node>> {
        let mut nodes_vec = Vec::new();

        let tile: Option<[SymTileDim; 2]> = node.tile_size.clone();
        let id = node.id;
        let x_in = node.inputs[0];
        let y_out = node.output;

        let x_ty = match &node.func.operations[0].0 {
            Operation::Silu(BaseOp::Variable(_, t)) => t.clone(),
            _ => ValueType::Float,
        };

        // Broadcast x -> two consumers: x_for_neg (sigmoid path), x_for_mul (for final multiply)
        let x_for_neg = ChannelID::new();
        let x_for_mul = ChannelID::new();
        nodes_vec.push(Box::new(Broadcast {
            routing_anchor: false,
            input: x_in,
            outputs: vec![x_for_neg, x_for_mul],
            id, meta: NodeMeta::default(), tile_size: tile.clone(),
        }) as Box<dyn Node>);

        // neg_x = -1 * x_for_neg
        let neg_x = ChannelID::new();
        nodes_vec.push(Box::new(Map::new(
            vec![x_for_neg],
            neg_x,
            TypelessFunction {
                operations: vec![(
                    Operation::Mul(
                        BaseOp::Constant(compiler::graph::function::Value::Float(-1.0)),
                        BaseOp::Variable(0, x_ty.clone()),
                    ),
                    vec![0],
                )],
                n_inputs: 1, n_outputs: 1,
            },
        )) as Box<dyn Node>);

        // e = exp(neg_x)
        let e = ChannelID::new();
        nodes_vec.push(Box::new(Map::new(
            vec![neg_x],
            e,
            TypelessFunction {
                operations: vec![(
                    Operation::Exp(
                        BaseOp::Variable(0, x_ty.clone()),
                    ),
                    vec![0],
                )],
                n_inputs: 1, n_outputs: 1,
            },
        )) as Box<dyn Node>);

        // denom = 1 + e
        let denom = ChannelID::new();
        nodes_vec.push(Box::new(Map::new(
            vec![e],
            denom,
            TypelessFunction {
                operations: vec![(
                    Operation::Add(
                        BaseOp::Constant(compiler::graph::function::Value::Float(1.0)),
                        BaseOp::Variable(0, x_ty.clone()),
                    ),
                    vec![0],
                )],
                n_inputs: 1, n_outputs: 1,
            },
        )) as Box<dyn Node>);

        // inv = 1 / denom
        let inv = ChannelID::new();
        nodes_vec.push(Box::new(Map::new(
            vec![denom],
            inv,
            TypelessFunction {
                operations: vec![(
                    Operation::Div(
                        BaseOp::Constant(compiler::graph::function::Value::Float(1.0)),
                        BaseOp::Variable(0, x_ty.clone()),
                    ),
                    vec![0],
                )],
                n_inputs: 1,
                n_outputs: 1,
            },
        )) as Box<dyn Node>);

        // y = x * inv
        nodes_vec.push(Box::new(Map::new(
            vec![x_for_mul, inv],
            y_out,
            TypelessFunction {
                operations: vec![(
                    Operation::Mul(
                        BaseOp::Variable(0, x_ty.clone()),
                        BaseOp::Variable(1, x_ty),
                    ),
                    vec![0],
                )],
                n_inputs: 2,
                n_outputs: 1,
            },
        )) as Box<dyn Node>);

        for child in &mut nodes_vec {
            *child.get_meta_mut() = node.meta.clone();
        }
        nodes_vec
    }
}
