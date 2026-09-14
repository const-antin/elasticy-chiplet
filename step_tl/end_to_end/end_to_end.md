# End-to-end Experiment

## Mixtral
* Baseline:
    ```
    attention (Static interleave parallelization)
    moe (No time multiplexing, Static Tile)
    - `timeshare_mem_bound/test_membound_qwen_sweep_revet.py::test_baseline_for_membound_timeshare`
    - Can use the same logic as Qwen as the model parameters are configurable
    - Same counting logic but don't subtract the unallocated experts
    ```

## Qwen
* Baseline (Can reuse the same one as Mixtral):
    ```
    attention (Static interleave parallelization)
    moe (No time multiplexing, Static Tile)
    - `timeshare_mem_bound/test_membound_qwen_sweep_revet.py::test_baseline_for_membound_timeshare`
    - Same counting logic but don't subtract the unallocated experts
    ```
* Dynamic
    ```
    attention (Dynamic Parallelization)
    moe (Time multiplexing, Dynamic Tile)
        - `timeshare_mem_bound/test_membound_qwen_sweep_dyn_tile.py::test_timeshare_mn_mk_gemm_reshape_dyn_tile`

    ```

    

## File Source
Therefore, we need total 
* Static Interleave Attention
    * Source: `dynamic_par/static_parallel.py`
* Dynamic Interleave Attention
    * Source: `dynamic_par/dynamic_parallel.py`

* Static Tile + No time-multiplexing
    * Source: `timeshare_mem_bound/test_membound_qwen_sweep_revet.py::test_baseline_for_membound_timeshare`
        * This calles `timeshare_mem_bound/test_weight_stationary_gemm_dyn_tile.py::ws_tile_mn_mk_gemm_reshape_dyn_tile`
        * We modify this file mainly to create `dynamic_no_timemultiplex.py`

* Dynamic Tile + Time-multiplexing (Qwen)
    * Source: `timeshare_mem_bound/test_membound_qwen_sweep_dyn_tile.py::test_timeshare_mn_mk_gemm_reshape_dyn_tile`
    
* Dynamic Tile + No time-multiplexing (Mixtral)
    * Source: `timeshare_mem_bound/test_membound_qwen_sweep_dyn_tile.py::test_baseline_for_membound_timeshare`

    
## Files
```
4 x [1,1,1] (tile: [16,HID])

attention
|_ qkv_gen.py: Same for all cases
    - qkv_gen, rms_norm
|_ qkv_gen_attention.py: Same for all cases
|_ flashattn.py: Commonly used for both static and dym
|_ static_parallel.py
|_ dynamic_parallel.py

Dyn: 4 x [Dyn, num_kv_heads] (tile: [query_per_kvhead, HID])
Static: 4 x [16, num_kv_heads] (tile: [query_per_kvhead, HID])

[64,num_kv_heads] (tile: [query_per_kvhead, HID])
- EagerMerge or StaticReassemble

conversion:
|_ o_proj.py: reshape_o_proj
|_ dyn_par_input_reassemble.py: input_reassemble
|_ static_par_input_reassemble.py: input_reassemble

1 x [B] (tile: [1,HID])

moe
|_ static_no_timemultiplex.py
    - Time-multiplexing X
    - Static tile
|_ dynamic_no_timemultiplex.py
    - Time-multiplexing X
    - Dynamic tile
|_ dynamic_timemultiplex.py
    - Time-multiplexing O
    - Dynamic tile
```

## Experiment Files
* `end_to_end/static_baseline.py`: For both Mixtral and Qwen
* `end_to_end/dynamic_combined.py` (Qwen & Mixtral)

## Dimensions
* B: batch
* HEAD: head dimension
* N_HEAD: number of heads
* N_KV_HEAD: number of KV heads (query_per_kvhead = N_HEAD // N_KV_HEAD)
* HID: hidden dimension
* MOE_INTER_DIM: the intermediate dimension in the FFNs in the MoE layer

## Tensor shape
Input: [B,1,HID] 
    - As we are simulating inference, we will assume 1 sequence per request

QKV generation
    - query: [B,1,HID] => [B,1,N_HEAD*HEAD] (q_proj)
                       => [B,1,N_HEAD,HEAD] (view)
                       => [B,1,N_HEAD,HEAD] (RMS Norm)
                       => [B,N_HEAD,1,HEAD] (transpose)
                       =>                   (rotary embedding)
    - key: [B,HID] => [B,1,N_KV_HEAD*HEAD]  (k_proj)
                   => [B,1,N_KV_HEAD,HEAD]  (view)
                   => [B,1,N_KV_HEAD,HEAD]  (RMS Norm)
                   => [B,N_KV_HEAD,1,HEAD]  (transpose)
                   => [] (rotary embedding)
    - value: [B,HID] => [B,1,N_KV_HEAD*HEAD] (v_proj)
                     => [B,1,N_KV_HEAD,HEAD] (view)
                     => [B,1,N_KV_HEAD,HEAD] (RMS Norm)
                     => [B,N_KV_HEAD,1,HEAD] (transpose)
    - cos

    - sin


    - attention: 
    

    
        
Attention:
    - query: [B,N_HEAD,1,HEAD]
    - key + k_cache: [B,N_HEAD,1+N,HEAD]
    - val + v_cache: [B,N_HEAD,1+N,HEAD]
    - qKT: [B,N_HEAD,1,HEAD] * [B,N_HEAD,1+N,HEAD] => [B,N_HEAD,1,1+N]
    - softmax: [B,N_HEAD,1,1+N] => [B,N_HEAD,1,1+N]
    - x V: [B,N_HEAD,1,1+N], [B,N_HEAD,1+N,HEAD] => [B,N_HEAD,1,HEAD]

    - Overall flow:
        [B,N_HEAD,1,HEAD] * [B,N_HEAD,1+N,HEAD] => [B,N_HEAD,1,1+N] (qkT)
                                                => [B,N_HEAD,1,1+N] (softmax)
        [B,N_HEAD,1,1+N]  * [B,N_HEAD,1+N,HEAD] => [B,N_HEAD,1,HEAD] (x V)
        
        [B,N_HEAD,1,HEAD] => [B,1,N_HEAD*HEAD] (reshape)

        [B,1,N_HEAD*HEAD] * [N_HEAD*HEAD,HID] => [B,1,HID] (o_proj)

-----
RMS Norm:
        - query: 
            var: [B,N_HEAD,1,HEAD] => [B,N_HEAD,1,1]  (torch.rsqt(hidden_states.pow(2).mean(-1, keepdim=True) + eps))
            out: [B,N_HEAD,1,HEAD] * [B,N_HEAD,1,1] => [B,N_HEAD,1,HEAD]
        - key: same (but instead of N_HEAD, it's N_KV_HEAD)

Rotary Embedding:
    - query:
        unsqueeze cos,sin: [B,1,HEAD] => [B,1,1,HEAD]
        q * cos: [B,N_HEAD,1,1] * [B,1,1,HEAD]
        rotate_half(q): 
            [B,N_HEAD,1,HEAD//2]_1  => [B,N_HEAD,1,HEAD//2]_2 * -1
            [B,N_HEAD,1,HEAD//2]_2  => [B,N_HEAD,1,HEAD//2]_1
        rotate_half(q) * sin: [B,N_HEAD,1,HEAD] * [B,1,1,HEAD]
        out: [B,N_HEAD,1,HEAD], [B,N_KV_HEAD,1,HEAD]
    - Note: As we align it with the tile size in the stream, this becomes partition - reassemble where the two output streams from partition are twisted.

## Tiling and Parallelization used in the existing implementations

Input: Batch dim - Parallelized by 4. For dyn par, has to be collected and redistributed.



### Attention
Par: batch (4), head_dim (4)
Tile: Seq len (32)

### MOE


Option 1
1. Attention을 여러 head로 만들어서 모아서 MoE랑 연결하기 (전반적으로 static interleave가 더 performance했으니까 그거랑 비교하기)
2. Collect (B,D)
    - head 사이에 static parallelize써서 모으기
    - dyn_par: batch은 reorder되어도 되니까 Eager merge써서 끝나는대로 모으기
    - 

Option 2
- 앞에는 그냥 static coarse로 해서 par 4 batch dim해서 구현하고 static reassemble로 모으고 retile해서 partition에 뿌리면 될 듯.
- 지금 static case는 parallel 4 stream그대로 먹이고, dyn 케이스에는 모은 거를 지금 input으로 뿌리
- Head은 parallelize하지 말고 일단 구현 (그래서 기존의 batch par & expert par는 지키는 게 되니까)
- 그러면 현재꺼를 head을 고려한 방식으로 update하고
- 그냥 각 batch region에서 다시 eager merge로 모으면 된다. 다음 iteration때 어떻게 reorder되었는지 알 수 있게 index랑 seq len도 모으면 된다.
