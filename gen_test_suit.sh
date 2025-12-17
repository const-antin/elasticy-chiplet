model_name="small_qwen"
folder_name="${model_name}_b64_static16"
pb_name="${model_name}_static_16_b64_1104.pb"
viz_str="11042356"

mv moe_expert_par_gemm_reshape_hwsim_revet_${viz_str}* dyn_tiling/hwsim_result/$model_name/$folder_name/
# mv moe_expert_par_gemm_dyn_tile_${viz_str}* dyn_tiling/hwsim_result/$model_name/$folder_name/
mv *.hex dyn_tiling/hwsim_result/$model_name/$folder_name/
mv *.npy dyn_tiling/hwsim_result/$model_name/$folder_name/
mv graph.pb dyn_tiling/hwsim_result/$model_name/$folder_name/$pb_name
cp dyn_tiling/hwsim_result/$model_name/$folder_name/$pb_name ../hwsim
zip -r $folder_name.zip dyn_tiling/hwsim_result/$model_name/$folder_name/