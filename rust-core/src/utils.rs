//! Utility functions shared across the AMT core library

/// Accept one bare hostname or IP, never an authority containing a port or userinfo.
pub fn sanitize_host(host: &str) -> Option<String> {
    if let Some(inner) = host.strip_prefix('[').and_then(|s| s.strip_suffix(']')) {
        return inner
            .parse::<std::net::Ipv6Addr>()
            .ok()
            .map(|ip| ip.to_string());
    }
    if let Ok(ip) = host.parse::<std::net::IpAddr>() {
        return Some(ip.to_string());
    }
    let name = host.strip_suffix('.').unwrap_or(host);
    if name.len() > 253
        || name.split('.').any(|s| {
            s.is_empty()
                || s.len() > 63
                || s.starts_with('-')
                || s.ends_with('-')
                || !s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
    {
        return None;
    }
    // Reject ambiguous numeric addresses that URL parsing would reinterpret.
    let parsed = reqwest::Url::parse(&format!("https://{host}/")).ok()?;
    parsed
        .host_str()?
        .eq_ignore_ascii_case(host)
        .then(|| host.to_ascii_lowercase())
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
        for host in [
            "192.168.1.1:16993",
            "127.1",
            "[::1]:80",
            "user@host",
            "a/b",
            "a..b",
            "a?b",
            "a#b",
        ] {
            assert_eq!(sanitize_host(host), None);
        }
        for host in ["[::1]", "::1"] {
            assert_eq!(sanitize_host(host).as_deref(), Some("::1"));
        }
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
