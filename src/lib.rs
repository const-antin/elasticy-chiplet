pub mod build_sim;
pub mod dispatch_graphs;
pub mod overlap;
pub mod hwsim;
pub mod proto_driver;
pub mod simple_step_perf_parser;
pub mod mixtral_moe_graph;
pub mod smallermixtral_export_parse;
pub mod my_parallel_gemms;
pub mod kernel_oc_kernel;
pub mod par_gemm;
pub mod pb_pnr;
pub mod phased_pnr;

#[cfg(test)]
mod prepack_df_sim_graph_examples;
#[cfg(test)]
#[path = "test/step_graphs/nonparallel/mod.rs"]
mod full_system_tests;
