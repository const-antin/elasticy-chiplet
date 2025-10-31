#[cfg(test)]
pub mod utils {
    use crate::hwsim::{
        graph::{
            function::{BaseOp, Operation, TypelessFunction, ValueType},
            nodes::{
                next_id, Accum, AddressReader, AddressWriter, Broadcast, Bufferize, Enumerate,
                FlatMap, Map, Node, RepeatRef, RepeatStatic, Scan, Streamify, Zip,
            },
        },
        scalar::Scalar,
        types::{ChannelMessage, Data, Tile},
    };
    use dam::channel::ChannelID;
    use ndarray::ArrayD;
    pub struct TestbenchConstructor {
        pub nodes: Vec<Box<dyn Node>>,
    }

    impl TestbenchConstructor {
        pub fn new() -> Self {
            TestbenchConstructor { nodes: Vec::new() }
        }

        pub fn new_input(&mut self) -> ChannelID {
            let i = ChannelID::new();
            let o = ChannelID::new();
            let n = AddressReader::new(i, vec![o], Scalar::FP32(0.0));
            self.nodes.push(Box::new(n));
            o
        }

        pub fn new_input_from_tensor(&mut self, data: ArrayD<Scalar>) -> ChannelID {
            let i = ChannelID::new();
            let o = ChannelID::new();
            let n = AddressReader::new_with_data(i, vec![o], data, Scalar::FP32(0.0));
            self.nodes.push(Box::new(n));
            o
        }

        pub fn new_input_from_tensor_fp32(&mut self, data: ArrayD<f32>) -> ChannelID {
            let i = ChannelID::new();
            let o = ChannelID::new();
            let n = AddressReader::new_with_data(
                i,
                vec![o],
                data.mapv(|x| Scalar::FP32(x)),
                Scalar::FP32(0.0),
            );
            self.nodes.push(Box::new(n));
            o
        }

        pub fn new_input_from_tensor_i32(&mut self, data: ArrayD<i32>) -> ChannelID {
            let i = ChannelID::new();
            let o = ChannelID::new();
            let n = AddressReader::new_with_data(
                i,
                vec![o],
                data.mapv(|x| Scalar::I32(x)),
                Scalar::I32(0),
            );
            self.nodes.push(Box::new(n));
            o
        }

        pub fn new_output(&mut self, gets: ChannelID) -> ChannelID {
            let o = ChannelID::new();
            let n = AddressWriter::new(vec![gets], o, vec![], Scalar::default());
            self.nodes.push(Box::new(n));
            o
        }

        pub fn new_output_from_tensor(&mut self, data: ArrayD<Scalar>) -> ChannelID {
            let o = ChannelID::new();
            let n = AddressWriter::new_with_data(vec![o], o, data, Scalar::default());
            self.nodes.push(Box::new(n));
            o
        }

        /* Tiled ax^T + b implementation. a, x, b are all matrices.
         *         n                      k
         *   |-----------|          |-----------|  --- Second matrix is fed in as transposed
         *   |           |          |           |
         * m |           |        n |           |
         *   |           |          |           |
         *   |           |          |           |
         *   |-----------|          |-----------|
         */
        pub fn kernel_axtpy(
            &mut self,
            in_a: ChannelID,
            in_x: ChannelID,
            in_y: ChannelID,
            _m: usize,
            n: usize,
            k: usize,
            acc_init: Scalar,
            type_: ValueType,
        ) -> ChannelID {
            let a_buf = self.bufferize(in_a, 1);
            let a_rpt = self.repeat_static(a_buf, k);
            let a_str = self.streamify(a_rpt);

            let b_buf = self.bufferize(in_x, 2);
            let b_rpt = self.repeat_static(b_buf, n);
            let b_str = self.streamify(b_rpt);

            let mm = self.matmul_t(a_str, b_str, type_);
            let acc = self.acc_add(mm, 1, acc_init); // TODO: This could be flipped right here.

            let add = self.add(acc, in_y);
            add
        }

        pub fn flat_map(&mut self, in_channel: ChannelID, rank: usize) -> ChannelID {
            let o = ChannelID::new();
            let n = FlatMap::new_no_send(in_channel, o, rank);
            self.nodes.push(Box::new(n));
            o
        }

        pub fn acc_add(&mut self, in_channel: ChannelID, rank: usize, init: Scalar) -> ChannelID {
            let o = ChannelID::new();
            let n = Accum::new(
                vec![in_channel],
                o,
                TypelessFunction {
                    operations: vec![(
                        Operation::Add(
                            BaseOp::Variable(0, ValueType::Int),
                            BaseOp::Variable(1, ValueType::Int),
                        ),
                        vec![0],
                    )],
                    n_inputs: 2,
                    n_outputs: 1,
                },
                rank,
                init,
            );
            self.nodes.push(Box::new(n));
            o
        }

        pub fn delay(&mut self, in_channel: ChannelID, first: Tile) -> ChannelID {
            let o = ChannelID::new();

            let scan = Scan::new(
                in_channel,
                o,
                TypelessFunction {
                    operations: vec![(
                        Operation::Identity(BaseOp::Variable(1, ValueType::Int)),
                        vec![0],
                    )],
                    n_inputs: 2,
                    n_outputs: 1,
                },
                Some(first),
                1,
            );

            self.nodes.push(Box::new(scan));
            o
        }

        pub fn enumerate(&mut self, in_channel: ChannelID, rank: usize) -> (ChannelID, ChannelID) {
            let idx = ChannelID::new();
            let el = ChannelID::new();
            let n = Enumerate {
                inputs: vec![in_channel],
                outputs: vec![idx, el],
                rank,
                tile_size: None,
                id: next_id(),
            };
            self.nodes.push(Box::new(n));
            println!("idx: {:?}, el: {:?}", idx, el);
            (idx, el)
        }

        pub fn matmul(&mut self, in_a: ChannelID, in_b: ChannelID) -> ChannelID {
            let o = ChannelID::new();
            let n0 = Map::new(
                vec![in_a, in_b],
                o,
                TypelessFunction {
                    operations: vec![(
                        Operation::Matmul(
                            BaseOp::Variable(0, ValueType::Int),
                            BaseOp::Variable(1, ValueType::Int),
                        ),
                        vec![0],
                    )],
                    n_inputs: 2,
                    n_outputs: 1,
                },
            );
            self.nodes.push(Box::new(n0));
            o
        }

        pub fn matmul_t(
            &mut self,
            in_a: ChannelID,
            in_b: ChannelID,
            type_: ValueType,
        ) -> ChannelID {
            let o = ChannelID::new();
            let n0 = Map::new(
                vec![in_a, in_b],
                o,
                TypelessFunction {
                    operations: vec![(
                        Operation::MatmulT(BaseOp::Variable(0, type_), BaseOp::Variable(1, type_)),
                        vec![0],
                    )],
                    n_inputs: 2,
                    n_outputs: 1,
                },
            );
            self.nodes.push(Box::new(n0));
            o
        }

        pub fn bufferize(&mut self, in_channel: ChannelID, rank: usize) -> ChannelID {
            let o = ChannelID::new();
            let n = Bufferize::new(in_channel, o, rank);
            self.nodes.push(Box::new(n));
            o
        }

        pub fn streamify(&mut self, in_channel: ChannelID) -> ChannelID {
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

        pub fn broadcast(&mut self, in_channel: ChannelID, outputs: usize) -> Vec<ChannelID> {
            let os = (0..outputs).map(|_| ChannelID::new()).collect::<Vec<_>>();
            let n = Broadcast::new(in_channel, os.clone());
            self.nodes.push(Box::new(n));
            os
        }

        pub fn repeat_static(&mut self, in_channel: ChannelID, count: usize) -> ChannelID {
            let o = ChannelID::new();
            let n = RepeatStatic::new(in_channel, count, o);
            self.nodes.push(Box::new(n));
            o
        }

        pub fn transpose(&mut self, in_channel: ChannelID) -> ChannelID {
            let b = self.bufferize(in_channel, 1);
            let o = ChannelID::new();
            let t = Map::new(
                vec![b],
                o,
                TypelessFunction {
                    operations: vec![(
                        Operation::Permute {
                            op: BaseOp::Variable(0, ValueType::Int),
                            permute: vec![1, 0],
                            transpose: true,
                        },
                        vec![0],
                    )],
                    n_inputs: 1,
                    n_outputs: 1,
                },
            );
            let s = self.streamify(o);
            self.nodes.push(Box::new(t));
            s
        }

        pub fn gemm(
            &mut self,
            a: ChannelID,
            _x: ChannelID,
            _n: ChannelID,
            _b: ChannelID,
        ) -> ChannelID {
            let a_buf = self.bufferize(a, 1);
            let _a_rpt = self.repeat_static(a_buf, 1);
            todo!()
        }

        pub fn add(&mut self, a: ChannelID, b: ChannelID) -> ChannelID {
            let o = ChannelID::new();
            let n = Map::new(
                vec![a, b],
                o,
                TypelessFunction {
                    operations: vec![(
                        Operation::Add(
                            BaseOp::Variable(0, ValueType::Int),
                            BaseOp::Variable(1, ValueType::Int),
                        ),
                        vec![0],
                    )],
                    n_inputs: 2,
                    n_outputs: 1,
                },
            );
            self.nodes.push(Box::new(n));
            o
        }

        pub fn scan_max(&mut self, in_chan: ChannelID, _rank: usize) -> ChannelID {
            let out = ChannelID::new();
            let node = Scan::new(
                in_chan,
                out,
                TypelessFunction {
                    operations: vec![(
                        Operation::Max(
                            BaseOp::Variable(0, ValueType::Float),
                            BaseOp::Variable(1, ValueType::Float),
                        ),
                        vec![0],
                    )],
                    n_inputs: 1,
                    n_outputs: 1,
                },
                None,
                1,
            );
            self.nodes.push(Box::new(node));
            out
        }

        pub fn map_exp(&mut self, in_chan: ChannelID) -> ChannelID {
            let out = ChannelID::new();
            let node = Map::new(
                vec![in_chan],
                out,
                TypelessFunction {
                    operations: vec![(
                        Operation::Exp(BaseOp::Variable(0, ValueType::Float)),
                        vec![0],
                    )],
                    n_inputs: 1,
                    n_outputs: 1,
                },
            );
            self.nodes.push(Box::new(node));
            out
        }

        pub fn accum_scale_add(
            &mut self,
            in_a: ChannelID,
            in_b: ChannelID,
            init: Scalar,
        ) -> ChannelID {
            let o = ChannelID::new();
            let n = Accum::new(
                vec![in_a, in_b],
                o,
                TypelessFunction {
                    operations: vec![(
                        Operation::ScaleAdd(
                            BaseOp::Variable(0, ValueType::Float),
                            BaseOp::Variable(1, ValueType::Float),
                            BaseOp::Variable(2, ValueType::Float),
                        ),
                        vec![0],
                    )],
                    n_inputs: 3,
                    n_outputs: 1,
                },
                1,
                init,
            );
            self.nodes.push(Box::new(n));
            o
        }

        pub fn zip(&mut self, in_a: ChannelID, in_b: ChannelID) -> ChannelID {
            let o = ChannelID::new();
            let n = Zip::new(in_a, in_b, vec![o]);
            self.nodes.push(Box::new(n));
            o
        }

        pub fn sub(&mut self, in_a: ChannelID, in_b: ChannelID) -> ChannelID {
            let o = ChannelID::new();
            let n = Map::new(
                vec![in_a, in_b],
                o,
                TypelessFunction {
                    operations: vec![(
                        Operation::Add(
                            BaseOp::Variable(0, ValueType::Float),
                            BaseOp::Variable(1, ValueType::Float),
                        ),
                        vec![0],
                    )],
                    n_inputs: 2,
                    n_outputs: 1,
                },
            );
            self.nodes.push(Box::new(n));
            o
        }

        pub fn mul(&mut self, in_a: ChannelID, in_b: ChannelID) -> ChannelID {
            let o = ChannelID::new();
            let n = Map::new(
                vec![in_a, in_b],
                o,
                TypelessFunction {
                    operations: vec![(
                        Operation::Mul(
                            BaseOp::Variable(0, ValueType::Float),
                            BaseOp::Variable(1, ValueType::Float),
                        ),
                        vec![0],
                    )],
                    n_inputs: 2,
                    n_outputs: 1,
                },
            );
            self.nodes.push(Box::new(n));
            o
        }

        pub fn div(&mut self, in_a: ChannelID, in_b: ChannelID) -> ChannelID {
            let o = ChannelID::new();
            let n = Map::new(
                vec![in_a, in_b],
                o,
                TypelessFunction {
                    operations: vec![(
                        Operation::Div(
                            BaseOp::Variable(0, ValueType::Float),
                            BaseOp::Variable(1, ValueType::Float),
                        ),
                        vec![0],
                    )],
                    n_inputs: 2,
                    n_outputs: 1,
                },
            );
            self.nodes.push(Box::new(n));
            o
        }

        pub fn map_scale_add(&mut self, in_a: ChannelID, in_b: ChannelID) -> ChannelID {
            let o = ChannelID::new();
            let n = Map::new(
                vec![in_a, in_b],
                o,
                TypelessFunction {
                    operations: vec![(
                        Operation::ScaleAdd(
                            BaseOp::Variable(0, ValueType::Float),
                            BaseOp::Variable(1, ValueType::Float),
                            BaseOp::Variable(2, ValueType::Float),
                        ),
                        vec![0],
                    )],
                    n_inputs: 2,
                    n_outputs: 1,
                },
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
                    .map(|x| {
                        (0..tile_size)
                            .map(|y| {
                                Scalar::I32(
                                    start_value
                                        + (i as i32) * (tiles_x * tiles_y * tile_size) as i32
                                        + (j as i32) * (tiles_x * tile_size) as i32
                                        + (x as i32) * (tile_size as i32)
                                        + (y as i32),
                                )
                            })
                            .collect::<Vec<Scalar>>()
                    })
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

    fn matmul_tile(tile_a: Tile, tile_b: Tile) -> Tile {
        let a = tile_a.data;
        let b = tile_b.data;
        let n = a.len();
        let m = b[0].len();
        let k = a[0].len();

        let mut result = vec![vec![Scalar::I32(0); m]; n];

        for i in 0..n {
            for j in 0..m {
                let mut sum = Scalar::I32(0);
                for l in 0..k {
                    // Assuming Scalar::I32, implement addition and multiplication
                    if let (Scalar::I32(ai), Scalar::I32(bj)) = (&a[i][l], &b[l][j]) {
                        if let Scalar::I32(s) = sum {
                            sum = Scalar::I32(s + ai * bj);
                        }
                    }
                }
                result[i][j] = sum;
            }
        }

        Tile::new(result)
    }

    #[macro_export]
    macro_rules! generator_with_instruction {
        ($pgm:ident, $instruction:expr, $body:expr, $channels:expr) => {
            $pgm.add_child(dam::utility_contexts::GeneratorContext::new(
                || {
                    std::iter::once(crate::hwsim::types::ChannelMessage::Instruction(
                        $instruction,
                    ))
                    .chain($body)
                    .chain(std::iter::once(crate::hwsim::types::ChannelMessage::End))
                },
                $channels.remove(0),
            ));
        };
    }

    #[macro_export]
    macro_rules! run_sim {
        ($pgm:ident) => {{
            use dam::simulation::DotConvertible;

            let initialized = $pgm.initialize(Default::default()).unwrap();
            let executed = initialized.run(Default::default());
            executed.dump_failures();
            assert!(executed.passed());
            executed.to_dot_string()
        }};
    }

    macro_rules! tile_elementwise_op {
        ($fn_name:ident, $op:tt, $err_msg:expr) => {
            pub fn $fn_name(a: Tile, b: Tile) -> Tile {
                let mut result_data = vec![vec![Scalar::I32(0); a.data[0].len()]; a.data.len()];

                for i in 0..a.data.len() {
                    for j in 0..a.data[0].len() {
                        if let (Scalar::I32(ai), Scalar::I32(bj)) = (&a.data[i][j], &b.data[i][j]) {
                            result_data[i][j] = Scalar::I32(ai $op bj);
                        } else if let (Scalar::FP32(ai), Scalar::FP32(bj)) = (&a.data[i][j], &b.data[i][j]) {
                            result_data[i][j] = Scalar::FP32(ai $op bj);
                        } else if let (Scalar::U32(ai), Scalar::U32(bj)) = (&a.data[i][j], &b.data[i][j]) {
                            result_data[i][j] = Scalar::U32(ai $op bj);
                        } else {
                            panic!($err_msg, a.data[i][j], b.data[i][j]);
                        }
                    }
                }

                Tile::new(result_data)
            }
        };
    }

    tile_elementwise_op!(tile_el_add, +, "Expected matching Scalar types in tile addition, found {:?} and {:?}");
    tile_elementwise_op!(tile_el_mul, *, "Expected matching Scalar types in tile multiplication, found {:?} and {:?}");
    tile_elementwise_op!(tile_el_sub, -, "Expected matching Scalar types in tile subtraction, found {:?} and {:?}");
    tile_elementwise_op!(tile_el_div, /, "Expected matching Scalar types in tile division, found {:?} and {:?}");

    macro_rules! tiled_op {
        ($fn_name:ident, $op:tt) => {
            pub fn $fn_name(a: Vec<Vec<Tile>>, b: Vec<Vec<Tile>>) -> Vec<Vec<Tile>> {
                let n = a.len();
                let m = b[0].len();
                let mut result = vec![
                    vec![
                        Tile::new(vec![
                            vec![Scalar::I32(0); a[0][0].data.len()];
                            a[0][0].data.len()
                        ]);
                        m
                    ];
                    n
                ];

                for i in 0..n {
                    for j in 0..m {
                        result[i][j] = $op(a[i][j].clone(), b[i][j].clone());
                    }
                }

                result
            }
        };
    }

    tiled_op!(tiled_add, tile_el_add);
    tiled_op!(tiled_sub, tile_el_sub);
    tiled_op!(tiled_mul, tile_el_mul);
    tiled_op!(tiled_div, tile_el_div);

    pub fn tiled_matmul(a: Vec<Vec<Tile>>, b: Vec<Vec<Tile>>) -> Vec<Vec<Tile>> {
        let n = a.len(); // number of tile rows in a
        let m = b[0].len(); // number of tile columns in b
        let inner = a[0].len(); // number of tiles in a row of a / column of b

        let tile_size = a[0][0].data.len(); // assuming square tiles
        let zero_tile = Tile::new(vec![vec![Scalar::I32(0); tile_size]; tile_size]);

        let mut result = vec![vec![zero_tile.clone(); m]; n];

        for i in 0..n {
            for j in 0..m {
                for k in 0..inner {
                    let tile_product = matmul_tile(a[i][k].clone(), b[k][j].clone());

                    for x in 0..tile_size {
                        for y in 0..tile_size {
                            if let Scalar::I32(val) = &tile_product.data[x][y] {
                                result[i][j].data[x][y] =
                                    if let Scalar::I32(current) = &result[i][j].data[x][y] {
                                        Scalar::I32(current + val)
                                    } else {
                                        panic!(
                                            "Expected Scalar::I32 in result tile, found {:?}",
                                            result[i][j].data[x][y]
                                        );
                                    }
                            }
                        }
                    }
                }
            }
        }

        result
    }

    pub fn collect_2d<I: Iterator<Item = ChannelMessage>>(iter: I) -> Vec<Vec<Tile>> {
        let mut tiles = vec![vec![]];
        for msg in iter {
            if let ChannelMessage::Data(Data::Tile(tile), st) = msg {
                tiles.last_mut().unwrap().push(tile);
                if st == 1 {
                    tiles.push(vec![]);
                }
                if st == 2 {
                    return tiles;
                }
            }
        }
        panic!("Improperly formatted input, expected end of tile data");
    }

    pub fn iterate_with_st(input: Vec<Vec<Tile>>) -> Vec<ChannelMessage> {
        let mut result = Vec::new();
        for (col_idx, row) in input.iter().enumerate() {
            for (row_idx, tile) in row.iter().enumerate() {
                let st = if col_idx == input.len() - 1 && row_idx == row.len() - 1 {
                    2
                } else if row_idx == row.len() - 1 {
                    1
                } else {
                    0
                };
                result.push(ChannelMessage::Data(Data::Tile(tile.clone()), st));
            }
        }
        result
    }

    pub fn transpose_tile(tile: &Tile) -> Tile {
        let data = &tile.data;
        let mut transposed_data = vec![vec![Scalar::I32(0); data.len()]; data[0].len()];

        for i in 0..data.len() {
            for j in 0..data[0].len() {
                transposed_data[j][i] = data[i][j].clone();
            }
        }

        Tile::new(transposed_data)
    }

    pub fn tiled_transpose(tile: Vec<Vec<Tile>>) -> Vec<Vec<Tile>> {
        let n = tile.len();
        let m = if n > 0 { tile[0].len() } else { 0 };
        let mut result = vec![vec![]; m];
        for i in 0..n {
            for j in 0..m {
                if result[j].len() < n {
                    result[j].resize(n, Tile::new(vec![]));
                }
                result[j][i] = transpose_tile(&tile[i][j]);
            }
        }
        result
    }
}
