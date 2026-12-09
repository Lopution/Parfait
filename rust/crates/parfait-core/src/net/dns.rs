//! Minimal RFC 1035 wire codec and RFC 9460 HTTPS RR (`ech` / `ipv4hint`)
//! parser for Parfait's strict DoH resolver (`NET-14`).

use std::fmt;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

/// SvcParam key for `ipv4hint` (RFC 9460 §7.1).
pub const SVC_PARAM_KEY_IPV4HINT: u16 = 4;

/// SvcParam key for `ech` (RFC 9460 §9.5 / RFC 9849).
pub const SVC_PARAM_KEY_ECH: u16 = 5;

/// DNS record type A (IPv4).
pub const DNS_TYPE_A: u16 = 1;

/// DNS record type AAAA (IPv6).
pub const DNS_TYPE_AAAA: u16 = 28;

/// DNS record type HTTPS (SVCB for HTTPS).
pub const DNS_TYPE_HTTPS: u16 = 65;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DnsError {
    InvalidArgument(String),
    Codec(String),
}

impl fmt::Display for DnsError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidArgument(msg) => write!(f, "invalid DNS argument: {msg}"),
            Self::Codec(msg) => write!(f, "DnsCodecException: {msg}"),
        }
    }
}

impl std::error::Error for DnsError {}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DnsQuestion {
    pub name: String,
    pub qtype: u16,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DnsAnswer {
    pub name: String,
    pub rtype: u16,
    pub ttl: u32,
    pub address: Option<IpAddr>,
    /// Retained only for type 65 (HTTPS) records so callers can parse SvcParams.
    pub rdata: Option<Vec<u8>>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DnsResponse {
    pub id: u16,
    pub is_truncated: bool,
    pub rcode: u8,
    pub question: Option<DnsQuestion>,
    pub answers: Vec<DnsAnswer>,
    pub raw_size: usize,
}

impl DnsResponse {
    pub const fn is_ok(&self) -> bool {
        self.rcode == 0
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HttpsSvcParam {
    pub key: u16,
    pub value: Vec<u8>,
}

/// Encodes one RFC 1035 query for `name` and `qtype` (`1` = A, `28` = AAAA, `65` = HTTPS).
pub fn encode_query(
    id: u16,
    name: &str,
    qtype: u16,
    recursion_desired: bool,
) -> Result<Vec<u8>, DnsError> {
    let without_dot = name.strip_suffix('.').unwrap_or(name);
    if without_dot.is_empty() {
        return Err(DnsError::InvalidArgument("empty DNS name".to_owned()));
    }
    let labels: Vec<&str> = without_dot.split('.').collect();
    let mut total = 1usize;
    for label in &labels {
        if label.is_empty() || label.len() > 63 || !label.is_ascii() {
            return Err(DnsError::InvalidArgument("invalid label length".to_owned()));
        }
        total += 1 + label.len();
    }
    if total > 255 {
        return Err(DnsError::InvalidArgument(
            "name exceeds 255 octets".to_owned(),
        ));
    }

    let mut out = Vec::with_capacity(12 + total + 4);
    out.extend_from_slice(&id.to_be_bytes());
    let flags: u16 = if recursion_desired { 0x0100 } else { 0 };
    out.extend_from_slice(&flags.to_be_bytes());
    out.extend_from_slice(&1u16.to_be_bytes()); // QDCOUNT
    out.extend_from_slice(&0u16.to_be_bytes()); // ANCOUNT
    out.extend_from_slice(&0u16.to_be_bytes()); // NSCOUNT
    out.extend_from_slice(&0u16.to_be_bytes()); // ARCOUNT
    for label in labels {
        out.push(label.len() as u8);
        out.extend_from_slice(label.as_bytes());
    }
    out.push(0);
    out.extend_from_slice(&qtype.to_be_bytes());
    out.extend_from_slice(&1u16.to_be_bytes()); // CLASS IN
    Ok(out)
}

/// Decodes a DNS wire-format response payload (`application/dns-message`).
pub fn decode_response(bytes: &[u8]) -> Result<DnsResponse, DnsError> {
    if bytes.len() < 12 {
        return Err(DnsError::Codec(
            "response shorter than DNS header".to_owned(),
        ));
    }
    let mut reader = WireReader::new(bytes);
    let id = reader.u16()?;
    let flags = reader.u16()?;
    let question_count = reader.u16()?;
    let answer_count = reader.u16()?;
    let _nscount = reader.u16()?;
    let _arcount = reader.u16()?;

    let mut question = None;
    for _ in 0..question_count {
        let name = reader.name()?;
        let qtype = reader.u16()?;
        let _class = reader.u16()?;
        question = Some(DnsQuestion { name, qtype });
    }

    let mut answers = Vec::with_capacity(usize::from(answer_count).min(64));
    for _ in 0..answer_count {
        answers.push(read_answer(&mut reader)?);
    }

    Ok(DnsResponse {
        id,
        is_truncated: (flags & 0x0200) != 0,
        rcode: (flags & 0x000f) as u8,
        question,
        answers,
        raw_size: bytes.len(),
    })
}

fn read_answer(reader: &mut WireReader<'_>) -> Result<DnsAnswer, DnsError> {
    let name = reader.name()?;
    let rtype = reader.u16()?;
    let _class = reader.u16()?;
    let ttl = reader.u32()?;
    let data_len = usize::from(reader.u16()?);
    let data = reader.bytes(data_len)?;

    let address = match (rtype, data.len()) {
        (DNS_TYPE_A, 4) => Some(IpAddr::V4(Ipv4Addr::new(
            data[0], data[1], data[2], data[3],
        ))),
        (DNS_TYPE_AAAA, 16) => {
            let mut octets = [0u8; 16];
            octets.copy_from_slice(data);
            Some(IpAddr::V6(Ipv6Addr::from(octets)))
        }
        _ => None,
    };

    Ok(DnsAnswer {
        name,
        rtype,
        ttl,
        address,
        rdata: (rtype == DNS_TYPE_HTTPS).then(|| data.to_vec()),
    })
}

/// Parses RFC 9460 §2.2 SvcParams from an HTTPS (type 65) RDATA payload.
pub fn parse_https_svc_params(rdata: &[u8]) -> Result<Vec<HttpsSvcParam>, DnsError> {
    if rdata.is_empty() {
        return Ok(Vec::new());
    }
    let mut reader = WireReader::new(rdata);
    let _priority = reader.u16()?;
    let _target = reader.target_name()?;
    let mut params = Vec::new();
    while reader.remaining() > 0 {
        let key = reader.u16()?;
        let length = usize::from(reader.u16()?);
        let value = reader.bytes(length)?.to_vec();
        params.push(HttpsSvcParam { key, value });
    }
    Ok(params)
}

/// Extracts the ECHConfigList bytes (SvcParam key 5) from an HTTPS RR's RDATA.
///
/// An empty `ech` SvcParam returns `Ok(None)` so callers never mistake a
/// plain-TLS probe for a valid ECH config.
pub fn ech_config_from_https_rdata(rdata: &[u8]) -> Result<Option<Vec<u8>>, DnsError> {
    for param in parse_https_svc_params(rdata)? {
        if param.key == SVC_PARAM_KEY_ECH {
            return Ok((!param.value.is_empty()).then_some(param.value));
        }
    }
    Ok(None)
}

/// Extracts `ipv4hint` addresses (SvcParam key 4) from an HTTPS RR's RDATA.
pub fn ipv4_hints_from_https_rdata(rdata: &[u8]) -> Result<Vec<Ipv4Addr>, DnsError> {
    for param in parse_https_svc_params(rdata)? {
        if param.key == SVC_PARAM_KEY_IPV4HINT {
            let mut out = Vec::with_capacity(param.value.len() / 4);
            for &[a, b, c, d] in param.value.as_chunks::<4>().0 {
                out.push(Ipv4Addr::new(a, b, c, d));
            }
            return Ok(out);
        }
    }
    Ok(Vec::new())
}

struct WireReader<'a> {
    raw: &'a [u8],
    offset: usize,
}

impl<'a> WireReader<'a> {
    fn new(raw: &'a [u8]) -> Self {
        Self { raw, offset: 0 }
    }

    fn remaining(&self) -> usize {
        self.raw.len().saturating_sub(self.offset)
    }

    fn u8(&mut self) -> Result<u8, DnsError> {
        let b = *self
            .raw
            .get(self.offset)
            .ok_or_else(|| DnsError::Codec("truncated u8".to_owned()))?;
        self.offset += 1;
        Ok(b)
    }

    fn u16(&mut self) -> Result<u16, DnsError> {
        let slice = self.bytes(2)?;
        Ok(u16::from_be_bytes([slice[0], slice[1]]))
    }

    fn u32(&mut self) -> Result<u32, DnsError> {
        let slice = self.bytes(4)?;
        Ok(u32::from_be_bytes([slice[0], slice[1], slice[2], slice[3]]))
    }

    fn bytes(&mut self, len: usize) -> Result<&'a [u8], DnsError> {
        let end = self
            .offset
            .checked_add(len)
            .filter(|&e| e <= self.raw.len())
            .ok_or_else(|| DnsError::Codec("truncated data".to_owned()))?;
        let slice = &self.raw[self.offset..end];
        self.offset = end;
        Ok(slice)
    }

    /// Reads an uncompressed wire-format domain name (RFC 9460 §2.2 rejects pointers).
    fn target_name(&mut self) -> Result<String, DnsError> {
        let mut labels = Vec::new();
        loop {
            let len = self.u8()?;
            if len == 0 {
                break;
            }
            if (len & 0xc0) != 0 {
                return Err(DnsError::Codec(
                    "compressed name in HTTPS target".to_owned(),
                ));
            }
            let raw_label = self.bytes(usize::from(len))?;
            labels.push(bytes_to_latin1_string(raw_label));
        }
        Ok(labels.join("."))
    }

    /// Reads a possibly compressed RFC 1035 §4.1.4 domain name with bounded pointer hops.
    fn name(&mut self) -> Result<String, DnsError> {
        let mut labels = Vec::new();
        let mut offset = self.offset;
        let mut jumped = false;
        let mut pointer_jumps = 0u8;
        loop {
            let len = *self
                .raw
                .get(offset)
                .ok_or_else(|| DnsError::Codec("name runs past end of message".to_owned()))?;
            if len == 0 {
                offset += 1;
                break;
            }
            if (len & 0xc0) == 0xc0 {
                let next = *self
                    .raw
                    .get(offset + 1)
                    .ok_or_else(|| DnsError::Codec("truncated compression pointer".to_owned()))?;
                pointer_jumps += 1;
                if pointer_jumps > 32 {
                    return Err(DnsError::Codec("compression pointer loop".to_owned()));
                }
                let pointer = (usize::from(len & 0x3f) << 8) | usize::from(next);
                if !jumped {
                    self.offset += 2;
                    jumped = true;
                }
                offset = pointer;
                continue;
            }
            if (len & 0xc0) != 0 {
                return Err(DnsError::Codec("unsupported name encoding".to_owned()));
            }
            let label_len = usize::from(len);
            let start = offset + 1;
            let end = start
                .checked_add(label_len)
                .filter(|&e| e <= self.raw.len())
                .ok_or_else(|| DnsError::Codec("truncated label".to_owned()))?;
            labels.push(bytes_to_latin1_string(&self.raw[start..end]));
            offset = end;
        }
        if !jumped {
            self.offset = offset;
        }
        Ok(labels.join("."))
    }
}

fn bytes_to_latin1_string(bytes: &[u8]) -> String {
    bytes.iter().map(|&b| char::from(b)).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex_to_bytes(hex: &str) -> Vec<u8> {
        let clean: String = hex.chars().filter(|c| !c.is_whitespace()).collect();
        (0..clean.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&clean[i..i + 2], 16).unwrap())
            .collect()
    }

    #[test]
    fn encodes_query_header_labels_and_rejects_invalid_names() {
        let q = encode_query(0x1234, "app-api.pixiv.net", DNS_TYPE_A, true).unwrap();
        assert_eq!(&q[..12], &hex_to_bytes("1234 0100 0001 0000 0000 0000"));
        assert_eq!(&q[13..20], b"app-api");
        assert_eq!(q[20], 5);
        assert_eq!(&q[q.len() - 5..], &[0, 0, 1, 0, 1]);

        let no_rd = encode_query(0, "example.com.", DNS_TYPE_A, false).unwrap();
        assert_eq!(no_rd[2], 0x00);

        assert!(matches!(
            encode_query(0, "", DNS_TYPE_A, true),
            Err(DnsError::InvalidArgument(_))
        ));
        assert!(matches!(
            encode_query(0, "a..com", DNS_TYPE_A, true),
            Err(DnsError::InvalidArgument(_))
        ));
        let overlong = format!("{}.com", "a".repeat(64));
        assert!(matches!(
            encode_query(0, &overlong, DNS_TYPE_A, true),
            Err(DnsError::InvalidArgument(_))
        ));
    }

    #[test]
    fn decodes_a_aaaa_truncation_rcode_and_rejects_pointer_loops() {
        let mixed = hex_to_bytes(
            "0001 8180 0001 0002 0000 0000 \
             0469 7069 7600 0001 0001 \
             c00c 0001 0001 0000003c 0004 0102 0304 \
             c00c 001c 0001 0000003c 0010 \
             2001 0db8 0000 0000 0000 0000 0000 0001",
        );
        let resp = decode_response(&mixed).unwrap();
        assert_eq!(resp.id, 1);
        assert!(resp.is_ok());
        assert!(!resp.is_truncated);
        assert_eq!(resp.question.as_ref().unwrap().name, "ipiv");
        assert_eq!(resp.answers.len(), 2);
        assert_eq!(
            resp.answers[0].address,
            Some(IpAddr::V4(Ipv4Addr::new(1, 2, 3, 4)))
        );
        assert_eq!(
            resp.answers[1].address,
            Some("2001:db8::1".parse::<IpAddr>().unwrap())
        );

        let truncated = decode_response(&hex_to_bytes(
            "0001 8380 0001 0000 0000 0000 0469 7069 7600 0001 0001",
        ))
        .unwrap();
        assert!(truncated.is_truncated);
        assert!(truncated.is_ok());

        let nxdomain = decode_response(&hex_to_bytes(
            "0001 8183 0001 0000 0000 0000 0469 7069 7600 0001 0001",
        ))
        .unwrap();
        assert!(!nxdomain.is_ok());
        assert_eq!(nxdomain.rcode, 3);

        // Self-referencing compression pointer at offset 12.
        let mut loop_pkt = hex_to_bytes("0001 8180 0001 0001 0000 0000");
        loop_pkt.extend_from_slice(&[0xc0, 0x0c]);
        assert!(matches!(
            decode_response(&loop_pkt),
            Err(DnsError::Codec(_))
        ));
    }

    #[test]
    fn parses_real_captured_cloudflare_ech_https_rr() {
        let bytes = hex_to_bytes(
            "abcd818000010001000000010e636c6f7564666c6172652d65636803636f6d00\
             00410001c00c00410001000000ba008800010000010006026833026832000400\
             0868120a7668120b76000500470045fe0d0041d500200020c15c0dc77c1a06\
             fdc9673c404f8498b784449370bffe2c8373d9c271bb956e42000400010001\
             0012636c6f7564666c6172652d6563682e636f6d0000000600202606470000\
             0000000000000068120a7626064700000000000000000068120b76",
        );
        let resp = decode_response(&bytes).unwrap();
        assert_eq!(resp.id, 0xabcd);
        assert_eq!(resp.answers.len(), 1);
        let answer = &resp.answers[0];
        assert_eq!(answer.rtype, DNS_TYPE_HTTPS);
        let rdata = answer.rdata.as_ref().unwrap();

        let ech = ech_config_from_https_rdata(rdata).unwrap().unwrap();
        assert_eq!(ech.len(), 71);
        assert_eq!(&ech[..2], &[0x00, 0x45]);

        let params = parse_https_svc_params(rdata).unwrap();
        let keys: Vec<u16> = params.iter().map(|p| p.key).collect();
        assert_eq!(keys, vec![1, 4, 5, 6]);

        let hints = ipv4_hints_from_https_rdata(rdata).unwrap();
        assert_eq!(
            hints,
            vec![
                Ipv4Addr::new(104, 18, 10, 118),
                Ipv4Addr::new(104, 18, 11, 118)
            ]
        );
    }

    #[test]
    fn rejects_compressed_https_target_and_treats_empty_ech_as_none() {
        let compressed = [0x00, 0x01, 0xc0, 0x0c];
        assert!(matches!(
            parse_https_svc_params(&compressed),
            Err(DnsError::Codec(_))
        ));

        let empty_ech = [0x00, 0x01, 0x00, 0x00, 0x05, 0x00, 0x00];
        assert_eq!(ech_config_from_https_rdata(&empty_ech).unwrap(), None);
        assert!(parse_https_svc_params(&[]).unwrap().is_empty());
    }
}
