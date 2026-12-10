//! Characterize the existing non-credit-backed DAM seam with real channels.
//! These are host-transport tests, not evidence that a Bluespec consumer always accepts.
use dam::channel::{ChannelElement, EnqueueStatus, PeekResult};
use dam::simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions};
use dam::structures::Time;
use dam::utility_contexts::FunctionContext;
use std::sync::{Arc, Mutex};
#[path="../src/composition.rs"]
mod composition;

fn exercise(depth: usize, pause: bool, latency: u64) -> Vec<Vec<u64>> {
    let mut program = ProgramBuilder::default();
    let (a_tx, b_rx) = program.bounded::<u64>(depth);
    let (b_tx, a_rx) = program.bounded::<u64>(depth);
    let records = Arc::new(Mutex::new(vec![Vec::new(), Vec::new()]));
    for (id, (tx, rx)) in [(a_tx, a_rx), (b_tx, b_rx)].into_iter().enumerate() {
        let mut worker = FunctionContext::new();
        tx.attach_sender(&worker); rx.attach_receiver(&worker);
        let result = records.clone();
        worker.set_run(move |time| {
            let mut sent = 0u64;
            let mut received = Vec::new();
            for cycle in 0..192u64 {
                assert_eq!(time.tick().time(), 2*cycle);
                let pending = match rx.peek() {
                    PeekResult::Something(v) if v.time <= time.tick() => Some(v.data),
                    _ => None,
                };
                time.advance(Time::new(2*cycle+1));
                let ready = if sent < 64 { loop {
                    match tx.enqueue_status(time) {
                        EnqueueStatus::Ready => break true,
                        EnqueueStatus::Full => break false,
                        EnqueueStatus::Pending => std::thread::yield_now(),
                        EnqueueStatus::Closed => panic!("peer closed early"),
                    }
                }} else { false };
                // Production non-credit-backed lanes query output capacity,
                // step the consumer, and dequeue only AFTER its guarded ACK.
                if !(pause && id == 1 && (16..24).contains(&cycle)) {
                    if let Some(value) = pending {
                        assert_eq!(value, received.len() as u64);
                        assert_eq!(rx.dequeue(time).unwrap().data, value);
                        received.push(cycle);
                    }
                }
                if ready {
                    tx.enqueue(time, ChannelElement::new(Time::new(2*(cycle+latency)), sent)).unwrap();
                    sent += 1;
                }
                time.advance(Time::new(2*(cycle+1)));
            }
            assert_eq!(sent,64); assert_eq!(received.len(),64);
            result.lock().unwrap()[id] = received;
        });
        program.add_child(worker);
    }
    let result = program.initialize(InitializationOptionsBuilder::default()
        .run_flavor_inference(false).build().unwrap()).unwrap().run(RunOptions::default());
    assert!(result.passed());
    Arc::try_unwrap(records).unwrap().into_inner().unwrap()
}

#[test]
fn guarded_ack_depth_one_has_ii_two_even_when_consumer_never_stalls() {
    for v in exercise(1,false,1) { assert_eq!(v,(0..64).map(|i|1+2*i).collect::<Vec<_>>()); }
}
#[test]
fn two_transport_slots_cover_registered_ack_without_changing_one_cycle_latency() {
    for v in exercise(composition::LinkKind::Memory.host_channel_depth(1),false,1) { assert_eq!(v,(1..=64).collect::<Vec<_>>()); }
}
#[test]
fn stalled_guarded_consumer_retains_every_value_and_restarts_at_full_rate() {
    let v=exercise(composition::LinkKind::Memory.host_channel_depth(1),true,1);
    assert_eq!(v[0],(1..=64).collect::<Vec<_>>());
    assert_eq!(v[1],(1..=15).chain(24..=72).collect::<Vec<_>>());
}

#[test]
fn registered_ack_slot_preserves_requested_memory_link_latency() {
    for latency in [2,4,8,16] {
        let depth=composition::LinkKind::Memory.host_channel_depth(latency);
        for v in exercise(depth,false,u64::from(latency)) {
            assert_eq!(v,(u64::from(latency)..u64::from(latency)+64).collect::<Vec<_>>());
        }
    }
}
