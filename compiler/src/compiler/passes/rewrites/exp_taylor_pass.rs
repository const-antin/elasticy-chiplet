use dam::channel::ChannelID;
use crate::compiler::{self, graph::{
    function::{BaseOp, Operation, TypelessFunction, ValueType}, nodes::{Broadcast, Map, Node, NodeMeta}, tile::SymTileDim
}};

pub struct ExpToTaylorPass {}

impl ExpToTaylorPass {
    pub fn run(nodes: Vec<Box<dyn Node>>) -> Vec<Box<dyn Node>> {
        let mut new_nodes = Vec::new();

        for node in nodes {
            if let Some(m) = node.as_any().downcast_ref::<Map>() {
                match &m.func.operations[0].0 {
                    _operation @ crate::compiler::graph::function::Operation::Exp(_) => {
                        // println!("Found exp map node: {:?}", m);
                        let tree = ExpToTaylorPass::make_exp_taylor(m);
                        new_nodes.extend(tree);
                    }
                    Operation::Softplus(_) => {
                        new_nodes.extend(Self::make_softplus_taylor(m));
                    }
                    _ => {new_nodes.push(node);}
                }
            } else {
                new_nodes.push(node);
            }
        }
        new_nodes
    }

    /// Second-order Taylor approximation at zero:
    /// softplus(x) ~= ln(2) + x/2 + x*x/8.
    /// This is a local polynomial, not a stable/exact softplus implementation.
    /// Horner form uses four maps and a two-way input broadcast.
    fn make_softplus_taylor(node: &Map) -> Vec<Box<dyn Node>> {
        use compiler::graph::function::Value;
        let mut result: Vec<Box<dyn Node>> = Vec::new();
        let x_poly = ChannelID::new();
        let x_product = ChannelID::new();
        result.push(Box::new(Broadcast {
            routing_anchor: false,
            input: node.inputs[0], outputs: vec![x_poly, x_product],
            id: node.id, meta: node.meta.clone(), tile_size: node.tile_size.clone(),
        }));
        let v = |i| BaseOp::Variable(i, ValueType::Float);
        let constant = |x| BaseOp::Constant(Value::Float(x));
        let scaled = ChannelID::new();
        let shifted = ChannelID::new();
        let product = ChannelID::new();
        for (inputs, output, operation) in [
            (vec![x_poly], scaled, Operation::Mul(v(0), constant(0.125))),
            (vec![scaled], shifted, Operation::Add(v(0), constant(0.5))),
            (vec![x_product, shifted], product, Operation::Mul(v(0), v(1))),
            (vec![product], node.output, Operation::Add(v(0), constant(std::f32::consts::LN_2))),
        ] {
            let n_inputs = inputs.len();
            let mut map = Map::new(inputs, output, TypelessFunction {
                operations: vec![(operation, vec![0])], n_inputs, n_outputs: 1,
            });
            map.meta = node.meta.clone();
            map.tile_size = node.tile_size.clone();
            result.push(Box::new(map));
        }
        result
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
            routing_anchor: false,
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
                        BaseOp::Constant(compiler::graph::function::Value::Float(1.0)),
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
                        BaseOp::Constant(compiler::graph::function::Value::Float(2.0)),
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
