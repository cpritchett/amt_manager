//! A single lock covers a grant, its target and its one-use attachment.
//! No lock is held across I/O. Dropping the sender cancels the bridge.
use super::*;
use std::sync::Mutex as SyncMutex;
use tokio::{sync::oneshot, time::Instant};

#[derive(Default, Clone)]
pub(super) struct Sessions(Arc<SyncMutex<Registry>>);

#[derive(Default)]
struct Registry {
    closed: bool,
    grants: HashMap<String, Grant>,
}

struct Grant {
    protocol: Protocol,
    device: String,
    pending: Option<(String, Instant, KvmSessionState)>,
    _stop: oneshot::Sender<()>,
}

pub(super) struct Lease {
    registry: Sessions,
    pub id: String,
    pub stopped: oneshot::Receiver<()>,
}

impl Drop for Lease {
    fn drop(&mut self) {
        self.registry.0.lock().unwrap().grants.remove(&self.id);
    }
}

impl Sessions {
    pub fn issue(
        &self,
        device: String,
        target: KvmSessionState,
        ttl: Duration,
    ) -> Option<(String, String)> {
        let id = Uuid::new_v4().to_string();
        let ticket = Uuid::new_v4().to_string();
        let deadline = Instant::now() + ttl;
        let mut registry = self.0.lock().unwrap();
        if registry.closed || registry.grants.len() >= limits::SESSIONS {
            return None;
        }
        let (cancel, cancelled) = oneshot::channel();
        registry.grants.insert(
            id.clone(),
            Grant {
                protocol: target.protocol,
                device,
                pending: Some((ticket.clone(), deadline, target)),
                _stop: cancel,
            },
        );
        let weak = Arc::downgrade(&self.0);
        let key = id.clone();
        tokio::spawn(async move {
            tokio::select! {
                _ = cancelled => {}
                _ = tokio::time::sleep_until(deadline) => {
                    if let Some(registry) = weak.upgrade() {
                        let mut registry = registry.lock().unwrap();
                        if registry.grants.get(&key).is_some_and(|g| g.pending.is_some()) {
                            registry.grants.remove(&key);
                        }
                    }
                }
            }
        });
        Some((id, ticket))
    }

    pub fn can_claim(&self, id: &str, ticket: &str, protocol: Protocol) -> bool {
        let mut registry = self.0.lock().unwrap();
        let Some(grant) = registry.grants.get(id) else {
            return false;
        };
        let Some((expected, deadline, _)) = grant.pending.as_ref() else {
            return false;
        };
        if *deadline <= Instant::now() {
            registry.grants.remove(id);
            return false;
        }
        grant.protocol == protocol && constant_time_eq(expected, ticket)
    }

    pub fn claim(
        &self,
        id: String,
        ticket: &str,
        protocol: Protocol,
    ) -> Option<(Lease, KvmSessionState)> {
        let mut registry = self.0.lock().unwrap();
        let grant = registry.grants.get_mut(&id)?;
        let (expected, deadline, _) = grant.pending.as_ref()?;
        if *deadline <= Instant::now() {
            registry.grants.remove(&id);
            return None;
        }
        if grant.protocol != protocol || !constant_time_eq(expected, ticket) {
            return None;
        }
        let (_, _, target) = grant.pending.take()?;
        let (stop, stopped) = oneshot::channel();
        grant._stop = stop;
        Some((
            Lease {
                registry: self.clone(),
                id,
                stopped,
            },
            target,
        ))
    }

    pub fn stop(&self, id: &str, protocol: Protocol) {
        let mut registry = self.0.lock().unwrap();
        if registry
            .grants
            .get(id)
            .is_some_and(|g| g.protocol == protocol)
        {
            registry.grants.remove(id);
        }
    }

    pub fn revoke(&self, device: &str) {
        self.0
            .lock()
            .unwrap()
            .grants
            .retain(|_, g| g.device != device);
    }

    pub fn shutdown(&self) {
        let mut registry = self.0.lock().unwrap();
        registry.closed = true;
        registry.grants.clear();
    }

    #[cfg(test)]
    pub fn len(&self) -> usize {
        self.0.lock().unwrap().grants.len()
    }
}
