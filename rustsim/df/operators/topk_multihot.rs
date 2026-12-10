//! Top-k over one held dense BF16 tile, with an optional timed simulation override.
use crate::hwsim::hwsim_df::{
    data::{Message, TaggedTile, Tile},
    operators::helpers::{advance_on_nothing, enqueue_now, wait_until},
};
use dam::{
    channel::{PeekResult, Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

pub fn select_bf16(scores: &[u16], k: usize) -> u128 {
    assert!(scores.len() <= 128);
    select_bf16_wide(scores, k).data
}
pub fn select_bf16_wide(scores: &[u16], k: usize) -> Tile {
    assert!(!scores.is_empty() && scores.len() <= 256 && k <= scores.len());
    assert!(
        scores.iter().all(|&v| v & 0x7fff <= 0x7f80),
        "TopKMultihot: NaN score"
    );
    let mut mask = Tile::default();
    for _ in 0..k {
        let mut best = None;
        for (i, &bits) in scores.iter().enumerate() {
            let score = f32::from_bits((bits as u32) << 16);
            if !mask.selected(i)
                && best.map_or(true, |j| score > f32::from_bits((scores[j] as u32) << 16))
            {
                best = Some(i);
            }
        }
        mask.select(best.unwrap());
    }
    mask
}
pub fn read_mock_masks(path: &std::path::Path, width: usize, k: usize) -> Vec<Tile> {
    let text = std::fs::read_to_string(path).expect("TopK mock selector file");
    assert!(
        text.is_empty() || text.ends_with('\n'),
        "Mock mask must end with LF"
    );
    assert!(
        text.split_terminator('\n')
            .all(|line| line.len() == 64 && line.bytes().all(|b| b.is_ascii_hexdigit())),
        "Mock mask must have 64 hex digits followed by LF"
    );
    let masks = super::address_readers::load_hex_tile_lines(path).expect("TopK mock selector file");
    for mask in &masks {
        assert!(
            mask.rest.iter().all(|x| *x == 0),
            "TopK mock mask exceeds 256 bits"
        );
        assert!(
            (width..256).all(|i| !mask.selected(i)),
            "TopK mock selector outside eligible width"
        );
        assert_eq!(
            mask.data.count_ones() + mask.upper.count_ones(),
            k as u32,
            "TopK mock cardinality differs from k"
        );
    }
    masks
}

#[context_macro]
pub struct TopKMultihot {
    mock_masks: Option<Vec<Tile>>,
    k: usize,
    width: usize,
    columns: usize,
    lanes: usize,
    input: Receiver<Message>,
    output: Sender<Message>,
}
impl TopKMultihot {
    pub fn with_mock_file(mut self, path: Option<std::path::PathBuf>) -> Self {
        self.mock_masks = path.map(|p| read_mock_masks(&p, self.width, self.k));
        self
    }
    pub fn new(
        k: usize,
        width: usize,
        columns: usize,
        lanes: usize,
        input: Receiver<Message>,
        output: Sender<Message>,
    ) -> Self {
        assert!(width > 0 && width <= columns && columns <= 256 && k <= width);
        assert_eq!(lanes, 256, "TopKMultihot requires one dense physical tile");
        let s = Self {
            mock_masks: None,
            k,
            width,
            columns,
            lanes,
            input,
            output,
            context_info: ContextInfo::default(),
        };
        s.input.attach_receiver(&s);
        s.output.attach_sender(&s);
        s
    }
}
impl Context for TopKMultihot {
    fn init(&mut self) {}
    fn run(&mut self) {
        let mut index = 0;
        loop {
            match self.input.peek() {
                PeekResult::Something(el) => {
                    wait_until(&self.time, el.time);
                    match el.data {
                        Message::Tile(t) => {
                            let scores: Vec<_> =
                                (0..self.width).map(|i| t.tile.bf16_lane(i)).collect();
                            let real = select_bf16_wide(&scores, self.k);
                            self.time.incr_cycles(1 + self.k as u64);
                            let mask = self
                                .mock_masks
                                .as_ref()
                                .map_or(real, |m| *m.get(index).expect("TopK mock file exhausted"));
                            enqueue_now(
                                &self.time,
                                &self.output,
                                Message::Tile(TaggedTile {
                                    tile: mask,
                                    st: t.st,
                                    t_st: t.t_st,
                                }),
                            );
                            self.input.dequeue(&self.time).unwrap();
                            index += 1;
                        }
                        Message::End => {
                            if let Some(m) = &self.mock_masks {
                                assert_eq!(index, m.len(), "Unused TopK mock masks");
                            }
                            enqueue_now(&self.time, &self.output, Message::End);
                            self.input.dequeue(&self.time).unwrap();
                            return;
                        }
                        Message::Ref(_) => panic!("TopKMultihot requires score tiles"),
                    }
                }
                PeekResult::Nothing(t) => advance_on_nothing(&self.time, t),
                PeekResult::Closed => panic!("TopKMultihot input closed without End"),
            }
        }
    }
}
#[cfg(test)]
#[path = "topk_multihot_tests.rs"]
mod tests;
