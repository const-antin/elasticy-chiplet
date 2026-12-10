import matplotlib.pyplot as plt
import matplotlib.cm as cm
from matplotlib.ticker import FuncFormatter
import argparse

def plot_node_start_end_times(node_times, title_prefix):
    colors = cm.rainbow([i / len(node_times) for i in range(len(node_times))])  # Generate a list of colors
    fig, ax = plt.subplots(figsize=(10, 6))  # Create a figure and axis

    for i, (node, start, end) in enumerate(node_times):
        ax.plot([start, end], [node, node], linestyle='-', linewidth=2, color=colors[i], marker='o', label=f'Node {node}')

    ax.set_xlabel('Time')
    ax.set_ylabel('Node')
    ax.set_title(f'{title_prefix} Node Start and End Times')
    ax.xaxis.set_major_formatter(FuncFormatter(lambda x, _: f'{int(x):,}'))  # Add commas to y-axis labels
    ax.set_yticks(range(len(node_times)))
    ax.yaxis.set_major_formatter(FuncFormatter(lambda y, _: f'{int(y)}'))  # Ensure y-axis labels are integers
    ax.legend(loc='upper right', bbox_to_anchor=(1.15, 1))  # Place the legend outside the plot
    plt.tight_layout()  # Adjust layout to prevent clipping
    plt.savefig('evaluation_results/pmu_node_start_end_times.png')  # Save the figure
    plt.show()

def read_node_times(filepath):
    node_times = []
    with open(filepath, 'r') as file:
        for line in file:
            if line.strip() and not line.startswith('//'):  # Skip empty lines and comments
                parts = line.split(',')
                node = int(parts[0].strip())
                start = int(parts[1].strip())
                end = int(parts[2].strip())
                node_times.append((node, start, end))
    return node_times

# Example data: list of tuples (node index, start time, end time)

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description='Plot node start and end times.')
    parser.add_argument('title_prefix', type=str, help='Prefix for the plot title')
    # parser.add_argument('filepath', type=str, help='Path to the node start and end times file')
    args = parser.parse_args()
    filepath = 'evaluation_results/pmu_node_start_and_end_times.txt'

    node_times = read_node_times(filepath)
    plot_node_start_end_times(node_times, args.title_prefix)