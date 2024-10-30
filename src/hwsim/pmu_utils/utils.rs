use super::fill_cnt_pipeline::BuffId;

#[derive(Debug, Clone, Copy)]
pub enum ScalarRef {
    Buffer(BuffId),
}

#[macro_export]
macro_rules! scalar_ref {
    (Buffer;$id:expr) => {
        Scalar::Ref($id)
    };
}

// Use a string to distinguish betwen Int32 and Float32
#[macro_export]
macro_rules! scalar_val {
    (i32;$val: expr) => {
        Scalar::I32($val)
    };
    (f32;$val: expr) => {
        Scalar::FP32($val)
    };
}