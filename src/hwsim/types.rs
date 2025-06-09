use dam::types::DAMType;

use super::scalar::Scalar;

#[derive(PartialEq, Debug, Clone)]
pub enum Data {
    Tile(Tile),
    Ref(usize),
    Scalar(Scalar),
}

#[derive(PartialEq, Debug, Clone)]
pub enum ChannelMessage {
    Data(Data, usize), // Latter is the stop token. Its zero when no dimension ends.
    Instruction((u16, u8)), // (instruction idx, port)
    End,
    StopSim, // Just a signal to stop the simulation. Not necessarily in actual hardware.
}

impl ChannelMessage {
    pub fn to_tile(&self) -> Result<Tile, ()> {
        match self {
            ChannelMessage::Data(data, _) => match data {
                Data::Tile(tile) => Ok(tile.clone()),
                _ => Err(())
            },
            _ => Err(())
        }
    }

    pub fn new_tile(tile_data: Vec<Vec<Scalar>>, st_rank: usize) -> Self {
        ChannelMessage::Data(Data::Tile(Tile::new(tile_data)), st_rank)
    }

    pub fn with_updated_rank(&self, new_rank: usize) -> Self {
        match self {
            ChannelMessage::Data(data, _) => ChannelMessage::Data(data.clone(), new_rank),
            ChannelMessage::End => ChannelMessage::End,
            ChannelMessage::Instruction(_) => self.clone(),
            ChannelMessage::StopSim => ChannelMessage::StopSim,
        }
    }

    pub fn from_scalar(scalar: Scalar, st_rank: usize) -> Self {
        ChannelMessage::Data(Data::from_scalar(scalar), st_rank)
    }
}

impl DAMType for ChannelMessage {
    fn dam_size(&self) -> usize {
        std::mem::size_of::<Self>()
    }
}

impl Default for ChannelMessage {
    fn default() -> Self {
        ChannelMessage::End
    }
}

impl Data {
    pub fn from_scalar(scalar: Scalar) -> Self {
        Data::Tile(Tile::from_scalar(scalar))
    }

    pub fn from_scalar_with_st(scalar: Scalar, _token_value: usize) -> Self {
        Data::Tile(Tile::from_scalar(scalar))
    }

    pub fn from_scalar_vec(scalar: Vec<Vec<Scalar>>) -> Self {
        Data::Tile(Tile::new(scalar))
    }

    pub fn from_scalar_vec_with_st(scalar: Vec<Vec<Scalar>>, _token_value: usize) -> Self {
        Data::Tile(Tile::new(scalar))
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Tile {
    pub data: Vec<Vec<Scalar>>
}

impl Tile {
    pub fn new(data: Vec<Vec<Scalar>>) -> Self {
        Self { data }
    }

    pub fn from_scalar(scalar: Scalar) -> Self {
        Self {
            data: vec![vec![scalar]]
        }
    }

    pub fn transpose(&self) -> Tile {
        let transposed_data: Vec<Vec<Scalar>> = (0..self.data[0].len())
            .map(|i| self.data.iter().map(|row| row[i].clone()).collect())
            .collect();
        Tile::new(transposed_data)
    }
}

impl DAMType for Tile {
    fn dam_size(&self) -> usize {
        std::mem::size_of_val(&self.data)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Storage {
    pub data: Data,
    pub stop_token: usize,
}

impl Default for Storage {
    fn default() -> Self {
        Storage {
            data: Data::Tile(Tile::new(vec![])), // or Tile::default()
            stop_token: 0,
        }
    }
}