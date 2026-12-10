#![allow(unused_imports)]

//! DAM [`Context`] — see crate-level `operators` docs.
//!
//! Two-dimensional counter: emits the `(i, j)` index pair of a `rows x cols`
//! grid on two separate output streams, row-major (`j` fastest). The 1D
//! [`super::Counter`] can only say *where in a stream* a tile is; causal
//! masking needs *both* logical coordinates of a score tile at once, so that
//! a mask can be built from `j <= i` (GH #3: "This needs a node with a 2D
//! counter so we can causal-mask logical tiles").
//!
//! The coordinates are **logical**-tile coordinates. A logical tile spans
//! several hardware tiles, and the mask predicate has to compare positions in
//! logical space, not within-hardware-tile space — which is why this cannot
//! just be two independent [`super::Counter`]s driven off the same trigger.
//!
//! ## Stop tokens
//!
//! `st` carries the usual "how many loop levels close here" meaning, so a
//! consumer can see the row structure without counting:
//!
//! ```text
//! rows=2, cols=3      (i,j):  (0,0) (0,1) (0,2) (1,0) (1,1) (1,2)
//!                        st:    0     0     1     0     0     2
//! ```
//!
//! i.e. `st=1` closes a row (`j == cols-1`), `st=2` also closes the grid
//! (the final element). Both streams carry identical `st`/`t_st`, so either
//! can be followed for structure.
//!
//! ## Trigger modes
//!
//! With `trigger: None`, a pure source: one `rows x cols` sweep, then
//! [`Message::End`] on both outputs. With `trigger: Some(..)`, restarts a
//! fresh sweep per trigger tile and only the final invocation emits `End` —
//! matching [`super::Counter`]'s triggered mode and `HwSimCounter.bsv`.

use dam::{
    channel::{Receiver, Sender},
    context::Context,
    dam_macros::context_macro,
    structures::ContextInfo,
};

use crate::hwsim::hwsim_df::{
    data::{Message, TaggedTile, Tile},
    operators::helpers::{dequeue_trigger_and_check_is_last, enqueue_now},
};

#[context_macro]
pub struct Counter2D {
    rows: usize,
    cols: usize,
    trigger: Option<Receiver<Message>>,
    row_output: Sender<Message>,
    col_output: Sender<Message>,
}

impl Counter2D {
    pub fn new(rows: usize, cols: usize, row_output: Sender<Message>, col_output: Sender<Message>) -> Self {
        assert!(rows > 0, "Counter2D: rows must be at least 1");
        assert!(cols > 0, "Counter2D: cols must be at least 1");
        let s = Self {
            rows,
            cols,
            trigger: None,
            row_output,
            col_output,
            context_info: ContextInfo::default(),
        };
        s.row_output.attach_sender(&s);
        s.col_output.attach_sender(&s);
        s
    }

    pub fn new_triggered(
        rows: usize,
        cols: usize,
        trigger: Receiver<Message>,
        row_output: Sender<Message>,
        col_output: Sender<Message>,
    ) -> Self {
        assert!(rows > 0, "Counter2D: rows must be at least 1");
        assert!(cols > 0, "Counter2D: cols must be at least 1");
        let s = Self {
            rows,
            cols,
            trigger: Some(trigger),
            row_output,
            col_output,
            context_info: ContextInfo::default(),
        };
        s.trigger.as_ref().unwrap().attach_receiver(&s);
        s.row_output.attach_sender(&s);
        s.col_output.attach_sender(&s);
        s
    }

    /// One full `rows x cols` row-major sweep. `is_last_invocation` decides
    /// whether this sweep also closes both streams with [`Message::End`] —
    /// same contract as [`super::Counter::run_once`].
    fn run_once(&self, is_last_invocation: bool) {
        for i in 0..self.rows {
            for j in 0..self.cols {
                let row_close = j + 1 == self.cols;
                let grid_close = row_close && i + 1 == self.rows;
                let st = if grid_close {
                    2
                } else if row_close {
                    1
                } else {
                    0
                };
                // Both coordinates leave in the same cycle: they describe one
                // position, and a consumer zipping them must not have to
                // reason about skew.
                enqueue_now(
                    &self.time,
                    &self.row_output,
                    Message::Tile(TaggedTile { tile: Tile { data: i as u128 , ..Default::default() }, st, t_st: 0 }),
                );
                enqueue_now(
                    &self.time,
                    &self.col_output,
                    Message::Tile(TaggedTile { tile: Tile { data: j as u128 , ..Default::default() }, st, t_st: 0 }),
                );
                self.time.incr_cycles(1);
            }
        }
        if is_last_invocation {
            enqueue_now(&self.time, &self.row_output, Message::End);
            enqueue_now(&self.time, &self.col_output, Message::End);
            self.time.incr_cycles(1);
        }
    }
}

impl Context for Counter2D {
    fn init(&mut self) {}

    fn run(&mut self) {
        match &self.trigger {
            None => self.run_once(true),
            Some(trigger) => loop {
                let is_last = dequeue_trigger_and_check_is_last(&self.time, trigger);
                self.run_once(is_last);
                if is_last {
                    return;
                }
            },
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use dam::channel::Receiver;
    use dam::simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions};
    use dam::utility_contexts::GeneratorContext;

    #[dam::dam_macros::context_macro]
    struct Collector {
        input: Receiver<Message>,
        collected: std::sync::Arc<std::sync::Mutex<Vec<Message>>>,
    }

    impl Collector {
        fn new(input: Receiver<Message>, collected: std::sync::Arc<std::sync::Mutex<Vec<Message>>>) -> Self {
            let s = Self { input, collected, context_info: ContextInfo::default() };
            s.input.attach_receiver(&s);
            s
        }
    }

    impl Context for Collector {
        fn init(&mut self) {}
        fn run(&mut self) {
            loop {
                match self.input.dequeue(&self.time) {
                    Ok(el) => {
                        self.collected.lock().unwrap().push(el.data);
                        self.time.incr_cycles(1);
                    }
                    Err(_) => return,
                }
            }
        }
    }

    fn tile_msg(data: u128) -> Message {
        Message::Tile(TaggedTile { tile: Tile { data , ..Default::default() }, st: 0, t_st: 0 })
    }

    fn triggers_then_end(n: usize) -> Box<dyn Iterator<Item = Message>> {
        Box::new((0..n).map(|_| tile_msg(0)).chain(std::iter::once(Message::End)))
    }

    /// Collect both streams from one un-triggered sweep.
    fn sweep(rows: usize, cols: usize) -> (Vec<Message>, Vec<Message>) {
        let mut pb = ProgramBuilder::default();
        let (s_row, r_row) = pb.unbounded();
        let (s_col, r_col) = pb.unbounded();
        let got_row = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let got_col = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_row, got_row.clone()));
        pb.add_child(Collector::new(r_col, got_col.clone()));
        pb.add_child(Counter2D::new(rows, cols, s_row, s_col));
        let initialized =
            pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
        let _ = initialized.run(RunOptions::default());
        let row = got_row.lock().unwrap().clone();
        let col = got_col.lock().unwrap().clone();
        (row, col)
    }

    fn data_and_st(v: &[Message]) -> Vec<(u128, u32)> {
        v.iter()
            .filter_map(|m| match m {
                Message::Tile(t) => Some((t.tile.data, t.st as u32)),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn counter_2d_emits_row_major_pairs_with_nested_stop_tokens() {
        let (row, col) = sweep(2, 3);

        // 6 positions + End on each stream.
        assert_eq!(row.len(), 7, "row stream: expected 6 tiles + End, got {row:?}");
        assert_eq!(col.len(), 7, "col stream: expected 6 tiles + End, got {col:?}");
        assert!(matches!(row[6], Message::End));
        assert!(matches!(col[6], Message::End));

        // Row-major: j fastest. st=1 closes a row, st=2 closes the grid.
        assert_eq!(
            data_and_st(&row),
            vec![(0, 0), (0, 0), (0, 1), (1, 0), (1, 0), (1, 2)],
            "row coordinate should hold for a whole row, and carry the nested st"
        );
        assert_eq!(
            data_and_st(&col),
            vec![(0, 0), (1, 0), (2, 1), (0, 0), (1, 0), (2, 2)],
            "col coordinate should sweep 0..cols-1 per row, with matching st"
        );
    }

    /// The reason this operator exists: the two coordinates must line up
    /// position-for-position so a consumer can evaluate `j <= i` per element.
    #[test]
    fn counter_2d_pairs_are_aligned_and_cover_the_grid_exactly_once() {
        let (row, col) = sweep(3, 4);
        let ri = data_and_st(&row);
        let ci = data_and_st(&col);
        assert_eq!(ri.len(), 12);
        assert_eq!(ci.len(), 12);

        let pairs: Vec<(u128, u128)> =
            ri.iter().zip(ci.iter()).map(|(r, c)| (r.0, c.0)).collect();
        let mut expected = Vec::new();
        for i in 0..3u128 {
            for j in 0..4u128 {
                expected.push((i, j));
            }
        }
        assert_eq!(pairs, expected, "zipped streams must enumerate the grid row-major");

        // st must agree on both streams, or "follow either for structure" is false.
        assert_eq!(
            ri.iter().map(|x| x.1).collect::<Vec<_>>(),
            ci.iter().map(|x| x.1).collect::<Vec<_>>(),
            "row and col streams must carry identical stop tokens"
        );
    }

    /// A 1x1 grid closes both levels on its single element.
    #[test]
    fn counter_2d_single_element_grid_closes_both_levels_at_once() {
        let (row, col) = sweep(1, 1);
        assert_eq!(data_and_st(&row), vec![(0, 2)]);
        assert_eq!(data_and_st(&col), vec![(0, 2)]);
        assert!(matches!(row[1], Message::End));
        assert!(matches!(col[1], Message::End));
    }

    #[test]
    fn counter_2d_triggered_restarts_per_invocation_end_only_once() {
        let mut pb = ProgramBuilder::default();
        let (s_trig, r_trig) = pb.unbounded();
        let (s_row, r_row) = pb.unbounded();
        let (s_col, r_col) = pb.unbounded();

        pb.add_child(GeneratorContext::new(move || triggers_then_end(2), s_trig));

        let got_row = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let got_col = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        pb.add_child(Collector::new(r_row, got_row.clone()));
        pb.add_child(Collector::new(r_col, got_col.clone()));
        pb.add_child(Counter2D::new_triggered(2, 2, r_trig, s_row, s_col));

        let initialized =
            pb.initialize(InitializationOptionsBuilder::default().build().unwrap()).unwrap();
        let _ = initialized.run(RunOptions::default());

        let row = got_row.lock().unwrap().clone();
        let col = got_col.lock().unwrap().clone();
        // 4 positions per sweep x 2 sweeps + a single End.
        assert_eq!(row.len(), 9, "expected 8 tiles + one End, got {row:?}");
        assert_eq!(col.len(), 9, "expected 8 tiles + one End, got {col:?}");
        assert_eq!(
            data_and_st(&row).iter().map(|x| x.0).collect::<Vec<_>>(),
            vec![0, 0, 1, 1, 0, 0, 1, 1],
            "each invocation should restart the row sweep"
        );
        assert_eq!(
            data_and_st(&col).iter().map(|x| x.0).collect::<Vec<_>>(),
            vec![0, 1, 0, 1, 0, 1, 0, 1],
            "each invocation should restart the col sweep"
        );
        assert!(matches!(row[8], Message::End));
        assert!(matches!(col[8], Message::End));
    }
}
