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
    qwen_static_path,
    qwen_dynamic_path,
    mixtral_static_path,
    mixtral_dynamic_path,
    is_large,
):
    """Create three bar charts comparing static vs dynamic for Qwen and Mixtral"""

    # Font sizes matching fig11_change_scale.py
    uniform_fort = 36
    legend_font = uniform_fort
    xlabel_font = uniform_fort
    ylabel_font = uniform_fort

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

    # Extract allocated_flops values
    qwen_alloc_flops = [
        qwen_static["allocated_flops"].values[0],
        qwen_dynamic["allocated_flops"].values[0],
    ]
    mixtral_alloc_flops = [
        mixtral_static["allocated_flops"].values[0],
        mixtral_dynamic["allocated_flops"].values[0],
    ]

    # Create figure with 3 subplots with custom spacing
    fig, axes = plt.subplots(1, 3, figsize=(18, 5), gridspec_kw={"wspace": 0.75})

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

    # ax1.set_xlabel("Model", fontsize=xlabel_font, fontweight="bold")
    ax1.set_ylabel("Speedup", fontsize=ylabel_font)
    ax1.set_xticks(x)
    ax1.set_xticklabels(["Qwen", "Mixtral"], fontsize=xlabel_font)
    ax1.set_ylim(0.8, 1.5)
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
    # ax2.set_xlabel("Model", fontsize=xlabel_font, fontweight="bold")
    ax2.set_ylabel("On-chip\nMemory (MB)", fontsize=ylabel_font)
    ax2.set_yscale("log")
    # ax2.set_title("On-chip Memory Usage Comparison", fontsize=xlabel_font)
    ax2.set_xticks(x)
    ax2.set_xticklabels(["Qwen", "Mixtral"], fontsize=xlabel_font)
    ax2.tick_params(axis="y", which="both", labelsize=ylabel_font)
    ax2.tick_params(axis="x", labelsize=xlabel_font)

    # Custom formatter to show plain numbers instead of scientific notation
    from matplotlib.ticker import FixedLocator, FuncFormatter

    # ax2.yaxis.set_major_locator(LogLocator(base=10, numticks=15))
    # ax2.yaxis.set_major_formatter(FuncFormatter(lambda y, _: f"{int(y)}"))
    # Force the exact ticks you want
    ax2.yaxis.set_major_locator(FixedLocator([100, 60, 40, 30]))

    # Format as plain integers (no ×10^n)
    ax2.yaxis.set_major_formatter(FuncFormatter(lambda y, _: f"{int(y)}"))

    # Fix log scale tick label sizes
    for label in ax2.yaxis.get_ticklabels():
        label.set_fontsize(ylabel_font)

    ax2.grid(True, alpha=0.3, linestyle="-", linewidth=1.5, axis="y")

    # Add arrows showing memory savings for each model
    for i, model_name in enumerate(["Qwen", "Mixtral"]):
        # Get static and dynamic memory values
        static_mem = (
            qwen_mem[0] / (1024 * 1024) if i == 0 else mixtral_mem[0] / (1024 * 1024)
        )
        dynamic_mem = (
            qwen_mem[1] / (1024 * 1024) if i == 0 else mixtral_mem[1] / (1024 * 1024)
        )

        # Calculate savings percentage
        savings_pct = ((static_mem - dynamic_mem) / static_mem) * 100

        # Position of arrow (x coordinate) - centered on dynamic bar
        x_pos = i + width / 2

        # Add vertical arrow on top of dynamic bar
        ax2.annotate(
            "",
            xy=(x_pos, dynamic_mem),  # End point (dynamic bar top)
            xytext=(x_pos, static_mem),  # Start point (static bar height)
            arrowprops=dict(
                arrowstyle="<->",
                lw=3,
                color="black",
                shrinkA=0,
                shrinkB=0,
                mutation_scale=30,  # Larger arrow heads
            ),
            zorder=3,
        )

        # Add text annotation showing percentage savings (no box)
        mid_y = (static_mem + dynamic_mem) / 2

        # Adjust position for Mixtral (i==1) - move up and left
        if i == 1:  # Mixtral
            text_x = x_pos + 0.25  # Move left
            text_y = mid_y * 1.25  # Move up
        else:  # Qwen
            text_x = x_pos + 0.1
            text_y = mid_y

        ax2.text(
            text_x,
            text_y,
            f"{savings_pct:.0f}%",
            ha="left" if i == 0 else "right",
            va="center",
            fontsize=ylabel_font - 8,
            fontweight="bold",
            zorder=4,
        )

    # Chart 3: Allocated FLOPS
    ax3 = axes[2]
    bars3_static = ax3.bar(
        x - width / 2,
        [qwen_alloc_flops[0] / 1000, mixtral_alloc_flops[0] / 1000],
        width,
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[0],
    )
    bars3_dynamic = ax3.bar(
        x + width / 2,
        [qwen_alloc_flops[1] / 1000, mixtral_alloc_flops[1] / 1000],
        width,
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[1],
    )
    # ax3.set_xlabel("Model", fontsize=xlabel_font, fontweight="bold")
    ax3.set_ylabel("Allocated Comp.\n(KFLOPs/cycle)", fontsize=ylabel_font)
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
        bbox_to_anchor=(0.5, 1.12),
        ncol=2,
        fontsize=legend_font,
        frameon=False,
    )

    plt.tight_layout()
    postfix = "_small" if not is_large else ""
    plt.savefig(
        f"./end_to_end/model_comparison{postfix}.pdf", dpi=300, bbox_inches="tight"
    )
    print(f"Saved chart to model_comparison{postfix}.pdf")
    # plt.show()


if __name__ == "__main__":

    # qwen_model_name = "SmallerQwen30B"
    # mixtral_model_name = "SmallerMixtral8x7B"
    qwen_model_name = "Qwen30B"
    mixtral_model_name = "Mixtral8x7B"
    is_large = True
    qwen_static_path = f"./end_to_end/static_{qwen_model_name}.csv"
    qwen_dynamic_path = f"./end_to_end/dynamic_{qwen_model_name}.csv"
    mixtral_static_path = f"./end_to_end/static_{mixtral_model_name}.csv"
    mixtral_dynamic_path = f"./end_to_end/dynamic_{mixtral_model_name}.csv"
    create_bar_charts(
        qwen_static_path,
        qwen_dynamic_path,
        mixtral_static_path,
        mixtral_dynamic_path,
        is_large,
    )
