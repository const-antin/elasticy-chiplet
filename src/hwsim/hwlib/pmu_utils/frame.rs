use crate::hwsim::types::Storage;

use super::{bitmap::Bitmap, config::{FRAME_COUNT, FRAME_SIZE}};

#[derive(Debug)]
pub enum FrameError {
    FrameFull,
    InvalidFrameId,
    AllocationFailed,
}

#[derive(Debug)]
pub struct Frame {
    pub id: usize,
    pub data: [Storage; FRAME_SIZE],
    pub num_stored: usize,
}

impl Frame {
    pub fn new(id: usize) -> Self {
        Frame {
            id,
            data: std::array::from_fn(|_| Storage::default()),
            num_stored: 0,
        }
    }
    
    pub fn clear(&mut self) {
        self.data = std::array::from_fn(|_| Storage::default());
        self.num_stored = 0;
    }
    
    pub fn store(&mut self, values: Storage) -> Result<(), FrameError> {
        if self.num_stored >= FRAME_SIZE {
            return Err(FrameError::FrameFull);
        }
        
        self.data[self.num_stored] = values;
        self.num_stored += 1;
        Ok(())
    }
    
    pub fn retrieve_all(&self) -> &[Storage] {
        &self.data[0..self.num_stored]
    }

    pub fn retrieve(&self, loc:usize) -> &Storage {
        &self.data[loc]
    }
}

pub struct FrameStorage {
    frames: [Frame; FRAME_COUNT],
    bitmap: Bitmap,
}

impl FrameStorage {
    pub fn new() -> Self {
        let frames = std::array::from_fn(|id| Frame::new(id));
        
        FrameStorage {
            frames,
            bitmap: Bitmap::new(FRAME_COUNT),
        }
    }

    pub fn get_store_count(&self, frame_id: i32) -> usize {
        self.frames[frame_id as usize].num_stored
    }
    
    pub fn allocate(&mut self) -> Option<usize> {
        let frame_id = self.bitmap.find_free()?;
        self.bitmap.set(frame_id);
        Some(frame_id)
    }
    
    pub fn deallocate(&mut self, frame_id: usize) -> Result<(), FrameError> {
        if frame_id >= FRAME_COUNT {
            return Err(FrameError::InvalidFrameId);
        }
        
        self.bitmap.clear(frame_id);
        self.frames[frame_id].clear();
        Ok(())
    }
    
    pub fn get_frame(&self, frame_id: usize) -> Result<&Frame, FrameError> {
        if frame_id >= FRAME_COUNT {
            return Err(FrameError::InvalidFrameId);
        }
        
        Ok(&self.frames[frame_id])
    }
    
    pub fn get_frame_mut(&mut self, frame_id: usize) -> Result<&mut Frame, FrameError> {
        if frame_id >= FRAME_COUNT {
            return Err(FrameError::InvalidFrameId);
        }
        
        Ok(&mut self.frames[frame_id])
    }
    
    pub fn store_data(&mut self, frame_id: usize, value: Storage) -> Result<(), FrameError> {
        let frame = self.get_frame_mut(frame_id)?;
        frame.store(value)
    }
    
    pub fn get_used_count(&self) -> usize {
        self.bitmap.get_set_count()
    }

    pub fn debug_bitmap(&self) -> String {
        self.bitmap.data.iter().rev()
            .map(|byte| {
                // Calculate how many bits to display for this byte
                let remaining_bits = std::cmp::min(8, FRAME_COUNT - 
                    (self.bitmap.data.len() - 1 - 
                     self.bitmap.data.iter().position(|&b| b == *byte).unwrap_or(0)) * 8);
                
                // Format the byte as binary string with proper width
                format!("{:0width$b}", byte, width = remaining_bits)
            })
            .collect::<Vec<String>>()
            .join("")
    }
}