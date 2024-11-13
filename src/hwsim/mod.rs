use dam::{channel::{ChannelElement, Receiver, Sender}, context::Context, dam_macros::context_macro};

pub mod alu;
pub mod pcu; 
pub mod types;
pub mod pmu; 
pub mod interconnect;
pub mod scalar;
pub mod pipeline_stage;
pub mod switch;
pub mod passes;
pub mod pmu_utils;
pub mod primitive_pmu;
pub mod better_pcu;