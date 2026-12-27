//! Does what waits for the game, one after the other, away from the window's thread.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::{Sender, channel};

type Job = Box<dyn FnOnce() + Send>;

pub struct Worker {
    jobs: Sender<Job>,
    waiting: Arc<AtomicUsize>,
    is_allowed: Arc<AtomicBool>,
}

impl Worker {
    pub fn new() -> Self {
        let (jobs, queue) = channel::<Job>();
        let waiting = Arc::new(AtomicUsize::new(0));
        let is_allowed = Arc::new(AtomicBool::new(false));
        let (count, allowed) = (waiting.clone(), is_allowed.clone());
        std::thread::spawn(move || {
            for job in queue {
                // The user can switch to another program while a job waits, which must not get its keys
                if allowed.load(Ordering::Relaxed) {
                    job();
                }
                count.fetch_sub(1, Ordering::Relaxed);
            }
        });
        Worker { jobs, waiting, is_allowed }
    }

    /// Sets whether the game has the input. Without it, jobs that wait are dropped.
    pub fn allow(&self, is_allowed: bool) {
        self.is_allowed.store(is_allowed, Ordering::Relaxed);
    }

    /// Runs a job, or drops it when there are already `limit` others. The game disconnects a player for too many
    /// actions, so they must not pile up.
    pub fn run(&self, limit: usize, job: impl FnOnce() + Send + 'static) {
        if self.waiting.load(Ordering::Relaxed) >= limit {
            return;
        }
        self.waiting.fetch_add(1, Ordering::Relaxed);
        let _ = self.jobs.send(Box::new(job)); // the thread ends only with the program
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc::Receiver;

    /// Lets the test hold the worker until it sends something.
    fn hold(worker: &Worker) -> Sender<()> {
        let (release, held): (Sender<()>, Receiver<()>) = channel();
        let (started, has_started) = channel();
        worker.run(1, move || {
            started.send(()).unwrap();
            let _ = held.recv();
        });
        has_started.recv().unwrap();
        release
    }

    #[test]
    fn drops_jobs_that_pile_up() {
        let worker = Worker::new();
        worker.allow(true);
        let release = hold(&worker);
        let (done, results) = channel();
        for (limit, name) in [(1, "typing"), (2, "copy")] {
            let done = done.clone();
            worker.run(limit, move || done.send(name).unwrap());
        }
        drop((release, done));
        assert_eq!(results.iter().collect::<Vec<_>>(), ["copy"]);
    }

    #[test]
    fn drops_jobs_after_the_game_lost_the_input() {
        let worker = Worker::new();
        worker.allow(true);
        let release = hold(&worker);
        let (done, results) = channel();
        worker.run(2, move || done.send(()).unwrap());
        worker.allow(false);
        drop(release);
        assert!(results.recv().is_err());
    }
}
