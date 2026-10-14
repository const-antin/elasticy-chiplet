//! Characterize the proposed host clock seam with real bidirectional DAM
//! channels. These tests do not execute Bluesim or validate worker framing.
//! A channel pop is allowed before the hardware step ONLY for credit-backed,
//! guaranteed-admission inputs; production integration must check every ACK.
use dam::channel::{ChannelElement, EnqueueStatus, PeekResult};
use dam::simulation::{InitializationOptionsBuilder, ProgramBuilder, RunOptions};
use dam::structures::Time;
use dam::utility_contexts::FunctionContext;
use std::sync::{Arc, Mutex};

fn exercise(host_ticks: u64, pause_receiver: bool, latency: u64, depth: usize) -> Vec<Vec<u64>> {
    let mut program = ProgramBuilder::default();
    let (a_tx, b_rx) = program.bounded::<u64>(depth);
    let (b_tx, a_rx) = program.bounded::<u64>(depth);
    let results = Arc::new(Mutex::new(vec![Vec::new(), Vec::new()]));
    for (id, (tx, rx)) in [(a_tx, a_rx), (b_tx, b_rx)].into_iter().enumerate() {
        let mut worker = FunctionContext::new();
        tx.attach_sender(&worker);
        rx.attach_receiver(&worker);
        let records = results.clone();
        worker.set_run(move |time| {
            let mut sent = 0u64;
            let mut received = Vec::new();
            for cycle in 0..160u64 {
                assert_eq!(time.tick().time(), cycle * host_ticks);
                let paused = pause_receiver && id == 1 && (16..24).contains(&cycle);
                if !paused {
                    if let PeekResult::Something(next) = rx.peek() {
                        if next.time <= time.tick() {
                            let value = rx.dequeue(time).unwrap();
                            assert_eq!(value.data, received.len() as u64, "loss/reordering");
                            received.push(cycle);
                        }
                    }
                }
                // Publish input pops before output-capacity queries, without
                // advancing a hardware clock. One physical slot can be reused.
                time.advance(Time::new(cycle * host_ticks + host_ticks - 1));
                if sent < 64 {
                    let ready = loop {
                        match tx.enqueue_status(time) {
                            EnqueueStatus::Ready => break true,
                            EnqueueStatus::Full => break false,
                            EnqueueStatus::Pending => std::thread::yield_now(),
                            EnqueueStatus::Closed => panic!("peer closed before all sends"),
                        }
                    };
                    if ready {
                        tx.enqueue(time, ChannelElement::new(
                            Time::new((cycle + latency) * host_ticks), sent)).unwrap();
                        sent += 1;
                    }
                }
                time.advance(Time::new((cycle + 1) * host_ticks));
            }
            assert_eq!(sent, 64);
            assert_eq!(received.len(), 64);
            records.lock().unwrap()[id] = received;
        });
        program.add_child(worker);
    }
    let executed = program.initialize(InitializationOptionsBuilder::default()
        .run_flavor_inference(false).build().unwrap()).unwrap().run(RunOptions::default());
    assert!(executed.passed());
    Arc::try_unwrap(results).unwrap().into_inner().unwrap()
}

#[test]
fn one_host_tick_exposes_depth_one_feedback_bubbles() {
    for arrivals in exercise(1, false, 1, 1) {
        assert_eq!(arrivals, (0..64).map(|n| 1 + 2*n).collect::<Vec<_>>());
    }
}

#[test]
fn two_host_subphases_preserve_one_hardware_token_per_cycle() {
    for arrivals in exercise(2, false, 1, 1) {
        assert_eq!(arrivals, (1..=64).collect::<Vec<_>>());
    }
}

#[test]
fn paused_receiver_preserves_capacity_order_and_full_rate_restart() {
    let arrivals = exercise(2, true, 1, 1);
    assert_eq!(arrivals[0], (1..=64).collect::<Vec<_>>());
    let expected: Vec<_> = (1..=15).chain(24..=72).collect();
    assert_eq!(arrivals[1], expected);
}

#[test]
fn two_cycle_fifo_delay_retains_depth_one_capacity_and_order() {
    for arrivals in exercise(2, false, 2, 1) {
        assert_eq!(arrivals, (1..=64).map(|n| 2*n).collect::<Vec<_>>());
    }
}

#[test]
fn latency_sized_transport_pipeline_accepts_one_flit_every_cycle() {
    for latency in [1,2,4,8,16] {
        for arrivals in exercise(2, false, latency, latency as usize) {
            assert_eq!(arrivals, (latency..latency+64).collect::<Vec<_>>());
        }
    }
}

#[test]
fn pipelined_transport_preserves_order_and_drains_after_receiver_stall() {
    for latency in [1,2,4,8,16] {
        let arrivals = exercise(2, true, latency, latency as usize);
        assert_eq!(arrivals[0], (latency..latency+64).collect::<Vec<_>>());
        assert!(arrivals[1].windows(2).all(|w| w[1]>w[0]));
        assert!(arrivals[1].iter().all(|&t| !(16..24).contains(&t)));
        assert!(arrivals[1].iter().rev().take(16).collect::<Vec<_>>().windows(2)
            .all(|w| *w[0]==*w[1]+1));
    }
}
