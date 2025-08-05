use std::{any, collections::HashMap};

use dam::channel::ChannelID;

use crate::{hwsim::graph::{function::{Operation, TypelessFunction}, node_visitor::NodeVisitor, nodes::{self, Node}}, test::tensor_to_step::{tensor_to_step, tiled_tensor_to_step}};

pub struct ConvertToStaticBluespecPass {
    bluespec_code: String,
    module_counter: usize,
    node_id_to_module_name: HashMap<usize, String>,
    rule_ctr: usize,
    tile_size: usize,
    name: String,
    num_tile_readers: usize
}

impl ConvertToStaticBluespecPass {
    pub fn new(tile_size: usize, name: String) -> Self {
        // Create (or empty) the "gen_bsv" folder at the start of the pass.
        let gen_bsv_path = std::path::Path::new(&name);
        if gen_bsv_path.exists() {
            // Remove all files in the directory from previous runs.
            for entry in std::fs::read_dir(gen_bsv_path).unwrap() {
                let entry = entry.unwrap();
                let path = entry.path();
                if path.is_file() {
                    std::fs::remove_file(path).unwrap();
                } else if path.is_dir() {
                    std::fs::remove_dir_all(path).unwrap();
                }
            }
        } else {
            std::fs::create_dir(gen_bsv_path).unwrap();
        }

        Self {
            bluespec_code: String::new(),
            module_counter: 0,
            node_id_to_module_name: HashMap::new(),
            rule_ctr: 0,
            tile_size: tile_size,
            name: name,
            num_tile_readers: 0
        }
    }

    pub fn convert_to_bluespec(&mut self, nodes: &Vec<Box<dyn Node>>) {
        for node in nodes {
            node.accept(self);
        }
        let rules_code = self.create_rules(nodes);
        let rules_comma_separated = (1..=self.rule_ctr).map(|i| format!("rule_{i}")).collect::<Vec<String>>().join(", ");
        let descending_urgency = format!("    (* descending_urgency = \"{rules_comma_separated}\" *)\n");
        self.bluespec_code.push_str(descending_urgency.as_str());
        self.bluespec_code.push_str(rules_code.as_str());
        let code = self.get_bluespec_code();
        std::fs::write(format!("{}/Step.bsv", self.name), code).unwrap();
    }

    fn get_bluespec_code(&self) -> String {
        format!(
            concat!(
                "package Step;\n",
                "import Operation::*;\n",
                "import Bufferize::*;\n",
                "import Types::*;\n",
                "import Vector::*;\n",
                "import FShow::*;\n",
                "import Debug::*;\n",
                "import PMU::*;\n",
                "import RamulatorArbiter::*;\n",
                "\n",
                "module mkStep(Empty);\n",
                "    RamulatorArbiter_IFC#({}) ramulator_arbiter <- mkRamulatorArbiter({});\n",
                "{}\n",
                "endmodule\n",
                "endpackage\n"
            ),
            self.num_tile_readers,
            self.num_tile_readers,
            self.bluespec_code
        )
    }

    fn get_next_module_name(&mut self, node_id: usize) -> String {
        let name = format!("mod_{}", self.module_counter);
        self.module_counter += 1;
        self.node_id_to_module_name.insert(node_id, name.clone());
        name
    }

    fn create_rules(&mut self, nodes: &Vec<Box<dyn Node>>) -> String {
        let mut output_to_node_id: HashMap<ChannelID, (usize, usize)> = HashMap::new();
        let mut input_to_node_id: HashMap<ChannelID, (usize, usize)> = HashMap::new();

        for node in nodes {
            for (output_port_idx, cid) in node.get_outputs().iter().enumerate() {
                output_to_node_id.insert(*cid, (node.get_id(), output_port_idx));
            }
            for (input_port_idx, cid) in node.get_inputs().iter().enumerate() {
                input_to_node_id.insert(*cid, (node.get_id(), input_port_idx));
            }
        }

        // Join the two hashmaps (output_to_node_id and input_to_node_id) on the key (ChannelID)
        // and collect the pairs of ((output_node_id, output_port), (input_node_id, input_port))
        let mut connections: Vec<((usize, usize), (usize, usize))> = Vec::new();
        for (cid, &(output_node_id, output_port)) in output_to_node_id.iter() {
            if let Some(&(input_node_id, input_port)) = input_to_node_id.get(cid) {
                connections.push(((output_node_id, output_port), (input_node_id, input_port)));
            }
        }

        let mut rules_code = String::new();
        for connection in connections {
            self.rule_ctr += 1;
            rules_code.push_str(format!(
                "    rule rule_{rule_ctr};\n        let t <- {output_module_name}.get({output_port});\n        {input_module_name}.put({input_port}, t);\n    endrule\n",
                output_module_name = self.node_id_to_module_name.get(&connection.0.0).unwrap_or(&"error_module".to_string()),
                output_port = connection.0.1,
                input_module_name = self.node_id_to_module_name.get(&connection.1.0).unwrap_or(&"error_module".to_string()),
                input_port = connection.1.1,
                rule_ctr = self.rule_ctr
            ).as_str());
        }
        rules_code
    }

    fn match_function_to_bluespec_function(&self, function: &TypelessFunction) -> String {
        assert!(function.operations.len() == 1, "We only support single operation accumulators for now.");
        match &function.operations[0].0 {
            Operation::Add(base_op, _base_op1) => "add_tile",
            Operation::Sub(base_op, _base_op1) => "sub_tile",
            Operation::Mul(base_op, _base_op1) => "mul_tile",
            Operation::Div(base_op, _base_op1) => "div_tile",
            Operation::Max(base_op, _base_op1) => "max_tile",
            Operation::Min(base_op, _base_op1) => "min_tile",
            Operation::Lt(base_op, _base_op1) => "lt_tile",
            Operation::Leq(base_op, _base_op1) => "leq_tile",
            Operation::ScaleAdd(base_op, base_op1, _base_op2) => "scale_add_tile",
            Operation::Negate(_base_op) => "neg_tile",
            Operation::Exp(_base_op) => "exp_tile",
            Operation::Square(_base_op) => "square_tile",
            Operation::Pow(_base_op, _base_op1) => "pow_tile",
            Operation::Sin(_base_op) => "sin_tile",
            Operation::Cos(_base_op) => "cos_tile",
            Operation::Tanh(_base_op) => "tanh_tile",
            Operation::Silu(_base_op) => "silu_tile",
            Operation::Identity(_base_op) => "identity_tile",
            Operation::Modulo(_base_op, _base_op1) => "modulo_tile",
            Operation::Matmul(_base_op, _base_op1) => "matmul_tile",
            Operation::MatmulT(_base_op, _base_op1) => "matmul_t_tile",
            Operation::RepeatStatic(_repeat_static) => "repeat_static_tile",
            Operation::ExpandStatic(_base_op, _hash_map) => "expand_static_tile",
            Operation::Permute { op: _, permute: _, transpose: _ } => "permute_tile",
            Operation::RetileRow(_base_op) => panic!("RetileRow is not supported"),
            Operation::RetileCol(_base_op) => panic!("RetileCol is not supported"),
        }.to_string()
    }
}

impl NodeVisitor for ConvertToStaticBluespecPass {
    fn default(&mut self, _node: &dyn Node) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_address_reader(&mut self, node: &nodes::AddressReader) -> Box<dyn any::Any> {
        // This here becomes (a) a binary file, (b) a context to push the file into the datapath.
        let data = tiled_tensor_to_step(node.data.as_ref().unwrap().view(), node.get_id().to_string());

        // Unpack each element in data into a tile, and write the tile content into a hex file in form tile_element tile_element tile_element stop_token_value

        // We'll write to a file named after the node id, e.g., "address_reader_<id>.hex"
        use std::fs::File;
        use std::io::{BufWriter, Write};

        let tile_reader_id = self.num_tile_readers;
        self.num_tile_readers += 1;
        let num_elements = node.data.as_ref().unwrap().len();
        let file_name = format!("{}/address_reader_{}.hex", self.name, node.get_id());
        let file = File::create(&file_name).expect("Unable to create hex file");
        let mut writer = BufWriter::new(file);

        for msg in data {
            if let crate::hwsim::types::ChannelMessage::Data(crate::hwsim::types::Data::Tile(tile), stop_token) = &msg {
                let stop_token_value = format!("{:08X}", stop_token);

                // Write each element in the tile (row-major order)
                for row in &tile.data {
                    for elem in row {
                        // Convert Scalar to hex string
                        let hex_str = match elem {
                            crate::hwsim::scalar::Scalar::FP32(f) => {
                                // Convert f32 to u32 bits, then to hex
                                format!("{:08X}", f.to_bits())
                            }
                            crate::hwsim::scalar::Scalar::I32(i) => {
                                format!("{:08X}", *i as u32)
                            }
                            crate::hwsim::scalar::Scalar::U32(u) => {
                                format!("{:08X}", *u)
                            }
                        };
                        write!(writer, "{hex_str}").expect("Failed to write tile element");
                    }
                }
                // Write the stop token after each tile
                writeln!(writer, "{stop_token_value}").expect("Failed to write stop token");
            }
        }

        let name = self.get_next_module_name(node.get_id());
        self.bluespec_code.push_str(format!(
            "    let {name}_inner <- mkTileReader({num_lines}, \"{file_name}\", {tile_reader_id}, ramulator_arbiter.ports);\n    let {name} <- mkDebugOperation({name}_inner, \"{name}\");\n",
            num_lines = num_elements / self.tile_size / self.tile_size,
        ).as_str());
        
        return Box::new(name);
    }

    fn visit_address_writer(&mut self, node: &nodes::AddressWriter) -> Box<dyn any::Any> {
        let name = self.get_next_module_name(node.get_id());
        self.bluespec_code.push_str(format!(
            "    let {name}_inner <- mkPrinter(\"{name}\");\n    let {name} <- mkDebugOperation({name}_inner, \"{name}\");\n"
        ).as_str());
        Box::new(())
    }

    fn visit_accum(&mut self, node: &nodes::Accum) -> Box<dyn any::Any> {
        let function = self.match_function_to_bluespec_function(&node.fold);

        let name = self.get_next_module_name(node.get_id());
        self.bluespec_code.push_str(format!(
            "    let {name}_inner <- mkAccum({function}, {rank});\n    let {name} <- mkDebugOperation({name}_inner, \"{name}\");\n",
            rank = node.rank,
        ).as_str());
        Box::new(())
    }

    fn visit_accum_big_tile(&mut self, node: &nodes::AccumBigTile) -> Box<dyn any::Any> {
        let function = self.match_function_to_bluespec_function(&node.fold);

        let name = self.get_next_module_name(node.get_id());
        self.bluespec_code.push_str(format!(
            "    let {name}_inner <- mkAccumBigTile({function}, {rank});\n    let {name} <- mkDebugOperation({name}_inner, \"{name}\");\n",
            rank = node.rank,
        ).as_str());
        Box::new(())
    }

    fn visit_broadcast(&mut self, node: &nodes::Broadcast) -> Box<dyn any::Any> {
        assert!(node.outputs.len() == 2, "We only support dual output broadcasts for now.");

        let name = self.get_next_module_name(node.get_id());
        self.bluespec_code.push_str(format!(
            "    let {name}_inner <- mkBroadcast2();\n    let {name} <- mkDebugOperation({name}_inner, \"{name}\");\n"
        ).as_str());
        Box::new(())
    }

    fn visit_bufferize(&mut self, node: &nodes::Bufferize) -> Box<dyn any::Any> {
        assert!(node.data_inputs.len() == 1, "We only support single data input bufferizes for now.");
        assert!(node.token_requests.len() == 1, "We only support single token input bufferizes for now.");
        assert!(node.token_outputs.len() == 1, "We only support single token output bufferizes for now.");
        assert!(node.data_outputs.len() == 1, "We only support single data output bufferizes for now.");
        
        let name = self.get_next_module_name(node.get_id());

        self.bluespec_code.push_str(format!(
            "    PMU_IFC {name}_bufferize <- mkPMU({rank});\n    let {name}_inner = {name}_bufferize.operation;\n    let {name} <- mkDebugOperation({name}_inner, \"{name}\");\n",
            rank = node.rank,
        ).as_str());
        Box::new(())
    }

    fn visit_concatenate(&mut self, node: &nodes::Concatenate) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_enumerate(&mut self, node: &nodes::Enumerate) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_filter(&mut self, node: &nodes::Filter) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_flatmap(&mut self, node: &nodes::FlatMap) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_flatten(&mut self, node: &nodes::Flatten) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_fnblock(&mut self, node: &nodes::FnBlock) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_map(&mut self, node: &nodes::Map) -> Box<dyn any::Any> {
        let function = self.match_function_to_bluespec_function(&node.func);

        let name = self.get_next_module_name(node.get_id());
        let interface_name = match node.func.n_inputs {
            1 => "mkUnaryMap",
            2 => "mkBinaryMap",
            3 => "mkTernaryMap",
            _ => panic!("Map with {} inputs not supported.", node.func.n_inputs),
        };
        let id = node.get_id();

        
        self.bluespec_code.push_str(format!(
            "    let {name}_inner <- {interface_name}({id}, {function});\n    let {name} <- mkDebugOperation({name}_inner, \"{name}\");\n"
        ).as_str());
        Box::new(())
    }

    fn visit_matmul_t(&mut self, node: &nodes::MatmulT) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_parallelize(&mut self, node: &nodes::Parallelize) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_partition(&mut self, node: &nodes::Partition) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_promote(&mut self, node: &nodes::Promote) -> Box<dyn any::Any> {
        let name = self.get_next_module_name(node.get_id());
        self.bluespec_code.push_str(format!(
            "    let {name}_inner <- mkPromote({rank});\n    let {name} <- mkDebugOperation({name}_inner, \"{name}\");\n",
            rank = node.rank,
        ).as_str());
        Box::new(())
    }

    fn visit_reassemble(&mut self, node: &nodes::Reassemble) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_repeat(&mut self, node: &nodes::Repeat) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_repeat_ref(&mut self, node: &nodes::RepeatRef) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_repeat_static(&mut self, node: &nodes::RepeatStatic) -> Box<dyn any::Any> {
        let name = self.get_next_module_name(node.get_id());
        self.bluespec_code.push_str(format!(
            "    let {name}_inner <- mkRepeatStatic({count});\n    let {name} <- mkDebugOperation({name}_inner, \"{name}\");\n",
            count = node.count,
        ).as_str());
        Box::new(())
    }

    fn visit_reshape(&mut self, node: &nodes::Reshape) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_rotate(&mut self, node: &nodes::Rotate) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_scan(&mut self, node: &nodes::Scan) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_streamify(&mut self, node: &nodes::Streamify) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_unzip(&mut self, node: &nodes::Unzip) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_zip(&mut self, node: &nodes::Zip) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

}