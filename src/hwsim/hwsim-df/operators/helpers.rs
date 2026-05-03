use dam::{
    channel::{ChannelElement, Sender},
    structures::{Time, TimeManager},
};

use crate::hwsim::hwsim_df::{
    data::Message,
    operators::trace::trace_channel_send,
};

/// Advance local time until `el_time` is not after the context tick.
pub fn wait_until(time: &TimeManager, el_time: Time) {
    let tick = time.tick();
    if el_time > tick {
        time.incr_cycles(el_time.time() - tick.time());
    }
}

pub fn enqueue_now(time: &TimeManager, sender: &Sender<Message>, msg: Message) {
    trace_channel_send(time.tick().time(), sender.id(), &msg);
    sender
        .enqueue(time, ChannelElement::new(time.tick(), msg))
        .expect("enqueue");
}

/// Handle `PeekResult::Nothing` by advancing time toward the proof timestamp.
pub fn advance_on_nothing(time: &TimeManager, proof: Time) {
    let now = time.tick();
    time.incr_cycles(proof.time().saturating_sub(now.time()).max(1));
}
