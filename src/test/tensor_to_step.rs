use ndarray::ArrayViewD;

use crate::hwsim::{scalar::Scalar, types::{ChannelMessage, Data, Tile}};

pub fn tensor_to_step(array: ArrayViewD<Scalar>, idx: String) -> Box<dyn Iterator<Item = ChannelMessage>> {
    println!("Tensor to step called with dimensions {:?}", array.shape());

    // 1) figure out how many real values there are
    let total = array.len();
    // 2) our two mutable counters
    let mut seen = 0;
    let mut next_pct = 1;

    // 3) exactly the same recursive logic you had, pulled into a nested fn
    fn inner(a: ArrayViewD<Scalar>) -> Box<dyn Iterator<Item = ChannelMessage>> {
        assert!(a.ndim() >= 3, "tensor_to_step only supports arrays with more than 3 dimensions, since we're working on tiles.");

        let dim = a.ndim();
        if dim == 3 {
            // Extract 2D tiles from the 3D array
            let shape = a.shape();
            let num_tiles = shape[0];
            let tile_rows = shape[1];
            let tile_cols = shape[2];
            
            return Box::new(
                (0..num_tiles)
                    .enumerate()
                    .map(|(tile_idx, _)| {
                        // Extract a 2D slice as a tile
                        let tile_data: Vec<Vec<Scalar>> = (0..tile_rows)
                            .map(|i| {
                                (0..tile_cols)
                                    .map(|j| a[[tile_idx, i, j]])
                                    .collect()
                            })
                            .collect();
                        
                        let tile = Tile::new(tile_data);
                        
                        // If this is the last tile, use a special marker
                        if tile_idx == num_tiles - 1 {
                            ChannelMessage::Data(Data::Tile(tile), 1)
                        } else {
                            ChannelMessage::Data(Data::Tile(tile), 0)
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
                                )), dim_end-2))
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
