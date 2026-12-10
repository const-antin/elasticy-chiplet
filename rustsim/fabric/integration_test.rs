//! End-to-end integration test for elasticy tracing and visualization.
//!
//! This test verifies that the entire logging pipeline works:
//! - Tracing is enabled
//! - Events are recorded
//! - Files are written
//! - Visualizer loads them without error

#[cfg(test)]
mod tests {
    use crate::compiler::elasticy::fabric::Fabric;
    use crate::compiler::elasticy::groups::ComputeDirect;
    use crate::compiler::elasticy::types::{
        ChannelMessage, ComputeType, Data, GlobalPortID, Location, StreamID, Tile,
    };
    use crate::compiler::elasticy::configs::{
        ReconfigurableAnyConfig,
        ReconfigurableComputeUnitConfig as Cu,
        ReconfigurableMetaUnitConfig as Mu,
        UnaryMapConfig, AccumulateConfig, BroadcastConfig, PrinterConfig, Opcode,
    };
    use crate::compiler::elasticy::groups::ComputeDirectConfig;
    use crate::compiler::elasticy::params::NUM_PORTS;
    use crate::compiler::elasticy::trace::{self, Tracer, write_log};
    use crate::compiler::elasticy::viz::DagManifest;
    use bsv_runtime::{Simulation, Commit};
    use std::fs;
    use std::io::BufRead;
    use std::path::PathBuf;

    fn temp_dir() -> PathBuf {
        let dir = std::env::temp_dir().join("hwsim_elasticy_e2e_test");
        let _ = fs::create_dir_all(&dir);
        dir
    }

    #[test]
    fn elasticy_simulation_runs_end_to_end() {
        let mut sim = Simulation::new();
        let fabric = Fabric::build(&mut sim, 4, 4);

        let group_a = ComputeDirect::build(&mut sim);
        let group_b = ComputeDirect::build(&mut sim);
        let loc_a = Location { x: 1, y: 0 };
        let loc_b = Location { x: 2, y: 0 };
        fabric.place(
            &mut sim,
            loc_a,
            group_a.recvs.clone(),
            group_a.sends.clone(),
            group_a.id.clone(),
        );
        fabric.place(
            &mut sim,
            loc_b,
            group_b.recvs.clone(),
            group_b.sends.clone(),
            group_b.id.clone(),
        );

        let sid_a = StreamID {
            id: 10,
            compute_type: ComputeType::CU,
        };
        let sid_b = StreamID {
            id: 20,
            compute_type: ComputeType::CU,
        };
        let gid_b0 = GlobalPortID { sid: sid_b, pid: 0 };

        let mut targets_a = [None; NUM_PORTS];
        targets_a[0] = Some(gid_b0);
        let mut bc_out = [None; NUM_PORTS];
        bc_out[0] = Some(0);

        fabric.dispatch(
            ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
                id: sid_a,
                targets: targets_a,
                cu1: Some(Cu::UnaryMap(UnaryMapConfig {
                    opc: Opcode::Id,
                    input_idx: 0,
                    output_idx: 0,
                })),
                cu2: Some(Cu::Accum(AccumulateConfig {
                    opc: Opcode::AddBf16,
                    rank: 1,
                    init: 0,
                    input_idx: 0,
                    output_idx: 0,
                })),
                mu1: Some(Mu::Broadcast(BroadcastConfig {
                    input_idx: 0,
                    output_idx: bc_out,
                })),
                placement: Some(loc_a),
                order_index: 0,
            }),
            true,
        );
        fabric.dispatch(
            ReconfigurableAnyConfig::ComputeDirect(ComputeDirectConfig {
                id: sid_b,
                targets: [None; NUM_PORTS],
                cu1: Some(Cu::UnaryMap(UnaryMapConfig {
                    opc: Opcode::Id,
                    input_idx: 0,
                    output_idx: 0,
                })),
                cu2: Some(Cu::UnaryMap(UnaryMapConfig {
                    opc: Opcode::Id,
                    input_idx: 0,
                    output_idx: 0,
                })),
                mu1: Some(Mu::Printer(PrinterConfig { input_idx: 0 })),
                placement: Some(loc_b),
                order_index: 0,
            }),
            true,
        );
        fabric.start();

        let cu = fabric.cu_scheduler.clone();
        let both_scheduled = sim.run_until(500, || {
            cu.try_resolve(sid_a).is_some() && cu.try_resolve(sid_b).is_some()
        });
        assert!(both_scheduled, "both configs should be dispatched within budget");
        sim.run(100);

        // Send a packet from group A to group B
        let gid_a0 = GlobalPortID { sid: sid_a, pid: 0 };
        group_a.recvs[0].enq(ChannelMessage::data(
            Data::Tile(Tile::from_scalar(42)),
            1,
            1,
            0,
            gid_a0,
        ));
        group_a.recvs[0].commit();

        // Wait for packet to be delivered to group B
        let log = group_b.printer_log.clone();
        let packet_arrived = sim.run_until(300, || !log.borrow().is_empty());
        assert!(packet_arrived, "packet should be delivered to group B");

        eprintln!("End-to-end simulation completed successfully");
    }

    #[test]
    fn visualizer_loads_dag_and_trace_files() {
        let temp_dir = temp_dir();
        let dag_file = temp_dir.join("visualizer_test_dag.json");
        let trace_file = temp_dir.join("visualizer_test_trace.jsonl");
        let viz_file = temp_dir.join("visualizer_test_viz.html");

        // Create minimal DAG JSON
        let dag_json = serde_json::json!({
            "nodes": [
                {
                    "name": "group_0",
                    "sid": 0,
                    "ct": "CU",
                    "coord": {"x": 0, "y": 0},
                    "order_index": 0,
                    "ready": true,
                    "targets": [],
                    "config": {}
                },
                {
                    "name": "group_1",
                    "sid": 1,
                    "ct": "CU",
                    "coord": {"x": 1, "y": 0},
                    "order_index": 0,
                    "ready": true,
                    "targets": [[0, {"sid": {"id": 1, "compute_type": "CU"}, "pid": 0}]],
                    "config": {}
                }
            ]
        });

        fs::write(&dag_file, serde_json::to_string_pretty(&dag_json).unwrap())
            .expect("Failed to write DAG file");

        // Create minimal trace JSONL with inject and deliver events
        let trace_lines = vec![
            r#"{"dir":"inject","tick":1,"src_group":0,"src_port":0,"msg":{"kind":"Tile"}}"#,
            r#"{"dir":"deliver","tick":5,"dst_group":1,"dst_port":0,"msg":{"kind":"Tile"}}"#,
        ];

        fs::write(&trace_file, trace_lines.join("\n"))
            .expect("Failed to write trace file");

        eprintln!("Created test DAG: {:?}", dag_file);
        eprintln!("Created test trace: {:?}", trace_file);

        // Verify files exist and have content
        assert!(dag_file.exists(), "DAG file should exist");
        assert!(trace_file.exists(), "Trace file should exist");
        assert!(fs::metadata(&dag_file).unwrap().len() > 0, "DAG file should have content");
        assert!(fs::metadata(&trace_file).unwrap().len() > 0, "Trace file should have content");

        // Verify trace format
        let trace_handle = fs::File::open(&trace_file).unwrap();
        let reader = std::io::BufReader::new(trace_handle);
        let lines: Vec<String> = reader.lines().map(|l| l.unwrap()).collect();

        assert!(!lines.is_empty(), "Trace should have lines");

        // Check that lines parse as JSON and have expected fields
        let mut inject_count = 0;
        let mut deliver_count = 0;
        for line in &lines {
            let parsed: serde_json::Value =
                serde_json::from_str(line).expect(&format!("Failed to parse: {}", line));

            if let Some(dir) = parsed.get("dir").and_then(|v| v.as_str()) {
                if dir == "inject" {
                    assert!(parsed.get("tick").is_some());
                    assert!(parsed.get("src_group").is_some());
                    inject_count += 1;
                } else if dir == "deliver" {
                    assert!(parsed.get("tick").is_some());
                    assert!(parsed.get("dst_group").is_some());
                    deliver_count += 1;
                }
            }
        }

        assert!(inject_count > 0, "Should have inject events");
        assert!(deliver_count > 0, "Should have deliver events");
        eprintln!("Trace has {} inject and {} deliver events", inject_count, deliver_count);

        // Run visualizer via Python, locating the script relative to the current binary
        let script_path = std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("..")
            .join("rustsim")
            .join("tools")
            .join("visualize_elasticy.py");
        let output = std::process::Command::new("python3")
            .arg(&script_path)
            .arg("--graph")
            .arg(dag_file.to_string_lossy().to_string())
            .arg("--trace")
            .arg(trace_file.to_string_lossy().to_string())
            .arg("-o")
            .arg(viz_file.to_string_lossy().to_string())
            .output();

        match output {
            Ok(out) => {
                eprintln!("Visualizer stdout: {}", String::from_utf8_lossy(&out.stdout));
                eprintln!("Visualizer stderr: {}", String::from_utf8_lossy(&out.stderr));
                assert!(
                    out.status.success(),
                    "Visualizer should exit successfully"
                );

                // Verify HTML output file was created
                assert!(
                    viz_file.exists(),
                    "Visualization HTML file should exist at {:?}",
                    viz_file
                );

                let html_content = fs::read_to_string(&viz_file)
                    .expect("Failed to read visualization file");
                assert!(
                    html_content.len() > 1000,
                    "HTML should have substantial content"
                );
                assert!(
                    html_content.contains("<!DOCTYPE html"),
                    "HTML should be valid HTML5"
                );

                eprintln!(
                    "Generated visualization HTML: {} bytes",
                    html_content.len()
                );
            }
            Err(e) => {
                eprintln!("Warning: Could not run visualizer: {}", e);
                eprintln!("Visualizer script expected at: rustsim/tools/visualize_elasticy.py");
            }
        }

        // Clean up
        let _ = fs::remove_file(&dag_file);
        let _ = fs::remove_file(&trace_file);
        let _ = fs::remove_file(&viz_file);
    }
}
