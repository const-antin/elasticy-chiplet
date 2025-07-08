use dam::channel::ChannelID;

use crate::hwsim::{graph::{function::{BaseOp, Operation, TypelessFunction, ValueType}, node_visitor::NodeVisitor, nodes::{self, next_id, Node}}, scalar::Scalar};

pub struct Downtiler {
    hardware_tile_size: usize,
}

impl Downtiler {
    pub fn new(hardware_tile_size: usize) -> Self {
        Self { hardware_tile_size }
    }

    pub fn downtile(graph: Vec<Box<dyn Node>>, hardware_tile_size: usize) -> Vec<Box<dyn Node>> {
        let mut downtiler = Downtiler::new(hardware_tile_size);

        let retiled_graph: Vec<Box<dyn Node>> = graph.iter().flat_map(|n| {
            let result = n.accept(&mut downtiler);
    
            result.downcast::<Vec<Box<dyn Node>>>().unwrap_or_else(|e| {
                panic!("Retiler did not return a Vec<Box<dyn Node>>: {e:?}");
            }).into_iter()
        }).collect::<Vec<_>>();
    
        retiled_graph
    }

    fn scale_shape(&self, shape: &[usize]) -> Vec<usize> {
        let row_size = shape[0];
        let col_size = shape[1];
        assert!(row_size >= self.hardware_tile_size);
        assert!(col_size >= self.hardware_tile_size);

        let row_fold = row_size / self.hardware_tile_size;
        let col_fold = col_size / self.hardware_tile_size;

        let mut new_dim = vec![self.hardware_tile_size, self.hardware_tile_size, row_fold, col_fold];
        new_dim.extend(shape[2..].iter().copied());
        new_dim
    }
}

impl NodeVisitor for Downtiler {
    fn visit_address_reader(&mut self, node: &nodes::AddressReader) -> Box<dyn std::any::Any> {
        let new_dim = self.scale_shape(&node.shape.as_ref().unwrap());
        let mut my_reader = node.clone();
        my_reader.shape = Some(new_dim);

        Box::new(vec![Box::new(my_reader) as Box<dyn Node>])
    }

    fn visit_broadcast(&mut self, node: &nodes::Broadcast) -> Box<dyn std::any::Any> {
        let new_dim = self.scale_shape(&node.shape.as_ref().unwrap());
        let mut my_broadcast = node.clone();
        my_broadcast.shape = Some(new_dim);

        Box::new(vec![Box::new(my_broadcast) as Box<dyn Node>])
    }

    fn visit_map(&mut self, node: &nodes::Map) -> Box<dyn std::any::Any> {
        assert!(node.func.operations.len() == 1);
        match &node.func.operations[0].0 {
            Operation::Add(_, _)
            | Operation::Sub(_, _)
            | Operation::Mul(_, _)
            | Operation::Div(_, _)
            | Operation::Max(_, _)
            | Operation::Min(_, _)
            | Operation::Lt(_, _)
            | Operation::Leq(_, _)
            | Operation::Negate(_)
            | Operation::ScaleAdd(_, _, _)
            | Operation::Exp(_)
            | Operation::Square(_)
            | Operation::Pow(_, _)
            | Operation::Sin(_)
            | Operation::Cos(_)
            | Operation::Tanh(_)
            | Operation::Silu(_)
            | Operation::Identity(_)
            | Operation::Modulo(_, _) => {
                let new_dim = self.scale_shape(&node.shape.as_ref().unwrap());
                let mut my_map = node.clone();
                my_map.shape = Some(new_dim);
                return Box::new(vec![Box::new(my_map) as Box<dyn Node>])
            },
            Operation::Matmul(_base_op, _base_op1) => todo!(),
            Operation::MatmulT(_base_op, _base_op1) => {
                
                let new_dim = self.scale_shape(&node.shape.as_ref().unwrap());
                let fold_row = new_dim[2];
                let fold_col = new_dim[3];

                let a_in = node.inputs[0];
                let a_rpt_out = ChannelID::new();
                let a_rpt = nodes::RepeatStatic::new(a_in, fold_col, a_rpt_out);

                let b_in = node.inputs[1];
                let b_tkn_out = ChannelID::new();
                let b_tkn_in = ChannelID::new();
                let b_rpt = ChannelID::new();

                let b_buf = nodes::Bufferize::new_inlined_streamify_with_shape(
                    vec![b_in],
                    vec![b_tkn_out],
                    vec![b_tkn_in],
                    vec![b_rpt],
                    1,
                    vec![],
                    false,
                    Some(fold_row),
                    next_id(),
                    vec![],
                );
                let b_buf_rpt = nodes::RepeatStatic::new(b_tkn_out, fold_row, b_tkn_in);

                let matmul_to_acc = ChannelID::new();
                let mut matmul = node.clone();
                matmul.shape = Some(new_dim);
                matmul.inputs = vec![a_rpt_out, b_rpt];
                let out = matmul.output;
                matmul.output = matmul_to_acc;

                let acc = nodes::Accum::new(vec![matmul_to_acc], out, TypelessFunction {
                    operations: vec![(Operation::Add(BaseOp::Variable(0, ValueType::Float), BaseOp::Variable(1, ValueType::Float)), vec![0])],
                    n_inputs: 2,
                    n_outputs: 1
                }, 1, Scalar::FP32(0.0));

                Box::new(vec![
                    Box::new(a_rpt) as Box<dyn Node>,
                    Box::new(b_buf) as Box<dyn Node>,
                    Box::new(b_buf_rpt) as Box<dyn Node>,
                    Box::new(matmul) as Box<dyn Node>,
                    Box::new(acc) as Box<dyn Node>,
                ])
            },
            Operation::RepeatStatic( .. ) => todo!(),
            Operation::ExpandStatic( .. ) => todo!(),
            Operation::Permute { .. } => todo!(),
        }
    }
    
    fn visit_accum(&mut self, node: &nodes::Accum) -> Box<dyn std::any::Any> {
        // This node actually requires state now, since we're accumulating over a matrix
        // and not just a hardware tile. 

        // This becomes a memory unit -> repeat_static scheme.
        let new_dim = self.scale_shape(&node.shape.as_ref().unwrap());
                
        assert_eq!(new_dim.len(), node.shape.as_ref().unwrap().len() + 2);

        let feedback_loop = ChannelID::new();
        let intermediate = ChannelID::new();
        let accumulator = nodes::AccumBigTile::new(vec![node.inputs[0], feedback_loop], intermediate, node.output, node.fold.clone(), node.rank + 2);

        let bufferize_loop = ChannelID::new();
        let partial_sum = nodes::Bufferize::new_inlined_streamify_with_shape(
            vec![intermediate],
            vec![bufferize_loop],
            vec![bufferize_loop],
            vec![feedback_loop],
            node.rank + 2,
            vec![],
            false,
            Some(new_dim.iter().product::<usize>()),
            next_id(),
            vec![],
        );

        Box::new(vec![
            Box::new(accumulator) as Box<dyn Node>,
            Box::new(partial_sum) as Box<dyn Node>,
        ])
    }
    
    fn visit_promote(&mut self, node: &nodes::Promote) -> Box<dyn std::any::Any> {
        let num_old_dims = node.shape.as_ref().unwrap().len();
        let new_dim = self.scale_shape(&node.shape.as_ref().unwrap());
        let num_new_dims = new_dim.len();
        let num_added_dims = num_new_dims - num_old_dims;
        let mut my_promote = node.clone();
        my_promote.rank = node.rank + num_added_dims;
        my_promote.shape = Some(new_dim);
        
        Box::new(vec![Box::new(my_promote) as Box<dyn Node>])
    }

    fn visit_address_writer(&mut self, node: &nodes::AddressWriter) -> Box<dyn std::any::Any> {
        let new_dim = self.scale_shape(&node.shape.as_ref().unwrap());
        let mut my_writer = node.clone();
        my_writer.shape = Some(new_dim);

        Box::new(vec![Box::new(my_writer) as Box<dyn Node>])
    }
    
    
}