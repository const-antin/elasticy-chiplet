date
time pytest end_to_end/static_baseline.py::test_static_qwen_tile64 -s # 100m (16x seq), 50m (1x seq)
date
time pytest end_to_end/static_baseline.py::test_static_qwen_tile8 -s # 120m (16x seq), 60m (1x seq)
date
time pytest end_to_end/dynamic_combined.py::test_dynamic_models_qwen -s # 57m (16x seq), 30m (1x seq)

date
time pytest end_to_end/static_baseline.py::test_static_mixtral_tile16 -s # 90m
date
time pytest end_to_end/static_baseline.py::test_static_mixtral_tile32 -s # 110m
date
time pytest end_to_end/dynamic_combined.py::test_dynamic_models_mixtral -s

# small: both around 3m 30s
# full: Mixtral 32(110m), Qwen 32(98m)