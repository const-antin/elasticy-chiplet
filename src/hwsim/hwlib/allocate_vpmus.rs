// TODO: Variable number of data request and output send ports

use dam::simulation::ProgramBuilder;
use dam::channel::{Receiver, Sender};

use crate::hwsim::types::ScalarVec;

use super::ppmu::{PPMUHwConfig, VPMURtConfig, VPMU};
use crate::hwsim::hwlib::pmu_utils::config::{PMU_DATA_INPUT_PORTS, PMU_TOKEN_OUTPUT_PORTS, PMU_DATA_OUTPUT_PORTS, PMU_TOKEN_INPUT_PORTS};

// Use Vecs of Vecs for more flexible access
struct ConnectionSet<T> {
    // Each row/column has a Vec of channels
    rows: Vec<Vec<T>>,
}

impl<T> ConnectionSet<T> {
    fn new(n: usize) -> Self {
        let mut rows = Vec::with_capacity(n);
        for _ in 0..n {
            rows.push(Vec::new());
        }
        ConnectionSet { rows }
    }
    
    // Push a value to a specific row
    fn push(&mut self, row: usize, value: T) {
        self.rows[row].push(value);
    }

}

// <<(VPMU, send_data, receive_token, <send_token>, <receive_data>)>>
pub fn create_vpmu_grid(n: usize, pgb: &mut ProgramBuilder) -> Vec<Vec<Option<(VPMU, Vec<Sender<ScalarVec>>, Vec<Receiver<ScalarVec>>, Vec<Sender<ScalarVec>>, Vec<Receiver<ScalarVec>>)>>> {
    // Create a grid structure to hold all the VPMUs
    let mut vpmu_grid: Vec<Vec<Option<(VPMU, Vec<Sender<ScalarVec>>, Vec<Receiver<ScalarVec>>, Vec<Sender<ScalarVec>>, Vec<Receiver<ScalarVec>>)>>> = Vec::with_capacity(n);

    // Create channels for PCU interaction for each VPMU
    let mut input_senders: Vec<Sender<ScalarVec>> = Vec::with_capacity(n * n * PMU_DATA_INPUT_PORTS);
    let mut input_receivers = Vec::with_capacity(n * n * PMU_DATA_INPUT_PORTS);
    let mut token_senders: Vec<Sender<ScalarVec>> = Vec::with_capacity(n * n * PMU_TOKEN_OUTPUT_PORTS);
    let mut token_receivers = Vec::with_capacity(n * n * PMU_TOKEN_OUTPUT_PORTS);
    let mut data_request_senders: Vec<Sender<ScalarVec>> = Vec::with_capacity(n * n * PMU_TOKEN_INPUT_PORTS);
    let mut data_request_receivers = Vec::with_capacity(n * n * PMU_TOKEN_INPUT_PORTS);
    let mut data_senders: Vec<Sender<ScalarVec>> = Vec::with_capacity(n * n * PMU_DATA_OUTPUT_PORTS);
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
    
    // Create channel sets for horizontal connections
    let mut h_store_lr_senders = ConnectionSet::new(n);
    let mut h_store_lr_receivers = ConnectionSet::new(n);
    let mut h_store_rl_senders = ConnectionSet::new(n);
    let mut h_store_rl_receivers = ConnectionSet::new(n);
    
    let mut h_load_lr_senders = ConnectionSet::new(n);
    let mut h_load_lr_receivers = ConnectionSet::new(n);
    let mut h_load_rl_senders = ConnectionSet::new(n);
    let mut h_load_rl_receivers = ConnectionSet::new(n);
    
    let mut h_data_req_lr_senders = ConnectionSet::new(n);
    let mut h_data_req_lr_receivers = ConnectionSet::new(n);
    let mut h_data_req_rl_senders = ConnectionSet::new(n);
    let mut h_data_req_rl_receivers = ConnectionSet::new(n);
    
    let mut h_free_space_req_lr_senders = ConnectionSet::new(n);
    let mut h_free_space_req_lr_receivers = ConnectionSet::new(n);
    let mut h_free_space_req_rl_senders = ConnectionSet::new(n);
    let mut h_free_space_req_rl_receivers = ConnectionSet::new(n);
    
    let mut h_free_space_resp_lr_senders = ConnectionSet::new(n);
    let mut h_free_space_resp_lr_receivers = ConnectionSet::new(n);
    let mut h_free_space_resp_rl_senders = ConnectionSet::new(n);
    let mut h_free_space_resp_rl_receivers = ConnectionSet::new(n);
    
    let mut h_dealloc_req_lr_senders = ConnectionSet::new(n);
    let mut h_dealloc_req_lr_receivers = ConnectionSet::new(n);
    let mut h_dealloc_req_rl_senders = ConnectionSet::new(n);
    let mut h_dealloc_req_rl_receivers = ConnectionSet::new(n);
    
    // Create channel sets for vertical connections
    let mut v_store_tb_senders = ConnectionSet::new(n);
    let mut v_store_tb_receivers = ConnectionSet::new(n);
    let mut v_store_bt_senders = ConnectionSet::new(n);
    let mut v_store_bt_receivers = ConnectionSet::new(n);
    
    let mut v_load_tb_senders = ConnectionSet::new(n);
    let mut v_load_tb_receivers = ConnectionSet::new(n);
    let mut v_load_bt_senders = ConnectionSet::new(n);
    let mut v_load_bt_receivers = ConnectionSet::new(n);
    
    let mut v_data_req_tb_senders = ConnectionSet::new(n);
    let mut v_data_req_tb_receivers = ConnectionSet::new(n);
    let mut v_data_req_bt_senders = ConnectionSet::new(n);
    let mut v_data_req_bt_receivers = ConnectionSet::new(n);
    
    let mut v_free_space_req_tb_senders = ConnectionSet::new(n);
    let mut v_free_space_req_tb_receivers = ConnectionSet::new(n);
    let mut v_free_space_req_bt_senders = ConnectionSet::new(n);
    let mut v_free_space_req_bt_receivers = ConnectionSet::new(n);
    
    let mut v_free_space_resp_tb_senders = ConnectionSet::new(n);
    let mut v_free_space_resp_tb_receivers = ConnectionSet::new(n);
    let mut v_free_space_resp_bt_senders = ConnectionSet::new(n);
    let mut v_free_space_resp_bt_receivers = ConnectionSet::new(n);
    
    let mut v_dealloc_req_tb_senders = ConnectionSet::new(n);
    let mut v_dealloc_req_tb_receivers = ConnectionSet::new(n);
    let mut v_dealloc_req_bt_senders = ConnectionSet::new(n);
    let mut v_dealloc_req_bt_receivers = ConnectionSet::new(n);
    
    // Create horizontal channels (left to right, right to left) for each row
    for row in 0..n {
        for _ in 0..n-1 {
            // Left to right channels
            let (store_send_lr, store_recv_lr) = pgb.unbounded();
            let (load_send_lr, load_recv_lr) = pgb.unbounded();
            let (data_req_send_lr, data_req_recv_lr) = pgb.unbounded();
            let (free_space_req_send_lr, free_space_req_recv_lr) = pgb.unbounded();
            let (free_space_resp_send_lr, free_space_resp_recv_lr) = pgb.unbounded();
            let (dealloc_req_send_lr, dealloc_req_recv_lr) = pgb.unbounded();
            
            // Right to left channels
            let (store_send_rl, store_recv_rl) = pgb.unbounded();
            let (load_send_rl, load_recv_rl) = pgb.unbounded();
            let (data_req_send_rl, data_req_recv_rl) = pgb.unbounded();
            let (free_space_req_send_rl, free_space_req_recv_rl) = pgb.unbounded();
            let (free_space_resp_send_rl, free_space_resp_recv_rl) = pgb.unbounded();
            let (dealloc_req_send_rl, dealloc_req_recv_rl) = pgb.unbounded();
            
            // Store in their respective collections
            h_store_lr_senders.push(row, store_send_lr);
            h_store_lr_receivers.push(row, store_recv_lr);
            h_store_rl_senders.push(row, store_send_rl);
            h_store_rl_receivers.push(row, store_recv_rl);
            
            h_load_lr_senders.push(row, load_send_lr);
            h_load_lr_receivers.push(row, load_recv_lr);
            h_load_rl_senders.push(row, load_send_rl);
            h_load_rl_receivers.push(row, load_recv_rl);
            
            h_data_req_lr_senders.push(row, data_req_send_lr);
            h_data_req_lr_receivers.push(row, data_req_recv_lr);
            h_data_req_rl_senders.push(row, data_req_send_rl);
            h_data_req_rl_receivers.push(row, data_req_recv_rl);
            
            h_free_space_req_lr_senders.push(row, free_space_req_send_lr);
            h_free_space_req_lr_receivers.push(row, free_space_req_recv_lr);
            h_free_space_req_rl_senders.push(row, free_space_req_send_rl);
            h_free_space_req_rl_receivers.push(row, free_space_req_recv_rl);
            
            h_free_space_resp_lr_senders.push(row, free_space_resp_send_lr);
            h_free_space_resp_lr_receivers.push(row, free_space_resp_recv_lr);
            h_free_space_resp_rl_senders.push(row, free_space_resp_send_rl);
            h_free_space_resp_rl_receivers.push(row, free_space_resp_recv_rl);
            
            h_dealloc_req_lr_senders.push(row, dealloc_req_send_lr);
            h_dealloc_req_lr_receivers.push(row, dealloc_req_recv_lr);
            h_dealloc_req_rl_senders.push(row, dealloc_req_send_rl);
            h_dealloc_req_rl_receivers.push(row, dealloc_req_recv_rl);
        }
    }
    
    // Create vertical channels (top to bottom, bottom to top) for each column
    for col in 0..n {
        for _ in 0..n-1 {
            // Top to bottom channels
            let (store_send_tb, store_recv_tb) = pgb.unbounded();
            let (load_send_tb, load_recv_tb) = pgb.unbounded();
            let (data_req_send_tb, data_req_recv_tb) = pgb.unbounded();
            let (free_space_req_send_tb, free_space_req_recv_tb) = pgb.unbounded();
            let (free_space_resp_send_tb, free_space_resp_recv_tb) = pgb.unbounded();
            let (dealloc_req_send_tb, dealloc_req_recv_tb) = pgb.unbounded();
            
            // Bottom to top channels
            let (store_send_bt, store_recv_bt) = pgb.unbounded();
            let (load_send_bt, load_recv_bt) = pgb.unbounded();
            let (data_req_send_bt, data_req_recv_bt) = pgb.unbounded();
            let (free_space_req_send_bt, free_space_req_recv_bt) = pgb.unbounded();
            let (free_space_resp_send_bt, free_space_resp_recv_bt) = pgb.unbounded();
            let (dealloc_req_send_bt, dealloc_req_recv_bt) = pgb.unbounded();
            
            // Store in their respective collections
            v_store_tb_senders.push(col, store_send_tb);
            v_store_tb_receivers.push(col, store_recv_tb);
            v_store_bt_senders.push(col, store_send_bt);
            v_store_bt_receivers.push(col, store_recv_bt);
            
            v_load_tb_senders.push(col, load_send_tb);
            v_load_tb_receivers.push(col, load_recv_tb);
            v_load_bt_senders.push(col, load_send_bt);
            v_load_bt_receivers.push(col, load_recv_bt);
            
            v_data_req_tb_senders.push(col, data_req_send_tb);
            v_data_req_tb_receivers.push(col, data_req_recv_tb);
            v_data_req_bt_senders.push(col, data_req_send_bt);
            v_data_req_bt_receivers.push(col, data_req_recv_bt);
            
            v_free_space_req_tb_senders.push(col, free_space_req_send_tb);
            v_free_space_req_tb_receivers.push(col, free_space_req_recv_tb);
            v_free_space_req_bt_senders.push(col, free_space_req_send_bt);
            v_free_space_req_bt_receivers.push(col, free_space_req_recv_bt);
            
            v_free_space_resp_tb_senders.push(col, free_space_resp_send_tb);
            v_free_space_resp_tb_receivers.push(col, free_space_resp_recv_tb);
            v_free_space_resp_bt_senders.push(col, free_space_resp_send_bt);
            v_free_space_resp_bt_receivers.push(col, free_space_resp_recv_bt);
            
            v_dealloc_req_tb_senders.push(col, dealloc_req_send_tb);
            v_dealloc_req_tb_receivers.push(col, dealloc_req_recv_tb);
            v_dealloc_req_bt_senders.push(col, dealloc_req_send_bt);
            v_dealloc_req_bt_receivers.push(col, dealloc_req_recv_bt);
        }
    }
    
    // Create VPMU grid
    for row in 0..n {
        let mut vpmu_row = Vec::with_capacity(n);
        
        for col in 0..n {
            // let idx = row * n + col;
            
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
                // For channels to the left, we need to take the LAST item for the row
                // We're taking ownership by removing the item
                if let Some(recv) = h_store_lr_receivers.rows[row].pop() {
                    store_receivers.push(recv);
                }
                if let Some(send) = h_store_rl_senders.rows[row].pop() {
                    store_senders.push(send);
                }
                
                if let Some(recv) = h_load_lr_receivers.rows[row].pop() {
                    load_receivers.push(recv);
                }
                if let Some(send) = h_load_rl_senders.rows[row].pop() {
                    load_senders.push(send);
                }
                
                if let Some(recv) = h_data_req_lr_receivers.rows[row].pop() {
                    data_req_receivers.push(recv);
                }
                if let Some(send) = h_data_req_rl_senders.rows[row].pop() {
                    data_req_senders.push(send);
                }
                
                if let Some(recv) = h_free_space_req_rl_receivers.rows[row].pop() {
                    free_space_req_receivers.push(recv);
                }
                if let Some(send) = h_free_space_req_lr_senders.rows[row].pop() {
                    free_space_req_senders.push(send);
                }
                
                if let Some(recv) = h_free_space_resp_lr_receivers.rows[row].pop() {
                    free_space_resp_receivers.push(recv);
                }
                if let Some(send) = h_free_space_resp_rl_senders.rows[row].pop() {
                    free_space_resp_senders.push(send);
                }
                
                if let Some(recv) = h_dealloc_req_rl_receivers.rows[row].pop() {
                    dealloc_req_receivers.push(recv);
                }
                if let Some(send) = h_dealloc_req_lr_senders.rows[row].pop() {
                    dealloc_req_senders.push(send);
                }
            }
            
            // Connect to the VPMU to the right (if not on right edge)
            if col < n - 1 {
                // For channels to the right, we need to take the FIRST item for the row
                store_senders.push(h_store_lr_senders.rows[row].remove(0));
                store_receivers.push(h_store_rl_receivers.rows[row].remove(0));
                load_senders.push(h_load_lr_senders.rows[row].remove(0));
                load_receivers.push(h_load_rl_receivers.rows[row].remove(0));
                data_req_senders.push(h_data_req_lr_senders.rows[row].remove(0));
                data_req_receivers.push(h_data_req_rl_receivers.rows[row].remove(0));
                free_space_req_receivers.push(h_free_space_req_lr_receivers.rows[row].remove(0));
                free_space_req_senders.push(h_free_space_req_rl_senders.rows[row].remove(0));
                free_space_resp_senders.push(h_free_space_resp_lr_senders.rows[row].remove(0));
                free_space_resp_receivers.push(h_free_space_resp_rl_receivers.rows[row].remove(0));
                dealloc_req_receivers.push(h_dealloc_req_lr_receivers.rows[row].remove(0));
                dealloc_req_senders.push(h_dealloc_req_rl_senders.rows[row].remove(0));
            }
            
            // Connect to the VPMU above (if not on top edge)
            if row > 0 {
                // For channels to above, we need to take the LAST item for the column
                if let Some(recv) = v_store_tb_receivers.rows[col].pop() {
                    store_receivers.push(recv);
                }
                if let Some(send) = v_store_bt_senders.rows[col].pop() {
                    store_senders.push(send);
                }
                
                if let Some(recv) = v_load_tb_receivers.rows[col].pop() {
                    load_receivers.push(recv);
                }
                if let Some(send) = v_load_bt_senders.rows[col].pop() {
                    load_senders.push(send);
                }
                
                if let Some(recv) = v_data_req_tb_receivers.rows[col].pop() {
                    data_req_receivers.push(recv);
                }
                if let Some(send) = v_data_req_bt_senders.rows[col].pop() {
                    data_req_senders.push(send);
                }
                
                if let Some(recv) = v_free_space_req_bt_receivers.rows[col].pop() {
                    free_space_req_receivers.push(recv);
                }
                if let Some(send) = v_free_space_req_tb_senders.rows[col].pop() {
                    free_space_req_senders.push(send);
                }
                
                if let Some(recv) = v_free_space_resp_tb_receivers.rows[col].pop() {
                    free_space_resp_receivers.push(recv);
                }
                if let Some(send) = v_free_space_resp_bt_senders.rows[col].pop() {
                    free_space_resp_senders.push(send);
                }
                
                if let Some(recv) = v_dealloc_req_bt_receivers.rows[col].pop() {
                    dealloc_req_receivers.push(recv);
                }
                if let Some(send) = v_dealloc_req_tb_senders.rows[col].pop() {
                    dealloc_req_senders.push(send);
                }
            }
            
            // Connect to the VPMU below (if not on bottom edge)
            if row < n - 1 {
                // For channels to below, we need to take the FIRST item for the column
                store_senders.push(v_store_tb_senders.rows[col].remove(0));
                store_receivers.push(v_store_bt_receivers.rows[col].remove(0));
                load_senders.push(v_load_tb_senders.rows[col].remove(0));
                load_receivers.push(v_load_bt_receivers.rows[col].remove(0));
                data_req_senders.push(v_data_req_tb_senders.rows[col].remove(0));
                data_req_receivers.push(v_data_req_bt_receivers.rows[col].remove(0));
                free_space_req_receivers.push(v_free_space_req_tb_receivers.rows[col].remove(0));
                free_space_req_senders.push(v_free_space_req_bt_senders.rows[col].remove(0));
                free_space_resp_senders.push(v_free_space_resp_tb_senders.rows[col].remove(0));
                free_space_resp_receivers.push(v_free_space_resp_bt_receivers.rows[col].remove(0));
                dealloc_req_receivers.push(v_dealloc_req_tb_receivers.rows[col].remove(0));
                dealloc_req_senders.push(v_dealloc_req_bt_senders.rows[col].remove(0));
            }

            // Create the VPMU with all the connections
            let hw_config = PPMUHwConfig {
                input_simd: 1,
                output_simd: 1,
                max_num_outputs: PMU_DATA_OUTPUT_PORTS,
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

            // Get the appropriate number of input receivers and senders
            for _ in 0..PMU_DATA_INPUT_PORTS {
                pmu_input_receivers.push(input_receivers.remove(0));
                pmu_input_senders.push(input_senders.remove(0));
            }

            // Get the appropriate number of token output senders and receivers
            for _ in 0..PMU_TOKEN_OUTPUT_PORTS {
                pmu_token_senders.push(token_senders.remove(0));
                pmu_token_output_receivers.push(token_receivers.remove(0));
            }

            // Get the appropriate number of token input receivers and senders
            for _ in 0..PMU_TOKEN_INPUT_PORTS {
                pmu_token_receivers.push(data_request_receivers.remove(0));
                pmu_token_input_senders.push(data_request_senders.remove(0));
            }

            // Get the appropriate number of data output senders and receivers
            for _ in 0..PMU_DATA_OUTPUT_PORTS {
                pmu_data_senders.push(data_senders.remove(0));
                pmu_data_receivers.push(data_receivers.remove(0));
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
                2,  // TODO: This isn't correct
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