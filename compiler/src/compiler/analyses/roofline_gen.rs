/// Tools to generate a roofline plot.

fn gen_roofline(
    max_flops_per_cycle: f64,
    throughput_per_cycle: f64,
    accelerator_flops_per_cycle: f64,
    accelerator_flops_per_byte: f64,
    accelerator_name: &str,
) -> String {
    // Dimensions of the graph
    let x_max = 350.0;
    let x_min = 50.0;
    let y_max = 350.0;
    let y_min = 50.0;

    let x_len = x_max - x_min;
    let y_len = y_max - y_min;
    
    // Point in value space where line slope changes 
    let intersect_x = max_flops_per_cycle / throughput_per_cycle;
    let intersect_y = max_flops_per_cycle;

    let initial_max_x = (intersect_x * 1.2).ceil();
    let max_x = if initial_max_x > accelerator_flops_per_byte * 1.2 { initial_max_x } else { (accelerator_flops_per_byte * 1.2).ceil() };

    let to_coordinate_space= |x: f64, y: f64|  {
        let x = (x.log10() / max_x.log10()) * x_len + x_min;
        let y = y_max - (y.log10() / max_flops_per_cycle.log10()) * y_len;

        (x, y)
    };

    let ticks = (1..7).map(|i| i as f64).map(|i| {
        let x = 10f64.powf(i / 6f64 * max_x.log10());
        let y = 10f64.powf(i / 6f64 * max_flops_per_cycle.log10());
        (x, y)
    }).collect::<Vec<(f64, f64)>>();

    let xtick_1 = format!("{:.2}", ticks[0].0);
    let xtick_2 = format!("{:.2}", ticks[1].0);
    let xtick_3 = format!("{:.2}", ticks[2].0);
    let xtick_4 = format!("{:.2}", ticks[3].0);
    let xtick_5 = format!("{:.2}", ticks[4].0);
    let xtick_6 = format!("{:.2}", ticks[5].0);

    let ytick_1 = format!("{:.2}", ticks[0].1);
    let ytick_2 = format!("{:.2}", ticks[1].1);
    let ytick_3 = format!("{:.2}", ticks[2].1);
    let ytick_4 = format!("{:.2}", ticks[3].1);
    let ytick_5 = format!("{:.2}", ticks[4].1);
    let ytick_6 = format!("{:.2}", ticks[5].1);
    
    let (intersect_x, intersect_y) = to_coordinate_space(intersect_x, intersect_y);

    // Accelerator point
    let (acc_x, acc_y) = to_coordinate_space(accelerator_flops_per_byte, accelerator_flops_per_cycle);

    let label_x = acc_x + 6.0;
    let label_y = acc_y + 4.0;

    // Increasing Line
    let (incr_x0, incr_x1) = (x_min, intersect_x);
    let (incr_y0, incr_y1) = (intersect_y, y_max);

    // Flat Line
    let (end_x, end_y) = to_coordinate_space(max_x, max_flops_per_cycle);

    format!(r#"
        <svg width="450" height="400" xmlns="http://www.w3.org/2000/svg">
            <!-- X-Axis -->
            <line x1="20" y1="350" x2="370" y2="350" stroke="black" stroke-width="2" />
            
            <!-- Y-Axis -->
            <line x1="50" y1="20" x2="50" y2="370" stroke="black" stroke-width="2" />

            <!-- X-Axis Label -->
            <text x="330" y="390" font-family="Arial" font-size="14">Flops/Byte</text>

            <!-- Y-Axis Label -->
            <text x="60" y="30" font-family="Arial" font-size="14">Flops/Cycle</text>
            
            <!-- X-Axis-Ticks -->
            <line x1="100" y1="345" x2="100" y2="355" stroke="black" />
            <line x1="150" y1="345" x2="150" y2="355" stroke="black" />
            <line x1="200" y1="345" x2="200" y2="355" stroke="black" />
            <line x1="250" y1="345" x2="250" y2="355" stroke="black" />
            <line x1="300" y1="345" x2="300" y2="355" stroke="black" />
            <line x1="350" y1="345" x2="350" y2="355" stroke="black" />

            <!-- Y-Axis-Ticks -->
            <line x1="45" y1="300" x2="55" y2="300" stroke="black" />
            <line x1="45" y1="250" x2="55" y2="250" stroke="black" />
            <line x1="45" y1="200" x2="55" y2="200" stroke="black" />
            <line x1="45" y1="150" x2="55" y2="150" stroke="black" />
            <line x1="45" y1="100" x2="55" y2="100" stroke="black" />
            <line x1="45" y1=" 50" x2="55" y2=" 50" stroke="black" />

            <!-- X-Axis-Label (Ticks) -->
            <text x="95" y="370" font-family="Arial" font-size="12">{xtick_1}</text>
            <text x="145" y="370" font-family="Arial" font-size="12">{xtick_2}</text>
            <text x="195" y="370" font-family="Arial" font-size="12">{xtick_3}</text>
            <text x="245" y="370" font-family="Arial" font-size="12">{xtick_4}</text>
            <text x="295" y="370" font-family="Arial" font-size="12">{xtick_5}</text>
            <text x="345" y="370" font-family="Arial" font-size="12">{xtick_6}</text>

            <!-- Y-Axis-Label (Ticks) -->
            <text x="5" y="305" font-family="Arial" font-size="12">{ytick_1}</text>
            <text x="5" y="255" font-family="Arial" font-size="12">{ytick_2}</text>
            <text x="5" y="205" font-family="Arial" font-size="12">{ytick_3}</text>
            <text x="5" y="155" font-family="Arial" font-size="12">{ytick_4}</text>
            <text x="5" y="105" font-family="Arial" font-size="12">{ytick_5}</text>
            <text x="5" y="55" font-family="Arial" font-size="12">{ytick_6}</text>

            <!-- Graph -->
            <!-- Linear Increase -->
            <line x1="{incr_x1}" y1="{incr_y0}" x2="{incr_x0}" y2="{incr_y1}" stroke="blue" stroke-width="2" />

            <!-- Constant Line -->
            <line x1="{intersect_x}" y1="{intersect_y}" x2="{end_x}" y2="{end_y}" stroke="blue" stroke-width="2" />

            <!-- Points -->            
            <!-- Accelerator -->
            <circle cx="{acc_x}" cy="{acc_y}" r="3" fill="red" />
            <text x="{label_x}" y="{label_y}" font-family="Arial" font-size="12">{accelerator_name}</text>
        </svg>
"#).to_string()
}

pub fn write_roofline(
    max_flops_per_cycle: f64,
    throughput_per_cycle: f64,
    accelerator_flops_per_cycle: f64,
    accelerator_flops_per_byte: f64,
    accelerator_name: &str,
    file_name: &str,
) {
    let roofline = gen_roofline(
        max_flops_per_cycle,
        throughput_per_cycle,
        accelerator_flops_per_cycle,
        accelerator_flops_per_byte,
        accelerator_name,
    );
    // write roofline to file
    std::fs::write(file_name, roofline).expect("Unable to write file");
}

#[test]
fn roofline_test() {
    write_roofline(
        120.0,
        1.2,
        10.0,
        200.0,
        "My Accelerator",
        "roofline.svg"
    );
}