/* * This class helps simulate closely coupled hardware pipelines, like the 
 *   inner workings of a PCU. Pipeline_FIFO models a FIFO of Channel Size 1.
 * * This FIFO is similar to the DAM Channel, but has some key differences 
 *   in terms of timing behavior:
 *
 * * Just like a DAM Channel, the FIFO implicitly advances the time when 
 *   an element is enqueued or dequeued to the current time.
 * * However, this FIFO implementation allows for both an enqueue and a
 *   dequeue at the same clock cycle. This is not possible in a DAM Channel.
 * * This models the behavior of an actual hardware pipeline closely, since
 *   a FlipFlop can be read and written to in the same clock cycle.
 * 
 * * To enable backpressure, the FIFO has a peek() function that allows the
 *   receiver to look at the next element without dequeuing it.
 * * This way, the reader can access and hold data in the pipeline for
 *   several cycles. 
 * 
 * * This is required for true backpressure: For a pipeline stage [i], if the
 *   next stage [i+1] is not ready to accept data, the pipeline stage [i] 
 *   should not dequeue the data. Therefore, the dequeue() in stage [i] 
 *   should only happen after the enqueue(). However, the data thats enqueued
 *   from stage [i] to [i+1] is dependent on the data in the register between
 *   [i-1] and [i]. Therefore, in a tightly coupled pipeline, the data should
 *   first be peek'ed and only dequeued after the enqueue has happened.
 */

use dam::structures::{Time, TimeManager};
use tokio::sync::mpsc::{self, error::SendError};

#[derive(Debug)]
pub struct Timestamped<T> {
    pub data: T,
    pub time: Time,
}

pub struct Sender<T> {
    sender: mpsc::Sender<Timestamped<T>>,
    receiver: mpsc::Receiver<()>
}

impl <T> Sender<T> {
    pub async fn send(&mut self, data: T, mngr: &TimeManager, delay: u64) -> Result<(), SendError<Timestamped<T>>> {
        let t = self.sender.send(
            Timestamped { data: data, time: mngr.tick() + delay }).await; // After sending something, wait until it is dequeued. 
        self.receiver.recv().await;
        t
    }
}

pub struct Receiver<T> {
    receiver: mpsc::Receiver<Timestamped<T>>,
    sender: mpsc::Sender<()>,
    peeked: Option<Option<Timestamped<T>>>
}

impl <T> Receiver<T> {
    pub async fn advance(&mut self, mngr: &TimeManager) -> Option<()> {
        if self.peeked.is_some() {
            self.peeked.take();
            self.sender.send(()).await.unwrap();
            return Some(());
        }
        
        // After dequeuing something, send a signal to the sender 
        // to signal that the next enqueue() can return.
        let next = self.receiver.recv().await; 
        self.sender.send(()).await.unwrap();
        next.as_ref().map(|t| mngr.advance(t.time));
        if next.is_some() {
            Some(())
        } else {
            None
        }
    }

    pub async fn peek_once(&mut self, mngr: &TimeManager) -> Option<T> {
        if self.peeked.is_none() {
            self.peeked = Some(self.receiver.recv().await);
        }
        self.peeked.as_ref().unwrap().as_ref().map(|t| mngr.advance(t.time));
        self.peeked.as_mut().unwrap().take().map(|t| t.data)
    }

    pub async fn peek(&mut self, mngr: &TimeManager) -> Option<&T> {
        if self.peeked.is_some() && self.peeked.as_ref().unwrap().is_none() {
            panic!("Called peek() after peek_once()!");
        }
        if self.peeked.is_none() {
            self.peeked = Some(self.receiver.recv().await);
        }
        self.peeked.as_ref().unwrap().as_ref().map(|t| mngr.advance(t.time));
        self.peeked.as_ref().unwrap().as_ref().map(|t| &t.data)
    }
}

pub fn channel<T>() -> (Sender<T>, Receiver<T>) {
    let (tx, rx) = mpsc::channel(1);
    let (tx2, rx2) = mpsc::channel(1);
    (Sender { sender: tx, receiver: rx2 }, Receiver { receiver: rx, sender: tx2, peeked: None })
}

#[cfg(test)] 
mod tests {
    use tokio::runtime::Builder;
    use std::sync::atomic::{AtomicIsize, Ordering};
    use super::*;

    async fn send(mut snd: Sender<i32>, counter: &AtomicIsize) {
        let mngr = TimeManager::default();

        counter.fetch_add(1, Ordering::SeqCst);
        snd.send(1, &mngr, 0).await.unwrap();

        counter.fetch_add(1, Ordering::SeqCst);
        snd.send(2, &mngr, 0).await.unwrap();
        
        counter.fetch_add(1, Ordering::SeqCst);
        snd.send(3, &mngr, 0).await.unwrap();
        
        counter.fetch_add(1, Ordering::SeqCst);
        snd.send(4, &mngr, 0).await.unwrap();
    }

    async fn recv(mut rcv: Receiver<i32>, counter: &AtomicIsize) {
        let mngr = TimeManager::default();

        println!("Start receiving");

        rcv.peek(&mngr).await;
        assert!(counter.load(Ordering::SeqCst) == 1);
        rcv.advance(&mngr).await;
        println!("Acknowledged 1");

        
        assert_eq!(rcv.peek_once(&mngr).await.unwrap(), 2);
        assert!(counter.load(Ordering::SeqCst) == 2);
        rcv.advance(&mngr).await;
        println!("Ack 2");

        assert_eq!(rcv.peek_once(&mngr).await.unwrap(), 3);
        assert!(counter.load(Ordering::SeqCst) == 3);
        rcv.advance(&mngr).await;
        

        assert_eq!(rcv.peek_once(&mngr).await.unwrap(), 4);
        assert!(counter.load(Ordering::SeqCst) == 4);
        rcv.advance(&mngr).await;
    }

    async fn run_channels() {
        let (snd, rcv) = channel::<i32>();
        let counter = AtomicIsize::new(0);

        let snd_task = send(snd, &counter);
        let rcv_task = recv(rcv, &counter);
        futures::join!(snd_task, rcv_task);
    }

    #[test]
    fn test_channel() {
        let rt = Builder::new_multi_thread()
        .worker_threads(1)
        .thread_stack_size(3 * 1024 * 1024) 
        .build()
        .expect("Failed to create Tokio runtime");

        rt.block_on(run_channels());
    }
}