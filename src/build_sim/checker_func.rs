use crate::hwsim::scalar::Scalar;

pub fn within_tolerance_f32(a: &Scalar, b: &Scalar) -> bool {
    match (a, b) {
        (Scalar::FP32(a_val), Scalar::FP32(b_val)) => {
            ((a_val - b_val).abs() < 1e-9) && ((a_val - b_val).abs() < 1e-7)
        }
        (Scalar::StopToken(a_stop), Scalar::StopToken(b_stop)) => a_stop == b_stop,
        _ => false,
    }
}

pub fn within_tolerance_f32_f32(a: &(Scalar, Scalar), b: &(Scalar, Scalar)) -> bool {
    match (a, b) {
        ((Scalar::FP32(a), Scalar::FP32(b)), (Scalar::FP32(c), Scalar::FP32(d))) => {
            (a - b).abs() < 1e-9 && (c - d).abs() < 1e-7 &&
            (a - c).abs() < 1e-9 && (b - d).abs() < 1e-7
        }

        ((Scalar::StopToken(a_stop), Scalar::StopToken(b_stop)), 
        (Scalar::StopToken(c_stop), Scalar::StopToken(d_stop))) => 
            a_stop == b_stop && c_stop == d_stop,
        _ => false,
    }
}

pub fn always_true<VT>(_: VT, _: VT) -> bool {
    true
}
