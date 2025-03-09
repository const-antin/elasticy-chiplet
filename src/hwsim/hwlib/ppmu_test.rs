// // This isn't the real vpmu, it's just to test the ppmu and bitmap implementations

// #[cfg(test)]
// mod tests {

//     use crate::hwsim::hwlib::pmu_utils::CONFIG::{FRAME_COUNT, FRAME_SIZE, MEMORY_SIZE};
//     use crate::hwsim::hwlib::memory_sim::MemorySimulator;
//     use crate::hwsim::hwlib::pmu_utils::CONFIG::{NETWORK_LATENCY, FRAME_LOAD_LATENCY};
//     use crate::hwsim::scalar::Scalar;
//     use crate::hwsim::types::ScalarVec;

//     // extremely basic tests

//     // Works regardless of config values
//     #[test]
//     fn test_ppmu_creation() {
//         let mut memory_sim = MemorySimulator::new(1);
//         let mut test_vec = Vec::new();
//         test_vec.push(Scalar::I32(17));
//         let scalarvec = ScalarVec {
//             data: test_vec,
//         };
//         memory_sim.store((0, 0), scalarvec);
//         assert_eq!(memory_sim.ppmus.len(), 1); // Check correct number of ppmus
//         assert_eq!(memory_sim.ppmus.get(&(0, 0)).unwrap().frames.len(), FRAME_COUNT); // Check correct number of ppmus
//         assert_eq!(memory_sim.ppmus.get(&(0, 0)).unwrap().frames[0].data[0], Scalar::I32(17)); // check data was stored
//     }

//     // Works regardless of config values
//     #[test]
//     fn test_load_data_fetches_data_one_frame() {
//         if FRAME_SIZE >= 4 {
//             let mut memory_sim = MemorySimulator::new(1);
//             let mut test_vec = Vec::new();
//             test_vec.push(Scalar::I32(17));
//             test_vec.push(Scalar::I32(23));
//             test_vec.push(Scalar::I32(1));
//             test_vec.push(Scalar::I32(9));
//             let scalarvec = ScalarVec {
//                 data: test_vec,
//             };
//             let (stored_location, _cycles) = memory_sim.store((0, 0), scalarvec.clone());

//             let mut store_address = Vec::new();
//             store_address.push(((0, 0), 0));

//             assert_eq!(stored_location.clone(), store_address);

//             let (loaded_data, load_cycles) = memory_sim.load((0, 0), stored_location);

//             // check that store locations are correct
//             assert_eq!(scalarvec, loaded_data); // check round trip
//             assert_eq!(load_cycles, FRAME_LOAD_LATENCY * ((scalarvec.data.len() + FRAME_SIZE - 1) / FRAME_SIZE));
//         }
//     }

//     // Works regardless of config values
//     #[test]
//     fn test_load_data_fetches_data_multiple_frames() {
//         if FRAME_SIZE == 4 {
//             let mut memory_sim = MemorySimulator::new(1);
//             let mut test_vec = Vec::new();
//             test_vec.push(Scalar::I32(17));
//             test_vec.push(Scalar::I32(23));
//             test_vec.push(Scalar::I32(1));
//             test_vec.push(Scalar::I32(9));
//             test_vec.push(Scalar::I32(8));
//             test_vec.push(Scalar::I32(2));
//             let scalarvec = ScalarVec {
//                 data: test_vec,
//             };
//             let (stored_location, _cycles) = memory_sim.store((0, 0), scalarvec.clone());

//             let mut store_address = Vec::new();
//             store_address.push(((0, 0), 0));
//             store_address.push(((0, 0), 1));

//             assert_eq!(stored_location.clone(), store_address);

//             let (loaded_data, load_cycles) = memory_sim.load((0, 0), stored_location);

//             // check that store locations are correct
//             assert_eq!(scalarvec, loaded_data); // check round trip
//             assert_eq!(load_cycles, FRAME_LOAD_LATENCY * ((scalarvec.data.len() + FRAME_SIZE - 1) / FRAME_SIZE));
//         }
//     }

//     // non neighbor tests. Only one ppmu at a time

//     // Works regardless of config values
//     #[test]
//     #[should_panic(expected = "Storage failed: Out of memory")]
//     fn test_full_memory_allocation() {
//         let mut memory_sim = MemorySimulator::new(1);
//         let mut test_vec = Vec::new();

//         for _ in 0..(FRAME_COUNT * FRAME_SIZE) {
//             test_vec.push(Scalar::I32(8));
//         }
//         let scalarvec = ScalarVec {
//             data: test_vec,
//         };

//         let (_stored_location, _cycles) = memory_sim.store((0, 0), scalarvec);
        
//         let frames = &memory_sim.ppmus.get(&(0, 0)).unwrap().frames;
//         for f in frames {
//             assert!(!memory_sim.ppmus.get(&(0, 0)).unwrap().frame_still_has_space(f.id));
//             for d in f.data {
//                 assert_eq!(d, Scalar::I32(8));
//             }
//         }

//         test_vec = Vec::new();
//         test_vec.push(Scalar::I32(8));
//         let scalarvec = ScalarVec {
//             data: test_vec,
//         };

//         // This should panic
//         let (_stored_location, _cycles) = memory_sim.store((0, 0), scalarvec);
//     }


//     #[test]
//     fn test_loading_stored_data() {
//         if MEMORY_SIZE == 32 && FRAME_SIZE == 4 {
//             let mut memory_sim = MemorySimulator::new(1);
//             let mut test_vec = Vec::new();
//             test_vec.push(Scalar::I32(17));
//             test_vec.push(Scalar::I32(23));
//             test_vec.push(Scalar::I32(1));
//             test_vec.push(Scalar::I32(9));
//             test_vec.push(Scalar::I32(8));
//             test_vec.push(Scalar::I32(2));
//             test_vec.push(Scalar::I32(17));
//             test_vec.push(Scalar::I32(23));
//             test_vec.push(Scalar::I32(1));
//             test_vec.push(Scalar::I32(9));
//             test_vec.push(Scalar::I32(8));
//             test_vec.push(Scalar::I32(2));
//             test_vec.push(Scalar::I32(17));
//             test_vec.push(Scalar::I32(23));
//             test_vec.push(Scalar::I32(1));
//             test_vec.push(Scalar::I32(9));
//             test_vec.push(Scalar::I32(8));
//             test_vec.push(Scalar::I32(2));
//             test_vec.push(Scalar::I32(17));
//             test_vec.push(Scalar::I32(23));
//             test_vec.push(Scalar::I32(1));
//             test_vec.push(Scalar::I32(9));
//             test_vec.push(Scalar::I32(8));
//             test_vec.push(Scalar::I32(2));
//             test_vec.push(Scalar::I32(17));
//             test_vec.push(Scalar::I32(23));
//             test_vec.push(Scalar::I32(1));
//             test_vec.push(Scalar::I32(9));
//             test_vec.push(Scalar::I32(8));
//             test_vec.push(Scalar::I32(2));
//             test_vec.push(Scalar::I32(17));
//             test_vec.push(Scalar::I32(23));

//             let scalarvec = ScalarVec {
//                 data: test_vec,
//             };
//             let (stored_location, _cycles) = memory_sim.store((0, 0), scalarvec.clone());

//             let mut store_address = Vec::new();
//             store_address.push(((0, 0), 0));
//             store_address.push(((0, 0), 1));
//             store_address.push(((0, 0), 2));
//             store_address.push(((0, 0), 3));
//             store_address.push(((0, 0), 4));
//             store_address.push(((0, 0), 5));
//             store_address.push(((0, 0), 6));
//             store_address.push(((0, 0), 7));

//             assert_eq!(stored_location.clone(), store_address);

//             let (loaded_data, load_cycles) = memory_sim.load((0, 0), stored_location);

//             // check that store locations are correct
//             assert_eq!(scalarvec, loaded_data); // check round trip
//             assert_eq!(load_cycles, FRAME_LOAD_LATENCY * ((scalarvec.data.len() + FRAME_SIZE - 1) / FRAME_SIZE));
//         }
//     }

//     // more complicated neighbor tests

//     #[test]
//     fn test_3x3_complicated() {
//         if MEMORY_SIZE == 32 && FRAME_SIZE == 4 {
//             let mut memory_sim = MemorySimulator::new(3); // 3x3
//             let mut test_vec_0_1 = Vec::new();
//             test_vec_0_1.push(Scalar::I32(17));
//             test_vec_0_1.push(Scalar::I32(23));
//             test_vec_0_1.push(Scalar::I32(1));
//             test_vec_0_1.push(Scalar::I32(9));
//             test_vec_0_1.push(Scalar::I32(8));
//             test_vec_0_1.push(Scalar::I32(2));
//             test_vec_0_1.push(Scalar::I32(17));
//             test_vec_0_1.push(Scalar::I32(23));
//             test_vec_0_1.push(Scalar::I32(1));
//             test_vec_0_1.push(Scalar::I32(9));
//             test_vec_0_1.push(Scalar::I32(8));
//             test_vec_0_1.push(Scalar::I32(2));
//             test_vec_0_1.push(Scalar::I32(17));
//             test_vec_0_1.push(Scalar::I32(23));
//             test_vec_0_1.push(Scalar::I32(1));
//             test_vec_0_1.push(Scalar::I32(9));
//             test_vec_0_1.push(Scalar::I32(8));
//             test_vec_0_1.push(Scalar::I32(2));
//             test_vec_0_1.push(Scalar::I32(17));
//             test_vec_0_1.push(Scalar::I32(23));
//             test_vec_0_1.push(Scalar::I32(1));
//             test_vec_0_1.push(Scalar::I32(9));
//             test_vec_0_1.push(Scalar::I32(8));
//             test_vec_0_1.push(Scalar::I32(2));
//             test_vec_0_1.push(Scalar::I32(17));
//             test_vec_0_1.push(Scalar::I32(23));
//             test_vec_0_1.push(Scalar::I32(1));
//             test_vec_0_1.push(Scalar::I32(9));
//             test_vec_0_1.push(Scalar::I32(8));
//             test_vec_0_1.push(Scalar::I32(2));
//             test_vec_0_1.push(Scalar::I32(17));
//             test_vec_0_1.push(Scalar::I32(23));

//             let scalarvec_0_1 = ScalarVec {
//                 data: test_vec_0_1,
//             };
//             let (stored_location_0_1, _cycles_0_1) = memory_sim.store((0, 1), scalarvec_0_1.clone());

//             let mut store_address_0_1 = Vec::new();
//             store_address_0_1.push(((0, 1), 0));
//             store_address_0_1.push(((0, 1), 1));
//             store_address_0_1.push(((0, 1), 2));
//             store_address_0_1.push(((0, 1), 3));
//             store_address_0_1.push(((0, 1), 4));
//             store_address_0_1.push(((0, 1), 5));
//             store_address_0_1.push(((0, 1), 6));
//             store_address_0_1.push(((0, 1), 7));

//             assert_eq!(stored_location_0_1.clone(), store_address_0_1);

//             let (loaded_data_0_1, load_cycles_0_1) = memory_sim.load((0, 1), stored_location_0_1.clone());
//             let (_loaded_data_0_1_from_1_1, load_cycles_0_1_from_1_1) = memory_sim.load((1, 1), stored_location_0_1.clone());

//             // check that store locations are correct
//             assert_eq!(scalarvec_0_1, loaded_data_0_1); // check round trip
//             assert_eq!(load_cycles_0_1, FRAME_LOAD_LATENCY * ((scalarvec_0_1.data.len() + FRAME_SIZE - 1) / FRAME_SIZE)); 
//             assert_eq!(load_cycles_0_1_from_1_1, FRAME_LOAD_LATENCY * ((scalarvec_0_1.data.len() + FRAME_SIZE - 1) / FRAME_SIZE) + stored_location_0_1.len() * 2 * NETWORK_LATENCY); 

//             // leaves 1 frame open in (1, 0), but doesn't finish filling up all frames
//             let mut test_vec_1_0 = Vec::new();
//             for _ in 0..(MEMORY_SIZE - FRAME_SIZE - 1) { 
//                 test_vec_1_0.push(Scalar::I32(8));
//             }
//             let scalarvec_1_0 = ScalarVec {
//                 data: test_vec_1_0,
//             };
//             let (stored_location_1_0, _cycles_1_0) = memory_sim.store((1, 0), scalarvec_1_0.clone());
//             let mut store_address_1_0 = Vec::new();
//             store_address_1_0.push(((1, 0), 0));
//             store_address_1_0.push(((1, 0), 1));
//             store_address_1_0.push(((1, 0), 2));
//             store_address_1_0.push(((1, 0), 3));
//             store_address_1_0.push(((1, 0), 4));
//             store_address_1_0.push(((1, 0), 5));
//             store_address_1_0.push(((1, 0), 6));
//             assert_eq!(stored_location_1_0.clone(), store_address_1_0);
//             let (loaded_data_1_0, _load_cycles_1_0) = memory_sim.load((1, 0), stored_location_1_0);
//             assert_eq!(scalarvec_1_0, loaded_data_1_0); // check round trip

//             // leaves 1 frame open in (1, 2), but doesn't finish filling up all frames
//             let mut test_vec_1_2 = Vec::new();
//             for _ in 0..(MEMORY_SIZE - FRAME_SIZE - 1) {
//                 test_vec_1_2.push(Scalar::I32(17));
//             }
//             let scalarvec_1_2 = ScalarVec {
//                 data: test_vec_1_2,
//             };
//             let (stored_location_1_2, _cycles_1_2) = memory_sim.store((1, 2), scalarvec_1_2.clone());
//             let mut store_address_1_2 = Vec::new();
//             store_address_1_2.push(((1, 2), 0));
//             store_address_1_2.push(((1, 2), 1));
//             store_address_1_2.push(((1, 2), 2));
//             store_address_1_2.push(((1, 2), 3));
//             store_address_1_2.push(((1, 2), 4));
//             store_address_1_2.push(((1, 2), 5));
//             store_address_1_2.push(((1, 2), 6));
//             assert_eq!(stored_location_1_2.clone(), store_address_1_2);
//             let (loaded_data_1_2, _load_cycles_1_2) = memory_sim.load((1, 2), stored_location_1_2);
//             assert_eq!(scalarvec_1_2, loaded_data_1_2); // check round trip


//             // now fill in the middle (1, 1)
//             // (0, 1) is full
//             // (1, 0) has 1 frame
//             // (1, 2) has 1 frame
//             // (2, 1) has 8 frames
//             // next thing to be filled in is (0, 0)

//             let mut test_vec_1_1 = Vec::new();
//             // 32 fills in (1, 1), 32 to fill up (2, 1), 8 to fill in both (1, 0) and (1, 2), 13 to fill in 4 frames of (0, 0)
//             for _ in 0..(32 + 32 + 4 + 4 + 13) {
//                 test_vec_1_1.push(Scalar::I32(13));
//             }
//             let scalarvec_1_1 = ScalarVec {
//                 data: test_vec_1_1,
//             };
//             let (stored_location_1_1, _cycles_1_1) = memory_sim.store((1, 1), scalarvec_1_1.clone());
//             let mut store_address_1_1 = Vec::new();
//             store_address_1_1.push(((1, 1), 0));
//             store_address_1_1.push(((1, 1), 1));
//             store_address_1_1.push(((1, 1), 2));
//             store_address_1_1.push(((1, 1), 3));
//             store_address_1_1.push(((1, 1), 4));
//             store_address_1_1.push(((1, 1), 5));
//             store_address_1_1.push(((1, 1), 6));
//             store_address_1_1.push(((1, 1), 7));

//             store_address_1_1.push(((1, 0), 7));

//             store_address_1_1.push(((1, 2), 7));

//             store_address_1_1.push(((2, 1), 0));
//             store_address_1_1.push(((2, 1), 1));
//             store_address_1_1.push(((2, 1), 2));
//             store_address_1_1.push(((2, 1), 3));
//             store_address_1_1.push(((2, 1), 4));
//             store_address_1_1.push(((2, 1), 5));
//             store_address_1_1.push(((2, 1), 6));
//             store_address_1_1.push(((2, 1), 7));

//             store_address_1_1.push(((0, 0), 0));
//             store_address_1_1.push(((0, 0), 1));
//             store_address_1_1.push(((0, 0), 2));
//             store_address_1_1.push(((0, 0), 3));
            

//             assert_eq!(stored_location_1_1.clone(), store_address_1_1);
//             let (loaded_data_1_1, load_cycles_1_1) = memory_sim.load((1, 1), stored_location_1_1.clone());
//             let (_loaded_data_1_1, load_cycles_1_1_from_2_2) = memory_sim.load((2, 2), stored_location_1_1);
//             assert_eq!(scalarvec_1_1, loaded_data_1_1); // check round trip

//             // 8 frames at (1, 1), 8 frames at (2, 1), 1 frame at (1, 0) and (1, 2), 4 frames at (0, 0)
//             let distance1: usize = 1 * 8 + 1 * 1 + 1 * 1 + 2 * 4;
//             assert_eq!(load_cycles_1_1, FRAME_LOAD_LATENCY * ((scalarvec_1_1.data.len() + FRAME_SIZE - 1) / FRAME_SIZE) + distance1 * 2 * NETWORK_LATENCY); 
            
//             let distance2: usize = 2 * 8 + 1 * 8 + 1 * 1 + 3 * 1 + 4 * 4;
//             assert_eq!(load_cycles_1_1_from_2_2, FRAME_LOAD_LATENCY * ((scalarvec_1_1.data.len() + FRAME_SIZE - 1)) / FRAME_SIZE + distance2 * 2 * NETWORK_LATENCY); 

//             // now fill in the bottom right (2, 2)
//             // (0, 1) is full
//             // (1, 0) is full
//             // (1, 2) is full
//             // (2, 1) is full
//             // (1, 1) is full
//             // (0, 0) has 4 frames

//             let mut test_vec_2_2 = Vec::new();
//             // 32 fills in (2, 2), 4 to fill in 2 frames of (0, 2)
//             for _ in 0..(32 + 5) {
//                 test_vec_2_2.push(Scalar::I32(13));
//             }
//             let scalarvec_2_2 = ScalarVec {
//                 data: test_vec_2_2,
//             };
//             let (stored_location_2_2, _cycles_2_2) = memory_sim.store((2, 2), scalarvec_2_2.clone());
//             let mut store_address_2_2 = Vec::new();
//             store_address_2_2.push(((2, 2), 0));
//             store_address_2_2.push(((2, 2), 1));
//             store_address_2_2.push(((2, 2), 2));
//             store_address_2_2.push(((2, 2), 3));
//             store_address_2_2.push(((2, 2), 4));
//             store_address_2_2.push(((2, 2), 5));
//             store_address_2_2.push(((2, 2), 6));
//             store_address_2_2.push(((2, 2), 7));

//             store_address_2_2.push(((2, 0), 0));
//             store_address_2_2.push(((2, 0), 1));
            

//             assert_eq!(stored_location_2_2.clone(), store_address_2_2);
//             let (loaded_data_2_2, _load_cycles_2_2) = memory_sim.load((2, 2), stored_location_2_2);
//             assert_eq!(scalarvec_2_2, loaded_data_2_2); // check round trip
//         }
        
//     }

//     #[test]
//     fn test_deallocate_3x3() {
//         if MEMORY_SIZE == 32 && FRAME_SIZE == 4 {
//             let mut memory_sim = MemorySimulator::new(3); // 3x3
//             let mut test_vec = Vec::new();
//             test_vec.push(Scalar::I32(17));
//             test_vec.push(Scalar::I32(23));
//             test_vec.push(Scalar::I32(1));
//             test_vec.push(Scalar::I32(9));
//             test_vec.push(Scalar::I32(8));
//             test_vec.push(Scalar::I32(2));
//             test_vec.push(Scalar::I32(17));
//             test_vec.push(Scalar::I32(23));
//             test_vec.push(Scalar::I32(1));
//             test_vec.push(Scalar::I32(9));
//             test_vec.push(Scalar::I32(8));
//             test_vec.push(Scalar::I32(2));
//             test_vec.push(Scalar::I32(17));
//             test_vec.push(Scalar::I32(23));
//             test_vec.push(Scalar::I32(1));
//             test_vec.push(Scalar::I32(9));
//             test_vec.push(Scalar::I32(8));
//             test_vec.push(Scalar::I32(2));
//             test_vec.push(Scalar::I32(17));
//             test_vec.push(Scalar::I32(23));
//             test_vec.push(Scalar::I32(1));
//             test_vec.push(Scalar::I32(9));
//             test_vec.push(Scalar::I32(8));
//             test_vec.push(Scalar::I32(2));
//             test_vec.push(Scalar::I32(17));
//             test_vec.push(Scalar::I32(23));
//             test_vec.push(Scalar::I32(1));
//             test_vec.push(Scalar::I32(9));
//             test_vec.push(Scalar::I32(8));
//             test_vec.push(Scalar::I32(2));
//             test_vec.push(Scalar::I32(17));
//             test_vec.push(Scalar::I32(23));

//             let scalarvec_0_1 = ScalarVec {
//                 data: test_vec,
//             };
//             let (stored_location_0_1, _cycles_0_1) = memory_sim.store((0, 1), scalarvec_0_1.clone());

//             // leaves 1 frame open in (1, 0), but doesn't finish filling up all frames
//             let mut test_vec_1_0 = Vec::new();
//             for _ in 0..(MEMORY_SIZE - FRAME_SIZE - 1) {
//                 test_vec_1_0.push(Scalar::I32(8));
//             }
//             let scalarvec_1_0 = ScalarVec {
//                 data: test_vec_1_0,
//             };
//             let (stored_location_1_0, _cycles_1_0) = memory_sim.store((1, 0), scalarvec_1_0.clone());

//             // leaves 1 frame open in (1, 2), but doesn't finish filling up all frames
//             let mut test_vec_1_2 = Vec::new();
//             for _ in 0..(MEMORY_SIZE - FRAME_SIZE - 1) {
//                 test_vec_1_2.push(Scalar::I32(17));
//             }
//             let scalarvec_1_2 = ScalarVec {
//                 data: test_vec_1_2,
//             };
//             let (stored_location_1_2, _cycles_1_2) = memory_sim.store((1, 2), scalarvec_1_2.clone());

//             // now fill in the middle (1, 1)
//             // (0, 1) is full
//             // (1, 0) has 1 frame
//             // (1, 2) has 1 frame
//             // (2, 1) has 8 frames
//             // next thing to be filled in is (0, 0)

//             let mut test_vec_1_1 = Vec::new();
//             // 32 fills in (1, 1), 32 to fill up (2, 1), 8 to fill in both (1, 0) and (1, 2), 13 to fill in 4 frames of (0, 0)
//             for _ in 0..(32 + 32 + 4 + 4 + 13) {
//                 test_vec_1_1.push(Scalar::I32(13));
//             }
//             let scalarvec_1_1 = ScalarVec {
//                 data: test_vec_1_1,
//             };
//             let (stored_location_1_1, _cycles_1_1) = memory_sim.store((1, 1), scalarvec_1_1.clone());

//             // now fill in the bottom right (2, 2)
//             // (0, 1) is full
//             // (1, 0) is full
//             // (1, 2) is full
//             // (2, 1) is full
//             // (1, 1) is full
//             // (0, 0) has 4 frames

//             let mut test_vec_2_2 = Vec::new();
//             // 32 fills in (2, 2), 4 to fill in 2 frames of (0, 2)
//             for _ in 0..(32 + 5) {
//                 test_vec_2_2.push(Scalar::I32(13));
//             }
//             let scalarvec_2_2 = ScalarVec {
//                 data: test_vec_2_2,
//             };
//             let (stored_location_2_2, _cycles_2_2) = memory_sim.store((2, 2), scalarvec_2_2.clone());


//             // at this point 
//             // (2, 2) is full
//             // (0, 1) is full
//             // (1, 0) is full
//             // (1, 2) is full
//             // (2, 1) is full
//             // (1, 1) is full
//             // (0, 0) has 4 free frames
//             // (2, 0) has 6 free frames

//             // Start to deallocate, check that things are filled as appropriate

//             // deallocate everything rooted at (1, 2)
//             memory_sim.deallocate(stored_location_1_2);
//             for i in 0..7 {
//                 assert_eq!(memory_sim.ppmus.get(&(1, 2)).unwrap().frame_bitmap.get(i), false);
//             }
//             assert_eq!(memory_sim.ppmus.get(&(1, 2)).unwrap().frame_bitmap.get(7), true);

//             // deallocate everything rooted at (1, 1)
//             // 32 fills in (1, 1), 32 to fill up (2, 1), 8 to fill in both (1, 0) and (1, 2), 13 to fill in 4 frames of (0, 0)
//             memory_sim.deallocate(stored_location_1_1);
//             // check (1, 1)
//             for i in 0..8 {
//                 assert_eq!(memory_sim.ppmus.get(&(1, 1)).unwrap().frame_bitmap.get(i), false);
//                 assert_eq!(memory_sim.ppmus.get(&(2, 1)).unwrap().frame_bitmap.get(i), false);
//             }
//             // check (1, 0) and (1, 2)
//             for i in 0..7 {
//                 assert_eq!(memory_sim.ppmus.get(&(1, 0)).unwrap().frame_bitmap.get(i), true);
//                 assert_eq!(memory_sim.ppmus.get(&(1, 2)).unwrap().frame_bitmap.get(i), false);
//             }
//             assert_eq!(memory_sim.ppmus.get(&(1, 0)).unwrap().frame_bitmap.get(7), false);
//             assert_eq!(memory_sim.ppmus.get(&(1, 2)).unwrap().frame_bitmap.get(7), false);
//             // check (0, 0)
//             for i in 0..8 {
//                 assert_eq!(memory_sim.ppmus.get(&(0, 0)).unwrap().frame_bitmap.get(i), false);
//             }

//             // deallocate (0, 1)
//             memory_sim.deallocate(stored_location_0_1);
//             for i in 0..8 {
//                 assert_eq!(memory_sim.ppmus.get(&(0, 1)).unwrap().frame_bitmap.get(i), false);
//             }

//             // deallocate (2, 2)
//             memory_sim.deallocate(stored_location_2_2);
//             for i in 0..8 {
//                 assert_eq!(memory_sim.ppmus.get(&(2, 2)).unwrap().frame_bitmap.get(i), false);
//                 assert_eq!(memory_sim.ppmus.get(&(2, 0)).unwrap().frame_bitmap.get(i), false);
//             }

//             // deallocate (1, 0), everything should be deallocated
//             memory_sim.deallocate(stored_location_1_0);
//             for x in 0..3 {
//                 for y in 0..3 {
//                     for i in 0..8 {
//                         assert_eq!(memory_sim.ppmus.get(&(x, y)).unwrap().frame_bitmap.get(i), false);
//                     }
//                 }
//             }
        
//         }

//     }




// }