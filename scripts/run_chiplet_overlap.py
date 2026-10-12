#!/usr/bin/env python3
"""Run the native IO-PMU overlap demonstration and plot its measured trace."""
import argparse
import html
import json
import os
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
CASES = {
    "streaming": ("Independent kernel inputs", []),
    "dependent": ("Dependent kernels", ["--dependent"]),
    "one_slot": ("One weight slot", ["--slots", "1"]),
    "fast_memory": ("Fast local memory", ["--memory-gap", "1"]),
    "slow_compute": ("Slow compute / backpressure", ["--mac-gap", "19", "--memory-gap", "1"]),
}


def plot(report, destination, title, subtitle="IO → Meta → Meta → Meta → PMU • actual native store/replay • modeled DMA, link and compute timing"):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    from matplotlib.patches import Patch

    lanes = ["activation RX", "result TX", "weight DMA", "compute"]
    colors = plt.get_cmap("tab10")
    fig, axes = plt.subplots(2, 1, figsize=(15, 7.5), sharex=True)
    fig.patch.set_facecolor("#f5f7fa")
    for ax, key in zip(axes, ["serialized", "overlapped"]):
        run = report[key]
        for event in run["events"]:
            if event["lane"] not in lanes:
                continue
            lane = lanes.index(event["lane"])
            width = event["end"] - event["start"]
            ax.broken_barh([(event["start"], width)], (lane-0.29, .58),
                           facecolors=colors(event["job"] % 10), edgecolors="white", linewidth=.5)
            if width > report["serialized"]["cycles"] / 45:
                ax.text(event["start"] + width/2, lane, f'K{event["job"]+1}',
                        ha="center", va="center", fontsize=8, color="white", weight="bold")
        ax.set_yticks(range(len(lanes)), ["Activation link RX", "Result link TX", "Local weights → IO PMU", "Compute"])
        ax.set_ylim(3.6, -.65)
        ax.set_title(f'{key.capitalize()} · {run["cycles"]:,} cycles', loc="left", fontsize=13, weight="bold")
        ax.axvline(run["cycles"], color="#24354b", linewidth=1, linestyle=":")
        ax.grid(axis="x", alpha=.15)
        ax.set_axisbelow(True)
        ax.spines[["top", "right", "left"]].set_visible(False)
    axes[-1].set_xlabel("Simulation cycle (shared scale)")
    axes[-1].set_xlim(0, report["serialized"]["cycles"]*1.02)
    handles = [Patch(color=colors(i % 10), label=f"Kernel {i+1}") for i in range(report["params"]["jobs"])]
    fig.legend(handles=handles, loc="lower center", ncol=min(8, len(handles)), frameon=False)
    fig.suptitle(f'{title}  |  {report["speedup"]:.2f}× speedup', x=.02, ha="left", fontsize=20, weight="bold")
    fig.text(.02, .92, subtitle, fontsize=10, color="#44516a")
    fig.text(.02, .07, "Bars show occupied intervals, including transfer gaps and compute stalls. Colors identify kernel weight/input sets.", fontsize=9, color="#44516a")
    fig.tight_layout(rect=(0, .10, 1, .90), h_pad=2)
    fig.savefig(destination, dpi=150, facecolor=fig.get_facecolor())
    plt.close(fig)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, help="Use an already-built chiplet_overlap executable")
    parser.add_argument("--output-dir", type=Path, default=ROOT / "examples/chiplet_overlap/out")
    parser.add_argument("--no-plots", action="store_true", help="Generate JSON only; no matplotlib required")
    args = parser.parse_args()
    if not args.no_plots:
        try:
            import matplotlib  # noqa: F401
        except ImportError:
            parser.error("install matplotlib to plot traces, or pass --no-plots")
    binary = args.binary
    if binary is None:
        cargo = shutil.which("cargo")
        if not cargo:
            parser.error("cargo is required unless --binary is supplied")
        manifest = ROOT / "hwsim/Cargo.toml"
        subprocess.run([cargo, "build", "--manifest-path", str(manifest), "--example", "chiplet_overlap"], check=True)
        metadata = json.loads(subprocess.check_output([cargo, "metadata", "--manifest-path", str(manifest),
                                                       "--no-deps", "--format-version", "1"], text=True))
        binary = Path(metadata["target_directory"]) / "debug/examples/chiplet_overlap"
        if os.name == "nt":
            binary = binary.with_suffix(".exe")
    binary = binary.resolve()
    out = args.output_dir.resolve()
    out.mkdir(parents=True, exist_ok=True)
    reports = {}
    for name, (title, flags) in CASES.items():
        destination = out / f"{name}.json"
        subprocess.run([str(binary), *flags, "--output", str(destination)], check=True)
        report = json.loads(destination.read_text())
        reports[name] = report
        if not args.no_plots:
            plot(report, out / f"{name}.png", title)
    # Mechanism checks: two slots enable cross-kernel prefetch; dependencies
    # prohibit computing a successor before its predecessor has been delivered.
    assert reports["streaming"]["overlapped"]["triple_overlap_cycles"] > 0
    assert reports["dependent"]["overlapped"]["weight_compute_overlap_cycles"] > 0
    assert reports["dependent"]["overlapped"]["triple_overlap_cycles"] == 0
    assert reports["one_slot"]["overlapped"]["weight_compute_overlap_cycles"] == 0
    rows = "".join(
        f'<tr><td>{html.escape(CASES[name][0])}</td><td>{r["serialized"]["cycles"]:,}</td>'
        f'<td>{r["overlapped"]["cycles"]:,}</td><td>{r["speedup"]:.2f}×</td>'
        f'<td>{r["overlapped"]["weight_compute_overlap_cycles"]:,}</td>'
        f'<td><a href="{name}.json">Trace</a></td></tr>' for name, r in reports.items())
    figures = "" if args.no_plots else "".join(
        f'<h2>{html.escape(title)}</h2><img src="{name}.png" alt="{html.escape(title)} timeline">'
        for name, (title, _) in CASES.items())
    (out / "index.html").write_text('''<!doctype html><html lang="en"><meta charset="utf-8">
<title>Chiplet overlap demonstration</title><style>
body{font:17px/1.5 system-ui;margin:40px auto;max-width:1400px;padding:0 24px;color:#24354b;background:#f5f7fa}
h1{font-size:38px}table{border-collapse:collapse;width:100%;background:white}td,th{padding:12px;text-align:left;border-bottom:1px solid #dde2e8}
img{width:100%;height:auto}code{background:#e5eaf0;padding:2px 6px}a{color:#125cbb}p{max-width:1000px}
</style><h1>Prefetch the next kernel while this one runs</h1>
<p><strong>IO → Meta → Meta → Meta → PMU.</strong> Reserve two weight slots. Fill the next slot while compute replays the current one. Start compute only when its complete activation vector and PMU token are ready; release its slot after compute finishes.</p>
<p>All results and every replayed weight are checked. This uses the repository's native IO-PMU group and its real store/replay path. The external DMA responses, half-duplex chiplet link, MAC timing, and admission policy are demonstration models, not a full RTL or placed-fabric benchmark.</p>
<table><tr><th>Case</th><th>Serialized cycles</th><th>Overlapped cycles</th><th>Speedup</th><th>Weight/compute overlap cycles</th><th>Data</th></tr>'''
        + rows + '''</table><p><code>T ≈ max(t_comm, t_compute, t_mem)</code> is a steady-state target for independent work with sufficient buffering. Startup, drain, PMU replay, a shared link, and true data dependencies add constraints. The dependent case derives each activation from the preceding result and waits for its delivery. It still overlaps weight prefetch with compute, but cannot overlap all three resources.</p>
<p>Weight admission and activation lookahead are bounded by the slot count. A result backlog also bounds compute admission. The native PMU's backing store is behavioral; these bounds are enforced by this demonstration controller. No physical-link connection table is changed.</p>'''
        + figures + "</html>", encoding="utf-8")
    print(f"Report: {out / 'index.html'}")


if __name__ == "__main__":
    main()
