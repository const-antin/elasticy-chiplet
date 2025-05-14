use std::sync::Arc;

use dam::simulation::ProgramBuilder;
use ramulator_wrapper::RamulatorWrapper;
use super::ppmu::{PPMUHwConfig, VPMURtConfig, VPMU};
use crate::hwsim::hwlib::pmu_utils::config::{PMU_DATA_INPUT_PORTS, PMU_TOKEN_OUTPUT_PORTS, PMU_DATA_OUTPUT_PORTS, PMU_TOKEN_INPUT_PORTS};

// A 2D grid to store channels by position
struct ChannelGrid<T> {
    // Grid dimensions
    #[allow(dead_code)] // could be useful in the future
    rows: usize,
    cols: usize,
    // Flat vector to store channels
    // Access pattern: channels[row * cols + col]
    channels: Vec<Option<T>>,
}

impl<T> ChannelGrid<T> {
    fn new(rows: usize, cols: usize) -> Self {
        let mut channels = Vec::with_capacity(rows * cols);
        for _ in 0..rows * cols {
            channels.push(None);
        }
        ChannelGrid { rows, cols, channels }
    }
    
    fn set(&mut self, row: usize, col: usize, value: T) {
        let idx = row * self.cols + col;
        self.channels[idx] = Some(value);
    }
    
    fn take(&mut self, row: usize, col: usize) -> Option<T> {
        let idx = row * self.cols + col;
        self.channels[idx].take()
    }
}

// <<(VPMU, send_data, receive_token, <send_token>, <receive_data>)>>
pub fn create_vpmu_grid(n: usize, pgb: &mut ProgramBuilder, ramulator_arc: Arc<RamulatorWrapper>) -> Vec<Vec<Option<VPMU>>> {
    // Create a grid structure to hold all the VPMUs
    let mut vpmu_grid: Vec<Vec<Option<VPMU>>> = Vec::with_capacity(n);
    
    // Helper macro to create channel grids
    macro_rules! create_horizontal_channel_grids {
        ($($name:ident),*) => {
            $(
                let mut $name = ChannelGrid::new(n, n-1);
            )*
        };
    }

    // Create channel grids for horizontal connections
    create_horizontal_channel_grids!(
        h_store_lr_senders, h_store_lr_receivers, h_load_lr_senders, h_load_lr_receivers,
        h_data_req_lr_senders, h_data_req_lr_receivers, h_free_space_req_lr_senders, h_free_space_req_lr_receivers,
        h_free_space_resp_lr_senders, h_free_space_resp_lr_receivers, h_dealloc_req_lr_senders, h_dealloc_req_lr_receivers,
        h_store_rl_senders, h_store_rl_receivers, h_load_rl_senders, h_load_rl_receivers,
        h_data_req_rl_senders, h_data_req_rl_receivers, h_free_space_req_rl_senders, h_free_space_req_rl_receivers,
        h_free_space_resp_rl_senders, h_free_space_resp_rl_receivers, h_dealloc_req_rl_senders, h_dealloc_req_rl_receivers
    );

    // Create channel grids for vertical connections
    macro_rules! create_vertical_channel_grids {
        ($($name:ident),*) => {
            $(
                let mut $name = ChannelGrid::new(n-1, n);
            )*
        };
    }

    create_vertical_channel_grids!(
        v_store_tb_senders, v_store_tb_receivers, v_load_tb_senders, v_load_tb_receivers,
        v_data_req_tb_senders, v_data_req_tb_receivers, v_free_space_req_tb_senders, v_free_space_req_tb_receivers,
        v_free_space_resp_tb_senders, v_free_space_resp_tb_receivers, v_dealloc_req_tb_senders, v_dealloc_req_tb_receivers,
        v_store_bt_senders, v_store_bt_receivers, v_load_bt_senders, v_load_bt_receivers,
        v_data_req_bt_senders, v_data_req_bt_receivers, v_free_space_req_bt_senders, v_free_space_req_bt_receivers,
        v_free_space_resp_bt_senders, v_free_space_resp_bt_receivers, v_dealloc_req_bt_senders, v_dealloc_req_bt_receivers
    );

    // Create horizontal channels for each row
    for row in 0..n {
        for col in 0..n-1 {
            // Create left-to-right channels between (row, col) and (row, col+1)
            macro_rules! create_and_store_channels {
                ($grid_lr_senders:expr, $grid_lr_receivers:expr, $grid_rl_senders:expr, $grid_rl_receivers:expr) => {
                    {
                        {
                            let (send_lr, recv_lr) = pgb.unbounded();
                            let (send_rl, recv_rl) = pgb.unbounded();
                            $grid_lr_senders.set(row, col, send_lr);
                            $grid_lr_receivers.set(row, col, recv_lr);
                            $grid_rl_senders.set(row, col, send_rl);
                            $grid_rl_receivers.set(row, col, recv_rl);
                        }
                    }
                };
            }

            create_and_store_channels!(
                h_store_lr_senders, h_store_lr_receivers, h_store_rl_senders, h_store_rl_receivers);

            create_and_store_channels!(
                h_load_lr_senders, h_load_lr_receivers, h_load_rl_senders, h_load_rl_receivers);

            create_and_store_channels!(
                h_data_req_lr_senders, h_data_req_lr_receivers, h_data_req_rl_senders, h_data_req_rl_receivers);

            create_and_store_channels!(
                h_free_space_req_lr_senders, h_free_space_req_lr_receivers, h_free_space_req_rl_senders, h_free_space_req_rl_receivers);

            create_and_store_channels!(
                h_free_space_resp_lr_senders, h_free_space_resp_lr_receivers, h_free_space_resp_rl_senders, h_free_space_resp_rl_receivers);

            create_and_store_channels!(
                h_dealloc_req_lr_senders, h_dealloc_req_lr_receivers, h_dealloc_req_rl_senders, h_dealloc_req_rl_receivers);
        }
    }
    
    // Create vertical channels for each column
    for col in 0..n {
        for row in 0..n-1 {
            macro_rules! create_and_store_channels {
            ($grid_tb_senders:expr, $grid_tb_receivers:expr, $grid_bt_senders:expr, $grid_bt_receivers:expr) => {
                {
                    let (send_tb, recv_tb) = pgb.unbounded();
                    let (send_bt, recv_bt) = pgb.unbounded();
                    $grid_tb_senders.set(row, col, send_tb);
                    $grid_tb_receivers.set(row, col, recv_tb);
                    $grid_bt_senders.set(row, col, send_bt);
                    $grid_bt_receivers.set(row, col, recv_bt);
                }
            };
            }

            create_and_store_channels!(
                v_store_tb_senders, v_store_tb_receivers, v_store_bt_senders, v_store_bt_receivers);

            create_and_store_channels!(
                v_load_tb_senders, v_load_tb_receivers, v_load_bt_senders, v_load_bt_receivers);

            create_and_store_channels!(
                v_data_req_tb_senders, v_data_req_tb_receivers, v_data_req_bt_senders, v_data_req_bt_receivers);

            create_and_store_channels!(
                v_free_space_req_tb_senders, v_free_space_req_tb_receivers, v_free_space_req_bt_senders, v_free_space_req_bt_receivers);

            create_and_store_channels!(
                v_free_space_resp_tb_senders, v_free_space_resp_tb_receivers, v_free_space_resp_bt_senders, v_free_space_resp_bt_receivers);

            create_and_store_channels!(
                v_dealloc_req_tb_senders, v_dealloc_req_tb_receivers, v_dealloc_req_bt_senders, v_dealloc_req_bt_receivers);
        }
    }
    
    // Now create the VPMU grid by connecting each VPMU to its neighbors
    for row in 0..n {
        let mut vpmu_row = Vec::with_capacity(n);
        for col in 0..n {
            // Prepare collections for this VPMU's connections
            let mut store_senders = Vec::new();
            let mut store_receivers = Vec::new();
            let mut load_senders = Vec::new();
            let mut load_receivers = Vec::new();
            let mut data_req_senders = Vec::new();
            let mut data_req_receivers = Vec::new();
            let mut free_space_req_senders = Vec::new();
            let mut free_space_req_receivers = Vec::new();
            let mut free_space_resp_senders = Vec::new();
            let mut free_space_resp_receivers = Vec::new();
            let mut dealloc_req_senders = Vec::new();
            let mut dealloc_req_receivers = Vec::new();
            
            macro_rules! connect_channels {
                ($senders:expr, $receivers:expr, $grid_senders:expr, $grid_receivers:expr, $row:expr, $col:expr) => {
                    if let Some(s) = $grid_senders.take($row, $col) {
                        $senders.push(s);
                    }
                    if let Some(r) = $grid_receivers.take($row, $col) {
                        $receivers.push(r);
                    }
                };
            }

            // Connect to the VPMU to the left (if not on left edge)
            if col > 0 {
                // Get channels for the connection to the left
                connect_channels!(store_senders, store_receivers, h_store_rl_senders, h_store_lr_receivers, row, col-1);
                connect_channels!(load_senders, load_receivers, h_load_rl_senders, h_load_lr_receivers, row, col-1);
                connect_channels!(data_req_senders, data_req_receivers, h_data_req_rl_senders, h_data_req_lr_receivers, row, col-1);
                connect_channels!(free_space_req_senders, free_space_req_receivers, h_free_space_req_lr_senders, h_free_space_req_rl_receivers, row, col-1);
                connect_channels!(free_space_resp_senders, free_space_resp_receivers, h_free_space_resp_rl_senders, h_free_space_resp_lr_receivers, row, col-1);
                connect_channels!(dealloc_req_senders, dealloc_req_receivers, h_dealloc_req_lr_senders, h_dealloc_req_rl_receivers, row, col-1);
            }
            
            // Connect to the VPMU to the right (if not on right edge)
            if col < n - 1 {
                // Get channels for the connection to the right
                connect_channels!(store_senders, store_receivers, h_store_lr_senders, h_store_rl_receivers, row, col);
                connect_channels!(load_senders, load_receivers, h_load_lr_senders, h_load_rl_receivers, row, col);
                connect_channels!(data_req_senders, data_req_receivers, h_data_req_lr_senders, h_data_req_rl_receivers, row, col);
                connect_channels!(free_space_req_senders, free_space_req_receivers, h_free_space_req_rl_senders, h_free_space_req_lr_receivers, row, col);
                connect_channels!(free_space_resp_senders, free_space_resp_receivers, h_free_space_resp_lr_senders, h_free_space_resp_rl_receivers, row, col);
                connect_channels!(dealloc_req_senders, dealloc_req_receivers, h_dealloc_req_rl_senders, h_dealloc_req_lr_receivers, row, col);
            }
            
            // Connect to the VPMU above (if not on top edge)
            if row > 0 {
                // Get channels for the connection above
                connect_channels!(store_senders, store_receivers, v_store_bt_senders, v_store_tb_receivers, row-1, col);
                connect_channels!(load_senders, load_receivers, v_load_bt_senders, v_load_tb_receivers, row-1, col);
                connect_channels!(data_req_senders, data_req_receivers, v_data_req_bt_senders, v_data_req_tb_receivers, row-1, col);
                connect_channels!(free_space_req_senders, free_space_req_receivers, v_free_space_req_tb_senders, v_free_space_req_bt_receivers, row-1, col);
                connect_channels!(free_space_resp_senders, free_space_resp_receivers, v_free_space_resp_bt_senders, v_free_space_resp_tb_receivers, row-1, col);
                connect_channels!(dealloc_req_senders, dealloc_req_receivers, v_dealloc_req_tb_senders, v_dealloc_req_bt_receivers, row-1, col);
            }
            
            // Connect to the VPMU below (if not on bottom edge)
            if row < n - 1 {
                // Get channels for the connection below
                connect_channels!(store_senders, store_receivers, v_store_tb_senders, v_store_bt_receivers, row, col);
                connect_channels!(load_senders, load_receivers, v_load_tb_senders, v_load_bt_receivers, row, col);
                connect_channels!(data_req_senders, data_req_receivers, v_data_req_tb_senders, v_data_req_bt_receivers, row, col);
                connect_channels!(free_space_req_senders, free_space_req_receivers, v_free_space_req_bt_senders, v_free_space_req_tb_receivers, row, col);
                connect_channels!(free_space_resp_senders, free_space_resp_receivers, v_free_space_resp_tb_senders, v_free_space_resp_bt_receivers, row, col);
                connect_channels!(dealloc_req_senders, dealloc_req_receivers, v_dealloc_req_bt_senders, v_dealloc_req_tb_receivers, row, col);
            }
            
            // Create the VPMU with all the connections
            let hw_config = PPMUHwConfig {
                repeat_count: 1, 
            };
            let rt_config = VPMURtConfig { stop_token: 1 };
            
            // Initialize vectors for PMU ports
            let pmu_input_receivers = Vec::with_capacity(PMU_DATA_INPUT_PORTS);
            let pmu_token_senders = Vec::with_capacity(PMU_TOKEN_OUTPUT_PORTS);
            let pmu_token_receivers = Vec::with_capacity(PMU_TOKEN_INPUT_PORTS);
            let pmu_data_senders = Vec::with_capacity(PMU_DATA_OUTPUT_PORTS);
                        
            let vpmu = VPMU::new(
                // PPMU stuff
                hw_config,
                store_senders,
                store_receivers,
                load_senders,
                load_receivers,
                data_req_senders,
                data_req_receivers,
                free_space_req_receivers,
                free_space_resp_senders,
                free_space_req_senders,
                free_space_resp_receivers,
                dealloc_req_receivers,
                dealloc_req_senders,
                col,
                row,
                n,
                n,
                // VPMU stuff
                pmu_input_receivers,
                pmu_token_senders,
                pmu_token_receivers,
                pmu_data_senders,
                rt_config,
                ramulator_arc.clone(),
            );
            
            vpmu_row.push(Some(vpmu));
        }
        vpmu_grid.push(vpmu_row);
    }
    
    vpmu_grid
}