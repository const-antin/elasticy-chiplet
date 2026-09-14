# Static Coasre Parallelization
* Graph in svg
* graph.pb
    * When (timing) simulated with Qwen30B's spec and unbounded channels, it takes around 33s.
    * To change the channel depth to unbounded, change line 289 in `dynamic_par/static_coarse_parallel.py::run_static_coarse_par`
* Both are generated with `dynamic_par/gen_b64_coarse.py::test_b64_static_coarse`