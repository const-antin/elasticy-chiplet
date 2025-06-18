use crate::hwsim::hwlib::pmu_utils::enums::Direction;

pub fn direction_to_target(x: usize, y: usize, n: usize, m: usize, target_x: usize, target_y: usize) -> Option<Direction> {
    // Priority: horizontal movement first, then vertical
    if target_x < x && x > 0 {
        Some(Direction::Left)
    } else if target_x > x && x < n - 1 {
        Some(Direction::Right)
    } else if target_y < y && y > 0 {
        Some(Direction::Up)
    } else if target_y > y && y < m - 1 {
        Some(Direction::Down)
    } else {
        None // Already at target or can't move in that direction
    }
}

pub fn direction_to_index(x: usize, y: usize, n: usize, m: usize, direction: Direction) -> Option<usize> {
    let mut index;
    
    match direction {
        Direction::Left => {
            if x == 0 { return None; } // No left neighbor
            return Some(0);
        }
        Direction::Right => {
            if x == n - 1 { return None; } // No right neighbor
            index = if x == 0 { 0 } else { 1 }; // Adjust for missing left channel
            return Some(index);
        }
        Direction::Up => {
            if y == 0 { return None; } // No up neighbor
            index = 0;
            if x > 0 { index += 1; }           // Account for left channel
            if x < n - 1 { index += 1; }   // Account for right channel
            return Some(index);
        }
        Direction::Down => {
            if y == m - 1 { return None; } // No down neighbor
            index = 0;
            if x > 0 { index += 1; }           // Account for left channel
            if x < n - 1 { index += 1; }   // Account for right channel
            if y > 0 { index += 1; }           // Account for up channel
            return Some(index);
        }
    }
}