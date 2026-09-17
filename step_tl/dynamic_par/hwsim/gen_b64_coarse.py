import csv
from dynamic_par.hwsim.static_coarse_parallel import (
    run_static_coarse_par,
)
from dynamic_par.hwsim.static_coarse_parallel_static import (
    run_static_coarse_par as run_static_coarse_par_static_seq_len,
)
from dataclasses import dataclass
import torch
import numpy as np
import random
import time


@dataclass
class Mixtral8x7B:
    hidden_dim = 4096
    head_dim = 128
    num_heads = 32
    num_kv_heads = 8
    query_per_kvhead = 4  # Should be (num_heads / num_kv_heads)


@dataclass
class Qwen30B:
    hidden_dim = 2048
    head_dim = 64
    num_heads = 32
    num_kv_heads = 4
    query_per_kvhead = 8  # Should be (num_heads / num_kv_heads)


def test_b64_static_coarse():
    # ====== Model config ======
    model_config = Qwen30B()

    # ====== Channel config ======
    metadata_fifo_depth = 16
    cache_write_back_fifo_depth = 4

    # ====== Compute bandwidth config ======
    compute_bw = {
        "qkt": 2048,
        "exp": 2048,
        "multv": 2048,
        "tile_wise_rowsum": 2048,
        "intra_tile_rowsum": 2048,
        "softmax_div": 2048,
        "decompose": 2048,
    }

    # ====== Cache config ======
    # maxN = 6464
    maxN = (4082 + 32 - 1) // 32 * 32  # 2752
    tile_N = 32
    cache_row_offset_tiled = maxN // tile_N

    # ====== Input config ======
    batch = 64

    # ====== Data Creation ======
    k_cache = torch.zeros(batch, maxN, model_config.head_dim)
    v_cache = torch.zeros(batch, maxN, model_config.head_dim)

    random.seed(42)
    # num_token_list = [random.randint(8, 30) for _ in range(batch)]

    # ---- config for batch 64 ----
    batch_list_b64 = [
        # batch with high stdev
        # {"start": 961, "end": 1024, "stdev": 1457},
        # {"start": 3239, "end": 3302, "stdev": 1374},
        # {"start": 1727, "end": 1790, "stdev": 1370},
        # # batch with medium_high stdev
        # {"start": 3897, "end": 3960, "stdev": 1226},
        # {"start": 881, "end": 944, "stdev": 1226},
        # {"start": 1013, "end": 1076, "stdev": 1226},
        # # # batch with similar stdev
        # {"start": 4007, "end": 4070, "stdev": 996},
        # {"start": 3123, "end": 3186, "stdev": 995},
        # {"start": 733, "end": 796, "stdev": 995},
        # # # batch with medium_low stdev
        # {"start": 1505, "end": 1568, "stdev": 754},
        # {"start": 355, "end": 418, "stdev": 754},
        {"start": 181, "end": 244, "stdev": 754},  # maxN: 4082
        # # batch with lowest stdev
        # {"start": 2019, "end": 2082, "stdev": 508},  # maxN: 2739
        # {"start": 4185, "end": 4248, "stdev": 484}, # maxN: 2740
        # {"start": 271, "end": 334, "stdev": 477}, # maxN: 2522
    ]

    results = []
    for batch_spec in batch_list_b64:
        result_dict = {
            "stdev": batch_spec["stdev"],
            "start_idx": batch_spec["start"],
            "end_idx": batch_spec["end"],
        }
        assert (
            batch == batch_spec["end"] - batch_spec["start"] + 1
        ), "Batch must be equal to high - low + 1"

        trace_file = f"/home/ginasohn/step_tl/dynamic_par/azure_trace/b{batch}/conv_stdev{batch_spec['stdev']:04d}_{batch_spec['start']:04d}_{batch_spec['end']:04d}.npy"
        raw_np_arr = np.load(trace_file)
        np_arr_int = raw_np_arr.astype(np.int64)
        num_token_list = np_arr_int.tolist()
        print(f"num_token_list: {num_token_list}")

        seq_len_tiled = torch.tensor(
            [(x + 1 + tile_N - 1) // tile_N for x in num_token_list], dtype=torch.uint64
        )

        offset = torch.tensor([x % tile_N for x in num_token_list], dtype=torch.uint64)

        # ====== Initialize KV cache ======
        # k_cache: [batch, maxN, head_dim]
        # v_cache: [batch, maxN, head_dim]
        for i in range(batch):
            k_cache[i, : num_token_list[i]] = torch.randn(
                num_token_list[i], model_config.head_dim
            )
            v_cache[i, : num_token_list[i]] = torch.randn(
                num_token_list[i], model_config.head_dim
            )

        simulate_mode = (
            "hw_serialize"  # "full", "timing", "serialize", "hw_serialize" None
        )
        static_coarse_cycles, duration_ms, duration_s = run_static_coarse_par(
            batch=batch,
            cache_row_offset_tiled=cache_row_offset_tiled,
            tile_N=tile_N,
            metadata_fifo_depth=metadata_fifo_depth,
            cache_write_back_fifo_depth=cache_write_back_fifo_depth,
            model_config=model_config,
            k_cache=k_cache.reshape(batch * maxN, model_config.head_dim),
            v_cache=v_cache.reshape(batch * maxN, model_config.head_dim),
            output_underlying=torch.zeros(
                (batch * model_config.query_per_kvhead, model_config.head_dim),
                dtype=torch.float32,
            ),  # [B * query_per_kvhead, D]
            seq_len=seq_len_tiled,
            offset=offset,
            compute_bw=compute_bw,
            num_token_list=num_token_list,
            maxN=maxN,
            mock_bf16=False,
            simulate_rust=simulate_mode,  # "full", "timing", "serialize", None
            check_gold=False,
            save_graph=True,
        )
        # with open(
        #     f"/home/ginasohn/step_tl/dynamic_par/static_coarse_stdev{batch_spec['stdev']:04d}_{batch_spec['start']:04d}_{batch_spec['end']:04d}.txt",
        #     "a",
        #     encoding="utf-8",
        # ) as file:
        #     file.write(f"{static_coarse_cycles}\n")

        result_dict["static_coarse_cycles"] = static_coarse_cycles
        result_dict["duration_ms"] = duration_ms
        result_dict["duration_s"] = duration_s

        results.append(result_dict)

    if simulate_mode == "full" or simulate_mode == "timing":
        # save results to csv
        out_file = f"/home/ginasohn/step_tl/dynamic_par/hwsim/static_coarse/batch64_static_coarse_decomp_{time.strftime('%d%H%M%S')}.csv"
        try:
            with open(out_file, "w", newline="", encoding="utf-8") as csvfile:
                fieldnames = [
                    "batch",
                    "unit_flops",
                    "max_N",
                    "tile_N",
                    "stdev",
                    "start_idx",
                    "end_idx",
                    "static_coarse_cycles",
                    "duration_ms",
                    "duration_s",
                ]
                writer = csv.DictWriter(csvfile, fieldnames=fieldnames)

                writer.writeheader()

                # Write data rows
                for result in results:
                    writer.writerow(
                        {
                            "batch": batch,
                            "unit_flops": compute_bw["qkt"],
                            "max_N": maxN,
                            "tile_N": tile_N,
                            "stdev": result["stdev"],
                            "start_idx": result["start_idx"],
                            "end_idx": result["end_idx"],
                            "static_coarse_cycles": result["static_coarse_cycles"],
                            "duration_ms": result["duration_ms"],
                            "duration_s": result["duration_s"],
                        }
                    )

            print(f"Results written to {out_file}")
        except Exception as e:
            print(f"Error writing CSV file: {e}")


def test_b64_static_coarse_static_seq():
    # ====== Model config ======
    model_config = Qwen30B()

    # ====== Channel config ======
    metadata_fifo_depth = 16
    cache_write_back_fifo_depth = 4

    # ====== Compute bandwidth config ======
    compute_bw = {
        "qkt": 2048,
        "exp": 2048,
        "multv": 2048,
        "tile_wise_rowsum": 2048,
        "intra_tile_rowsum": 2048,
        "softmax_div": 2048,
        "decompose": 2048,
    }

    # ====== Cache config ======
    # maxN = 6464
    maxN = (4082 + 32 - 1) // 32 * 32  # 2752
    tile_N = 32
    cache_row_offset_tiled = maxN // tile_N

    # ====== Input config ======
    batch = 64

    # ====== Data Creation ======
    k_cache = torch.zeros(batch, maxN, model_config.head_dim)
    v_cache = torch.zeros(batch, maxN, model_config.head_dim)

    random.seed(42)
    # num_token_list = [random.randint(8, 30) for _ in range(batch)]

    # ---- config for batch 64 ----
    batch_list_b64 = [
        # batch with high stdev
        # {"start": 961, "end": 1024, "stdev": 1457},
        # {"start": 3239, "end": 3302, "stdev": 1374},
        # {"start": 1727, "end": 1790, "stdev": 1370},
        # # batch with medium_high stdev
        # {"start": 3897, "end": 3960, "stdev": 1226},
        # {"start": 881, "end": 944, "stdev": 1226},
        # {"start": 1013, "end": 1076, "stdev": 1226},
        # # # batch with similar stdev
        # {"start": 4007, "end": 4070, "stdev": 996},
        # {"start": 3123, "end": 3186, "stdev": 995},
        # {"start": 733, "end": 796, "stdev": 995},
        # # # batch with medium_low stdev
        # {"start": 1505, "end": 1568, "stdev": 754},
        # {"start": 355, "end": 418, "stdev": 754},
        {"start": 181, "end": 244, "stdev": 754},  # maxN: 4082
        # # batch with lowest stdev
        # {"start": 2019, "end": 2082, "stdev": 508},  # maxN: 2739
        # {"start": 4185, "end": 4248, "stdev": 484}, # maxN: 2740
        # {"start": 271, "end": 334, "stdev": 477}, # maxN: 2522
    ]

    results = []
    for batch_spec in batch_list_b64:
        result_dict = {
            "stdev": batch_spec["stdev"],
            "start_idx": batch_spec["start"],
            "end_idx": batch_spec["end"],
        }
        assert (
            batch == batch_spec["end"] - batch_spec["start"] + 1
        ), "Batch must be equal to high - low + 1"

        trace_file = f"/home/ginasohn/step_tl/dynamic_par/azure_trace/b{batch}/conv_stdev{batch_spec['stdev']:04d}_{batch_spec['start']:04d}_{batch_spec['end']:04d}.npy"
        raw_np_arr = np.load(trace_file)
        np_arr_int = raw_np_arr.astype(np.int64)
        num_token_list = np_arr_int.tolist()
        print(f"num_token_list: {num_token_list}")

        seq_len_tiled = torch.tensor(
            [(x + 1 + tile_N - 1) // tile_N for x in num_token_list], dtype=torch.uint64
        )

        static_seq_len_tiled = torch.tensor(
            [(maxN + tile_N - 1) // tile_N for _ in range(batch)], dtype=torch.uint64
        )

        offset = torch.tensor([x % tile_N for x in num_token_list], dtype=torch.uint64)

        # ====== Initialize KV cache ======
        # k_cache: [batch, maxN, head_dim]
        # v_cache: [batch, maxN, head_dim]
        for i in range(batch):
            k_cache[i, : num_token_list[i]] = torch.randn(
                num_token_list[i], model_config.head_dim
            )
            v_cache[i, : num_token_list[i]] = torch.randn(
                num_token_list[i], model_config.head_dim
            )

        simulate_mode = (
            "hw_serialize"  # "full", "timing", "serialize", "hw_serialize" None
        )
        static_coarse_cycles, duration_ms, duration_s = (
            run_static_coarse_par_static_seq_len(
                batch=batch,
                cache_row_offset_tiled=cache_row_offset_tiled,
                tile_N=tile_N,
                metadata_fifo_depth=metadata_fifo_depth,
                cache_write_back_fifo_depth=cache_write_back_fifo_depth,
                model_config=model_config,
                k_cache=k_cache.reshape(batch * maxN, model_config.head_dim),
                v_cache=v_cache.reshape(batch * maxN, model_config.head_dim),
                output_underlying=torch.zeros(
                    (batch * model_config.query_per_kvhead, model_config.head_dim),
                    dtype=torch.float32,
                ),  # [B * query_per_kvhead, D]
                seq_len=seq_len_tiled,
                static_seq_len=static_seq_len_tiled,
                offset=offset,
                compute_bw=compute_bw,
                num_token_list=num_token_list,
                maxN=maxN,
                mock_bf16=False,
                simulate_rust=simulate_mode,  # "full", "timing", "serialize", None
                check_gold=False,
                save_graph=True,
            )
        )
        # with open(
        #     f"/home/ginasohn/step_tl/dynamic_par/static_coarse_stdev{batch_spec['stdev']:04d}_{batch_spec['start']:04d}_{batch_spec['end']:04d}.txt",
        #     "a",
        #     encoding="utf-8",
        # ) as file:
        #     file.write(f"{static_coarse_cycles}\n")

        result_dict["static_coarse_cycles"] = static_coarse_cycles
        result_dict["duration_ms"] = duration_ms
        result_dict["duration_s"] = duration_s

        results.append(result_dict)

    if simulate_mode == "full" or simulate_mode == "timing":
        # save results to csv
        out_file = f"/home/ginasohn/step_tl/dynamic_par/hwsim/static_coarse/batch64_static_coarse_decomp_{time.strftime('%d%H%M%S')}.csv"
        try:
            with open(out_file, "w", newline="", encoding="utf-8") as csvfile:
                fieldnames = [
                    "batch",
                    "unit_flops",
                    "max_N",
                    "tile_N",
                    "stdev",
                    "start_idx",
                    "end_idx",
                    "static_coarse_cycles",
                    "duration_ms",
                    "duration_s",
                ]
                writer = csv.DictWriter(csvfile, fieldnames=fieldnames)

                writer.writeheader()

                # Write data rows
                for result in results:
                    writer.writerow(
                        {
                            "batch": batch,
                            "unit_flops": compute_bw["qkt"],
                            "max_N": maxN,
                            "tile_N": tile_N,
                            "stdev": result["stdev"],
                            "start_idx": result["start_idx"],
                            "end_idx": result["end_idx"],
                            "static_coarse_cycles": result["static_coarse_cycles"],
                            "duration_ms": result["duration_ms"],
                            "duration_s": result["duration_s"],
                        }
                    )

            print(f"Results written to {out_file}")
        except Exception as e:
            print(f"Error writing CSV file: {e}")
