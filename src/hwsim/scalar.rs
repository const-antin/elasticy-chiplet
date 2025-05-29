use dam::types::DAMType;

#[derive(PartialEq, Debug, Clone, Copy)]
pub enum Scalar {
    U32(u32),
    I32(i32),
    FP32(f32)
}

impl Default for Scalar {
    fn default() -> Self {
        Scalar::I32(0)
    }
}

impl DAMType for Scalar {
    fn dam_size(&self) -> usize {
        1
    }
}

impl Scalar {
    pub fn width(&self) -> usize {
        32
    }
}