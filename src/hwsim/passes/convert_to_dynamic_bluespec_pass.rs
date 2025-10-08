use std::{any, collections::{HashMap, HashSet}};

use dam::channel::ChannelID;
// use graphviz_rust::dot_structures::Edge;
use itertools::Itertools;

use crate::{hwsim::{graph::{function::{Operation, TypelessFunction}, node_visitor::NodeVisitor, nodes::{self, Node}}, passes::nodetype::{NodeType, NodeTypeVisitor}, scalar::Scalar}, test::tensor_to_step::tiled_tensor_to_step};

pub struct ConvertToDynamicBluespecPass {
    hypernodes: String,
    bluespec_code: String,
    node_id_to_module_name: HashMap<usize, String>,
    tile_size: usize,
    name: String,
    num_tile_readers: usize,
    channel_map: HashMap<ChannelID, i32>,
    node_id_to_node_type: HashMap<usize, NodeType>
}

impl ConvertToDynamicBluespecPass {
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
            channel_map: HashMap::new(),
            bluespec_code: String::new(),
            node_id_to_module_name: HashMap::new(),
            tile_size: tile_size,
            name: name,
            num_tile_readers: 0,
            hypernodes: String::new(),
            node_id_to_node_type: HashMap::new()
        }
    }

    pub fn convert_to_bluespec(&mut self, nodes: &Vec<Box<dyn Node>>) {
        // Build node type map
        let mut node_visitor = NodeTypeVisitor {};
        nodes.iter().for_each(|n| {
            let nodetype = n.accept(&mut node_visitor)
                    .downcast_ref::<NodeType>()
                    .unwrap()
                    .clone();
            self.node_id_to_node_type.insert(n.get_id(), nodetype);
        });

        // Build channel map
        let outputs: HashSet<ChannelID> = nodes
            .iter()
            .flat_map(|x| {
                x.get_outputs().into_iter().map(move |output| (output))
            })
            .collect::<HashSet<_>>();
        let inputs: HashSet<ChannelID> = nodes
            .iter()
            .flat_map(|x| {
                x.get_inputs().into_iter().map(move |output| output)
            })
            .collect::<HashSet<_>>();
        let all_channels = inputs.union(&outputs)
            .cloned()
            .collect::<HashSet<_>>();

        self.channel_map = all_channels.iter()
            .enumerate()
            .map(|(i, channel)| (channel.clone(), i as i32))
            .collect::<HashMap<_, _>>();

        // Build fifos
        let fifo_code = format!("    Vector#({}, FIFO#(ChannelMessage)) fifos <- replicateM(mkFIFO);\n", all_channels.len());
        let inner_fifo_code = format!("    Vector#({}, FIFO#(ChannelMessage)) fifo_inner <- replicateM(mkFIFO);\n", inputs.len() + outputs.len());
        
        let elements_per_type = self.node_id_to_node_type.iter().fold(
            HashMap::new(),
            |mut map, (_, node_type)| {
                *map.entry(*node_type).or_insert(0) += 1;
                map
            },
        );

        let _allocation_table_fifos = elements_per_type.iter().map(|(t, no_els)| {
format!("
    Vector#({no_els}, FIFOF#(Bool)) preempt_{x} <- replicateM(mkFIFOF);
    Vector#({no_els}, Reg#(Maybe#(CNodeID))) deallocate_{x} <- replicateM(mkReg(tagged Invalid));
    Vector#({no_els}, Reg#(Maybe#(CNodeID))) mark_active_{x} <- replicateM(mkDReg(tagged Invalid));
    Vector#({no_els}, FIFOF#(Bool)) allocate_{x} <- replicateM(mkFIFOF);
    Vector#({no_els}, FIFOF#(CNodeID)) activate_{x} <- replicateM(mkFIFOF);
", no_els=no_els, x=t.name())});

        let _allocation_table = elements_per_type.iter().map(|(t, no_els)| {
            format!(
"    AllocationTable#({no_els}, {no_els}) allocator_{x} <- mkLRUAllocationTable(\
preempt_{x},\
deallocate_{x},\
mark_active_{x},\
allocate_{x},\
activate_{x}\
);", x=t.name())}).join("\n");

        self.bluespec_code.push_str(format!("\nmodule mkStep(Empty);\n").as_str());
        self.bluespec_code.push_str(fifo_code.as_str());
        self.bluespec_code.push_str(inner_fifo_code.as_str());
        for node in nodes {
            node.accept(self);
        }
        self.bluespec_code.push_str("endmodule\n");
        let code = self.get_bluespec_code();
        std::fs::write(format!("{}/Step.bsv", self.name), code).unwrap();
    }

    fn get_bluespec_code(&self) -> String {
        let ramulator_string = "";
        // let ramulator_string = if self.num_tile_readers > 0 {
        //     format!("    RamulatorArbiter_IFC#({}) ramulator_arbiter <- mkRamulatorArbiter({});\n", self.num_tile_readers, self.num_tile_readers)
        // } else {
        //     "".to_string()
        // };

        format!(
            concat!(
                "package Step;\n",
                "import Operation::*;\n",
                "import List::*;\n",
                "import FIFO::*;\n",
                "import Types::*;\n",
                "import Vector::*;\n",
                "import FShow::*;\n",
                "import Debug::*;\n",
                "import PMU::*;\n",
                "import Decoupled::*;\n",
                "import GetPut::*;\n",
                // "import RamulatorArbiter::*;\n",
                "import RandomLoad::*;\n",
                "\n",
                "{}\n",
                // "module mkStep(Empty);\n",
                "{}",
                "{}\n",
                // "endmodule\n",
                "endpackage\n"
            ),
            self.hypernodes,
            ramulator_string,
            self.bluespec_code
        )
    }

    fn get_next_module_name_and_id(&mut self, node_id: usize) -> (String, usize) {
        let name = format!("mod_{}", node_id);
        (name.clone(), node_id)
    }

    fn match_function_to_bluespec_function(&self, function: &TypelessFunction) -> String {
        assert!(function.operations.len() == 1, "We only support single operation accumulators for now.");
        match &function.operations[0].0 {
            Operation::Add(_base_op, _base_op1) => "add_tile",
            Operation::Sub(_base_op, _base_op1) => "sub_tile",
            Operation::Mul(_base_op, _base_op1) => "mul_tile",
            Operation::Div(_base_op, _base_op1) => "div_tile",
            Operation::Max(_base_op, _base_op1) => "max_tile",
            Operation::Min(_base_op, _base_op1) => "min_tile",
            Operation::Lt(_base_op, _base_op1) => "lt_tile",
            Operation::Leq(_base_op, _base_op1) => "leq_tile",
            Operation::ScaleAdd(_base_op, _base_op1, _base_op2) => "scale_add_tile",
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
            Operation::RetileRow(_base_op) => "retile_row_tile",
            Operation::RetileCol(_base_op) => "retile_col_tile",
        }.to_string()
    }

    fn handle_hypernode(&mut self, node_id: usize, node: &nodes::Hypernode) {
        // Idea: Essentially, do everything we're doing at the higher level, but also include interfaces for inputs & outputs
        let other_code = std::mem::take(&mut self.bluespec_code);
        let other_map = std::mem::take(&mut self.channel_map);

        let all_inputs = node.get_inputs();
        let all_outputs = node.get_outputs();

        self.bluespec_code.push_str(format!(
            "(* synthesize *)\nmodule mkHypernode_{id} (Empty);\n",
            id = node_id,
        ).as_str());

        for node in &node.nodes {
            node.accept(self);
        }

        let mut input_body = String::new();
        let mut output_body = String::new();

        // Problem now: Match i/o to inner module names. hmm.
        for node in &node.nodes {
            for (mod_idx, input) in node.get_inputs().iter().enumerate() {
                if let Some(matching_input_idx) = all_inputs.iter().position(|x| x == input) {
                    let module_name = self.node_id_to_module_name.get(&node.get_id()).unwrap();
                    let str = format!("        if (i == {matching_input_idx}) begin\n            {module_name}.put({mod_idx}, t);\n        end\n");
                    input_body.push_str(str.as_str());
                }
            }
            for (mod_idx, output) in node.get_outputs().iter().enumerate() {
                if let Some(matching_output_idx) = all_outputs.iter().position(|x| x == output) {
                    let module_name = self.node_id_to_module_name.get(&node.get_id()).unwrap();
                    let str = format!("        if (i == {matching_output_idx}) begin\n            t <- {module_name}.get({mod_idx});\n        end\n");
                    output_body.push_str(str.as_str());
                }
            }
        }

        let output_block = format!(
            "    method ActionValue#(ChannelMessage) get(Int#(32) i);\n        ChannelMessage t = unpack(0);\n{output_body}\n        return t;\n    endmethod\n",
            output_body = output_body,
        );

        let input_block = format!(
            "    method Action put(Int#(32) i, ChannelMessage t);\n{input_body}\n    endmethod\n",
            input_body = input_body
        );

        self.bluespec_code.push_str(&input_block);
        self.bluespec_code.push_str(&output_block);
        self.bluespec_code.push_str("endmodule\n");

        println!("Hypernode is {:?}", self.bluespec_code);
        self.hypernodes.push_str(std::mem::take(&mut self.bluespec_code).as_str());
        self.bluespec_code.push_str(&other_code);
        self.channel_map = other_map;
    }

    fn make_port_code(&mut self, _node_id: usize, inputs: &Vec<ChannelID>, outputs: &Vec<ChannelID>) -> (String, String) {
        // Convert the inputs and outputs into Cons(x0, Cons(x1, Nil)) form
        fn to_cons_form<T: std::fmt::Display>(items: &[T], is_list: bool) -> String {
            let mut s = if is_list {String::from("Nil")} else {String::from("nil")};
            let cons = if is_list { "Cons" } else { "cons" };
            for item in items.iter().rev() {
                s = format!("{cons}({}, {})", item, s);
            }
            s
        }

        let mut instantiations = String::new();
        for port in inputs.iter().chain(outputs.iter()).unique() {
            let channel_id = self.channel_map.get(port).unwrap();
            instantiations.push_str(format!("    FIFO#(ChannelMessage) fifos[{}] <- mkFIFO;\n", channel_id).as_str());
        }

        let external_inputs: HashSet<_> = inputs.iter().collect::<HashSet<_>>().difference(&outputs.iter().collect::<HashSet<_>>()).cloned().collect();
        let external_outputs: HashSet<_> = outputs.iter().collect::<HashSet<_>>().difference(&inputs.iter().collect::<HashSet<_>>()).cloned().collect();

        let input_ports = inputs.iter().map(|channel| {
            let channel_id = self.channel_map.get(channel).unwrap();
            if external_inputs.contains(channel) {
                // instantiations.push_str(format!("    Initializable receiver_{channel_id} <- mkReceiveFromPipe(toPut(fifo_{channel_id}), {channel_id});\n").as_str());
            }
            format!("fifoToGetS(fifos[{}])", channel_id)
        }).collect::<Vec<_>>();

        let output_ports = outputs.iter().map(|channel| {
            let channel_id = self.channel_map.get(channel).unwrap();
            if external_outputs.contains(channel) {
                // instantiations.push_str(format!("    Initializable sender_{channel_id} <- mkSendIntoPipe(toGet(fifo_{channel_id}), {channel_id});\n").as_str());
            }
            format!("toPut(fifos[{}])", channel_id)
        }).collect::<Vec<_>>();

        // let init_receivers = external_inputs
        //     .iter()
        //     .map(|channel| {
        //         let channel_id = self.channel_map.get(channel).unwrap();
        //         format!("        receiver_{channel_id}.init();")
        //     })
        //     .collect::<Vec<_>>()
        //     .join("\n");
// 
        // let init_senders = external_outputs
        //     .iter()
        //     .map(|channel| {
        //         let channel_id = self.channel_map.get(channel).unwrap();
        //         format!("        sender_{channel_id}.init();")
        //     })
        //     .collect::<Vec<_>>()
        //     .join("\n");

        // let init_code = format!("    rule init;\n{init_senders}\n{init_receivers}\n    endrule\n");
        // let _xi = todo!(); // self.get_next_group_id;
        let _xi = 0;
        let init_code = String::new();

        // let init_code = format!("AllocationWrapper_IFC#({num_inputs}, {num_outputs}) wrap_mod_{x}_{xi:?} <- mkAllocationWrapper ({module_id},
        //             preempt_{x}[{xi:?}],
        //             deallocate_{x}[{xi:?}], 
        //             mark_active_{x}[{xi:?}],
        //             allocate_{x}[{xi:?}],
        //             activate_{x}[{xi:?}],
        //             False, 
        //             {input_in_cons}, 
        //             {input_out_cons}, 
        //             {output_in_cons}, 
        //             {output_out_cons}
        //         );", 
        //         num_inputs = inputs.len(),
        //         num_outputs = outputs.len(),
        //         x = self.node_id_to_node_type.get(&node_id).unwrap().name(),
        //         xi = xi,
        //         module_id = node_id,
        //         input_in_cons = todo!(), 
        //         input_out_cons = todo!(), 
        //         output_in_cons = todo!(), 
        //         output_out_cons = todo!()
        //     );

        // self.bluespec_code.push_str(&instantiations);

        let joined = format!(
            "{}, {}",
            to_cons_form(&input_ports, false),
            to_cons_form(&output_ports, false),            
        );

        return (joined, init_code);
    }
}

impl NodeVisitor for ConvertToDynamicBluespecPass {
    fn default(&mut self, _node: &dyn Node) -> Box<dyn any::Any> {
        panic!("Not implemented for {:?}", _node);
    }

    fn visit_address_reader(&mut self, node: &nodes::AddressReader) -> Box<dyn any::Any> {
        // This here becomes (a) a binary file, (b) a context to push the file into the datapath.
        if node.data.is_none() {
            let (name, id) = self.get_next_module_name_and_id(node.get_id());
            let shape = {
                let mut s = String::from("Nil");
                for dim in node.shape.iter() {
                    s = format!("Cons({}, {})", dim, s);
                }
                s
            };
            println!("Shape: {} for input: {:?}", shape, node.shape);
            let (ports, rules) = self.make_port_code(node.get_id(), &vec![], &node.get_outputs());
            self.bluespec_code.push_str(format!(
                "    Empty {name} <- mkRandomOffChipLoad({id}, {shape},{ports});\n"
            ).as_str());
            self.bluespec_code.push_str(rules.as_str());
            return Box::new(());
        }

        let file_name;
        let tile_reader_id;
        let num_elements;

        tile_reader_id = self.num_tile_readers;
        self.num_tile_readers += 1;

        if node.data.is_some() {
            let data = tiled_tensor_to_step(node.data.as_ref().unwrap().view(), node.get_id().to_string());
            // Unpack each element in data into a tile, and write the tile content into a hex file in form tile_element tile_element tile_element stop_token_value

            // We'll write to a file named after the node id, e.g., "address_reader_<id>.hex"
            use std::fs::File;
            use std::io::{BufWriter, Write};

            num_elements = node.data.as_ref().unwrap().len();
            file_name = format!("{}/address_reader_{}.hex", self.name, node.get_id());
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
        } else {
            file_name = "TODOFILLOUTTODO".to_string();
            num_elements = 0;
        }

        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        self.bluespec_code.push_str(format!(
            "    Operation_IFC {name}_inner <- mkTileReader({id}, {num_lines}, \"{file_name}\", {tile_reader_id}, ramulator_arbiter.ports);\n    Operation_IFC {name} <- mkDebugOperation({name}_inner, \"{name}\");\n",
            num_lines = num_elements / self.tile_size / self.tile_size,
        ).as_str());
        
        return Box::new(name);
    }

    fn visit_address_writer(&mut self, node: &nodes::AddressWriter) -> Box<dyn any::Any> {
        let _tile_reader_id = self.num_tile_readers;
        self.num_tile_readers += 1;

        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        // TODO: Don't just emit a printer, but this here: 
        // self.bluespec_code.push_str(format!(
        //     "    Operation_IFC {name}_inner <- mkTileWriter({tile_reader_id}, ramulator_arbiter.ports, {ports});\n",
        //     ports = self.make_port_code(&node.get_inputs(), &node.get_outputs())
        // ).as_str());

        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &vec![]);
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkPrinter({id}, \"Output\", {ports});\n"
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        return Box::new(name);
    }

    fn visit_accum(&mut self, node: &nodes::Accum) -> Box<dyn any::Any> {
        let function = self.match_function_to_bluespec_function(&node.fold);

        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkAccum({id}, {function}, {rank}, {ports});\n",
            rank = node.rank
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_accum_big_tile(&mut self, node: &nodes::AccumBigTile) -> Box<dyn any::Any> {
        let function = self.match_function_to_bluespec_function(&node.fold);

        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkAccumBigTile({id}, {function}, {rank}, {ports});\n",
            rank = node.rank
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_broadcast(&mut self, node: &nodes::Broadcast) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Broadcast_IFC#({len}) {name} <- mkBroadcast({id}, {len}, {ports});\n",
            len = node.get_outputs().len()
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_bufferize(&mut self, node: &nodes::Bufferize) -> Box<dyn any::Any> {
        assert!(node.data_inputs.len() == 1, "We only support single data input bufferizes for now.");
        assert!(node.token_requests.len() == 1, "We only support single token input bufferizes for now.");
        assert!(node.token_outputs.len() == 1, "We only support single token output bufferizes for now.");
        assert!(node.data_outputs.len() == 1, "We only support single data output bufferizes for now.");

        let (name, id) = self.get_next_module_name_and_id(node.get_id());

        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name}_bufferize <- mkPMU({id}, {rank}, {ports});\n",
            rank = node.rank
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_concatenate(&mut self, _node: &nodes::Concatenate) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_dyn_off_chip_load(&mut self, node: &nodes::DynOffChipLoad) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let shape = {
            let mut s = String::from("Nil");
            let shape = node.shape.clone();
            for dim in shape.iter() {
                s = format!("Cons({}, {})", dim, s);
            }
            s
        };

        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkDynamicRandomLoad({id}, {shape}, {ports}, {trigger_rank});\n",
            trigger_rank = node.trigger_rank
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_enumerate(&mut self, _node: &nodes::Enumerate) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_filter(&mut self, _node: &nodes::Filter) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_flatmap(&mut self, _node: &nodes::FlatMap) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_flatten(&mut self, node: &nodes::Flatten) -> Box<dyn any::Any> {
        assert!(node.ranks.len() == 1, "We only support single rank flatten for now, but got {} ranks. ({:?})", node.ranks.len(), node.ranks);
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkFlatten({id}, {rank}, {ports});\n",
            rank = node.ranks[0]
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_fnblock(&mut self, _node: &nodes::FnBlock) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_hypernode(&mut self, node: &nodes::Hypernode) -> Box<dyn any::Any> {
        let (name, id_) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name}_inner <- mkHypernode_{id}({id_}, {ports});\n",
            id = node.get_id()
        ).as_str());
        self.handle_hypernode(node.get_id(), node);
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_map(&mut self, node: &nodes::Map) -> Box<dyn any::Any> {
        let function = self.match_function_to_bluespec_function(&node.func);

        let (name, id_) = self.get_next_module_name_and_id(node.get_id());
        let interface_name = match node.func.n_inputs {
            1 => "mkUnaryMap",
            2 => "mkBinaryMap",
            3 => "mkTernaryMap",
            _ => panic!("Map with {} inputs not supported.", node.func.n_inputs),
        };

        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name}_inner <- {interface_name}({id_}, {function}, {ports});\n",
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_matmul_t(&mut self, _node: &nodes::MatmulT) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_parallelize(&mut self, _node: &nodes::Parallelize) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_partition(&mut self, node: &nodes::Partition) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Partition_IFC#({num_partitions}) {name} <- mkPartition({id}, {rank}, {num_partitions}, {ports});\n",
            rank = node.rank,
            num_partitions = node.outputs.len()
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_promote(&mut self, node: &nodes::Promote) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkPromote({id}, {rank}, {ports});\n",
            rank = node.rank
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_reassemble(&mut self, node: &nodes::Reassemble) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Reassemble_IFC#({num_inputs}) {name} <- mkReassemble({id}, {num_inputs}, {ports});\n",
            num_inputs = node.inputs.len()
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_repeat(&mut self, _node: &nodes::Repeat) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_repeat_ref(&mut self, _node: &nodes::RepeatRef) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_repeat_static(&mut self, node: &nodes::RepeatStatic) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkRepeatStatic({id}, {count}, {ports});\n",
            count = node.count
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_reshape(&mut self, node: &nodes::Reshape) -> Box<dyn any::Any> {
        panic!("Non-tiled reshape {:?} does not have a backend defined yet. Are you sure you don't want a tiledReshape in your graph?", node);

        // assert!(node.split_dims.len() == 1, "We only support single split dimension reshapes for now.");
        // assert!(node.chunk_sizes.len() == 1, "We only support single chunk size reshapes for now.");
        // let (name, id) = self.get_next_module_name_and_id(node.get_id());
        // let (ports, rules) = self.make_port_code(&node.get_inputs(), &node.get_outputs());
        // self.bluespec_code.push_str(format!(
        //     "    Empty {name} <- mkReshape({id}, {split_dim}, {chunk_size}, {pad_elem}, {ports});\n",
        //     split_dim = node.split_dims[0],
        //     chunk_size = node.chunk_sizes[0],
        //     pad_elem = {if node.elem == Some(Scalar::I32(0)) {"tagged Valid 0"} else if node.elem == None {"tagged Invalid"} else {panic!("Unexpected element type")}}
        // ).as_str());
        // self.bluespec_code.push_str(rules.as_str());
        // Box::new(())
    }

    fn visit_tiled_reshape(&mut self,node: &nodes::TiledReshape) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkTiledReshape({id}, {chunk_size}, {num_cols}, {num_rows}, {pad_elem}, {ports});\n",
            chunk_size = node.chunk_size,
            num_cols = node.rank_1_elements,
            num_rows = node.rank_2_elements,
            pad_elem = {if node.elem == Some(Scalar::I32(0)) {"tagged Valid 0"} else if node.elem == None {"tagged Invalid"} else {panic!("Unexpected element type")}}
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_retile_streamify(&mut self, node: &nodes::RetileStreamify) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());

        assert!(node.split_row);
        assert!(node.filter_mask.is_some());

        self.bluespec_code.push_str(format!(
            "    Empty {name}_inner <- mkRetileStreamify({id}, {split_row}, {ports});\n",
            split_row = node.split_row,
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_rotate(&mut self, _node: &nodes::Rotate) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_select_gen(&mut self, node: &nodes::SelectGen) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());

        let (ports, rules) = self.make_port_code(node.get_id(), &vec![], &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name} <- mkRandomSelectGen({id}, {fanout}, {ports});\n",
            fanout = "8 /*TODOFILLOUTTODO*/"
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_scan(&mut self, _node: &nodes::Scan) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_streamify(&mut self, _node: &nodes::Streamify) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_tiled_retile_streamify(&mut self,node: &nodes::TiledRetileStreamify) -> Box<dyn any::Any> {
        let (name, id) = self.get_next_module_name_and_id(node.get_id());
        let (ports, rules) = self.make_port_code(node.get_id(), &node.get_inputs(), &node.get_outputs());
        self.bluespec_code.push_str(format!(
            "    Empty {name}_inner <- mkTiledRetileStreamify({id}, {split_row}, {ports});\n",
            split_row = if node.split_row {"True"} else {"False"}
        ).as_str());
        self.bluespec_code.push_str(rules.as_str());
        Box::new(())
    }

    fn visit_unzip(&mut self, _node: &nodes::Unzip) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

    fn visit_zip(&mut self, _node: &nodes::Zip) -> Box<dyn any::Any> {
        panic!("Not implemented");
    }

}