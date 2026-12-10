//! Opt-in flit trace, for debugging throughput and stalls.
//!
//! Records every flit dequeue with metadata: cycle, channel ID, source group,
//! destination group. Disabled by default; opt in via `Simulation::with_tracer()`.

use std::cell::{Cell, Ref, RefCell};
use std::io;
use std::rc::Rc;

/// One flit dequeued from a channel, cycle-stamped with source/dest.
#[derive(Clone, Debug, serde::Serialize)]
pub struct TraceEvent {
    pub cycle: u64,
    pub channel_id: usize,
    pub source_group: String,
    pub dest_group: String,
}

/// Activity snapshot: which groups/FIFOs were active at a cycle.
#[derive(Clone, Debug)]
pub struct ActivitySnapshot {
    pub cycle: u64,
    pub active_groups: Vec<String>,
}

/// Records [`TraceEvent`]s as the simulation runs. Owns its own cycle
/// counter rather than reaching into the Simulation (Module::eval
/// takes no cycle argument, but we tick once per Simulation::tick).
pub struct Tracer {
    events: RefCell<Vec<TraceEvent>>,
    cycle: Cell<u64>,
}

impl Tracer {
    pub fn new() -> Rc<Tracer> {
        Rc::new(Tracer {
            events: RefCell::new(Vec::new()),
            cycle: Cell::new(0),
        })
    }

    /// Advance the tracer's own cycle counter by one. Call once per
    /// Simulation::tick().
    pub fn tick(&self) {
        self.cycle.set(self.cycle.get() + 1);
    }

    /// Record a flit dequeued from a channel.
    pub fn record(&self, channel_id: usize, source_group: &str, dest_group: &str) {
        self.events.borrow_mut().push(TraceEvent {
            cycle: self.cycle.get(),
            channel_id,
            source_group: source_group.to_string(),
            dest_group: dest_group.to_string(),
        });
    }

    /// Borrow the events recorded so far.
    pub fn events(&self) -> Ref<'_, Vec<TraceEvent>> {
        self.events.borrow()
    }
}

impl Default for Tracer {
    fn default() -> Self {
        Tracer {
            events: RefCell::new(Vec::new()),
            cycle: Cell::new(0),
        }
    }
}

/// Write trace events to a JSON file.
pub fn write_log(path: &str, tracer: &Tracer) -> io::Result<()> {
    let events = tracer.events();
    let file = std::fs::File::create(path)?;
    serde_json::to_writer_pretty(file, &*events)?;
    Ok(())
}

/// Analyze trace to identify stalls and activity patterns.
pub fn analyze_trace(tracer: &Tracer, max_cycles: u64) {
    let events = tracer.events();
    if events.is_empty() {
        println!("  ⚠️  No flit activity recorded");
        return;
    }

    let first_activity = events[0].cycle;
    let last_activity = events[events.len() - 1].cycle;
    let stall_duration = max_cycles.saturating_sub(last_activity);
    let stall_percent = (stall_duration as f64 / max_cycles as f64) * 100.0;

    println!("  📊 Trace Analysis:");
    println!("    Activity window: cycles {} to {}", first_activity, last_activity);
    println!("    Active cycles: {} / {}", last_activity - first_activity + 1, max_cycles);
    println!("    STALL duration: {} cycles ({:.1}% of runtime)", stall_duration, stall_percent);

    // Activity per cycle stats
    let mut events_per_cycle: std::collections::HashMap<u64, usize> = std::collections::HashMap::new();
    for event in events.iter() {
        *events_per_cycle.entry(event.cycle).or_insert(0) += 1;
    }

    let counts: Vec<usize> = events_per_cycle.values().copied().collect();
    if !counts.is_empty() {
        let min = counts.iter().min().copied().unwrap_or(0);
        let max = counts.iter().max().copied().unwrap_or(0);
        let avg = counts.iter().sum::<usize>() as f64 / counts.len() as f64;
        println!("    Flits/cycle (active): min={}, max={}, avg={:.1}", min, max, avg);
    }

    // Show activity phases
    let mut phases = Vec::new();
    let mut phase_start = first_activity;
    let mut last_active_cycle = first_activity;

    for cycle in first_activity..=last_activity {
        if events_per_cycle.contains_key(&cycle) {
            last_active_cycle = cycle;
        } else if cycle > phase_start {
            // End of a phase
            phases.push((phase_start, last_active_cycle));
            phase_start = cycle + 1;
        }
    }
    if last_active_cycle >= phase_start {
        phases.push((phase_start, last_active_cycle));
    }

    if phases.len() > 1 {
        println!("    Activity phases: {} distinct periods", phases.len());
        for (i, (start, end)) in phases.iter().enumerate() {
            if i < 3 {
                println!("      Phase {}: cycles {} to {} ({})", i+1, start, end, end - start + 1);
            }
        }
    } else if !phases.is_empty() {
        println!("    Continuous activity (no gaps)");
    }

    if stall_percent > 50.0 {
        println!("    🚨 CRITICAL: Fabric is idle for {:.1}% of runtime", stall_percent);
        if last_activity < 1000 {
            println!("       → IO units likely exhausted their workload at cycle {}", last_activity);
            println!("       → Check: does the workload span the full 20k cycles?");
            println!("       → Or: are compute units done and not pulling data?");
        }
    }
}


#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn records_events_with_cycle_stamps() {
        let tracer = Tracer::new();
        tracer.tick();
        tracer.record(1, "Group0", "Group1");
        tracer.tick();
        tracer.record(2, "Group1", "Group2");

        let events = tracer.events();
        assert_eq!(events.len(), 2);
        assert_eq!(events[0].cycle, 1);
        assert_eq!(events[0].channel_id, 1);
        assert_eq!(events[1].cycle, 2);
        assert_eq!(events[1].channel_id, 2);
    }
}
