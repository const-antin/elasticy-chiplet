tile='dyn_tile'
# tile=32

mkdir -p elasticy_data/smallermixtral_timemultiplex
mkdir -p elasticy_data/smallermixtral_timemultiplex/${tile}
mv graph_${tile}.pb elasticy_data/smallermixtral_timemultiplex/${tile}/
mv moe_timeshare_expert_${tile}* elasticy_data/smallermixtral_timemultiplex/${tile}/
mv *.hex elasticy_data/smallermixtral_timemultiplex/${tile}/
mv *.npy elasticy_data/smallermixtral_timemultiplex/${tile}/

zip -r elasticy_data/smallermixtral_timemultiplex/smallermixtral_timemultiplex_${tile}.zip elasticy_data/smallermixtral_timemultiplex/${tile}/