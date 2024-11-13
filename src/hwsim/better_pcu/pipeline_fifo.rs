use dam::structures::{Time, TimeManager};
use futures::{channel::mpsc::{self, SendError}, FutureExt, SinkExt, StreamExt};
// Implementation of a Channel that blocks send() until the receiver has dequeued the sent item.
// This is needed since mpsc::channel(i) for futures actually has capacity #N_SENDERS + i, so its 
// capacity is not actually 0.
// This implementation emulates a channel of zero capacity.

pub struct Timestamped<T> {
    pub data: T,
    pub time: Time,
}

pub struct Sender<T> {
    sender: mpsc::Sender<Timestamped<T>>,
    receiver: mpsc::Receiver<()>
}

impl <T> Sender<T> {
    pub async fn send(&mut self, data: T, mngr: &TimeManager, delay: u64) -> Result<(), SendError> {
        let t = self.sender.send(Timestamped { data: data, time: mngr.tick() + delay }).await; // After sending something, wait until it is dequeued. 
        self.receiver.next().await;
        t
    }
}

pub struct Receiver<T> {
    receiver: mpsc::Receiver<Timestamped<T>>,
    sender: mpsc::Sender<()>,
    peeked: Option<Option<Timestamped<T>>>
}

impl <T> Receiver<T> {
    pub async fn next(&mut self, mngr: &TimeManager) -> Option<T> {
        if self.peeked.is_some() {
            let peeked = self.peeked.take();
            self.sender.send(()).await.unwrap();
            return peeked.unwrap().map(|t| t.data);
        }
        let next = self.receiver.next().await; // After dequeuing something, send a signal to the sender so it can send the next thing.
        self.sender.send(()).await.unwrap();
        next.as_ref().map(|t| mngr.advance(t.time));
        next.map(|t| t.data)
    }

    pub async fn peek(&mut self, mngr: &TimeManager) -> Option<&T> {
        if self.peeked.is_none() {
            self.peeked = Some(self.receiver.next().await);
        }
        self.peeked.as_ref().unwrap().as_ref().map(|t| mngr.advance(t.time));
        self.peeked.as_ref().unwrap().as_ref().map(|t| &t.data)
    }
}

pub fn channel<T>() -> (Sender<T>, Receiver<T>) {
    let (tx, rx) = mpsc::channel(0);
    let (tx2, rx2) = mpsc::channel(0);
    (Sender { sender: tx, receiver: rx2 }, Receiver { receiver: rx, sender: tx2, peeked: None })
}

#[cfg(test)] 
mod tests {
    use futures::executor::block_on;
    use tokio::runtime::Builder;
    use std::time::Duration;
    use super::*;

    async fn send(mut snd: Sender<i32>) {
        let mngr = TimeManager::default();

        snd.send(0, &mngr, 0).await;
        println!("Sent 0");
        snd.send(1, &mngr, 0).await;
        println!("Sent 1");
        snd.send(2, &mngr, 0).await;
        println!("Sent 2");
    }

    async fn recv(mut rcv: Receiver<i32>) {
        let mngr = TimeManager::default();

        rcv.peek(&mngr).await;
        assert_eq!(rcv.next(&mngr).await.unwrap(), 0);
        println!("Received 0");
        assert_eq!(rcv.next(&mngr).await.unwrap(), 1);
        println!("Received 1");
        assert_eq!(rcv.next(&mngr).await.unwrap(), 2);
        println!("Received 2");
    }

    async fn run_channels() {
        let (mut snd, mut rcv) = channel::<i32>();
        let snd_task = send(snd);
        let rcv_task = recv(rcv);
        futures::join!(snd_task, rcv_task);
    }

    #[test]
    fn test_channel() {
        let rt = Builder::new_multi_thread()
        .worker_threads(1) // Specify the number of threads
        .thread_stack_size(3 * 1024 * 1024) // Increase the stack size to 3 MB or more
        .build()
        .expect("Failed to create Tokio runtime");

        rt.block_on(run_channels());
    }
}