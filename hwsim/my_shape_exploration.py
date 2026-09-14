n = 4
par = 2  # number of lanes (parallelism factor)


def do_gemm_t(all_a, all_b):
    """
    all_a: [lane_1_pair, lane_2_pair]  — each pair has n//par elements
    all_b: [lane_1_pair, lane_2_pair]

    Interleaves lanes back to natural column order, then computes
    GEMM^T dot product: result = sum_k A[k] * B[k]  (scalar)
    """
    all_my_a = []
    for i in range(len(all_a[0]) + len(all_a[1])):
        if i % 2 == 0:
            all_my_a.append(all_a[0][i // 2])
        else:
            all_my_a.append(all_a[1][i // 2])

    all_my_b = []
    for i in range(len(all_b[0]) + len(all_b[1])):
        if i % 2 == 0:
            all_my_b.append(all_b[0][i // 2])
        else:
            all_my_b.append(all_b[1][i // 2])

    terms = [f"({all_my_a[k]})*({all_my_b[k]})" for k in range(len(all_my_a))]
    return " + ".join(terms)


def simple_gemm_par_1():
    a = [[f"a_{i}_{j}" for j in range(n)] for i in range(n)]
    b = [[f"b_{i}_{j}" for j in range(n)] for i in range(n)]

    # Split columns into even/odd lanes
    a_lane_1 = [[row[j] for j in range(0, n, 2)] for row in a]  # cols 0, 2
    a_lane_2 = [[row[j] for j in range(1, n, 2)] for row in a]  # cols 1, 3
    b_lane_1 = [[row[j] for j in range(0, n, 2)] for row in b]
    b_lane_2 = [[row[j] for j in range(1, n, 2)] for row in b]

    n_k = n // par  # elements per lane per row
    n_tiles = n // par

    # A streams: each row repeated n_tiles times
    a_rpt_lane_1 = []
    a_rpt_lane_2 = []
    a_row_map = []
    for i in range(n):
        for rpt in range(n_tiles):
            for k in range(n_k):
                a_rpt_lane_1.append(a_lane_1[i][k])
                a_rpt_lane_2.append(a_lane_2[i][k])
            a_row_map.append(i)

    # B streams: cycle through all rows, whole cycle repeated n_tiles times
    b_rpt_lane_1 = []
    b_rpt_lane_2 = []
    b_row_map = []
    for rpt in range(n_tiles):
        for j in range(n):
            for k in range(n_k):
                b_rpt_lane_1.append(b_lane_1[j][k])
                b_rpt_lane_2.append(b_lane_2[j][k])
            b_row_map.append(j)

    assert len(a_rpt_lane_1) == len(b_rpt_lane_1)

    print("a_rpt_lane_1:", a_rpt_lane_1)
    print("a_rpt_lane_2:", a_rpt_lane_2)
    print("b_rpt_lane_1:", b_rpt_lane_1)
    print("b_rpt_lane_2:", b_rpt_lane_2)

    # Consume pairs of n_k elements — each pair gives a full dot product = one C[i][j]
    result = [[None] * n for _ in range(n)]
    num_pairs = len(a_rpt_lane_1) // n_k
    for p in range(num_pairs):
        start = p * n_k
        a_l1 = a_rpt_lane_1[start:start + n_k]
        a_l2 = a_rpt_lane_2[start:start + n_k]
        b_l1 = b_rpt_lane_1[start:start + n_k]
        b_l2 = b_rpt_lane_2[start:start + n_k]

        i = a_row_map[p]
        j = b_row_map[p]

        val = do_gemm_t([a_l1, a_l2], [b_l1, b_l2])
        print(f"Pair {p}: A_row={i}, B_row={j}  →  C[{i}][{j}] = {val}")
        result[i][j] = val

    # Verify against ground truth: C = A @ B^T => C[i][j] = sum_k A[i][k] * B[j][k]
    print("\n=== Verification ===")
    computed = 0
    all_match = True
    for i in range(n):
        for j in range(n):
            terms = [f"({a[i][k]})*({b[j][k]})" for k in range(n)]
            truth = " + ".join(terms)
            if result[i][j] is not None:
                computed += 1
                match = result[i][j] == truth
                if not match:
                    all_match = False
                print(f"C[{i}][{j}] = {result[i][j]}  {'✓' if match else '✗'}")
            else:
                print(f"C[{i}][{j}] = <not computed>")
    print(f"\nComputed {computed}/{n*n} elements, all match: {all_match}")


simple_gemm_par_1()