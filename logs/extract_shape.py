import re
import sys
from collections import defaultdict

tags = []

def extract_tag_numbers(filename):
    with open(filename, 'r') as f:
        for line in f:
            match = re.search(r'Tag_Data st:\s*(\d+)', line)
            if match:
                tags.append(int(match.group(1)))

if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <input_file>")
        sys.exit(1)
    extract_tag_numbers(sys.argv[1])

    last_tag = 0
    el_before = defaultdict(lambda: 0)
    for tag in tags:
        for el in range(last_tag, tag+1):
            el_before[el] = el_before[el] + 1

    minimum = 0
    maximum = max(el_before.keys())
    lst = []
    for el in range(minimum, maximum+1):
        lst.append(el_before[el])

    for i in range(1, len(lst)):
        lst[i-1] = lst[i-1] / lst[i]

    print("el_before: ", el_before)
    print("shape: ", lst)

