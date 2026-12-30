//! A durable fence around the device's non-idempotent power operation.
//! Commit the claim before network I/O. Never keep SQLite locked across an await.
use crate::wsman::{AmtError, AmtWsmanClient, SoapRequest, SoapResponse};
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{path::Path, time::Duration};
use uuid::Uuid;

const POWER_URI: &str = "http://intel.com/wbem/wscim/1/amt-schema/1/AMT_PowerService";
const STATUS_URI: &str =
    "http://schemas.dmtf.org/wbem/wscim/1/cim-schema/2/CIM_AssociatedPowerManagementService";
const IO_LIMIT: Duration = Duration::from_secs(20);
const STORAGE_ERROR: &str = "Power journal unavailable. Check the device before retrying.";

#[derive(Clone, Copy)]
pub enum Caller {
    Local,
    Relay,
    Unauthenticated,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Request {
    pub request_id: String,
    pub command: String,
    pub retry_of: Option<String>,
}

/// All fields are controlled by this service. Never echo a raw SOAP response.
#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Reply {
    pub request_id: String,
    pub outcome: String,
    pub replayed: bool,
    pub retry_of: Option<String>,
    pub power_state: Option<u16>,
}

struct Attempt {
    id: String,
    caller: &'static str,
    target: String,
    command: String,
    retry: Option<String>,
    valid: bool,
}

fn canonical_id(raw: &str) -> Option<String> {
    Uuid::parse_str(raw)
        .ok()
        .filter(|id| id.get_version_num() == 4 && id.get_variant() == uuid::Variant::RFC4122)
        .map(|id| id.to_string())
}

impl Attempt {
    fn new(caller: Caller, target: &str, request: Request) -> Self {
        let id = canonical_id(&request.request_id);
        let retry = request.retry_of.as_deref().and_then(canonical_id);
        let valid = id.is_some()
            && (request.retry_of.is_none() || retry.is_some())
            && (request.command != "Status" || retry.is_none());
        let command = match request.command.as_str() {
            "On" | "Off" | "ForceOff" | "GracefulShutdown" | "ForceRestart" | "Nmi" | "Sleep"
            | "Hibernate" | "MasterBusReset" | "Status" => request.command,
            _ => "invalid".into(),
        };
        Self {
            caller: match caller {
                Caller::Local => "local",
                Caller::Relay => "relay-token",
                Caller::Unauthenticated => "unauthenticated",
            },
            target: hex::encode(Sha256::digest(target.trim().to_ascii_lowercase())),
            id: id.unwrap_or_else(|| Uuid::new_v4().to_string()),
            retry,
            command,
            valid,
        }
    }
    fn reply(&self, outcome: &str) -> Reply {
        Reply {
            request_id: self.id.clone(),
            outcome: outcome.into(),
            replayed: false,
            retry_of: None,
            power_state: None,
        }
    }

    fn record(&self, db: &Connection, outcome: &str) -> rusqlite::Result<()> {
        db.execute("INSERT INTO audit(started,finished,caller,target,action,request_id,retry_of,outcome)
            VALUES(unixepoch(), CASE WHEN ?6='pending' THEN NULL ELSE unixepoch() END, ?1,?2,?3,?4,?5,?6)",
            params![self.caller,self.target,self.command,self.id,self.retry,outcome])?;
        Ok(())
    }

    fn claim(&self, db: &Connection) -> rusqlite::Result<Decision> {
        if !self.valid || self.command == "invalid" {
            self.record(db, "invalid")?;
            return Ok(Decision::Return(self.reply("invalid")));
        }
        let original = db.query_row(
            "SELECT target,action,retry_of,outcome FROM audit WHERE request_id=?1 ORDER BY seq LIMIT 1",
            [&self.id],
            |row| Ok((
                row.get::<_, String>(0)?,
                row.get::<_, String>(1)?,
                row.get::<_, Option<String>>(2)?,
                row.get::<_, String>(3)?,
            )),
        ).optional()?;
        if let Some((target, action, retry, outcome)) = original {
            if self.target != target || self.command != action || self.retry != retry {
                self.record(db, "conflict")?;
                return Ok(Decision::Return(self.reply("conflict")));
            }
            self.record(db, "replayed")?;
            let mut reply = self.reply(&outcome);
            reply.replayed = true;
            return Ok(Decision::Return(reply));
        }
        let prior = db.query_row(
            "SELECT request_id,action,outcome,checked,finished>unixepoch()-30 FROM audit
            WHERE target=?1 AND action!='Status' AND outcome IN ('pending','unknown','accepted','rejected')
            ORDER BY seq DESC LIMIT 1",
            [&self.target],
            |r| Ok(Prior {
                id: r.get(0)?,
                action: r.get(1)?,
                outcome: r.get(2)?,
                checked: r.get(3)?,
                recent: r.get::<_, Option<bool>>(4)?.unwrap_or(false),
            }),
        ).optional()?;
        if self.command == "Status" {
            self.record(db, "pending")?;
            return Ok(Decision::Read(
                prior
                    .filter(|p| p.outcome == "unknown" || (p.outcome == "accepted" && p.recent))
                    .map(|p| p.id),
            ));
        }
        if let Some(reason) = blocked(prior.as_ref(), self) {
            self.record(db, reason)?;
            return Ok(Decision::Return(self.reply(reason)));
        }
        self.record(db, "pending")?;
        Ok(Decision::Write)
    }
}

struct Prior {
    id: String,
    action: String,
    outcome: String,
    checked: bool,
    recent: bool,
}
fn blocked(prior: Option<&Prior>, attempt: &Attempt) -> Option<&'static str> {
    if let Some(previous) = prior {
        if previous.outcome == "pending" {
            return Some("busy");
        }
        if let Some(retry) = &attempt.retry {
            if previous.id != *retry || !previous.checked {
                return Some("conflict");
            }
            return None;
        }
        if previous.outcome == "unknown"
            || (previous.outcome == "accepted"
                && previous.recent
                && previous.action == attempt.command)
        {
            return Some("checkRequired");
        }
    } else if attempt.retry.is_some() {
        return Some("conflict");
    }
    None
}
enum Decision {
    Return(Reply),
    Read(Option<String>),
    Write,
}

async fn transaction<T: Send + 'static>(
    dir: &Path,
    work: impl FnOnce(&Connection) -> rusqlite::Result<T> + Send + 'static,
) -> Result<T, String> {
    let dir = dir.to_path_buf();
    tokio::task::spawn_blocking(move || -> Result<T, String> {
        std::fs::create_dir_all(&dir).map_err(|_| STORAGE_ERROR)?;
        let path = dir.join("power-audit.sqlite3");
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            std::fs::OpenOptions::new()
                .write(true).create(true).truncate(false).mode(0o600)
                .open(&path).map_err(|_| STORAGE_ERROR)?;
        }
        let mut db = Connection::open(path).map_err(|_| STORAGE_ERROR)?;
        db.busy_timeout(Duration::from_secs(2)).map_err(|_| STORAGE_ERROR)?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate).map_err(|_| STORAGE_ERROR)?;
        tx.execute_batch("CREATE TABLE IF NOT EXISTS audit(
            seq INTEGER PRIMARY KEY, started INTEGER NOT NULL, finished INTEGER, caller TEXT NOT NULL,
            target TEXT NOT NULL, action TEXT NOT NULL, request_id TEXT NOT NULL, retry_of TEXT,
            outcome TEXT NOT NULL, checked INTEGER NOT NULL DEFAULT 0);
            CREATE INDEX IF NOT EXISTS audit_request ON audit(request_id,seq);
            CREATE INDEX IF NOT EXISTS audit_target ON audit(target,seq);
            CREATE INDEX IF NOT EXISTS audit_started ON audit(started);
            DELETE FROM audit WHERE started < unixepoch()-604800;
            UPDATE audit SET outcome='unknown',finished=unixepoch() WHERE outcome='pending' AND started<=unixepoch()-45;").map_err(|_| STORAGE_ERROR)?;
        let result = work(&tx).map_err(|_| STORAGE_ERROR)?;
        tx.commit().map_err(|_| STORAGE_ERROR)?;
        Ok(result)
    }).await.map_err(|_| STORAGE_ERROR)?
}

/// Record a rejected operation before it can reach the device. Untrusted
/// identifiers and command names are normalized in exactly one place.
///
/// # Errors
/// Returns an error if no durable journal is available.
pub async fn reject(
    dir: &Path,
    caller: Caller,
    target: &str,
    request: Request,
) -> Result<Reply, String> {
    let attempt = Attempt::new(caller, target, request);
    transaction(dir, move |db| {
        attempt.record(db, "denied")?;
        Ok(attempt.reply("denied"))
    })
    .await
}

/// Use the same durable admission policy for direct and relayed actions.
///
/// # Errors
/// Refuses writes if the claim cannot be committed. A completion error
/// leaves a pending claim, which ages into an uncertain outcome.
pub async fn execute(
    dir: &Path,
    caller: Caller,
    client: &mut AmtWsmanClient,
    request: Request,
) -> Result<Reply, String> {
    if matches!(caller, Caller::Unauthenticated) {
        return reject(dir, caller, &client.base_url(), request).await;
    }
    let attempt = Attempt::new(caller, &client.base_url(), request);
    let (attempt, decision) = transaction(dir, move |db| {
        let decision = attempt.claim(db)?;
        Ok((attempt, decision))
    })
    .await?;
    let mut reply = match decision {
        Decision::Return(reply) => return Ok(reply),
        Decision::Read(prior) => {
            let state = tokio::time::timeout(IO_LIMIT, client.enumerate_all(STATUS_URI))
                .await
                .ok()
                .and_then(Result::ok)
                .filter(SoapResponse::is_success)
                .and_then(|response| response.find_text("PowerState"))
                .and_then(|value| value.trim().parse::<u16>().ok());
            let mut reply = attempt.reply("unavailable");
            if let Some(value) = state {
                reply.outcome = "observed".into();
                reply.power_state = Some(value);
                reply.retry_of = prior;
            }
            reply
        }
        Decision::Write => {
            let soap = power_request(&attempt.command);
            let response = tokio::time::timeout(IO_LIMIT, client.request_once(&soap)).await;
            let outcome = match response {
                Ok(Ok(response)) => classify(&response),
                Ok(Err(AmtError::Auth(_))) => "rejected",
                _ => "unknown",
            };
            attempt.reply(outcome)
        }
    };
    transaction(dir, move |db| {
        let changed = db.execute("UPDATE audit SET finished=unixepoch(),outcome=?1 WHERE request_id=?2 AND outcome='pending'",
            params![reply.outcome,attempt.id])?;
        if changed != 1 {
            reply = attempt.reply("unknown");
        }
        if let Some(prior) = &reply.retry_of {
            db.execute("UPDATE audit SET checked=1 WHERE request_id=?1 AND target=?2 AND outcome IN ('unknown','accepted')",params![prior,attempt.target])?;
        }
        Ok(reply)
    }).await
}

fn power_request(command: &str) -> SoapRequest {
    SoapRequest::new("RequestState", POWER_URI).with_body(format!(
        r#"<e:RequestState><w:SelectorSet><w:Selector Name="PowerState">{}</w:Selector></w:SelectorSet></e:RequestState>"#,
        crate::wsman::escape_xml(command)))
}

fn classify(response: &SoapResponse) -> &'static str {
    if matches!(response.status, 408 | 504) {
        return "unknown";
    }
    if let Some(fault) = &response.fault {
        let text = fault.to_ascii_lowercase();
        return if text.contains("timeout")
            || text.contains("timedout")
            || text.contains("timed out")
        {
            "unknown"
        } else {
            "rejected"
        };
    }
    if !response.is_success() {
        return "unknown";
    }
    let Ok(doc) = roxmltree::Document::parse(&response.xml) else {
        return "unknown";
    };
    let ns = "http://www.w3.org/2003/05/soap-envelope";
    let Some(body) = doc
        .root_element()
        .children()
        .find(|n| n.has_tag_name((ns, "Body")))
    else {
        return "unknown";
    };
    let mut values = body
        .descendants()
        .filter(|n| n.is_element() && n.tag_name().name() == "ReturnValue");
    let value = values.next().and_then(|n| n.text());
    if values.next().is_some() {
        return "unknown";
    }
    match value.and_then(|v| v.trim().parse::<u32>().ok()) {
        Some(0 | 4096) => "accepted",
        Some(_) => "rejected",
        None => "unknown",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn power_envelope_binds_the_resource_and_selector() {
        let value = "reserved <&>";
        let text = power_request(value).to_envelope();
        let doc = roxmltree::Document::parse(&text).unwrap();
        let request = doc
            .descendants()
            .find(|n| n.has_tag_name((POWER_URI, "RequestState")))
            .unwrap();
        let selector = request
            .descendants()
            .find(|n| {
                n.has_tag_name(("http://schemas.dmtf.org/wbem/wsman/1/wsman.xsd", "Selector"))
            })
            .unwrap();
        assert_eq!(selector.text(), Some(value));
        assert_eq!(selector.attribute("Name"), Some("PowerState"));
        assert!(doc.descendants().any(
            |n| n.text() == Some("http://schemas.xmlsoap.org/ws/2004/09/transfer/RequestState")
        ));
    }

    fn input(id: &str, command: &str) -> Request {
        Request {
            request_id: id.into(),
            command: command.into(),
            retry_of: None,
        }
    }

    #[tokio::test]
    async fn interrupted_claim_survives_reopen_and_cannot_be_retried_without_a_read() {
        let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
        let request = Uuid::new_v4().to_string();
        let make = |id: &str| {
            Attempt::new(
                Caller::Local,
                "workstation:16993",
                input(id, "ForceRestart"),
            )
        };
        let first = make(&request);
        transaction(&dir, move |db| {
            assert!(matches!(first.claim(db)?, Decision::Write));
            Ok(())
        })
        .await
        .unwrap();
        let prior = make(&request);
        let conflict = Attempt::new(
            Caller::Local,
            "other:16993",
            input(&request, "ForceRestart"),
        );
        let mut retry = make(&Uuid::new_v4().to_string());
        retry.retry = Some(request.clone());
        let another = make(&Uuid::new_v4().to_string());
        transaction(&dir, move |db| {
            assert!(
                matches!(prior.claim(db)?,Decision::Return(r) if r.replayed && r.outcome=="pending")
            );
            assert!(matches!(conflict.claim(db)?,Decision::Return(r) if r.outcome=="conflict"));
            db.execute(
                "UPDATE audit SET started=unixepoch()-50 WHERE outcome='pending'",
                [],
            )?;
            Ok(())
        })
        .await
        .unwrap();
        transaction(&dir, move |db| {
            assert!(matches!(retry.claim(db)?,Decision::Return(r) if r.outcome=="conflict"));
            assert!(matches!(another.claim(db)?,Decision::Return(r) if r.outcome=="checkRequired"));
            db.execute("UPDATE audit SET started=unixepoch()-604801", [])?;
            Ok(())
        })
        .await
        .unwrap();
        transaction(&dir, |db| {
            assert_eq!(
                db.query_row("SELECT count(*) FROM audit", [], |r| r.get::<_, i64>(0))?,
                0
            );
            Ok(())
        })
        .await
        .unwrap();
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[tokio::test]
    async fn invalid_inputs_are_not_copied_to_the_audit_log() {
        let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
        let request = input("not-a-uuid", "sensitive payload");
        let denied = reject(&dir, Caller::Relay, "private-target", request)
            .await
            .unwrap();
        assert_eq!(denied.outcome, "denied");
        let bytes = std::fs::read(dir.join("power-audit.sqlite3")).unwrap();
        let text = String::from_utf8_lossy(&bytes);
        for raw in ["not-a-uuid", "sensitive payload", "private-target"] {
            assert!(!text.contains(raw));
        }
        std::fs::remove_dir_all(dir).unwrap();
    }
}
