//! HTTP `Content-Range` parser for continued transfers (`NET-15`).

/// Parsed `Content-Range: bytes <start>-<end>/<total>` (`total == None` for `*`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ContentRange {
    pub start: u64,
    pub end: u64,
    pub total: Option<u64>,
}

/// Parses a `Content-Range` header value matching `^bytes (\d+)-(\d+)/(\d+|\*)$`.
pub fn parse_content_range(value: &str) -> Option<ContentRange> {
    let trimmed = value.trim();
    let rest = trimmed.strip_prefix("bytes ")?;
    let (span, total_str) = rest.split_once('/')?;
    let (start_str, end_str) = span.split_once('-')?;

    let start = parse_ascii_digits(start_str)?;
    let end = parse_ascii_digits(end_str)?;
    let total = if total_str == "*" {
        None
    } else {
        Some(parse_ascii_digits(total_str)?)
    };

    Some(ContentRange { start, end, total })
}

fn parse_ascii_digits(s: &str) -> Option<u64> {
    if s.is_empty() || !s.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    s.parse::<u64>().ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_valid_content_ranges_and_rejects_malformed() {
        assert_eq!(
            parse_content_range("bytes 0-99/1000"),
            Some(ContentRange {
                start: 0,
                end: 99,
                total: Some(1000),
            })
        );
        assert_eq!(
            parse_content_range("  bytes 512-1023/*  "),
            Some(ContentRange {
                start: 512,
                end: 1023,
                total: None,
            })
        );
        for bad in [
            "",
            "items 0-9/10",
            "bytes */100",
            "bytes -1-10/100",
            "bytes +0-10/100",
            "bytes 0-10/",
            "bytes 0-10/abc",
            "bytes 0-10/100 extra",
        ] {
            assert_eq!(parse_content_range(bad), None, "must reject: {bad}");
        }
    }
}
