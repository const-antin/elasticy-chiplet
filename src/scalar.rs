#[derive(PartialEq, Debug, Clone, Copy)]
pub enum Scalar {
    I32(i32), FP32(f32), Bit(bool), StopToken(usize), DontCare, Empty
}

impl Scalar {
    pub fn width(&self) -> usize { // TODO: We might want to add 1 Bit for the stop token here
        match self {
            Scalar::Bit(_) => 1,
            Scalar::I32(_) => 32,
            Scalar::FP32(_) => 32,
            _ => panic!("No idea what width that is.")
        }
    }

    fn eq(&self, other: &Self) -> bool {
        match (self, other) {
            (Scalar::DontCare, _) => true,
            (_, Scalar::DontCare) => true,
            (Scalar::Bit(b1), Scalar::Bit(b2)) => b1 == b2,
            (Scalar::I32(s1), Scalar::I32(s2)) => s1 == s2,
            (Scalar::FP32(f1), Scalar::FP32(f2)) => f1 == f2,
            (Scalar::StopToken(s1), Scalar::StopToken(s2)) => s1 == s2,
            _ => panic!("Incompatible types.")
        }
    }
}