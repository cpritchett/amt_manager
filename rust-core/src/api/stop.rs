//! A one-use stop signal for a single operator-approved discovery operation.
use flutter_rust_bridge::frb;
use tokio::sync::watch;

#[frb(opaque)]
pub struct DiscoveryStop {
    signal: watch::Sender<bool>,
}

impl DiscoveryStop {
    #[frb(sync)]
    #[must_use]
    pub fn create() -> Self {
        Self {
            signal: watch::channel(false).0,
        }
    }

    /// Cancel only work attached to this handle, even before the first poll.
    #[frb(sync)]
    pub fn cancel(&self) {
        self.signal.send_replace(true);
    }

    pub(super) async fn until_stopped<T>(
        &self,
        work: impl std::future::Future<Output = Result<T, String>>,
    ) -> Result<T, String> {
        let mut stop = self.signal.subscribe();
        tokio::select! {
            biased;
            _ = stop.wait_for(|cancelled| *cancelled) => Err("Discovery cancelled".into()),
            result = work => result,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::future::pending;

    #[tokio::test]
    async fn stopping_before_start_prevents_dispatch() {
        let stop = DiscoveryStop::create();
        stop.cancel();
        stop.cancel();
        let result: Result<(), _> = stop.until_stopped(async { panic!("work started") }).await;
        assert!(result.is_err());
    }

    #[tokio::test]
    async fn stopping_drops_in_flight_work_without_affecting_a_retry() {
        let stop = DiscoveryStop::create();
        let gate = tokio::sync::Semaphore::new(1);
        let work = async {
            let _slot = gate.try_acquire().unwrap();
            pending::<Result<(), String>>().await
        };
        let (result, ()) = tokio::join!(stop.until_stopped(work), async {
            tokio::task::yield_now().await;
            assert!(gate.try_acquire().is_err());
            stop.cancel();
        });
        assert!(result.is_err());
        assert!(gate.try_acquire().is_ok());
        let next = DiscoveryStop::create();
        stop.cancel();
        assert_eq!(next.until_stopped(async { Ok(42) }).await, Ok(42));
    }
}
