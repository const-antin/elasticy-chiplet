//! A tiny runnable Elasticy program: a Counter operator generates the stream
//! 0,1,2,... and a Printer operator consumes it — mirroring the structure of
//! `test/Programs/MetaPrinter.bsv`. Run with:
//!
//!     cargo run -p elasticy --example counter_printer

use std::cell::RefCell;
use std::rc::Rc;

use bsv_runtime::{Fifo, Simulation};
use elasticy::configs::{CounterConfig, PrinterConfig};
use elasticy::operators::{Counter, Printer};
use elasticy::types::{
    ChannelMessage, ChannelMessageBody, ComputeType, Data, GlobalPortID, StreamID,
};

fn main() {
    let max: u16 = 8;

    let mut sim = Simulation::new();
    let stream: Rc<Fifo<ChannelMessage>> = sim.fifo();

    let id = GlobalPortID {
        sid: StreamID {
            id: 0,
            compute_type: ComputeType::MU,
        },
        pid: 0,
    };

    // Counter: emits scalars 0..max, end token on the last element.
    let counter = Rc::new(Counter::new(sim.reg(0u16), stream.clone(), id));
    counter.reconfigure(Some(CounterConfig {
        input_idx: None,
        output_idx: 0,
        max,
    }));

    // Printer: records each element it consumes.
    let log = Rc::new(RefCell::new(Vec::new()));
    let printer = Rc::new(Printer::new(stream.clone(), log.clone()));
    printer.reconfigure(Some(PrinterConfig { input_idx: 0 }));

    sim.add_module(counter);
    sim.add_module(printer);

    // Run until the Printer has seen all `max` elements (or a generous cap).
    sim.run_until(200, || log.borrow().len() >= max as usize);

    println!("=== Elasticy: Counter -> Printer ===");
    println!("ran {} cycles", sim.cycle());
    for (i, m) in log.borrow().iter().enumerate() {
        if let ChannelMessageBody::Inner((Data::Tile(t), st, end, _)) = &m.body {
            println!(
                "  printed[{i}] = tile{:?}  stop_token={st}  end={end}",
                t.vals
            );
        }
    }
    println!("total printed: {}", log.borrow().len());
}
