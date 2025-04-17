use dam::simulation::ProgramBuilder;
use dam::channel::{Receiver, Sender};
use crate::hwsim::types::ScalarVec;
use super::ppmu::{PPMUHwConfig, VPMURtConfig, VPMU};
use crate::hwsim::hwlib::pmu_utils::config::{PMU_DATA_INPUT_PORTS, PMU_TOKEN_OUTPUT_PORTS, PMU_DATA_OUTPUT_PORTS, PMU_TOKEN_INPUT_PORTS};

// A 2D grid to store channels by position
struct ChannelGrid<T> {
    // Grid dimensions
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
pub fn create_vpmu_grid(n: usize, pgb: &mut ProgramBuilder) -> Vec<Vec<Option<(VPMU, Vec<Sender<ScalarVec>>, Vec<Receiver<ScalarVec>>, Vec<Sender<ScalarVec>>, Vec<Receiver<ScalarVec>>)>>> {
    // Create a grid structure to hold all the VPMUs
    let mut vpmu_grid: Vec<Vec<Option<(VPMU, Vec<Sender<ScalarVec>>, Vec<Receiver<ScalarVec>>, Vec<Sender<ScalarVec>>, Vec<Receiver<ScalarVec>>)>>> = Vec::with_capacity(n);
    
    // Create PCU interaction channels
    let mut input_senders = Vec::with_capacity(n * n * PMU_DATA_INPUT_PORTS);
    let mut input_receivers = Vec::with_capacity(n * n * PMU_DATA_INPUT_PORTS);
    let mut token_senders = Vec::with_capacity(n * n * PMU_TOKEN_OUTPUT_PORTS);
    let mut token_receivers = Vec::with_capacity(n * n * PMU_TOKEN_OUTPUT_PORTS);
    let mut data_request_senders = Vec::with_capacity(n * n * PMU_TOKEN_INPUT_PORTS);
    let mut data_request_receivers = Vec::with_capacity(n * n * PMU_TOKEN_INPUT_PORTS);
    let mut data_senders = Vec::with_capacity(n * n * PMU_DATA_OUTPUT_PORTS);
    let mut data_receivers = Vec::with_capacity(n * n * PMU_DATA_OUTPUT_PORTS);

    // Create PCU interaction channels
    for _ in 0..n*n {
        // Create multiple input channels
        for _ in 0..PMU_DATA_INPUT_PORTS {
            let (input_send, input_recv) = pgb.unbounded();
            input_senders.push(input_send);
            input_receivers.push(input_recv);
        }
        
        // Create multiple token output channels
        for _ in 0..PMU_TOKEN_OUTPUT_PORTS {
            let (output_token, receive_token) = pgb.unbounded();
            token_senders.push(output_token);
            token_receivers.push(receive_token);
        }
        
        // Create multiple token input channels
        for _ in 0..PMU_TOKEN_INPUT_PORTS {
            let (request_data, receive_data_request) = pgb.unbounded();
            data_request_senders.push(request_data);
            data_request_receivers.push(receive_data_request);
        }
        
        // Create multiple data output channels
        for _ in 0..PMU_DATA_OUTPUT_PORTS {
            let (data_send, data_recv) = pgb.unbounded();
            data_senders.push(data_send);
            data_receivers.push(data_recv);
        }
    }

    // Create channel grids for horizontal connections (left-to-right)
    let mut h_store_lr_senders = ChannelGrid::new(n, n-1);
    let mut h_store_lr_receivers = ChannelGrid::new(n, n-1);
    let mut h_load_lr_senders = ChannelGrid::new(n, n-1);
    let mut h_load_lr_receivers = ChannelGrid::new(n, n-1);
    let mut h_data_req_lr_senders = ChannelGrid::new(n, n-1);
    let mut h_data_req_lr_receivers = ChannelGrid::new(n, n-1);
    let mut h_free_space_req_lr_senders = ChannelGrid::new(n, n-1);
    let mut h_free_space_req_lr_receivers = ChannelGrid::new(n, n-1);
    let mut h_free_space_resp_lr_senders = ChannelGrid::new(n, n-1);
    let mut h_free_space_resp_lr_receivers = ChannelGrid::new(n, n-1);
    let mut h_dealloc_req_lr_senders = ChannelGrid::new(n, n-1);
    let mut h_dealloc_req_lr_receivers = ChannelGrid::new(n, n-1);

    // Create channel grids for horizontal connections (right-to-left)
    let mut h_store_rl_senders = ChannelGrid::new(n, n-1);
    let mut h_store_rl_receivers = ChannelGrid::new(n, n-1);
    let mut h_load_rl_senders = ChannelGrid::new(n, n-1);
    let mut h_load_rl_receivers = ChannelGrid::new(n, n-1);
    let mut h_data_req_rl_senders = ChannelGrid::new(n, n-1);
    let mut h_data_req_rl_receivers = ChannelGrid::new(n, n-1);
    let mut h_free_space_req_rl_senders = ChannelGrid::new(n, n-1);
    let mut h_free_space_req_rl_receivers = ChannelGrid::new(n, n-1);
    let mut h_free_space_resp_rl_senders = ChannelGrid::new(n, n-1);
    let mut h_free_space_resp_rl_receivers = ChannelGrid::new(n, n-1);
    let mut h_dealloc_req_rl_senders = ChannelGrid::new(n, n-1);
    let mut h_dealloc_req_rl_receivers = ChannelGrid::new(n, n-1);

    // Create channel grids for vertical connections (top-to-bottom)
    let mut v_store_tb_senders = ChannelGrid::new(n-1, n);
    let mut v_store_tb_receivers = ChannelGrid::new(n-1, n);
    let mut v_load_tb_senders = ChannelGrid::new(n-1, n);
    let mut v_load_tb_receivers = ChannelGrid::new(n-1, n);
    let mut v_data_req_tb_senders = ChannelGrid::new(n-1, n);
    let mut v_data_req_tb_receivers = ChannelGrid::new(n-1, n);
    let mut v_free_space_req_tb_senders = ChannelGrid::new(n-1, n);
    let mut v_free_space_req_tb_receivers = ChannelGrid::new(n-1, n);
    let mut v_free_space_resp_tb_senders = ChannelGrid::new(n-1, n);
    let mut v_free_space_resp_tb_receivers = ChannelGrid::new(n-1, n);
    let mut v_dealloc_req_tb_senders = ChannelGrid::new(n-1, n);
    let mut v_dealloc_req_tb_receivers = ChannelGrid::new(n-1, n);

    // Create channel grids for vertical connections (bottom-to-top)
    let mut v_store_bt_senders = ChannelGrid::new(n-1, n);
    let mut v_store_bt_receivers = ChannelGrid::new(n-1, n);
    let mut v_load_bt_senders = ChannelGrid::new(n-1, n);
    let mut v_load_bt_receivers = ChannelGrid::new(n-1, n);
    let mut v_data_req_bt_senders = ChannelGrid::new(n-1, n);
    let mut v_data_req_bt_receivers = ChannelGrid::new(n-1, n);
    let mut v_free_space_req_bt_senders = ChannelGrid::new(n-1, n);
    let mut v_free_space_req_bt_receivers = ChannelGrid::new(n-1, n);
    let mut v_free_space_resp_bt_senders = ChannelGrid::new(n-1, n);
    let mut v_free_space_resp_bt_receivers = ChannelGrid::new(n-1, n);
    let mut v_dealloc_req_bt_senders = ChannelGrid::new(n-1, n);
    let mut v_dealloc_req_bt_receivers = ChannelGrid::new(n-1, n);

    // Create horizontal channels for each row
    for row in 0..n {
        for col in 0..n-1 {
            // Create left-to-right channels between (row, col) and (row, col+1)
            let (store_send_lr, store_recv_lr) = pgb.unbounded();
            let (load_send_lr, load_recv_lr) = pgb.unbounded();
            let (data_req_send_lr, data_req_recv_lr) = pgb.unbounded();
            let (free_space_req_send_lr, free_space_req_recv_lr) = pgb.unbounded();
            let (free_space_resp_send_lr, free_space_resp_recv_lr) = pgb.unbounded();
            let (dealloc_req_send_lr, dealloc_req_recv_lr) = pgb.unbounded();
            
            // Store in their respective grids
            h_store_lr_senders.set(row, col, store_send_lr);
            h_store_lr_receivers.set(row, col, store_recv_lr);
            h_load_lr_senders.set(row, col, load_send_lr);
            h_load_lr_receivers.set(row, col, load_recv_lr);
            h_data_req_lr_senders.set(row, col, data_req_send_lr);
            h_data_req_lr_receivers.set(row, col, data_req_recv_lr);
            h_free_space_req_lr_senders.set(row, col, free_space_req_send_lr);
            h_free_space_req_lr_receivers.set(row, col, free_space_req_recv_lr);
            h_free_space_resp_lr_senders.set(row, col, free_space_resp_send_lr);
            h_free_space_resp_lr_receivers.set(row, col, free_space_resp_recv_lr);
            h_dealloc_req_lr_senders.set(row, col, dealloc_req_send_lr);
            h_dealloc_req_lr_receivers.set(row, col, dealloc_req_recv_lr);
            
            // Create right-to-left channels between (row, col+1) and (row, col)
            let (store_send_rl, store_recv_rl) = pgb.unbounded();
            let (load_send_rl, load_recv_rl) = pgb.unbounded();
            let (data_req_send_rl, data_req_recv_rl) = pgb.unbounded();
            let (free_space_req_send_rl, free_space_req_recv_rl) = pgb.unbounded();
            let (free_space_resp_send_rl, free_space_resp_recv_rl) = pgb.unbounded();
            let (dealloc_req_send_rl, dealloc_req_recv_rl) = pgb.unbounded();
            
            // Store in their respective grids
            h_store_rl_senders.set(row, col, store_send_rl);
            h_store_rl_receivers.set(row, col, store_recv_rl);
            h_load_rl_senders.set(row, col, load_send_rl);
            h_load_rl_receivers.set(row, col, load_recv_rl);
            h_data_req_rl_senders.set(row, col, data_req_send_rl);
            h_data_req_rl_receivers.set(row, col, data_req_recv_rl);
            h_free_space_req_rl_senders.set(row, col, free_space_req_send_rl);
            h_free_space_req_rl_receivers.set(row, col, free_space_req_recv_rl);
            h_free_space_resp_rl_senders.set(row, col, free_space_resp_send_rl);
            h_free_space_resp_rl_receivers.set(row, col, free_space_resp_recv_rl);
            h_dealloc_req_rl_senders.set(row, col, dealloc_req_send_rl);
            h_dealloc_req_rl_receivers.set(row, col, dealloc_req_recv_rl);
        }
    }
    
    // Create vertical channels for each column
    for col in 0..n {
        for row in 0..n-1 {
            // Create top-to-bottom channels between (row, col) and (row+1, col)
            let (store_send_tb, store_recv_tb) = pgb.unbounded();
            let (load_send_tb, load_recv_tb) = pgb.unbounded();
            let (data_req_send_tb, data_req_recv_tb) = pgb.unbounded();
            let (free_space_req_send_tb, free_space_req_recv_tb) = pgb.unbounded();
            let (free_space_resp_send_tb, free_space_resp_recv_tb) = pgb.unbounded();
            let (dealloc_req_send_tb, dealloc_req_recv_tb) = pgb.unbounded();
            
            // Store in their respective grids
            v_store_tb_senders.set(row, col, store_send_tb);
            v_store_tb_receivers.set(row, col, store_recv_tb);
            v_load_tb_senders.set(row, col, load_send_tb);
            v_load_tb_receivers.set(row, col, load_recv_tb);
            v_data_req_tb_senders.set(row, col, data_req_send_tb);
            v_data_req_tb_receivers.set(row, col, data_req_recv_tb);
            v_free_space_req_tb_senders.set(row, col, free_space_req_send_tb);
            v_free_space_req_tb_receivers.set(row, col, free_space_req_recv_tb);
            v_free_space_resp_tb_senders.set(row, col, free_space_resp_send_tb);
            v_free_space_resp_tb_receivers.set(row, col, free_space_resp_recv_tb);
            v_dealloc_req_tb_senders.set(row, col, dealloc_req_send_tb);
            v_dealloc_req_tb_receivers.set(row, col, dealloc_req_recv_tb);
            
            // Create bottom-to-top channels between (row+1, col) and (row, col)
            let (store_send_bt, store_recv_bt) = pgb.unbounded();
            let (load_send_bt, load_recv_bt) = pgb.unbounded();
            let (data_req_send_bt, data_req_recv_bt) = pgb.unbounded();
            let (free_space_req_send_bt, free_space_req_recv_bt) = pgb.unbounded();
            let (free_space_resp_send_bt, free_space_resp_recv_bt) = pgb.unbounded();
            let (dealloc_req_send_bt, dealloc_req_recv_bt) = pgb.unbounded();
            
            // Store in their respective grids
            v_store_bt_senders.set(row, col, store_send_bt);
            v_store_bt_receivers.set(row, col, store_recv_bt);
            v_load_bt_senders.set(row, col, load_send_bt);
            v_load_bt_receivers.set(row, col, load_recv_bt);
            v_data_req_bt_senders.set(row, col, data_req_send_bt);
            v_data_req_bt_receivers.set(row, col, data_req_recv_bt);
            v_free_space_req_bt_senders.set(row, col, free_space_req_send_bt);
            v_free_space_req_bt_receivers.set(row, col, free_space_req_recv_bt);
            v_free_space_resp_bt_senders.set(row, col, free_space_resp_send_bt);
            v_free_space_resp_bt_receivers.set(row, col, free_space_resp_recv_bt);
            v_dealloc_req_bt_senders.set(row, col, dealloc_req_send_bt);
            v_dealloc_req_bt_receivers.set(row, col, dealloc_req_recv_bt);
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
            
            // Connect to the VPMU to the left (if not on left edge)
            if col > 0 {
                // Get channels for the connection to the left
                if let Some(s) = h_store_rl_senders.take(row, col-1) {
                    store_senders.push(s);
                }
                if let Some(r) = h_store_lr_receivers.take(row, col-1) {
                    store_receivers.push(r);
                }
                if let Some(s) = h_load_rl_senders.take(row, col-1) {
                    load_senders.push(s);
                }
                if let Some(r) = h_load_lr_receivers.take(row, col-1) {
                    load_receivers.push(r);
                }
                if let Some(s) = h_data_req_rl_senders.take(row, col-1) {
                    data_req_senders.push(s);
                }
                if let Some(r) = h_data_req_lr_receivers.take(row, col-1) {
                    data_req_receivers.push(r);
                }
                if let Some(s) = h_free_space_req_lr_senders.take(row, col-1) {
                    free_space_req_senders.push(s);
                }
                if let Some(r) = h_free_space_req_rl_receivers.take(row, col-1) {
                    free_space_req_receivers.push(r);
                }
                if let Some(s) = h_free_space_resp_rl_senders.take(row, col-1) {
                    free_space_resp_senders.push(s);
                }
                if let Some(r) = h_free_space_resp_lr_receivers.take(row, col-1) {
                    free_space_resp_receivers.push(r);
                }
                if let Some(s) = h_dealloc_req_lr_senders.take(row, col-1) {
                    dealloc_req_senders.push(s);
                }
                if let Some(r) = h_dealloc_req_rl_receivers.take(row, col-1) {
                    dealloc_req_receivers.push(r);
                }
            }
            
            // Connect to the VPMU to the right (if not on right edge)
            if col < n - 1 {
                // Get channels for the connection to the right
                if let Some(s) = h_store_lr_senders.take(row, col) {
                    store_senders.push(s);
                }
                if let Some(r) = h_store_rl_receivers.take(row, col) {
                    store_receivers.push(r);
                }
                if let Some(s) = h_load_lr_senders.take(row, col) {
                    load_senders.push(s);
                }
                if let Some(r) = h_load_rl_receivers.take(row, col) {
                    load_receivers.push(r);
                }
                if let Some(s) = h_data_req_lr_senders.take(row, col) {
                    data_req_senders.push(s);
                }
                if let Some(r) = h_data_req_rl_receivers.take(row, col) {
                    data_req_receivers.push(r);
                }
                if let Some(s) = h_free_space_req_rl_senders.take(row, col) {
                    free_space_req_senders.push(s);
                }
                if let Some(r) = h_free_space_req_lr_receivers.take(row, col) {
                    free_space_req_receivers.push(r);
                }
                if let Some(s) = h_free_space_resp_lr_senders.take(row, col) {
                    free_space_resp_senders.push(s);
                }
                if let Some(r) = h_free_space_resp_rl_receivers.take(row, col) {
                    free_space_resp_receivers.push(r);
                }
                if let Some(s) = h_dealloc_req_rl_senders.take(row, col) {
                    dealloc_req_senders.push(s);
                }
                if let Some(r) = h_dealloc_req_lr_receivers.take(row, col) {
                    dealloc_req_receivers.push(r);
                }
            }
            
            // Connect to the VPMU above (if not on top edge)
            if row > 0 {
                // Get channels for the connection above
                if let Some(s) = v_store_bt_senders.take(row-1, col) {
                    store_senders.push(s);
                }
                if let Some(r) = v_store_tb_receivers.take(row-1, col) {
                    store_receivers.push(r);
                }
                if let Some(s) = v_load_bt_senders.take(row-1, col) {
                    load_senders.push(s);
                }
                if let Some(r) = v_load_tb_receivers.take(row-1, col) {
                    load_receivers.push(r);
                }
                if let Some(s) = v_data_req_bt_senders.take(row-1, col) {
                    data_req_senders.push(s);
                }
                if let Some(r) = v_data_req_tb_receivers.take(row-1, col) {
                    data_req_receivers.push(r);
                }
                if let Some(s) = v_free_space_req_tb_senders.take(row-1, col) {
                    free_space_req_senders.push(s);
                }
                if let Some(r) = v_free_space_req_bt_receivers.take(row-1, col) {
                    free_space_req_receivers.push(r);
                }
                if let Some(s) = v_free_space_resp_bt_senders.take(row-1, col) {
                    free_space_resp_senders.push(s);
                }
                if let Some(r) = v_free_space_resp_tb_receivers.take(row-1, col) {
                    free_space_resp_receivers.push(r);
                }
                if let Some(s) = v_dealloc_req_tb_senders.take(row-1, col) {
                    dealloc_req_senders.push(s);
                }
                if let Some(r) = v_dealloc_req_bt_receivers.take(row-1, col) {
                    dealloc_req_receivers.push(r);
                }
            }
            
            // Connect to the VPMU below (if not on bottom edge)
            if row < n - 1 {
                // Get channels for the connection below
                if let Some(s) = v_store_tb_senders.take(row, col) {
                    store_senders.push(s);
                }
                if let Some(r) = v_store_bt_receivers.take(row, col) {
                    store_receivers.push(r);
                }
                if let Some(s) = v_load_tb_senders.take(row, col) {
                    load_senders.push(s);
                }
                if let Some(r) = v_load_bt_receivers.take(row, col) {
                    load_receivers.push(r);
                }
                if let Some(s) = v_data_req_tb_senders.take(row, col) {
                    data_req_senders.push(s);
                }
                if let Some(r) = v_data_req_bt_receivers.take(row, col) {
                    data_req_receivers.push(r);
                }
                if let Some(s) = v_free_space_req_bt_senders.take(row, col) {
                    free_space_req_senders.push(s);
                }
                if let Some(r) = v_free_space_req_tb_receivers.take(row, col) {
                    free_space_req_receivers.push(r);
                }
                if let Some(s) = v_free_space_resp_tb_senders.take(row, col) {
                    free_space_resp_senders.push(s);
                }
                if let Some(r) = v_free_space_resp_bt_receivers.take(row, col) {
                    free_space_resp_receivers.push(r);
                }
                if let Some(s) = v_dealloc_req_bt_senders.take(row, col) {
                    dealloc_req_senders.push(s);
                }
                if let Some(r) = v_dealloc_req_tb_receivers.take(row, col) {
                    dealloc_req_receivers.push(r);
                }
            }
            
            // Create the VPMU with all the connections
            let hw_config = PPMUHwConfig {
                input_simd: 1,
                output_simd: 1,
                max_num_outputs: PMU_DATA_OUTPUT_PORTS,
                repeat_count: 1, 
            };
            let rt_config = VPMURtConfig { stop_token: 1 };
            
            // Initialize vectors for PMU ports
            let mut pmu_input_receivers = Vec::with_capacity(PMU_DATA_INPUT_PORTS);
            let mut pmu_token_senders = Vec::with_capacity(PMU_TOKEN_OUTPUT_PORTS);
            let mut pmu_token_receivers = Vec::with_capacity(PMU_TOKEN_INPUT_PORTS);
            let mut pmu_data_senders = Vec::with_capacity(PMU_DATA_OUTPUT_PORTS);
            
            // Store corresponding senders/receivers for return value
            let mut pmu_input_senders = Vec::with_capacity(PMU_DATA_INPUT_PORTS);
            let mut pmu_token_output_receivers = Vec::with_capacity(PMU_TOKEN_OUTPUT_PORTS);
            let mut pmu_token_input_senders = Vec::with_capacity(PMU_TOKEN_INPUT_PORTS);
            let mut pmu_data_receivers = Vec::with_capacity(PMU_DATA_OUTPUT_PORTS);
            
            // Get PMU data input channels
            for _ in 0..PMU_DATA_INPUT_PORTS {
                let (input_send, input_recv) = (input_senders.remove(0), input_receivers.remove(0));
                pmu_input_senders.push(input_send);
                pmu_input_receivers.push(input_recv);
            }
            
            // Get PMU token output channels
            for _ in 0..PMU_TOKEN_OUTPUT_PORTS {
                let (token_send, token_recv) = (token_senders.remove(0), token_receivers.remove(0));
                pmu_token_senders.push(token_send);
                pmu_token_output_receivers.push(token_recv);
            }
            
            // Get PMU token input channels
            for _ in 0..PMU_TOKEN_INPUT_PORTS {
                let (request_send, request_recv) = (data_request_senders.remove(0), data_request_receivers.remove(0));
                pmu_token_input_senders.push(request_send);
                pmu_token_receivers.push(request_recv);
            }
            
            // Get PMU data output channels
            for _ in 0..PMU_DATA_OUTPUT_PORTS {
                let (data_send, data_recv) = (data_senders.remove(0), data_receivers.remove(0));
                pmu_data_senders.push(data_send);
                pmu_data_receivers.push(data_recv);
            }
            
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
                2, // TODO: This isn't correct
                pmu_input_receivers,
                pmu_token_senders,
                pmu_token_receivers,
                pmu_data_senders,
                rt_config,
            );
            
            vpmu_row.push(Some((
                vpmu,
                pmu_input_senders,
                pmu_token_output_receivers,
                pmu_token_input_senders,
                pmu_data_receivers
            )));
        }
        vpmu_grid.push(vpmu_row);
    }
    
    vpmu_grid
}