use crate::hwsim::hwsim_df::{
    data::{Message, TaggedTile, Tile},
    operators::{
        address_readers::load_hex_tile_lines,
        topk_multihot::{select_bf16, select_bf16_wide},
        TopKMultihot,
    },
};
use dam::{
    channel::Receiver,
    context::Context,
    simulation::{ProgramBuilder, RunOptions},
    structures::ContextInfo,
    utility_contexts::GeneratorContext,
};
use serde::Deserialize;
use std::sync::{Arc, Mutex};
#[derive(Deserialize)]
struct Row {
    bits: Vec<u16>,
    tiles: Vec<String>,
    mask: String,
}
#[derive(Deserialize)]
struct Case {
    width: usize,
    columns: usize,
    k: usize,
    rows: Vec<Row>,
}
fn fixtures() -> Vec<Case> {
    serde_json::from_str(include_str!("../../../../tests/data/topk_multihot.json")).unwrap()
}
#[dam::dam_macros::context_macro]
struct SlowCollector {
    input: Receiver<Message>,
    values: Arc<Mutex<Vec<Message>>>,
}
impl SlowCollector {
    fn new(input: Receiver<Message>, values: Arc<Mutex<Vec<Message>>>) -> Self {
        let s = Self {
            input,
            values,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s
    }
}
impl Context for SlowCollector {
    fn init(&mut self) {}
    fn run(&mut self) {
        self.time.incr_cycles(50);
        loop {
            let m = self.input.dequeue(&self.time).unwrap().data;
            let end = matches!(m, Message::End);
            self.values.lock().unwrap().push(m);
            if end {
                return;
            }
            self.time.incr_cycles(50);
        }
    }
}
#[test]
fn topk_matches_torch_oracle_with_stalls_padding_tags_and_end() {
    for c in fixtures() {
        let mut input = Vec::new();
        let mut expected = Vec::new();
        for (r, row) in c.rows.iter().enumerate() {
            let mask = Tile {
                data: u128::from_str_radix(&row.mask[32..], 16).unwrap(),
                upper: u128::from_str_radix(&row.mask[..32], 16).unwrap(),
                ..Default::default()
            };
            assert_eq!(select_bf16_wide(&row.bits[..c.width], c.k), mask);
            for (i, chunk) in row.bits.chunks(16).enumerate() {
                let tile = Tile::from_bf16_row(chunk);
                assert_eq!(
                    format!("{:032x}{:032x}", tile.upper, tile.data),
                    row.tiles[i]
                );
                input.push(Message::Tile(TaggedTile {
                    tile,
                    st: if i + 1 == row.tiles.len() {
                        2 + r as u8
                    } else {
                        0
                    },
                    t_st: r as u8,
                }));
            }
            expected.push(Message::Tile(TaggedTile {
                tile: mask,
                st: r as u8,
                t_st: r as u8,
            }));
        }
        input.push(Message::End);
        expected.push(Message::End);
        let mut pb = ProgramBuilder::default();
        let (tx, rx) = pb.bounded::<Message>(1);
        let (out, recv) = pb.bounded::<Message>(1);
        pb.add_child(GeneratorContext::new(
            move || Box::new(input.into_iter()),
            tx,
        ));
        let (packed, packed_rx) = pb.bounded::<Message>(1);
        pb.add_child(
            crate::hwsim::hwsim_df::operators::AccumRetile::new(2, 16, rx, packed)
                .with_bf16_rows(true),
        );
        pb.add_child(TopKMultihot::new(
            c.k, c.width, c.columns, 256, packed_rx, out,
        ));
        let values = Arc::new(Mutex::new(Vec::new()));
        pb.add_child(SlowCollector::new(recv, values.clone()));
        assert!(pb
            .initialize(Default::default())
            .unwrap()
            .run(RunOptions::default())
            .passed());
        assert_eq!(
            *values.lock().unwrap(),
            expected,
            "N={} width={} k={}",
            c.columns,
            c.width,
            c.k
        );
    }
}
#[test]
fn topk_signed_zero_infinity_and_negative_ties() {
    assert_eq!(select_bf16(&[0x8000, 0, 0xff80, 0xff80], 2), 3);
    assert_eq!(select_bf16(&[0xff80, 0xff80, 0xff80], 2), 3);
    assert_eq!(select_bf16(&[0xbf80, 0xc000, 0xbf80], 1), 1);
}
#[test]
#[should_panic(expected = "NaN score")]
fn topk_rejects_eligible_nan_even_for_zero_k() {
    select_bf16(&[0x7fc0], 0);
}
#[test]
fn topk_hex_reader_preserves_all_sixteen_bf16_lanes() {
    let p = std::env::temp_dir().join(format!("topk-{}.hex", std::process::id()));
    let c = fixtures();
    let tiles = &c[0].rows[0].tiles;
    std::fs::write(
        &p,
        format!("// full BF16 row\n0x{} # comment\n{}\n", tiles[0], tiles[1]),
    )
    .unwrap();
    let parsed = load_hex_tile_lines(&p).unwrap();
    std::fs::remove_file(&p).unwrap();
    for (row, t) in parsed.iter().enumerate() {
        for i in 0..16 {
            assert_eq!(t.bf16_lane(i), c[0].rows[0].bits[row * 16 + i]);
        }
    }
}

#[test]
fn topk_mock_preserves_timing_and_replaces_each_selector() {
    fn run(mock: Option<std::path::PathBuf>) -> (Vec<Message>, u64) {
        let mut pb = ProgramBuilder::default();
        let (tx, rx) = pb.bounded(1);
        let (out, recv) = pb.bounded(1);
        let input = vec![
            Message::Tile(TaggedTile {
                tile: Tile::from_bf16_row(&[0x3f80; 256]),
                st: 0,
                t_st: 1,
            }),
            Message::Tile(TaggedTile {
                tile: Tile::from_bf16_row(&[0x3f80; 256]),
                st: 1,
                t_st: 2,
            }),
            Message::End,
        ];
        pb.add_child(GeneratorContext::new(
            move || Box::new(input.into_iter()),
            tx,
        ));
        pb.add_child(TopKMultihot::new(4, 256, 256, 256, rx, out).with_mock_file(mock));
        let values = Arc::new(Mutex::new(Vec::new()));
        pb.add_child(SlowCollector::new(recv, values.clone()));
        let summary = pb
            .initialize(Default::default())
            .unwrap()
            .run(Default::default());
        assert!(summary.passed());
        let result = values.lock().unwrap().clone();
        (result, summary.elapsed_cycles().unwrap())
    }
    let path = std::env::temp_dir().join(format!("topk-mock-{}.hex", std::process::id()));
    let masks = include_str!("../../../../../elasticy/test/topk-mock/499.hex");
    std::fs::write(&path, masks).unwrap();
    let (real, real_cycles) = run(None);
    let (mock, mock_cycles) = run(Some(path.clone()));
    let expected = super::read_mock_masks(&path, 256, 4);
    std::fs::remove_file(path).unwrap();
    assert_eq!(real_cycles, mock_cycles);
    for i in 0..2 {
        let Message::Tile(a) = real[i] else { panic!() };
        let Message::Tile(b) = mock[i] else { panic!() };
        assert_eq!((a.st, a.t_st), (b.st, b.t_st));
        assert_eq!(a.tile.data, 15);
        assert_eq!(b.tile, expected[i]);
        assert_ne!(a.tile, b.tile);
    }
    assert_eq!(mock[2], Message::End);
}

#[test]
fn topk_wide_selector_reaches_high_partition_ports() {
    let mut mask = Tile::default();
    mask.select(128);
    mask.select(255);
    let ports =
        super::super::one_hot_routing::partition_multi_hot_ports_wide(mask, 240, 16, &[true; 16]);
    assert_eq!(ports, vec![15]);
}

#[test]
fn topk_mock_rejects_bad_files() {
    let p = std::env::temp_dir().join(format!("topk-bad-mock-{}.hex", std::process::id()));
    for text in [
        "z".repeat(64) + "\n",
        format!("{:064x}\n", 3),
        format!("{:064x}\n", 1u128 << 61),
        "01\n".into(),
    ] {
        std::fs::write(&p, text).unwrap();
        assert!(std::panic::catch_unwind(|| super::read_mock_masks(&p, 60, 1)).is_err());
    }
    std::fs::remove_file(p).unwrap();
}
