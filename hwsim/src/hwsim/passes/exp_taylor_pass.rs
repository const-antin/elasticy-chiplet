use dam::channel::ChannelID;
use crate::hwsim::{self, graph::{
    function::{BaseOp, Operation, TypelessFunction, ValueType}, nodes::{Broadcast, Map, Node, NodeMeta}, tile::SymTileDim
}};

pub struct ExpToTaylorPass {}

impl ExpToTaylorPass {
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut new_nodes = Vec::new();

        for node in nodes {
            if let Some(m) = node.as_any().downcast_ref::<Map>() {
                match &m.func.operations[0].0 {
                    _operation @ crate::hwsim::graph::function::Operation::Exp(_) => {
                        // println!("Found exp map node: {:?}", m);
                        let tree = ExpToTaylorPass::make_exp_taylor(m);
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

    fn make_exp_taylor(node: &Map) -> Vec<Box<dyn Node>> {
        let mut nodes_vec = Vec::new();

        let tile: Option<[SymTileDim; 2]> = node.tile_size.clone();
        let id = node.id;
        let x_in = node.inputs[0];
        let y_out = node.output;

        let x_ty = match &node.func.operations[0].0 {
            Operation::Exp(BaseOp::Variable(_, t)) => t.clone(),
            _ => ValueType::Float,
        };

        // Broadcast x -> three consumers: x_a (for 1+x), x_b1 & x_b2 (for x*x)
        let x_a = ChannelID::new();
        let x_b1 = ChannelID::new();
        let x_b2 = ChannelID::new();
        nodes_vec.push(Box::new(Broadcast {
            input: x_in,
            outputs: vec![x_a, x_b1, x_b2],
            id, meta: NodeMeta::default(), tile_size: tile.clone(),
        }) as Box<dyn Node>);

        // one_plus_x = 1 + x_a
        let one_plus_x = ChannelID::new();
        nodes_vec.push(Box::new(Map::new(
            vec![x_a],
            one_plus_x,
            TypelessFunction {
                operations: vec![(
                    Operation::Add(
                        BaseOp::Constant(hwsim::graph::function::Value::Float(1.0)),
                        BaseOp::Variable(0, x_ty.clone()),
                    ),
                    vec![0],
                )],
                n_inputs: 1, n_outputs: 1,
            },
        )) as Box<dyn Node>);

        // x2 = x_b1 * x_b2
        let x2 = ChannelID::new();
        nodes_vec.push(Box::new(Map::new(
            vec![x_b1, x_b2],
            x2,
            TypelessFunction {
                operations: vec![(
                    Operation::Mul(
                        BaseOp::Variable(0, x_ty.clone()),
                        BaseOp::Variable(1, x_ty.clone()),
                    ),
                    vec![0],
                )],
                n_inputs: 2, n_outputs: 1,
            },
        )) as Box<dyn Node>);

        // half_x2 = x2 / 2
        let half_x2 = ChannelID::new();
        nodes_vec.push(Box::new(Map::new(
            vec![x2],
            half_x2,
            TypelessFunction {
                operations: vec![(
                    Operation::Div(
                        BaseOp::Variable(0, x_ty.clone()),
                        BaseOp::Constant(hwsim::graph::function::Value::Float(2.0)),
                    ),
                    vec![0],
                )],
                n_inputs: 1, n_outputs: 1,
            },
        )) as Box<dyn Node>);
        // id += 1;

        // y_out = (1 + x) + (x^2 / 2)
        nodes_vec.push(Box::new(Map::new(
            vec![one_plus_x, half_x2],
            y_out,
            TypelessFunction {
                operations: vec![(
                    Operation::Add(
                        BaseOp::Variable(0, x_ty.clone()),
                        BaseOp::Variable(1, x_ty),
                    ),
                    vec![0],
                )],
                n_inputs: 2, n_outputs: 1,
            },
        )) as Box<dyn Node>);

        for child in &mut nodes_vec {
            *child.get_meta_mut() = node.meta.clone();
        }
        nodes_vec
    }
}
