//! Utility functions shared across the AMT core library

#[allow(dead_code)]
pub fn sanitize_host(host: &str) -> Option<String> {
    // Remove port if present, validate IP/hostname
    let host = host.split(':').next()?;
    if host.is_empty() {
        return None;
    }
    Some(host.to_string())
}

#[allow(dead_code)]
pub fn is_valid_port(port: u16) -> bool {
    (1..=65535).contains(&port)
}

#[allow(dead_code)]
pub fn format_duration(seconds: u64) -> String {
    if seconds < 60 {
        format!("{seconds}s")
    } else if seconds < 3600 {
        format!("{}m {}s", seconds / 60, seconds % 60)
    } else {
        format!("{}h {}m", seconds / 3600, (seconds % 3600) / 60)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_sanitize_host() {
        assert_eq!(
            sanitize_host("192.168.1.1:16993"),
            Some("192.168.1.1".to_string())
        );
        assert_eq!(sanitize_host("amt.local"), Some("amt.local".to_string()));
        assert_eq!(sanitize_host(""), None);
    }

    #[test]
    fn test_format_duration() {
        assert_eq!(format_duration(30), "30s");
        assert_eq!(format_duration(120), "2m 0s");
        assert_eq!(format_duration(3661), "1h 1m");
    }
}
