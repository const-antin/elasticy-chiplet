tile=8

mkdir -p elasticy_data/smallermixtral_${tile}
mv graph_moe_${tile}.pb elasticy_data/smallermixtral_${tile}/
mv moe_expert_par_gemm_reshape_hwsim_revet_${tile}* elasticy_data/smallermixtral_${tile}/
mv *.hex elasticy_data/smallermixtral_${tile}/
mv *.npy elasticy_data/smallermixtral_${tile}/

zip -r elasticy_data/smallermixtral_${tile}.zip elasticy_data/smallermixtral_${tile}/