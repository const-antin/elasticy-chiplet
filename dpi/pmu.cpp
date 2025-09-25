#include <stdint.h>
#include <unordered_map>
#include <vector>
#include <queue>
#include <optional>
#include <cstring>
#include <iostream>
#include <cstdio>

// Debug flag - set to true to enable debug output
static const bool PMU_DEBUG = false;

// Type definitions matching BSV interface (all 32-bit)
using pmu_id_t = uint32_t;
using stop_token_t = uint32_t;
using ref_inner_t = uint32_t;
using cpp_token_t = uint32_t;

// Internal ranked element for tiles
struct ranked_tile {
    std::vector<uint8_t> tile_data;  // Copy of the actual tile data
    size_t size_in_bits;
    stop_token_t rank;

    ranked_tile(const void* data, size_t bits, stop_token_t r) 
        : size_in_bits(bits), rank(r) {
        // Calculate bytes needed (round up)
        size_t bytes = (bits + 7) / 8;
        tile_data.resize(bytes);
        std::memcpy(tile_data.data(), data, bytes);
    }
};

// Output token structure
struct output_token {
    cpp_token_t token_id;
    ref_inner_t ref;
    stop_token_t rank;
    bool deallocate;
    
    output_token(cpp_token_t id, ref_inner_t r, stop_token_t rank_val, bool dealloc)
        : token_id(id), ref(r), rank(rank_val), deallocate(dealloc) {}
};

using tile_body = std::vector<ranked_tile>;

// Data group with requesting rank
struct data_group {
    tile_body tiles;
    stop_token_t requesting_rank;
    
    data_group(tile_body&& t, stop_token_t req_rank) 
        : tiles(std::move(t)), requesting_rank(req_rank) {}
    
    data_group(const tile_body& t, stop_token_t req_rank) 
        : tiles(t), requesting_rank(req_rank) {}
};

// Static storage
static uint32_t global_token_id = 1000;
static std::unordered_map<pmu_id_t, stop_token_t> pmu_ranks;
static std::unordered_map<pmu_id_t, tile_body> tile_storage;  // Accumulating tiles
static std::unordered_map<pmu_id_t, std::queue<output_token>> token_output_queue;  // Tokens ready to emit
static std::unordered_map<pmu_id_t, std::unordered_map<cpp_token_t, tile_body>> completed_blocks;  // Blocks waiting for token return
static std::unordered_map<pmu_id_t, std::queue<data_group>> data_output_queue;  // Data ready to emit with requesting rank

// Internal helper functions
void initialize_pmu_if_needed(pmu_id_t id, stop_token_t rank = 0) {
    if (pmu_ranks.find(id) == pmu_ranks.end()) {
        pmu_ranks[id] = rank;
        tile_storage[id] = tile_body();
        token_output_queue[id] = std::queue<output_token>();
        completed_blocks[id] = std::unordered_map<cpp_token_t, tile_body>();
        data_output_queue[id] = std::queue<data_group>();
    }
}

// ============================================================================
// BDPI Functions for Bluespec SystemVerilog Interface
// ============================================================================

extern "C" {

/**
 * Put tile data into the memory unit
 * Stores ONE tile per call, accumulates until stop_token >= pmu_rank
 * @param id PMU identifier
 * @param tile_data Pointer to tile data
 * @param stop_token Stop token associated with this tile
 * @param put_size Size of the tile data in bits
 */
void cpp_pmu_put_data(pmu_id_t id, void* tile_data, stop_token_t stop_token, int32_t put_size) {
    initialize_pmu_if_needed(id);
    
    if (PMU_DEBUG) {
        std::cout << "Storing ONE tile with rank " << stop_token 
                  << " (size=" << put_size << " bits)" << std::endl;
    }
    
    // Store exactly one tile with its data copied
    tile_storage[id].emplace_back(tile_data, put_size, stop_token);
    
    if (PMU_DEBUG) {
        std::cout << "Total accumulated tiles: " << tile_storage[id].size() << std::endl;
    }
    
    // Check if this tile's stop token triggers block completion
    stop_token_t pmu_rank = pmu_ranks[id];
    
    if (PMU_DEBUG) {
        std::cout << "Checking stop condition: stop_token=" << stop_token 
                  << ", pmu_rank=" << pmu_rank << std::endl;
    }
    
    if (stop_token >= pmu_rank) {
        if (PMU_DEBUG) {
            std::cout << "Stop condition met! Emitting token for " << tile_storage[id].size() 
                      << " tiles" << std::endl;
        }
        
        // Generate output token
        cpp_token_t new_token_id = global_token_id++;
        stop_token_t output_token_rank = stop_token - pmu_rank;
        output_token new_token(new_token_id, 0, output_token_rank, false);
        
        // Store the completed block with the token ID (waiting for token return)
        completed_blocks[id][new_token_id] = std::move(tile_storage[id]);
        tile_storage[id].clear();  // Reset for next block
        
        // Emit the token (data will be emitted when token returns)
        token_output_queue[id].push(new_token);
        
        if (PMU_DEBUG) {
            std::cout << "Generated token: ID=" << new_token_id 
                      << ", rank=" << output_token_rank 
                      << " (data stored, waiting for token return)" << std::endl;
        }
    } else {
        if (PMU_DEBUG) {
            std::cout << "Stop condition NOT met, continuing to accumulate" << std::endl;
        }
    }
}

/**
 * Put token into the memory unit - THIS IS WHEN TOKEN RETURNS
 * When a token returns, release the associated data block
 * @param id PMU identifier
 * @param ref Reference/pointer data
 * @param stop_token Stop token rank (this is the requesting rank!)
 * @param deallocate Deallocate flag (32-bit, but treated as bool)
 */
void cpp_pmu_put_token(pmu_id_t id, ref_inner_t ref, stop_token_t stop_token, uint32_t deallocate) {
    initialize_pmu_if_needed(id);
    
    if (PMU_DEBUG) {
        std::cout << "Token returned: ref=0x" << std::hex << ref << std::dec 
                  << ", requesting_rank=" << stop_token 
                  << ", deallocate=" << (deallocate ? "true" : "false") << std::endl;
    }
    
    // Find the corresponding completed block by matching token characteristics
    bool found_block = false;
    
    for (auto it = completed_blocks[id].begin(); it != completed_blocks[id].end(); ++it) {
        cpp_token_t token_id = it->first;
        tile_body& block = it->second;
        
        if (PMU_DEBUG) {
            std::cout << "Checking token ID " << token_id << " for matching block" << std::endl;
        }
        
        if (deallocate) {
            // Move the block to data output queue and remove from completed_blocks
            data_output_queue[id].emplace(std::move(block), stop_token);
            completed_blocks[id].erase(it);
            
            if (PMU_DEBUG) {
                std::cout << "Deallocating: Moved data block for token ID " << token_id 
                          << " (data now available for reading with requesting_rank=" << stop_token << ")" << std::endl;
            }
        } else {
            // Copy the block to data output queue, keep in completed_blocks for reuse
            data_output_queue[id].emplace(block, stop_token);
            
            if (PMU_DEBUG) {
                std::cout << "Not deallocating: Copied data block for token ID " << token_id 
                          << " (data available for reading, original preserved for reuse)" << std::endl;
            }
        }
        
        found_block = true;
        break; // Take the first available block
    }
    
    if (!found_block && PMU_DEBUG) {
        std::cout << "No matching block found for returned token" << std::endl;
    }
}

/**
 * Get tile data from the memory unit
 * @param target Output buffer to copy tile data to
 * @param id PMU identifier
 */
void cpp_pmu_get_data_tile(void* target, pmu_id_t id) {
    if (data_output_queue.find(id) != data_output_queue.end() && 
        !data_output_queue[id].empty()) {
        
        data_group& front_group = data_output_queue[id].front();
        tile_body& front_data = front_group.tiles;
        
        if (!front_data.empty()) {
            ranked_tile& tile = front_data[0];
            
            if (PMU_DEBUG) {
                std::cout << "Reading tile data (size=" << tile.size_in_bits << " bits)" << std::endl;
            }
            
            // Copy the tile data to target buffer
            size_t bytes_to_copy = (tile.size_in_bits + 7) / 8;
            std::memcpy(target, tile.tile_data.data(), bytes_to_copy);
            
            front_data.erase(front_data.begin());

            // If this was the last tile in the group, remove the group
            if (front_data.empty()) {
                if (PMU_DEBUG) {
                    std::cout << "Block fully consumed, removing from queue" << std::endl;
                }
                data_output_queue[id].pop();
            }
        }
    }
}

/**
 * Get stop token from the data being read
 * @param id PMU identifier  
 * @return Stop token of the current data element
 */
stop_token_t cpp_pmu_get_data_st(pmu_id_t id) {
    if (data_output_queue.find(id) != data_output_queue.end() && 
        !data_output_queue[id].empty()) {
        
        data_group& front_group = data_output_queue[id].front();
        tile_body& front_data = front_group.tiles;
        
        if (!front_data.empty()) {
            stop_token_t original_rank = front_data[0].rank;
            
            // If this is the last element in the group, apply the formula
            if (front_data.size() == 1) {
                stop_token_t requesting_rank = front_group.requesting_rank;
                stop_token_t pmu_rank = pmu_ranks[id];
                stop_token_t output_rank = requesting_rank + pmu_rank;
                
                if (PMU_DEBUG) {
                    std::cout << "Last element in block, applying formula: " 
                              << "requesting_rank(" << requesting_rank << ") + pmu_rank(" << pmu_rank 
                              << ") = " << output_rank << std::endl;
                }
                return output_rank;
            } else {
                if (PMU_DEBUG) {
                    std::cout << "Not last element (" << front_data.size() << " remaining), keeping original rank: " << original_rank << std::endl;
                }
                return original_rank; // Keep original rank for non-last elements
            }
        }
    }
    
    return 0; // No data available
}

/**
 * Get reference from the generated token
 * @param id PMU identifier
 * @return Reference/pointer data from token
 */
ref_inner_t cpp_pmu_get_token_ref(pmu_id_t id) {
    if (token_output_queue.find(id) != token_output_queue.end() && 
        !token_output_queue[id].empty()) {
        
        return token_output_queue[id].front().ref;
    }
    
    return 0; // No token available
}

/**
 * Get stop token from the generated token
 * @param id PMU identifier
 * @return Stop token rank from generated token
 */
stop_token_t cpp_pmu_get_token_st(pmu_id_t id) {
    if (token_output_queue.find(id) != token_output_queue.end() && 
        !token_output_queue[id].empty()) {
        
        return token_output_queue[id].front().rank;
    }
    
    return 0; // No token available
}

/**
 * Get deallocate flag from the generated token
 * @param id PMU identifier
 * @return Deallocate flag
 */
bool cpp_pmu_get_token_deallocate(pmu_id_t id) {
    if (token_output_queue.find(id) != token_output_queue.end() && 
        !token_output_queue[id].empty()) {
        
        return true;
    }
    
    return false; // No token available
}

/**
 * Pop the token from the token queue.
 * @param id PMU identifier
 */
void cpp_pmu_pop_token(pmu_id_t id) {
    if (token_output_queue.find(id) != token_output_queue.end() && 
        !token_output_queue[id].empty()) {
        
        if (PMU_DEBUG) {
            std::cout << "Popping token from PMU " << id << std::endl;
        }
        token_output_queue[id].pop();  // Simply pop the token
    } else {
        if (PMU_DEBUG) {
            std::cout << "No tokens to pop for PMU " << id << std::endl;
        }
    }
}

/**
 * Check if PMU is ready to accept tile data
 */
bool cpp_pmu_put_data_ready(pmu_id_t id) {
    return true; // Always ready to accumulate data
}

/**
 * Check if PMU is ready to accept tokens
 */
bool cpp_pmu_put_token_ready(pmu_id_t id) {
    return true; // Always ready to process tokens
}

/**
 * Check if PMU has tile data ready for output
 */
bool cpp_pmu_get_data_ready(pmu_id_t id) {
    auto it = data_output_queue.find(id);
    return (it != data_output_queue.end()) && !it->second.empty();
}

/**
 * Check if PMU has tokens ready for output
 */
bool cpp_pmu_get_token_ready(pmu_id_t id) {
    auto it = token_output_queue.find(id);
    return (it != token_output_queue.end()) && !it->second.empty();
}

// ============================================================================
// Additional utility functions for debugging and management
// ============================================================================

/**
 * Initialize a PMU with a specific rank
 */
void cpp_pmu_init(pmu_id_t id, stop_token_t rank) {
    initialize_pmu_if_needed(id, rank);
    if (PMU_DEBUG) {
        std::cout << "PMU " << id << " initialized with rank " << rank << std::endl;
    }
}

/**
 * Get current PMU rank
 */
stop_token_t cpp_pmu_get_rank(pmu_id_t id) {
    auto it = pmu_ranks.find(id);
    return (it != pmu_ranks.end()) ? it->second : 0;
}

/**
 * Set PMU rank
 */
void cpp_pmu_set_rank(pmu_id_t id, stop_token_t rank) {
    if (PMU_DEBUG) {
        std::cout << "Setting PMU " << id << " rank to " << rank << std::endl;
    }
    initialize_pmu_if_needed(id, rank);
    pmu_ranks[id] = rank;
}

/**
 * Get statistics about a PMU (for debugging)
 */
void cpp_pmu_get_stats(pmu_id_t id, uint32_t* stored_tiles, uint32_t* pending_tokens, uint32_t* pending_data_groups) {
    *stored_tiles = 0;
    *pending_tokens = 0;
    *pending_data_groups = 0;
    
    if (tile_storage.find(id) != tile_storage.end()) {
        *stored_tiles = tile_storage[id].size();
    }
    
    if (token_output_queue.find(id) != token_output_queue.end()) {
        *pending_tokens = token_output_queue[id].size();
    }
    
    if (data_output_queue.find(id) != data_output_queue.end()) {
        *pending_data_groups = data_output_queue[id].size();
    }
}

/**
 * Reset a PMU (clear all state)
 */
void cpp_pmu_reset(pmu_id_t id) {
    pmu_ranks.erase(id);
    tile_storage.erase(id);
    token_output_queue.erase(id);
    completed_blocks.erase(id);
    data_output_queue.erase(id);
}

/**
 * Reset all PMUs (global reset)
 */
void cpp_pmu_reset_all() {
    pmu_ranks.clear();
    tile_storage.clear();
    token_output_queue.clear();
    completed_blocks.clear();
    data_output_queue.clear();
    global_token_id = 1000;
}

/**
 * Debug function to print PMU state
 */
void cpp_pmu_debug_print(pmu_id_t id) {
    printf("PMU %u Debug Info:\n", id);
    
    if (pmu_ranks.find(id) != pmu_ranks.end()) {
        printf("  Rank: %u\n", pmu_ranks[id]);
        printf("  Stored tiles (accumulating): %zu\n", tile_storage[id].size());
        printf("  Pending tokens (to emit): %zu\n", token_output_queue[id].size());
        printf("  Completed blocks (waiting for token return): %zu\n", completed_blocks[id].size());
        printf("  Pending data groups (ready to read): %zu\n", data_output_queue[id].size());
    } else {
        printf("  PMU not initialized\n");
    }
}

} // extern "C"