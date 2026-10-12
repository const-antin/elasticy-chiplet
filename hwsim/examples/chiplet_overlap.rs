//! Cycle-stepped scheduling demonstration using the actual native IO+3Meta+PMU group.
//! DMA, chiplet transport, and MAC timing are explicit harness models, not RTL.
use bsv_runtime::Simulation;
use hwsim::hwsim::elasticy::{
    configs::BufferizeConfig,
    groups::io_3meta_pmu::{Io3MetaPmu, Io3MetaPmuConfig},
    params::NUM_PORTS,
    types::{ChannelMessage, ChannelMessageBody, ComputeType, Data, GlobalPortID, StreamID, Tile},
};
use serde::Serialize;
use std::{collections::VecDeque, env, fs};

#[derive(Clone, Serialize)]
struct Params {
    jobs: usize,
    words: usize,
    slots: usize,
    memory_gap: u64,
    activation_gap: u64,
    link_latency: u64,
    mac_gap: u64,
    tail_cycles: u64,
    dependent: bool,
}
impl Default for Params {
    fn default() -> Self {
        Self {
            jobs: 8,
            words: 32,
            slots: 2,
            memory_gap: 4,
            activation_gap: 2,
            link_latency: 12,
            mac_gap: 2,
            tail_cycles: 16,
            dependent: false,
        }
    }
}
#[derive(Serialize)]
struct Event {
    lane: &'static str,
    job: usize,
    start: u64,
    end: u64,
}
#[derive(Serialize)]
struct Run {
    mode: &'static str,
    cycles: u64,
    outputs: Vec<i64>,
    events: Vec<Event>,
    max_weight_slots: usize,
    weight_words: usize,
    replay_words: usize,
    weight_compute_overlap_cycles: u64,
    triple_overlap_cycles: u64,
}
#[derive(Default)]
struct Job {
    token: Option<ChannelMessage>,
    weights_ready: bool,
    activation: Vec<i64>,
    replay_sent: bool,
    consumed: usize,
    sum: i64,
    compute_start: Option<u64>,
    finish_at: Option<u64>,
    compute_done: bool,
    delivered: bool,
}
fn weight(k: usize, i: usize) -> i64 {
    ((k * 7 + i * 3) % 17) as i64 - 8
}
fn activation(k: usize, i: usize, previous: i64) -> i64 {
    ((k as i64 * 5 + i as i64 + previous.rem_euclid(11)) % 13) - 6
}
fn reference(p: &Params) -> Vec<i64> {
    let mut out = Vec::new();
    for k in 0..p.jobs {
        let seed = if p.dependent && k > 0 { out[k - 1] } else { 0 };
        out.push(
            (0..p.words)
                .map(|i| weight(k, i) * activation(k, i, seed))
                .sum(),
        );
    }
    out
}
fn span(events: &mut Vec<Event>, lane: &'static str, job: usize, start: u64, end: u64) {
    assert!(end > start);
    events.push(Event {
        lane,
        job,
        start,
        end,
    });
}
fn overlap(events: &[Event], lanes: &[&str], cycles: u64) -> u64 {
    (0..cycles)
        .filter(|c| {
            lanes.iter().all(|lane| {
                events
                    .iter()
                    .any(|e| e.lane == *lane && e.start <= *c && *c < e.end)
            })
        })
        .count() as u64
}
fn run(p: &Params, serial: bool) -> Run {
    let mut sim = Simulation::new();
    let group = Io3MetaPmu::build(&mut sim);
    let sid = StreamID {
        id: 0,
        compute_type: ComputeType::IO,
    };
    let gid = GlobalPortID { sid, pid: 0 };
    let mut targets = [None; NUM_PORTS];
    targets[0] = Some(gid);
    targets[1] = Some(GlobalPortID { sid, pid: 1 });
    group.set_config(Io3MetaPmuConfig {
        id: sid,
        targets,
        io1: None,
        mu1: None,
        mu2: None,
        mu3: None,
        pmu1: Some(BufferizeConfig {
            data_input_idx: 0,
            data_output_idx: 0,
            token_input_idx: 1,
            token_output_idx: 1,
            rank: 1,
            storage_limit: (p.slots * p.words) as u32,
            evict_priority: None,
            accum_rank: None,
            self_loop_repeat: 0,
            self_loop_promotes: false,
            parallel: None,
            accum_reduces_t_st_level: false,
            token_promotes_t_st_level: false,
            passthrough: false,
        }),
        placement: None,
        order_index: 0,
    });
    let mut jobs: Vec<Job> = (0..p.jobs).map(|_| Job::default()).collect();
    let mut events = Vec::new();
    // A slot is reserved from DMA launch through compute completion. This bounds
    // building, stored, and replaying weights together, despite the native PMU's
    // unbounded backing store. No reconfiguration occurs while traffic is live.
    let mut admitted = 0;
    let mut retired = 0;
    let mut max_slots = 0;
    let mut dma: Option<(usize, usize, u64, u64)> = None; // job, word, next cycle, launch
    let mut waiting_tokens = VecDeque::new();
    let mut next_activation = 0;
    // One shared half-duplex link: activation RX and result TX never overlap.
    let mut rx: Option<(usize, usize, u64, u64)> = None;
    let mut tx: Option<(usize, u64, u64)> = None;
    let mut next_compute = 0;
    let mut next_mac = 0;
    let mut delivered = 0;
    let mut weight_words = 0;
    let mut replay_words = 0;
    // Watchdog scales with supplied latencies, rather than silently truncating.
    let limit = p.jobs as u64
        * (p.words as u64 * (p.memory_gap + p.activation_gap + p.mac_gap + 20)
            + 2 * p.link_latency
            + p.tail_cycles
            + 200);
    while delivered < p.jobs {
        let c = sim.cycle();
        assert!(c < limit, "overlap demo timed out at cycle {c}");
        if let Some((k, until, start)) = tx {
            if c >= until {
                jobs[k].delivered = true;
                delivered += 1;
                span(&mut events, "result TX", k, start, c);
                tx = None;
            }
        }
        if next_compute < p.jobs {
            let k = next_compute;
            if jobs[k].finish_at.is_some_and(|t| c >= t) {
                jobs[k].compute_done = true;
                span(&mut events, "compute", k, jobs[k].compute_start.unwrap(), c);
                retired += 1;
                next_compute += 1;
            }
        }
        // Result transmission takes priority over launching another RX.
        if tx.is_none() && rx.is_none() {
            if let Some(k) = jobs.iter().position(|j| j.compute_done && !j.delivered) {
                tx = Some((k, c + p.link_latency + 1, c));
            } else if next_activation < p.jobs {
                let k = next_activation;
                let dependency_ready = !p.dependent || k == 0 || jobs[k - 1].delivered;
                let slot_ready = k < retired + p.slots;
                if dependency_ready
                    && slot_ready
                    && (!serial || (k == delivered && jobs[k].weights_ready))
                {
                    rx = Some((k, 0, c + p.link_latency, c));
                    next_activation += 1;
                }
            }
        }
        if let Some((k, i, ready, start)) = rx {
            if c >= ready {
                let seed = if p.dependent && k > 0 {
                    jobs[k - 1].sum
                } else {
                    0
                };
                jobs[k].activation.push(activation(k, i, seed));
                if i + 1 == p.words {
                    span(&mut events, "activation RX", k, start, c + 1);
                    rx = None;
                } else {
                    rx = Some((k, i + 1, c + p.activation_gap, start));
                }
            }
        }
        if dma.is_none()
            && admitted < p.jobs
            && admitted - retired < p.slots
            && (!serial || admitted == delivered)
        {
            dma = Some((admitted, 0, c, c));
            waiting_tokens.push_back(admitted);
            admitted += 1;
            max_slots = max_slots.max(admitted - retired);
        }
        if let Some((k, i, ready, start)) = dma {
            if c >= ready && group.recvs[0].not_full() {
                let last = i + 1 == p.words;
                group.recvs[0].enq(ChannelMessage::data(
                    Data::Tile(Tile::from_scalar(weight(k, i))),
                    u8::from(last),
                    u8::from(last && k + 1 == p.jobs),
                    0,
                    gid,
                ));
                weight_words += 1;
                if last {
                    span(&mut events, "weight DMA", k, start, c + 1);
                    dma = None;
                } else {
                    dma = Some((k, i + 1, c + p.memory_gap, start));
                }
            }
        }
        if group.sends[1].not_empty() {
            let token = group.sends[1].first();
            assert!(matches!(
                &token.body,
                ChannelMessageBody::Data((Data::Ref((_, true)), _, _, _))
            ));
            group.sends[1].deq();
            let k = waiting_tokens.pop_front().expect("unexpected PMU token");
            jobs[k].token = Some(token);
            jobs[k].weights_ready = true;
            span(&mut events, "weights ready", k, c, c + 1);
        }
        if next_compute < p.jobs {
            let k = next_compute;
            if jobs[k].activation.len() == p.words
                && jobs[k].token.is_some()
                && k < delivered + p.slots
                && !jobs[k].replay_sent
                && group.recvs[1].not_full()
            {
                group.recvs[1].enq(jobs[k].token.take().unwrap());
                jobs[k].replay_sent = true;
            }
            if jobs[k].replay_sent && group.sends[0].not_empty() && c >= next_mac {
                let msg = group.sends[0].first();
                let value = match msg.body {
                    ChannelMessageBody::Data((Data::Tile(t), _, _, _)) => t.vals[0],
                    other => panic!("unexpected PMU replay {other:?}"),
                };
                let i = jobs[k].consumed;
                assert!(i < p.words, "extra replay word");
                assert_eq!(
                    value,
                    weight(k, i),
                    "stale/corrupted weight at kernel {k}, word {i}"
                );
                jobs[k].compute_start.get_or_insert(c);
                jobs[k].sum += value * jobs[k].activation[i];
                jobs[k].consumed += 1;
                replay_words += 1;
                group.sends[0].deq();
                next_mac = c + p.mac_gap;
                if i + 1 == p.words {
                    jobs[k].finish_at = Some(c + p.mac_gap + p.tail_cycles);
                }
            }
        }
        assert!(admitted - retired <= p.slots, "weight slot overflow");
        sim.tick(); // staged harness transfers and native modules commit together
    }
    assert!(waiting_tokens.is_empty() && dma.is_none() && rx.is_none() && tx.is_none());
    assert!(group.is_done(), "IO PMU failed to complete");
    assert_eq!(weight_words, p.jobs * p.words);
    assert_eq!(replay_words, weight_words);
    let outputs: Vec<_> = jobs.iter().map(|j| j.sum).collect();
    assert_eq!(
        outputs,
        reference(p),
        "dot products differ from independent reference"
    );
    let cycles = sim.cycle();
    Run {
        mode: if serial { "serialized" } else { "overlapped" },
        cycles,
        outputs,
        max_weight_slots: max_slots,
        weight_words,
        replay_words,
        weight_compute_overlap_cycles: overlap(&events, &["weight DMA", "compute"], cycles),
        triple_overlap_cycles: overlap(
            &events,
            &["weight DMA", "activation RX", "compute"],
            cycles,
        ),
        events,
    }
}
#[derive(Serialize)]
struct Report {
    model: &'static str,
    params: Params,
    serialized: Run,
    overlapped: Run,
    speedup: f64,
}
fn main() {
    let mut p = Params::default();
    let mut output = "overlap.json".to_string();
    let mut args = env::args().skip(1);
    while let Some(arg) = args.next() {
        if arg == "--dependent" {
            p.dependent = true;
            continue;
        }
        if arg == "--help" {
            println!("chiplet_overlap [--jobs N] [--words N] [--slots N] [--memory-gap N] [--activation-gap N] [--link-latency N] [--mac-gap N] [--tail-cycles N] [--dependent] [--output FILE]");
            return;
        }
        let v = args.next().expect("option requires a value");
        match arg.as_str() {
            "--output" => output = v,
            "--jobs" => p.jobs = v.parse().unwrap(),
            "--words" => p.words = v.parse().unwrap(),
            "--slots" => p.slots = v.parse().unwrap(),
            "--memory-gap" => p.memory_gap = v.parse().unwrap(),
            "--activation-gap" => p.activation_gap = v.parse().unwrap(),
            "--link-latency" => p.link_latency = v.parse().unwrap(),
            "--mac-gap" => p.mac_gap = v.parse().unwrap(),
            "--tail-cycles" => p.tail_cycles = v.parse().unwrap(),
            _ => panic!("unknown option {arg}"),
        }
    }
    assert!(
        p.jobs > 0
            && p.words > 0
            && p.slots > 0
            && p.memory_gap > 0
            && p.activation_gap > 0
            && p.mac_gap > 0
    );
    assert!(p
        .slots
        .checked_mul(p.words)
        .is_some_and(|n| n <= u32::MAX as usize));
    let serialized = run(&p, true);
    let overlapped = run(&p, false);
    assert_eq!(serialized.outputs, overlapped.outputs);
    let speedup = serialized.cycles as f64 / overlapped.cycles as f64;
    println!("Validated {} kernels: serialized {} cycles; overlapped {} cycles; {:.2}x speedup; {} weight/compute overlap cycles; {} triple-overlap cycles.",
        p.jobs, serialized.cycles, overlapped.cycles, speedup, overlapped.weight_compute_overlap_cycles, overlapped.triple_overlap_cycles);
    let report = Report { model: "Native IO -> Meta -> Meta -> Meta -> PMU; harness DMA, half-duplex link and MAC timing; not RTL", params:p, serialized, overlapped, speedup };
    fs::write(&output, serde_json::to_string_pretty(&report).unwrap()).expect("write report");
}

#[cfg(test)]
mod tests {
    use super::*;
    fn check(p: Params) -> (Run, Run) {
        let a = run(&p, true);
        let b = run(&p, false);
        assert_eq!(a.outputs, b.outputs);
        assert_eq!(a.weight_compute_overlap_cycles, 0);
        assert!(b.max_weight_slots <= p.slots);
        for k in 0..p.jobs {
            let event = |lane| {
                b.events
                    .iter()
                    .find(|e| e.job == k && e.lane == lane)
                    .unwrap()
            };
            assert!(event("compute").start >= event("activation RX").end);
            assert!(event("compute").start >= event("weights ready").end);
            assert!(event("result TX").start >= event("compute").end);
            if p.dependent && k > 0 {
                let previous = b
                    .events
                    .iter()
                    .find(|e| e.job == k - 1 && e.lane == "result TX")
                    .unwrap();
                assert!(event("activation RX").start >= previous.end);
            }
        }
        let link: Vec<_> = b
            .events
            .iter()
            .filter(|e| matches!(e.lane, "activation RX" | "result TX"))
            .collect();
        for (i, a) in link.iter().enumerate() {
            for b in &link[i + 1..] {
                assert!(a.end <= b.start || b.end <= a.start);
            }
        }
        (a, b)
    }
    #[test]
    fn independent_kernels_overlap_all_three_resources() {
        let (a, b) = check(Params::default());
        assert!(b.cycles < a.cycles);
        assert!(b.weight_compute_overlap_cycles > 0 && b.triple_overlap_cycles > 0);
    }
    #[test]
    fn dependent_kernels_prefetch_without_violating_dependencies() {
        let (a, b) = check(Params {
            dependent: true,
            ..Params::default()
        });
        assert!(b.cycles < a.cycles);
        assert!(b.weight_compute_overlap_cycles > 0);
        assert_eq!(b.triple_overlap_cycles, 0);
    }
    #[test]
    fn one_slot_prevents_cross_kernel_weight_compute_overlap() {
        let (_, b) = check(Params {
            slots: 1,
            ..Params::default()
        });
        assert_eq!(b.weight_compute_overlap_cycles, 0);
    }
    #[test]
    fn slow_compute_backpressures_replay_without_losing_data() {
        check(Params {
            mac_gap: 19,
            memory_gap: 1,
            ..Params::default()
        });
    }
    #[test]
    fn bottlenecks_and_pipeline_boundaries() {
        for p in [
            Params {
                jobs: 1,
                words: 1,
                link_latency: 0,
                tail_cycles: 0,
                ..Params::default()
            },
            Params {
                words: 3,
                jobs: 11,
                slots: 3,
                ..Params::default()
            },
            Params {
                memory_gap: 21,
                ..Params::default()
            },
            Params {
                activation_gap: 17,
                link_latency: 80,
                ..Params::default()
            },
            Params {
                memory_gap: 1,
                dependent: true,
                ..Params::default()
            },
        ] {
            check(p);
        }
    }
}
