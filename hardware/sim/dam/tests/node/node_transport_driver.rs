#[path = "../../runtime/src/node_worker.rs"]
mod node_worker;
use node_worker::NodeWorker;
use std::path::Path;
fn main() -> anyhow::Result<()> {
    let directory = std::env::args().nth(1).expect("fixture directory");
    let root = Path::new(&directory);
    let log = root.join("worker.log");
    let sockets = || {
        std::fs::read_dir("/tmp")
            .unwrap()
            .filter_map(Result::ok)
            .filter(|e| {
                e.file_name()
                    .to_string_lossy()
                    .starts_with(&format!("dam-node-{}-", std::process::id()))
            })
            .count()
    };
    assert_eq!(sockets(), 0);
    assert!(NodeWorker::spawn(Path::new("/usr/bin/false"), root, &log).is_err());
    assert_eq!(sockets(), 0);
    let mut worker = NodeWorker::spawn(&root.join("node-fake"), root, &log)?;
    assert_eq!(
        (worker.hello.width, worker.hello.height, worker.hello.lanes),
        (9, 10, 76)
    );
    let mut ready = vec![false; 76];
    assert!(worker.step(0, &[], &[], &ready, 0).is_err());
    assert!(worker.set_location(60, 0).is_err());
    assert_eq!(worker.set_location(9, 10)?.cycle, 0);
    assert!(worker.set_location(9, 10).is_err());
    assert!(worker.step(1, &[], &[], &ready, 0).is_err());
    assert_eq!(worker.step(1, &vec![u32::MAX; 64], &[], &ready, 0)?.status, 9);
    assert_eq!(worker.step(2, &[], &[], &ready, 0)?.status, 17);
    assert!(worker.step(2, &[], &[], &ready, 0).is_err());
    let mut data: Vec<u32> = (0..34).map(|i| 0xf1230000 + i).collect();
    data[33] &= 0x3fffffff;
    let lanes: Vec<_> = [0, 31, 32, 63, 64, 75]
        .into_iter()
        .map(|lane| {
            ready[lane] = true;
            (lane as u32, data.clone())
        })
        .collect();
    let reply = worker.step(0, &[], &lanes, &ready, 0)?;
    assert_eq!(reply.cycle, 3);
    assert_eq!(reply.received, ready);
    assert_eq!(reply.outputs, lanes);
    assert!(worker.step(0, &[], &[(76, data.clone())], &ready, 0).is_err());
    assert!(worker
        .step(0, &[], &[(64, data.clone()), (64, data.clone())], &ready, 0)
        .is_err());
    assert!(worker.step(0, &[], &[], &ready[..64], 0).is_err());
    ready[75] = false;
    let reply = worker.step(0, &[], &lanes, &ready, 0)?;
    assert_eq!(reply.outputs.len(), 5);
    assert!(!reply.received[75]);
    worker.finish()?;
    worker.finish()?;
    assert_eq!(sockets(), 0);
    let abandoned = NodeWorker::spawn(&root.join("node-fake"), root, &log)?;
    let pid = abandoned.pid();
    drop(abandoned);
    assert_eq!(sockets(), 0);
    assert!(!std::process::Command::new("kill")
        .args(["-0", &pid.to_string()])
        .stderr(std::process::Stdio::null())
        .status()?
        .success());
    for name in [
        "bad_magic",
        "bad_mask",
        "bad_lane",
        "bad_cycle",
        "bad_padding",
        "bad_ack",
        "early_close",
        "bad_output_padding",
        "duplicate_output",
        "unready_output",
    ] {
        let mut worker = NodeWorker::spawn(&root.join(name), root, &log)?;
        worker.set_location(0, 0)?;
        let pid = worker.pid();
        assert!(worker.step(0, &[], &[], &ready, 0).is_err(), "accepted {name}");
        assert!(!std::process::Command::new("kill")
            .args(["-0", &pid.to_string()])
            .stderr(std::process::Stdio::null())
            .status()?
            .success());
        drop(worker);
        assert_eq!(sockets(), 0);
    }
    println!("PASS v4 lanes0/31/32/63/64/75, geometry, location/config/start, malformed replies, shutdown and cleanup");
    Ok(())
}
