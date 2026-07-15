use dam::channel::{Receiver, Sender};

use crate::hwsim::scalar::Scalar;

pub enum ChanType {
    Receiver(Receiver<Scalar>),
    Sender(Sender<Scalar>),
}

// [Simulation Coverage] Type of Channels
pub enum ChannelEnum {
    F64(ChanType),
    U64(ChanType),
}