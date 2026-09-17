import pandas as pd
import matplotlib.pyplot as plt
import numpy as np
import matplotlib.colors as mcolors
import seaborn as sns
import sys

# ------------------------
# Style defaults (self-contained)
# ------------------------
tab10_colors = sns.color_palette("tab20c")
colors = [
    mcolors.to_hex(tab10_colors[0]),  # static
    mcolors.to_hex(tab10_colors[4]),  # dynamic
    mcolors.to_hex(tab10_colors[1]),  # static2
    mcolors.to_hex(tab10_colors[3]),
]
edgecolor = "black"


def load_csv(filepath):
    """Load CSV file and return dataframe"""
    return pd.read_csv(filepath)


def create_bar_charts(
    qwen_static_path,
    qwen_static2_path,
    qwen_dynamic_path,
    mixtral_static_path,
    mixtral_static2_path,
    mixtral_dynamic_path,
    is_large,
):
    """Create three bar charts comparing two static baselines vs dynamic for Qwen and Mixtral"""

    # Font sizes matching fig11_change_scale.py
    uniform_fort = 38
    legend_font = uniform_fort
    xlabel_font = uniform_fort
    ylabel_font = uniform_fort

    # Load all CSV files
    qwen_static = load_csv(qwen_static_path)
    qwen_static2 = load_csv(qwen_static2_path)
    qwen_dynamic = load_csv(qwen_dynamic_path)
    mixtral_static = load_csv(mixtral_static_path)
    mixtral_static2 = load_csv(mixtral_static2_path)
    mixtral_dynamic = load_csv(mixtral_dynamic_path)

    # Extract values for each metric
    qwen_cycles = [
        qwen_static["cycles"].values[0],
        qwen_static2["cycles"].values[0],
        qwen_dynamic["cycles"].values[0],
    ]
    mixtral_cycles = [
        mixtral_static["cycles"].values[0],
        mixtral_static2["cycles"].values[0],
        mixtral_dynamic["cycles"].values[0],
    ]

    qwen_mem = [
        qwen_static["on_chip_mem_byte"].values[0],
        qwen_static2["on_chip_mem_byte"].values[0],
        qwen_dynamic["on_chip_mem_byte"].values[0],
    ]
    mixtral_mem = [
        mixtral_static["on_chip_mem_byte"].values[0],
        mixtral_static2["on_chip_mem_byte"].values[0],
        mixtral_dynamic["on_chip_mem_byte"].values[0],
    ]

    # Extract allocated_flops values
    qwen_alloc_flops = [
        qwen_static["allocated_flops"].values[0],
        qwen_static2["allocated_flops"].values[0],
        qwen_dynamic["allocated_flops"].values[0],
    ]
    mixtral_alloc_flops = [
        mixtral_static["allocated_flops"].values[0],
        mixtral_static2["allocated_flops"].values[0],
        mixtral_dynamic["allocated_flops"].values[0],
    ]

    # Create figure with 3 subplots with custom spacing
    fig, axes = plt.subplots(1, 3, figsize=(17, 4), gridspec_kw={"wspace": 0.47})

    # Axes spine thickness
    thickness = 2.5
    for ax in axes:
        for p in ["left", "right", "top", "bottom"]:
            ax.spines[p].set_linewidth(thickness)
            ax.spines[p].set_color("black")

    x = np.arange(2)  # Two models: Qwen and Mixtral
    width = 0.2  # Width of bars (reduced for three bars)

    # Chart 1: Speedup (normalized against static)
    ax1 = axes[0]
    qwen_speedup = [
        qwen_cycles[0] / qwen_cycles[0],
        qwen_cycles[0] / qwen_cycles[1],
        qwen_cycles[0] / qwen_cycles[2],
    ]
    mixtral_speedup = [
        mixtral_cycles[0] / mixtral_cycles[0],
        mixtral_cycles[0] / mixtral_cycles[1],
        mixtral_cycles[0] / mixtral_cycles[2],
    ]

    bars1_static = ax1.bar(
        x - width,
        [mixtral_speedup[0], qwen_speedup[0]],
        width,
        label="Static (Mem-matched)",
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[0],
    )
    bars1_static2 = ax1.bar(
        x,
        [mixtral_speedup[1], qwen_speedup[1]],
        width,
        label="Static (Perf-matched)",
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[2],
    )
    bars1_dynamic = ax1.bar(
        x + width,
        [mixtral_speedup[2], qwen_speedup[2]],
        width,
        label="Dynamic",
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[1],
    )

    # ax1.set_xlabel("Model", fontsize=xlabel_font, fontweight="bold")
    ax1.set_title("Speedup", fontsize=ylabel_font, pad=15)
    ax1.set_xticks(x)
    ax1.set_xticklabels(
        ["Mixtral", "Qwen"], fontsize=xlabel_font
    )  # , rotation=30, ha='right')
    ax1.set_ylim(0.8, 1.5)
    # Add custom y-ticks including 1.25
    ax1.set_yticks([1.0, 1.25, 1.5])
    ax1.tick_params(axis="y", labelsize=ylabel_font)
    ax1.tick_params(axis="x", labelsize=xlabel_font)

    # Add horizontal line at y=1.0
    ax1.axhline(y=1.0, color="gray", linestyle="-", linewidth=2, alpha=0.7, zorder=1)
    # Add horizontal line at y=1.25
    ax1.axhline(y=1.25, color="gray", linestyle="-", linewidth=2, alpha=0.7, zorder=1)

    ax1.grid(True, alpha=0.3, linestyle="-", linewidth=1.5, axis="y")

    # Add curved arrows from static to dynamic for each model
    for i, model_name in enumerate(["Mixtral", "Qwen"]):
        # Get static and dynamic speedup values
        static_speedup = mixtral_speedup[0] if i == 0 else qwen_speedup[0]
        dynamic_speedup = mixtral_speedup[2] if i == 0 else qwen_speedup[2]

        # Position of arrows
        x_static = i - width  # Position of static bar (center)
        x_dynamic = i + width - width / 2  # Center of dynamic bar

        # Add curved arrow from top of static bar to center of dynamic bar
        ax1.annotate(
            "",
            xy=(x_dynamic, dynamic_speedup),  # End point (center of dynamic bar)
            xytext=(x_static, static_speedup),  # Start point (static bar top)
            arrowprops=dict(
                arrowstyle="->",
                lw=4,
                color="black",
                connectionstyle="arc3,rad=-0.3",  # Creates curved arrow (negative = curve upwards)
                shrinkA=0,
                shrinkB=0,
                mutation_scale=35,  # Larger arrow head
            ),
            zorder=3,
        )

    # Chart 2: On-chip Memory
    ax2 = axes[1]
    bars2_static = ax2.bar(
        x - width,
        [mixtral_mem[0] / (1024 * 1024), qwen_mem[0] / (1024 * 1024)],
        width,
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[0],
    )
    bars2_static2 = ax2.bar(
        x,
        [mixtral_mem[1] / (1024 * 1024), qwen_mem[1] / (1024 * 1024)],
        width,
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[2],
    )
    bars2_dynamic = ax2.bar(
        x + width,
        [mixtral_mem[2] / (1024 * 1024), qwen_mem[2] / (1024 * 1024)],
        width,
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[1],
    )
    # ax2.set_xlabel("Model", fontsize=xlabel_font, fontweight="bold")
    ax2.set_title("On-chip Mem. (MB)", fontsize=ylabel_font, pad=15)
    ax2.set_yscale("log")
    ax2.set_xticks(x)
    ax2.set_xticklabels(
        ["Mixtral", "Qwen"], fontsize=xlabel_font
    )  # , rotation=30, ha='right')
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
    for i, model_name in enumerate(["Mixtral", "Qwen"]):
        # Get static and dynamic memory values
        # For both models, use static2 as the reference
        static_mem = (
            mixtral_mem[1] / (1024 * 1024) if i == 0 else qwen_mem[1] / (1024 * 1024)
        )
        dynamic_mem = (
            mixtral_mem[2] / (1024 * 1024) if i == 0 else qwen_mem[2] / (1024 * 1024)
        )

        # Calculate savings percentage
        savings_pct = ((static_mem - dynamic_mem) / static_mem) * 100

        # Position of arrow (x coordinate) - centered on dynamic bar
        x_pos = i + width

        # Add vertical arrow on top of dynamic bar
        ax2.annotate(
            "",
            xy=(x_pos, dynamic_mem),  # End point (dynamic bar top)
            xytext=(x_pos, static_mem),  # Start point (static bar height)
            arrowprops=dict(
                arrowstyle="->",
                lw=4,
                color="black",
                shrinkA=0,
                shrinkB=0,
                mutation_scale=25,  # Larger arrow heads
            ),
            zorder=3,
        )

        # Add text annotation showing percentage savings (no box)
        mid_y = (static_mem + dynamic_mem) / 2

        # Adjust position for Mixtral (i==0) vs Qwen (i==1)
        if i == 0:  # Mixtral - position at top of arrow
            text_x = x_pos
            text_y = static_mem * 1.3  # Position above the arrow
            ha_align = "center"
        else:  # Qwen - position to the right
            text_x = x_pos + 0.1
            text_y = mid_y
            ha_align = "left"

        ax2.text(
            text_x,
            text_y,
            f"{savings_pct:.0f}%",
            ha=ha_align,
            va="center",
            fontsize=ylabel_font,
            fontweight="bold",
            zorder=4,
        )

    # Chart 3: Allocated FLOPS
    ax3 = axes[2]
    bars3_static = ax3.bar(
        x - width,
        [mixtral_alloc_flops[0] / 1000, qwen_alloc_flops[0] / 1000],
        width,
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[0],
    )
    bars3_static2 = ax3.bar(
        x,
        [mixtral_alloc_flops[1] / 1000, qwen_alloc_flops[1] / 1000],
        width,
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[2],
    )
    bars3_dynamic = ax3.bar(
        x + width,
        [mixtral_alloc_flops[2] / 1000, qwen_alloc_flops[2] / 1000],
        width,
        alpha=0.8,
        zorder=2,
        linewidth=3.0,
        edgecolor=edgecolor,
        color=colors[1],
    )
    # ax3.set_xlabel("Model", fontsize=xlabel_font, fontweight="bold")
    ax3.set_title("Allocated Comp.\n(KFLOPs/cycle)", fontsize=ylabel_font, pad=15)
    ax3.set_xticks(x)
    ax3.set_xticklabels(
        ["Mixtral", "Qwen"], fontsize=xlabel_font
    )  # , rotation=30, ha='right')
    ax3.tick_params(axis="y", labelsize=ylabel_font)
    ax3.tick_params(axis="x", labelsize=xlabel_font)
    ax3.grid(True, alpha=0.3, linestyle="-", linewidth=1.5, axis="y")

    # Create single shared legend at the top center
    handles, labels = ax1.get_legend_handles_labels()
    fig.legend(
        handles,
        labels,
        loc="upper center",
        bbox_to_anchor=(0.5, 1.57),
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
    qwen_static_path = f"./end_to_end/20260110/static_{qwen_model_name}_tile8.csv"
    qwen_static2_path = f"./end_to_end/20260110/static_{qwen_model_name}_tile64.csv"
    qwen_dynamic_path = f"./end_to_end/20260110/dynamic_{qwen_model_name}.csv"
    mixtral_static_path = (
        f"./end_to_end/20260106/static_{mixtral_model_name}_tile16.csv"
    )
    mixtral_static2_path = (
        f"./end_to_end/20260106/static_{mixtral_model_name}_tile32.csv"
    )
    mixtral_dynamic_path = f"./end_to_end/20260106/dynamic_{mixtral_model_name}.csv"
    create_bar_charts(
        qwen_static_path,
        qwen_static2_path,
        qwen_dynamic_path,
        mixtral_static_path,
        mixtral_static2_path,
        mixtral_dynamic_path,
        is_large,
    )
