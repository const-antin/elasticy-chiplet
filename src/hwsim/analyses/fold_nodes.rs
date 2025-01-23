use std::collections::HashMap;
use plotters::prelude::*;

pub fn node_usage_graph(node_timing : HashMap<usize, (u64, u64)>, filename : &str) {
    let mut output = String::new();

    // Iterate through the HashMap and format each entry
    for (node_id, (start_time, end_time)) in node_timing {
        output.push_str(&format!("{}, {}, {}\n", node_id, start_time, end_time));
    }

    std::fs::write(filename, output).unwrap();

    // // Extract, sort, and collect the data
    // let mut sorted_data: Vec<(usize, (u64, u64))> = node_timing.iter()
    //     .map(|(&id, &value)| (id, value))  // Clone key-value pairs
    //     .collect();
    // sorted_data.sort_by_key(|&(id, _)| id);

    // // Plotting with plotters
    // let root = BitMapBackend::new(filename, (800, 600)).into_drawing_area();
    // root.fill(&WHITE).unwrap();

    // // Get the maximum end time for setting x-axis range
    // let max_time = sorted_data.iter().map(|&(_, (_, end))| end).max().unwrap_or(0);
    // let (start_time, end_time) = (0, max_time + 10);

    // let mut chart = ChartBuilder::on(&root)
    //     .caption("Node Start and End Times", ("sans-serif", 30))
    //     .x_label_area_size(40)
    //     .y_label_area_size(40)
    //     .build_cartesian_2d(start_time..end_time, 0..sorted_data.len()).unwrap();

    // chart.configure_mesh()
    //     .x_desc("Time")
    //     .y_desc("Node ID")
    //     .draw().unwrap();

    // // Draw the timeline for each node
    // for (idx, &(id, (start, end))) in sorted_data.iter().enumerate() {
    //     chart.draw_series(vec![
    //         Rectangle::new(
    //             [(start, idx), (end, idx + 1)],
    //             BLUE.filled(),
    //         ),
    //     ]).unwrap();
    // }

    // root.present().unwrap();
}