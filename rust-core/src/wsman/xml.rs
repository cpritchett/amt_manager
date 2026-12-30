//! Bounded, namespace-aware XML handling for both native and relay calls.
use super::{AmtError, SoapResponse, ENUMERATION_NS, SOAP_ENVELOPE_NS};
use roxmltree::{Document, Node, ParsingOptions};

const MAX_RESPONSE: usize = 2 * 1024 * 1024;
const MAX_SEQUENCE: usize = 8 * 1024 * 1024;
const MAX_PAGES: usize = 64;
const XSI: &str = "http://www.w3.org/2001/XMLSchema-instance";

fn invalid() -> AmtError {
    AmtError::InvalidXml
}

pub(super) fn parse(source: &str) -> Result<Document<'_>, AmtError> {
    Document::parse_with_options(
        source,
        ParsingOptions {
            nodes_limit: 100_000,
            allow_dtd: false,
            ..ParsingOptions::default()
        },
    )
    .map_err(|_| invalid())
}

pub(super) async fn read(mut response: reqwest::Response) -> Result<String, AmtError> {
    if response
        .content_length()
        .is_some_and(|size| size > MAX_RESPONSE as u64)
    {
        return Err(invalid());
    }
    let mut buffer = Vec::new();
    while let Some(chunk) = response.chunk().await? {
        if chunk.len() > MAX_RESPONSE - buffer.len() {
            return Err(invalid());
        }
        buffer.extend_from_slice(&chunk);
    }
    let body = String::from_utf8(buffer).map_err(|_| invalid())?;
    if !matches!(response.status().as_u16(), 401 | 403) {
        parse(&body)?;
    }
    Ok(body)
}

fn nil(node: Node<'_, '_>) -> bool {
    matches!(node.attribute((XSI, "nil")), Some("true" | "1"))
}

pub(super) fn texts(source: &str, tag: &str) -> Vec<String> {
    let Ok(doc) = parse(source) else {
        return vec![];
    };
    doc.descendants()
        .filter(|n| n.is_element() && n.tag_name().name() == tag && !nil(*n))
        .map(|n| n.text().unwrap_or_default().trim().to_owned())
        .collect()
}

pub(super) fn fault(source: &str) -> Option<String> {
    let doc = parse(source).ok()?;
    let root = doc.root_element();
    if !root.has_tag_name((SOAP_ENVELOPE_NS, "Envelope")) {
        return None;
    }
    let body = root
        .children()
        .find(|n| n.has_tag_name((SOAP_ENVELOPE_NS, "Body")))?;
    let fault = body
        .children()
        .find(|n| n.has_tag_name((SOAP_ENVELOPE_NS, "Fault")))?;
    Some(
        ["Text", "faultstring", "Reason", "Subcode"]
            .iter()
            .find_map(|tag| {
                fault
                    .descendants()
                    .filter(|n| n.is_element() && n.tag_name().name() == *tag)
                    .filter_map(|n| n.text().map(str::trim))
                    .find(|s| !s.is_empty())
                    .map(str::to_owned)
            })
            .unwrap_or_else(|| "Unknown SOAP fault".into()),
    )
}

#[derive(Default)]
pub(super) struct Enumeration {
    xml: String,
    pages: usize,
    empty_pulls: usize,
}

impl Enumeration {
    pub(super) fn push(&mut self, response: &SoapResponse) -> Result<Option<String>, AmtError> {
        if let Some(fault) = &response.fault {
            return Err(AmtError::Soap(fault.clone()));
        }
        if !response.is_success()
            || self.pages >= MAX_PAGES
            || response.xml.len() > MAX_SEQUENCE - self.xml.len()
        {
            return Err(invalid());
        }
        let doc = parse(&response.xml)?;
        let marker = |node: Node<'_, '_>, name: &str| {
            node.has_tag_name((ENUMERATION_NS, name))
                || (node.tag_name().namespace().is_none() && node.has_tag_name(name))
        };
        self.xml.push_str(&response.xml[doc.root_element().range()]);
        self.pages += 1;
        if doc.descendants().any(|n| marker(n, "EndOfSequence")) {
            return Ok(None);
        }
        let Some(context) = doc.descendants().find(|n| marker(*n, "EnumerationContext")) else {
            // Some firmware completes with inline items and no context.
            // amtsim returns a final Ethernet PullResponse with Items but
            // no explicit EndOfSequence. Empty, markerless pulls are ambiguous.
            return if self.pages == 1
                || doc
                    .descendants()
                    .any(|n| marker(n, "Items") && n.children().any(|item| item.is_element()))
            {
                Ok(None)
            } else {
                Err(invalid())
            };
        };
        if nil(context) {
            return Ok(None);
        }
        let token = context.text().unwrap_or_default().trim();
        if token.is_empty() {
            return Ok(None);
        }
        if self.pages == MAX_PAGES || token.len() > 4096 {
            return Err(invalid());
        }
        let progress = doc
            .descendants()
            .any(|n| marker(n, "Items") && n.children().any(|item| item.is_element()));
        if progress {
            self.empty_pulls = 0;
        } else if self.pages > 1 {
            self.empty_pulls += 1;
            if self.empty_pulls >= 2 {
                return Err(invalid());
            }
        }
        Ok(Some(token.to_owned()))
    }

    pub(super) fn finish(self) -> Result<SoapResponse, AmtError> {
        let xml = format!("<Pages>{}</Pages>", self.xml);
        parse(&xml)?;
        Ok(SoapResponse {
            xml,
            fault: None,
            status: 200,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn page(inner: &str) -> SoapResponse {
        SoapResponse {
            xml: format!(
                r#"<p:PullResponse xmlns:p="{ENUMERATION_NS}" xmlns:i="{XSI}">{inner}</p:PullResponse>"#
            ),
            status: 200,
            fault: None,
        }
    }
    #[tokio::test]
    async fn enforce_limits_before_and_during_body_reads() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        for chunked in [false, true] {
            let socket = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let url = format!("http://{}", socket.local_addr().unwrap());
            let send = async {
                let (mut stream, _) = socket.accept().await.unwrap();
                let _ = stream.read(&mut [0; 1024]).await.unwrap();
                let size = MAX_RESPONSE + 1;
                let header = if chunked {
                    format!("Transfer-Encoding: chunked\r\n\r\n{size:x}\r\n")
                } else {
                    format!("Content-Length: {size}\r\n\r\n")
                };
                stream
                    .write_all(format!("HTTP/1.1 200 OK\r\n{header}").as_bytes())
                    .await
                    .unwrap();
                if chunked {
                    let body = format!("<Value>{}</Value>\r\n0\r\n\r\n", "x".repeat(size - 15));
                    let _ = stream.write_all(body.as_bytes()).await;
                }
            };
            let receive = async {
                let response = reqwest::Client::builder()
                    .no_proxy()
                    .build()
                    .unwrap()
                    .get(url)
                    .send()
                    .await
                    .unwrap();
                assert!(matches!(read(response).await, Err(AmtError::InvalidXml)));
            };
            tokio::join!(send, receive);
        }
    }

    #[test]
    fn markers_context_rotation_and_nil_values() {
        for end in [
            "<p:EndOfSequence/>",
            "<p:EndOfSequence \n />",
            "<p:EndOfSequence></p:EndOfSequence>",
            "<p:EnumerationContext i:nil='true'/>",
            "<p:EnumerationContext/>",
        ] {
            let mut pages = Enumeration::default();
            for token in ["one", "two"] {
                let reply=page(&format!("<p:EnumerationContext>{token}</p:EnumerationContext><p:Items><Value i:nil='1'/><Value>{token}</Value></p:Items>"));
                assert_eq!(pages.push(&reply).unwrap().as_deref(), Some(token));
            }
            assert_eq!(pages.push(&page(end)).unwrap(), None);
            assert_eq!(
                pages.finish().unwrap().find_all_text("Value"),
                ["one", "two"]
            );
        }
    }
    #[test]
    fn stalled_overlong_and_truncated_sequences_are_errors() {
        let mut pages = Enumeration::default();
        let empty = page("<EnumerationContext>same</EnumerationContext>");
        pages.push(&empty).unwrap();
        pages.push(&empty).unwrap();
        assert!(pages.push(&empty).is_err());
        let mut pages = Enumeration::default();
        let more = page("<EnumerationContext>more</EnumerationContext><Items><V/></Items>");
        for _ in 1..MAX_PAGES {
            pages.push(&more).unwrap();
        }
        assert!(pages.push(&more).is_err());
        assert!(Enumeration::default().push(&page("<Items>")).is_err());
        assert!(Enumeration::default()
            .push(&page(&"x".repeat(MAX_SEQUENCE)))
            .is_err());
        assert!(parse("<!DOCTYPE x><x/>").is_err());
    }
}
