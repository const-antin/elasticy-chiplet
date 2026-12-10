import sys
import matplotlib.pyplot as plt
import matplotlib.cm as cm
from matplotlib.ticker import FuncFormatter

# Algorithm idea: 
# Sort them by end time
# Assign tasks that have the earliest end time that do not overlap with previously executing tasks

# I also probably want to figure out the additional time necessary if we don't have enough pcus
# Probably should iterate through number of PCUs and compute time to execute
# While doing this, track when I no longer slow down due to lack of resources

# What i can't quite tell here is what dependencies there are between tasks in the given start and end times
# Is this the optimal case where each pcu is executing a different pipeline? 
# In other words, is the start time of each node given actually the earliest possible start time?

def graph(results):
    print(results)
    colors = cm.rainbow([i / len(results) for i in range(len(results))])  # Generate a list of colors
    for i, result in enumerate(results):
        x = [r[0] for r in result[1]]
        y = [r[1] for r in result[1]]
        plt.plot(x, y, linestyle='dotted', linewidth=2, color=colors[i], label=f'Reconfigure Time: {result[0]}')

    plt.xlabel('Number of PMUs')
    plt.ylabel('End Time')
    plt.title('End Time vs. Number of PMUs')
    plt.xticks(list(r[0] for r in results[0][1]))
    plt.ticklabel_format(style='plain', axis='y')
    plt.gca().yaxis.set_major_formatter(FuncFormatter(lambda x, _: f'{int(x):,}'))  # Add commas to y-axis labels
    plt.legend()
    plt.tight_layout()
    plt.savefig('evaluation_results/end_time_vs_pmus.png')
    # plt.show()
    return

def find_num_pcus(l):
    results = []
    for computation in range(1, len(l) + 1):
    #for computation in range(5, 6):
        node_start_end = []
        executing_nodes = []
        current_time = 0
        free_queue = list(range(1, computation + 1))
        pcus = []
        for index, el in enumerate(l):
            
            # If there are enough pcus, use one immediately
            if len(executing_nodes) < computation:
                start_time = max(current_time, el[0])
            # Otherwise, "wait" (jump forward) to the earliest end time
            else:
                earliest_end_time = min(node[1][1] for node in executing_nodes)
                current_time = max(earliest_end_time, el[0])
                start_time = current_time

            # Remove nodes that have finished executing
            finished_nodes = [node for node in executing_nodes if node[1][1] <= current_time]
            executing_nodes = [node for node in executing_nodes if node[1][1] > current_time]
            # Track the pcus that are now free
            for node in finished_nodes:
                free_queue.append(node[2])

            # Bookkeeping
            pcus.append((index, free_queue.pop(0)))
            end_time = start_time + el[1] - el[0]
            node_start_end.append((index, (start_time, end_time)))
            executing_nodes.append((index, (start_time, end_time), pcus[-1][1]))
            
        
        results.append((computation, node_start_end[-1][1][1]))
        #print(pcus) 
    # print(results)  
    return results
                

def main(reconfigure_time):
    with open('evaluation_results/pmu_node_start_and_end_times.txt', 'r') as file:
        start = []
        end = []
        for line in file:
            line_arr = line.strip().split(", ")
            start.append(int(line_arr[1]))
            end.append(int(line_arr[2]) + int(reconfigure_time))
        joined = zip(start, end)
        sorted_list = sorted(joined, key=lambda x: x[1])
        # print(sorted_list)
        return find_num_pcus(sorted_list)

if __name__ == "__main__":
    # reconfigure_time = 0
    # if len(sys.argv) > 1:
    #     # First argument after the script name
    #     reconfigure_time = sys.argv[1]
    l = [1, 100, 1000, 10000, 100000, 1000000, 3000000]
    results = []
    for reconfigure_time in l:
        r = main(reconfigure_time)
        results.append((reconfigure_time, r))

    graph(results)