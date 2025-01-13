import sys

# Algorithm idea: 
# Sort them by end time
# Assign tasks that have the earliest end time that do not overlap with previously executing tasks

# I also probably want to figure out the additional time necessary if we don't have enough pcus
# Probably should iterate through number of PCUs and compute time to execute
# While doing this, track when I no longer slow down due to lack of resources

# What i can't quite tell here is what dependencies there are between tasks in the given start and end times
# Is this the optimal case where each pcu is executing a different pipeline? 
# In other words, is the start time of each node given actually the earliest possible start time?

def find_num_pcus(l):
    results = []
    for pcus in range(1, len(l) + 1):
        node_start_end = []
        executing_nodes = []
        current_time = 0
        for index, el in enumerate(l):
            # Remove nodes that have finished executing
            executing_nodes = [node for node in executing_nodes if node[1][1] > current_time]
            
            if len(executing_nodes) < pcus:
                start_time = max(current_time, el[0])
                end_time = start_time + el[1] - el[0]
                node_start_end.append((index, (start_time, end_time)))
                executing_nodes.append((index, (start_time, end_time)))
            else:
                earliest_end_time = min(node[1][1] for node in executing_nodes)
                current_time = max(earliest_end_time, el[0])
                start_time = current_time
                end_time = start_time + el[1] - el[0]
                node_start_end.append((index, (start_time, end_time)))
                executing_nodes.append((index, (start_time, end_time)))
        
        results.append((pcus, node_start_end[-1][1][1]))
    print(results)        
                

def main(reconfigure_time):
    with open('evaluation_results/node_start_and_end_times.txt', 'r') as file:
        start = []
        end = []
        for line in file:
            line_arr = line.strip().split(", ")
            start.append(int(line_arr[1]))
            end.append(int(line_arr[2]) + int(reconfigure_time))
        joined = zip(start, end)
        sorted_list = sorted(joined, key=lambda x: x[1])
        print(sorted_list)
        find_num_pcus(sorted_list)

if __name__ == "__main__":
    reconfigure_time = 0
    if len(sys.argv) > 1:
        # First argument after the script name
        reconfigure_time = sys.argv[1]
    main(reconfigure_time)