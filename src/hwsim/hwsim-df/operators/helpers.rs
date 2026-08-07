use dam::{
    channel::{ChannelElement, PeekResult, Receiver, Sender},
    structures::{Time, TimeManager},
};

use crate::hwsim::hwsim_df::{
    data::Message,
    operators::trace::trace_channel_send,
};

/// Stop-token rank on the inner data stream (`tpl_2` in BSV `Tag_Inner`).
/// `Message::End` is treated as a boundary so the selector can always commit.
#[inline]
pub fn message_stop_rank(msg: &Message) -> u8 {
    match msg {
        Message::Tile(t) => t.st,
        Message::Ref(r) => r.st,
        Message::End => u8::MAX,
    }
}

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

/// Dequeues one `Message::Tile` from `trigger`, then peeks ahead (without
/// consuming) to determine whether this was the last trigger before the
/// channel's own `Message::End` -- i.e., whether THIS invocation is the
/// final one. Mirrors the trick the BSV `Counter`/`Select` hardware
/// already uses: the answer is known from the trigger itself, before the
/// invocation's own real steps are ever processed, so no lookahead is
/// ever needed on the real data path (`feedback`, `ctr`, etc.) -- only on
/// this dedicated control channel, which carries no payload data that
/// could be lost by looking one step ahead.
pub fn dequeue_trigger_and_check_is_last(time: &TimeManager, trigger: &Receiver<Message>) -> bool {
    loop {
        match trigger.peek() {
            PeekResult::Something(el) => {
                wait_until(time, el.time);
                let m = trigger.dequeue(time).unwrap().data;
                match m {
                    Message::Tile(_) => break,
                    other => panic!("trigger channel: expected Tile, got {other:?}"),
                }
            }
            PeekResult::Nothing(pt) => advance_on_nothing(time, pt),
            PeekResult::Closed => panic!("trigger channel closed without ever sending a Tile"),
        }
    }
    loop {
        match trigger.peek() {
            PeekResult::Something(el) => return matches!(el.data, Message::End),
            PeekResult::Nothing(pt) => advance_on_nothing(time, pt),
            PeekResult::Closed => return true,
        }
    }
}
