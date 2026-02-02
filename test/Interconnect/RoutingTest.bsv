package RoutingTest;

import FIFO::*;
import FIFOF::*;
import Vector::*;
import Types::*;
import Parameters::*;
import Operation::*;
import GetPut::*;
import Routing::*;
import StmtFSM::*;
import TestBase::*;

module mkRoutingTestbench (Test);
    RoutingMesh_IFC mesh <- mkRoutingMesh;

    // Test state
    Reg#(UInt#(32)) cycle_count <- mkReg(0);
    Reg#(UInt#(8)) test_phase <- mkReg(0);
    Reg#(UInt#(8)) packets_sent <- mkReg(0);
    Reg#(UInt#(8)) packets_received <- mkReg(0);
    
    // Verification state - track what we expect to receive
    Vector#(4, Reg#(Maybe#(UInt#(32)))) expected_data <- replicateM(mkReg(tagged Invalid));
    Reg#(Maybe#(Coords)) expected_location <- mkReg(tagged Invalid);
    
    rule increment_cycle;
        cycle_count <= cycle_count + 1;
        if (cycle_count > 500) begin
            $display("Test timed out at cycle %d", cycle_count);
            test_failure();
        end
    endrule

    // Phase 0: Setup stream table
    rule setup_stream_table_0 if (test_phase == 0 && cycle_count == 2);
        $display("=== Phase 0: Setting up stream tables ===");
        
        // Register stream 1000 -> node (1,1) PMU
        mesh.nodes[0][0].register_stream(1000, Coords{x:1, y:1}, 0);
        $display("Registered stream 1000 -> (1,1) PMU");
    endrule
    rule setup_stream_table_1 if (test_phase == 0 && cycle_count == 3);
        $display("=== Phase 0: Setting up stream tables ===");
        
        // Register stream 2000 -> node (2,2) PCU 0  
        mesh.nodes[0][0].register_stream(2000, Coords{x:2, y:2}, 1);
        $display("Registered stream 2000 -> (2,2) PCU0");
        test_phase <= test_phase + 1;
    endrule
    
    // Phase 1: Test stream-based routing to PMU
    rule test_stream_to_pmu_0 if (test_phase == 1 && cycle_count > 15);
        $display("=== Phase 1: Stream routing to PMU ===");
        
        let test_msg = ChannelMessageWithID {
            channel_message: tagged Tag_Data tuple2(tagged Tag_Tile 42, 1),
            stream_id: tagged Valid 1000,  // Use stream ID
            target: tagged Invalid
        };
        
        mesh.nodes[0][0].put_from_pmu(test_msg);
        expected_data[0] <= tagged Valid 42;
        expected_location <= tagged Valid Coords{x:1, y:1};
        packets_sent <= packets_sent + 1;
        
        $display("Sent message with stream 1000 from (0,0) -> should go to (1,1) PMU");
        test_phase <= test_phase + 1;
    endrule

    rule test_stream_to_pmu_1 if (test_phase == 2 && cycle_count > 15);
        $display("=== Phase 1: Stream routing to PMU ===");
        
        let test_msg = ChannelMessageWithID {
            channel_message: tagged Tag_Data tuple2(tagged Tag_Tile 43, 1),
            stream_id: tagged Invalid,  // Should follow previous test
            target: tagged Invalid
        };
        
        mesh.nodes[0][0].put_from_pmu(test_msg);
        expected_data[1] <= tagged Valid 43;
        expected_location <= tagged Valid Coords{x:1, y:1};
        packets_sent <= packets_sent + 1;
        
        $display("Sent message with stream 1000 from (0,0) -> should go to (1,1) PMU");
        test_phase <= test_phase + 1;
    endrule
    
    // Phase 2: Consume message at destination PMU
    rule consume_pmu_message_0 if (test_phase == 3);
        let msg <- mesh.nodes[1][1].get_to_pmu();
        packets_received <= packets_received + 1;
        
        // Verify the message
        if (msg.channel_message matches tagged Tag_Data .data_tuple) begin
            let tile_data = tpl_1(data_tuple);
            let st        = tpl_2(data_tuple);
            if (tile_data matches tagged Tag_Tile .tile_val &&& tile_val == 42) begin
                $display("SUCCESS: Received correct message at (1,1) PMU: tile=%d", tile_val);
            end else begin
                $display("ERROR: Wrong tile data received at (1,1) PMU");
                test_failure();
            end
        end else begin
            $display("ERROR: Wrong message type received at (1,1) PMU");
            test_failure();
        end
        
        test_phase <= test_phase + 1;
    endrule

    rule consume_pmu_message_1 if (test_phase == 4);
        let msg <- mesh.nodes[1][1].get_to_pmu();
        packets_received <= packets_received + 1;
        
        // Verify the message
        if (msg.channel_message matches tagged Tag_Data .data_tuple) begin
            let tile_data = tpl_1(data_tuple);
            let st        = tpl_2(data_tuple);
            if (tile_data matches tagged Tag_Tile .tile_val &&& tile_val == 43) begin
                $display("SUCCESS: Received correct message at (1,1) PMU: tile=%d", tile_val);
            end else begin
                $display("ERROR: Wrong tile data received at (1,1) PMU");
                test_failure();
            end
        end else begin
            $display("ERROR: Wrong message type received at (1,1) PMU");
            test_failure();
        end
        
        test_phase <= test_phase + 1;
    endrule
    
    // Phase 3: Test stream-based routing to PCU
    rule test_stream_to_pcu if (test_phase == 5 && cycle_count > 30);
        $display("=== Phase 3: Stream routing to PCU ===");
        
        let test_msg = ChannelMessageWithID {
            channel_message: tagged Tag_Data tuple2(tagged Tag_Tile 123, 2),
            stream_id: tagged Valid 2000,  // Use stream ID
            target: tagged Invalid
        };
        
        mesh.nodes[0][0].put_from_pmu(test_msg);
        expected_data[2] <= tagged Valid 123;
        expected_location <= tagged Valid Coords{x:2, y:2};
        packets_sent <= packets_sent + 1;
        
        $display("Sent message with stream 2000 from (0,0) -> should go to (2,2) PCU0");
        test_phase <= test_phase + 1;
    endrule
    
    // Phase 4: Consume message at destination PCU
    rule consume_pcu_message if (test_phase == 6);
        let msg <- mesh.nodes[2][2].pcu_outputs[0].get();
        packets_received <= packets_received + 1;
        
        // Verify the message
        if (msg.channel_message matches tagged Tag_Data .data_tuple) begin
            let tile_data = tpl_1(data_tuple);
            let st        = tpl_2(data_tuple);
            if (tile_data matches tagged Tag_Tile .tile_val &&& tile_val == 123) begin
                $display("SUCCESS: Received correct message at (2,2) PCU0: tile=%d", tile_val);
            end else begin
                $display("ERROR: Wrong tile data received at (2,2) PCU0");
                test_failure();
            end
        end else begin
            $display("ERROR: Wrong message type received at (2,2) PCU0");
            test_failure();
        end
        
        test_phase <= test_phase + 1;
    endrule
    
    // Phase 5: Test PCU to PCU routing
    rule test_pcu_to_pcu if (test_phase == 7 && cycle_count > 50);
        $display("=== Phase 5: PCU to PCU routing ===");
        
        // Register stream for PCU-to-PCU routing
        mesh.nodes[1][1].register_stream(3000, Coords{x:3, y:3}, 1);
        
        let test_msg = ChannelMessageWithID {
            channel_message: tagged Tag_Data tuple2(tagged Tag_Tile 456, 3),
            stream_id: tagged Valid 3000,
            target: tagged Invalid
        };
        
        mesh.nodes[1][1].pcu_inputs[0].put(test_msg);
        packets_sent <= packets_sent + 1;
        
        $display("Sent message with stream 3000 from (1,1) PCU0 -> should go to (3,3) PCU0");
        test_phase <= test_phase + 1;
    endrule
    
    // Phase 6: Consume PCU-to-PCU message
    rule consume_pcu_to_pcu if (test_phase == 8);
        let msg <- mesh.nodes[3][3].pcu_outputs[0].get();
        packets_received <= packets_received + 1;
        
        if (msg.channel_message matches tagged Tag_Data .data_tuple) begin
            let tile_data = tpl_1(data_tuple);
            let st        = tpl_2(data_tuple);
            if (tile_data matches tagged Tag_Tile .tile_val &&& tile_val == 456) begin
                $display("SUCCESS: PCU-to-PCU message received correctly: tile=%d", tile_val);
            end else begin
                $display("ERROR: Wrong PCU-to-PCU tile data");
                test_failure();
            end
        end else begin
            $display("ERROR: Wrong PCU-to-PCU message type");
            test_failure();
        end
        
        test_phase <= test_phase + 1;
    endrule
    
    // Phase 7: Test summary
    rule test_summary if (test_phase == 9 && cycle_count > 70);
        $display("=== Test Summary ===");
        $display("Packets sent: %d", packets_sent);
        $display("Packets received: %d", packets_received);
        
        if (packets_sent == packets_received) begin
            $display("SUCCESS: All routing tests passed!");
        end else begin
            $display("FAILURE: Packet count mismatch");
            test_failure();
        end
        
        test_success();
    endrule
    
endmodule

module mkTestRoutingMesh (Test);
    RoutingTestbench_IFC testbench <- mkRoutingTestbench;
endmodule

endpackage