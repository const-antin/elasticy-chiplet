#[path = "../../runtime/src/fabric_bandwidth.rs"]
mod fabric_bandwidth;
use fabric_bandwidth::Budget;
fn requests(which: usize, cycle: u32) -> u32 {
    match which {
        2 => {
            if cycle < 10 {
                1
            } else if cycle < 16 {
                0
            } else if cycle % 3 == 0 {
                15
            } else {
                5
            }
        }
        4 => {
            if cycle % 2 == 0 {
                5
            } else {
                10
            }
        }
        5 => {
            if cycle < 3 {
                0
            } else if cycle < 7 {
                8
            } else if cycle % 7 < 4 {
                15
            } else {
                2
            }
        }
        6 => 1,
        7 => 3,
        _ => 15,
    }
}
fn main() {
    let mut budgets: Vec<_> = [
        (1, 4, false),
        (2, 1, false),
        (1, 3, false),
        (0, 2, false),
        (0, 7, true),
        (2, 5, false),
        (16, 125, false),
        (16, 125, false),
        (16, 125, false),
    ]
    .into_iter()
    .map(|(c, p, b)| Budget::new(4, c, p, b))
    .collect();
    for cycle in 0..1001 {
        for (b, budget) in budgets.iter_mut().enumerate() {
            let wants = requests(b, cycle);
            let accepts = if b >= 6 { 15 } else if b == 2 {
                if cycle >= 12 {
                    15
                } else {
                    0
                }
            } else if cycle % 11 < 4 {
                0
            } else if cycle % 3 == 0 {
                5
            } else {
                15
            };
            let ready: u32 = (0..4)
                .map(|p| if budget.available(p) { 1 << p } else { 0 })
                .sum();
            let used = wants & accepts & ready;
            println!("BUDGET {cycle} {b} {ready} {used}");
            budget.advance(
                &(0..4).map(|p| wants & (1 << p) != 0).collect::<Vec<_>>(),
                &(0..4).map(|p| used & (1 << p) != 0).collect::<Vec<_>>(),
            );
        }
    }
}
