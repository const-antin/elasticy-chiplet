import pandas as pd
import matplotlib.pyplot as plt
import numpy as np
import matplotlib.colors as mcolors
import seaborn as sns
import sys

# ------------------------
# Style defaults (self-contained)
# ------------------------
tab10_colors = sns.color_palette("tab10")
colors = [
    mcolors.to_hex(tab10_colors[0]),
    mcolors.to_hex(tab10_colors[1]),
    mcolors.to_hex(tab10_colors[2]),
]
edgecolor = "black"


def load_csv(filepath):
    """Load CSV file and return dataframe"""
    return pd.read_csv(filepath)


def create_bar_charts(
    qwen_static_path, qwen_dynamic_path, mixtral_static_path, mixtral_dynamic_path
):
    """Create three bar charts comparing static vs dynamic for Qwen and Mixtral"""

    # Font sizes matching fig11_change_scale.py
    legend_font = 36 + 12
    xlabel_font = 40 + 12
    ylabel_font = 42 + 12

    # Load all CSV files
    qwen_static = load_csv(qwen_static_path)
    qwen_dynamic = load_csv(qwen_dynamic_path)
    mixtral_static = load_csv(mixtral_static_path)
    mixtral_dynamic = load_csv(mixtral_dynamic_path)

    # Extract values for each metric
    qwen_cycles = [qwen_static["cycles"].values[0], qwen_dynamic["cycles"].values[0]]
    mixtral_cycles = [
        mixtral_static["cycles"].values[0],
        mixtral_dynamic["cycles"].values[0],
    ]

    qwen_mem = [
        qwen_static["on_chip_mem_byte"].values[0],
        qwen_dynamic["on_chip_mem_byte"].values[0],
    ]
    mixtral_mem = [
        mixtral_static["on_chip_mem_byte"].values[0],
        mixtral_dynamic["on_chip_mem_byte"].values[0],
    ]

    # Calculate flops utilization: (flops/cycles)/allocated_flops
    qwen_util = [
        (qwen_static["flops"].values[0] / qwen_static["cycles"].values[0])
        / qwen_static["allocated_flops"].values[0]
        * 100,
        (qwen_dynamic["flops"].values[0] / qwen_dynamic["cycles"].values[0])
        / qwen_dynamic["allocated_flops"].values[0]
        * 100,
    ]
    mixtral_util = [
        (mixtral_static["flops"].values[0] / mixtral_static["cycles"].values[0])
        / mixtral_static["allocated_flops"].values[0]
        * 100,
        (mixtral_dynamic["flops"].values[0] / mixtral_dynamic["cycles"].values[0])
        / mixtral_dynamic["allocated_flops"].values[0]
        * 100,
    ]

    # Create figure with 3 subplots
    fig, axes = plt.subplots(1, 3, figsize=(26, 7))

    # Axes spine thickness
    thickness = 2.5
    for ax in axes:
        for p in ["left", "right", "top", "bottom"]:
            ax.spines[p].set_linewidth(thickness)
            ax.spines[p].set_color("black")

    x = np.arange(2)  # Two models: Qwen and Mixtral
    width = 0.35  # Width of bars

    # Chart 1: Speedup (normalized against static)
    ax1 = axes[0]
    qwen_speedup = [qwen_cycles[0] / qwen_cycles[0], qwen_cycles[0] / qwen_cycles[1]]
    mixtral_speedup = [
        mixtral_cycles[0] / mixtral_cycles[0],
        mixtral_cycles[0] / mixtral_cycles[1],
    ]

    bars1_static = ax1.bar(
        x - width / 2,
        [qwen_speedup[0], mixtral_speedup[0]],
        width,
        label="Static",
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[0],
    )
    bars1_dynamic = ax1.bar(
        x + width / 2,
        [qwen_speedup[1], mixtral_speedup[1]],
        width,
        label="Dynamic",
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[1],
    )

    ax1.set_xlabel("Model", fontsize=xlabel_font, fontweight="bold")
    ax1.set_ylabel("Speedup", fontsize=ylabel_font)
    ax1.set_xticks(x)
    ax1.set_xticklabels(["Qwen", "Mixtral"], fontsize=xlabel_font)
    ax1.set_ylim(0.8, 2.0)
    ax1.tick_params(axis="y", labelsize=ylabel_font)
    ax1.tick_params(axis="x", labelsize=xlabel_font)

    # Add horizontal line at y=1.0
    ax1.axhline(y=1.0, color="gray", linestyle="-", linewidth=2, alpha=0.7, zorder=1)

    ax1.grid(True, alpha=0.3, linestyle="-", linewidth=1.5, axis="y")

    # Chart 2: On-chip Memory
    ax2 = axes[1]
    bars2_static = ax2.bar(
        x - width / 2,
        [qwen_mem[0] / (1024 * 1024), mixtral_mem[0] / (1024 * 1024)],
        width,
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[0],
    )
    bars2_dynamic = ax2.bar(
        x + width / 2,
        [qwen_mem[1] / (1024 * 1024), mixtral_mem[1] / (1024 * 1024)],
        width,
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[1],
    )
    ax2.set_xlabel("Model", fontsize=xlabel_font, fontweight="bold")
    ax2.set_ylabel("On-chip Mem. (MB)", fontsize=ylabel_font)
    ax2.set_yscale("log")
    # ax2.set_title("On-chip Memory Usage Comparison", fontsize=xlabel_font)
    ax2.set_xticks(x)
    ax2.set_xticklabels(["Qwen", "Mixtral"], fontsize=xlabel_font)
    ax2.tick_params(axis="y", labelsize=ylabel_font)
    ax2.tick_params(axis="x", labelsize=xlabel_font)
    ax2.grid(True, alpha=0.3, linestyle="-", linewidth=1.5, axis="y")

    # Chart 3: FLOPS Utilization
    ax3 = axes[2]
    bars3_static = ax3.bar(
        x - width / 2,
        [qwen_util[0], mixtral_util[0]],
        width,
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[0],
    )
    bars3_dynamic = ax3.bar(
        x + width / 2,
        [qwen_util[1], mixtral_util[1]],
        width,
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[1],
    )
    ax3.set_xlabel("Model", fontsize=xlabel_font, fontweight="bold")
    ax3.set_ylabel("Comp. Util.(%)", fontsize=ylabel_font)
    # ax3.set_title(
    #     "FLOPS Utilization: (flops/cycles)/allocated_flops", fontsize=xlabel_font
    # )
    ax3.set_xticks(x)
    ax3.set_xticklabels(["Qwen", "Mixtral"], fontsize=xlabel_font)
    ax3.tick_params(axis="y", labelsize=ylabel_font)
    ax3.tick_params(axis="x", labelsize=xlabel_font)
    ax3.grid(True, alpha=0.3, linestyle="-", linewidth=1.5, axis="y")

    # Create single shared legend at the top center
    handles, labels = ax1.get_legend_handles_labels()
    fig.legend(
        handles,
        labels,
        loc="upper center",
        bbox_to_anchor=(0.5, 1.02),
        ncol=2,
        fontsize=legend_font,
        frameon=False,
    )

    plt.tight_layout()
    plt.savefig("./end_to_end/model_comparison.png", dpi=300, bbox_inches="tight")
    print("Saved chart to model_comparison.png")
    # plt.show()


if __name__ == "__main__":

    qwen_model_name = "SmallerQwen30B"
    mixtral_model_name = "SmallerMixtral8x7B"
    qwen_static_path = f"./end_to_end/static_{qwen_model_name}.csv"
    qwen_dynamic_path = f"./end_to_end/dynamic_{qwen_model_name}.csv"
    mixtral_static_path = f"./end_to_end/static_{mixtral_model_name}.csv"
    mixtral_dynamic_path = f"./end_to_end/dynamic_{mixtral_model_name}.csv"
    create_bar_charts(
        qwen_static_path, qwen_dynamic_path, mixtral_static_path, mixtral_dynamic_path
    )
