use dam::types::DAMType;

#[derive(PartialEq, Debug, Clone, Copy)]
pub enum Scalar {
    U32(u32),
    I32(i32),
    FP32(f32),
    Bit(bool),
    StopToken(usize),
    DontCare,
    Empty,
    Ref(usize),
    End, 
}

impl Default for Scalar {
    fn default() -> Self {
        Scalar::I32(0)
    }
}

impl DAMType for Scalar {
    fn dam_size(&self) -> usize {
        match self {
            Scalar::StopToken(_) => 1,
            _ => 1,
        }
    }
}

impl Scalar {
    pub fn width(&self) -> usize {
        // TODO: We might want to add 1 Bit for the stop token here
        match self {
            Scalar::Bit(_) => 1,
            Scalar::I32(_) => 32,
            Scalar::FP32(_) => 32,
            _ => panic!("No idea what width that is."),
        }
    }

    pub fn is_stop(&self) -> bool {
        match self {
            Scalar::StopToken(_) => true,
            _ => false,
        }
    }

    pub fn get_rank(&self) -> usize {
        match self {
            Scalar::StopToken(rank) => *rank,
            _ => panic!("Token is not a stop"),
        }
    }

    pub fn get_buffer_id(&self) -> usize {
        match self {
            Scalar::Ref(id) => *id,
            _ => panic!("Token is not a buffer id reference"),
        }
    }
}
