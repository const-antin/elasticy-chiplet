use ndarray::ArrayViewD;

use crate::hwsim::{scalar::Scalar, types::{ChannelMessage, Data, Tile}};

pub fn tensor_to_step(array: ArrayViewD<Scalar>, idx: String) -> Box<dyn Iterator<Item = ChannelMessage>> {
    // 1) figure out how many real values there are
    let total = array.len();
    // 2) our two mutable counters
    let mut seen = 0;
    let mut next_pct = 1;

    // 3) exactly the same recursive logic you had, pulled into a nested fn
    fn inner(a: ArrayViewD<Scalar>) -> Box<dyn Iterator<Item = ChannelMessage>> {
        let dim = a.ndim();
        if dim == 1 {
            return Box::new(
                a.iter()
                    .enumerate()
                    .map(|(i, &v)| {
                        // If this is the last element, use a special marker
                        if i == a.len() - 1 {
                            ChannelMessage::Data(Data::Tile(Tile::from_scalar(v)), 1)
                        } else {
                            ChannelMessage::Data(Data::from_scalar(v), 0)
                        }
                    })
                    .collect::<Vec<_>>()
                    .into_iter()
            );
        }
        let mut it: Box<dyn Iterator<Item = ChannelMessage>> = Box::new(std::iter::empty());
        for sub in a.axis_iter(ndarray::Axis(0)) {
            it = Box::new(it.chain(inner(sub)));
        }

        let dim_end: usize = dim.try_into().unwrap();
        let mut peekable = it.peekable();

        Box::new(std::iter::from_fn(move || {
            match peekable.next() {
                Some(msg) if peekable.peek().is_none() => {
                    // last element
                    if let ChannelMessage::Data(data, _) = msg {
                        match data {
                            Data::Tile(tile) => {
                                Some(ChannelMessage::Data(Data::Tile(Tile::new(
                                    tile.data
                                )), dim_end))
                            }
                            _ => Some(ChannelMessage::Data(data, 0)),
                        }
                    } else {
                        Some(msg)
                    }
                }
                Some(msg) => {
                    Some(msg)
                }
                None => None,
            }
        })) as Box<dyn Iterator<Item = ChannelMessage>>
    }

    // 4) build the raw iterator…
    let raw = inner(array);
    // 5) …then wrap it in a `.map` that prints progress whenever you cross each % point
    let with_progress = raw.map(move |item| {
        // detect a real data‐value (not a stop token)
        if let ChannelMessage::Data(data, _) = &item {
            seen += 1;
            let pct = seen * 100 / total;
            if pct >= next_pct {
                println!("Iterator {}, Progress: {}%", idx, pct);
                next_pct = pct + 1;
            }
        }
        item
    });

    // 6) return it
    Box::new(with_progress)
}
