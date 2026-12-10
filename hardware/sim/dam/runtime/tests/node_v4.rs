#[path = "../src/node_worker.rs"]
mod node_worker;

use node_worker::NodeWorker;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

static NEXT: AtomicU64 = AtomicU64::new(0);

struct Fixture(PathBuf);
impl Fixture {
    fn new() -> Self {
        let path = std::env::temp_dir().join(format!(
            "dam-v4-rust-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir(&path).unwrap();
        Self(path)
    }
    fn worker(&self, case: &str) -> anyhow::Result<NodeWorker> {
        let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../tests/node/node_v4_peer.py");
        let executable = self.0.join(case);
        fs::copy(source, &executable)?;
        fs::set_permissions(&executable, fs::Permissions::from_mode(0o755))?;
        NodeWorker::spawn(&executable, &self.0, &self.0.join(format!("{case}.log")))
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn v4_hello_and_lane_payloads() -> anyhow::Result<()> {
    let fixture = Fixture::new();
    for (case, lanes, words, credit_lane, bit) in [
        ("valid_legacy", 76, 34, 38, 29),
        ("valid_hybrid", 190, 43, 152, 6),
        ("valid_hybrid_alt", 190, 43, 152, 4),
    ] {
        let mut worker = fixture.worker(case)?;
        assert_eq!(worker.hello.protocol_version, 5);
        assert_eq!(worker.hello.transport_mode, u32::from(lanes == 190));
        assert_eq!(
            (worker.hello.lanes, worker.hello.data_words),
            (lanes, words)
        );
        assert_eq!(
            (worker.hello.grid_x, worker.hello.grid_y),
            if case == "valid_hybrid_alt" {
                (1, 2)
            } else {
                (2, 2)
            }
        );
        if case == "valid_hybrid_alt" {
            assert_eq!(
                (
                    worker.hello.data_vcs,
                    worker.hello.data_depth,
                    worker.hello.control_depth,
                    worker.hello.skid_slots
                ),
                (2, 1, 3, 2)
            );
        }
        assert_eq!(worker.set_location(0, 0)?.cycle, 0);
        let mut ready = vec![false; lanes as usize];
        ready[0] = true;
        ready[credit_lane] = true;
        let mut full = vec![0; words as usize];
        full[words as usize - 1] = if lanes == 190 { 1 << 19 } else { 1 << 31 };
        let mut narrow = vec![0; words as usize];
        narrow[0] = 1 << bit;
        let records = [(0, full), (credit_lane as u32, narrow)];
        let reply = worker.step(0, &[], &records, &ready, 0)?;
        assert!(reply.received[0] && reply.received[credit_lane as usize]);
        assert_eq!(reply.outputs, records);
        let mut bad = vec![0; words as usize];
        bad[0] = 1 << (bit + 1);
        assert!(worker
            .step(0, &[], &[(credit_lane as u32, bad)], &ready, 0)
            .is_err());
        assert!(worker
            .step(
                0,
                &[],
                &[(0, vec![0; words as usize]), (0, vec![0; words as usize])],
                &ready,
                0,
            )
            .is_err());
        if lanes == 190 {
            let mut bad_data = vec![0; words as usize];
            bad_data[42] = 1 << 20;
            assert!(worker.step(0, &[], &[(0, bad_data)], &ready, 0).is_err());
            let mut bad_control = vec![0; words as usize];
            bad_control[15] = 1;
            assert!(worker.step(0, &[], &[(38, bad_control)], &ready, 0).is_err());
        }
        assert_eq!(worker.step(0, &[], &[], &ready, 0)?.cycle, 2);
        worker.finish()?;
    }
    Ok(())
}

#[test]
fn malformed_v4_hello_is_rejected() {
    let fixture = Fixture::new();
    for case in [
        "bad_lanes",
        "bad_grid",
        "bad_grid_product",
        "bad_envelope",
        "bad_zero_width",
        "bad_mode",
        "bad_legacy_vcs",
        "bad_hybrid_skid",
    ] {
        assert!(fixture.worker(case).is_err(), "accepted {case}");
    }
}

#[test]
fn bad_v4_replies_poison_worker() -> anyhow::Result<()> {
    let fixture = Fixture::new();
    for (case, lane, words) in [
        ("unacked_hybrid", 152, 43),
        ("bad_feedback_padding", 152, 43),
        ("bad_legacy_padding", 38, 34),
    ] {
        let mut worker = fixture.worker(case)?;
        worker.set_location(0, 0)?;
        let mut ready = vec![false; worker.hello.lanes as usize];
        ready[lane] = true;
        let result = worker.step(0, &[], &[(lane as u32, vec![0; words])], &ready, 0);
        assert!(result.is_err(), "accepted {case}");
        assert!(worker.step(0, &[], &[], &ready, 0).is_err());
    }
    Ok(())
}
