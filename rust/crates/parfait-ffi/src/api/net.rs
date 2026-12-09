//! Synchronous FRB FFI surface for `parfait-core::net`.

use std::fmt;
use std::net::IpAddr;
use std::sync::Mutex;

use flutter_rust_bridge::frb;
use parfait_core::net::destination::{
    canonical_https_host, is_local_network_raw, is_public_network_raw,
};
use parfait_core::net::dns::{
    decode_response, ech_config_from_https_rdata, encode_query, ipv4_hints_from_https_rdata,
    parse_https_svc_params, DnsAnswer, DnsError, DnsQuestion, DnsResponse, HttpsSvcParam,
};
use parfait_core::net::range::parse_content_range;
use parfait_core::net::scores::{ImageRouteSample, ImageRouteScore, ImageRouteScores};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DnsFfiErrorKind {
    InvalidArgument,
    Codec,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DnsFfiError {
    pub kind: DnsFfiErrorKind,
    pub message: String,
}

impl fmt::Display for DnsFfiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for DnsFfiError {}

impl From<DnsError> for DnsFfiError {
    fn from(err: DnsError) -> Self {
        match err {
            DnsError::InvalidArgument(message) => Self {
                kind: DnsFfiErrorKind::InvalidArgument,
                message,
            },
            DnsError::Codec(message) => Self {
                kind: DnsFfiErrorKind::Codec,
                message,
            },
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DnsQuestionDto {
    pub name: String,
    pub qtype: u16,
}

impl From<DnsQuestion> for DnsQuestionDto {
    fn from(q: DnsQuestion) -> Self {
        Self {
            name: q.name,
            qtype: q.qtype,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DnsAnswerDto {
    pub name: String,
    pub rtype: u16,
    pub ttl: u32,
    pub address_bytes: Option<Vec<u8>>,
    pub rdata: Option<Vec<u8>>,
}

impl From<DnsAnswer> for DnsAnswerDto {
    fn from(a: DnsAnswer) -> Self {
        let address_bytes = a.address.map(|ip| match ip {
            IpAddr::V4(v4) => v4.octets().to_vec(),
            IpAddr::V6(v6) => v6.octets().to_vec(),
        });
        Self {
            name: a.name,
            rtype: a.rtype,
            ttl: a.ttl,
            address_bytes,
            rdata: a.rdata,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DnsResponseDto {
    pub id: u16,
    pub is_truncated: bool,
    pub rcode: u8,
    pub question: Option<DnsQuestionDto>,
    pub answers: Vec<DnsAnswerDto>,
    pub raw_size: u32,
}

impl From<DnsResponse> for DnsResponseDto {
    fn from(r: DnsResponse) -> Self {
        Self {
            id: r.id,
            is_truncated: r.is_truncated,
            rcode: r.rcode,
            question: r.question.map(Into::into),
            answers: r.answers.into_iter().map(Into::into).collect(),
            raw_size: u32::try_from(r.raw_size).unwrap_or(u32::MAX),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HttpsSvcParamDto {
    pub key: u16,
    pub value: Vec<u8>,
}

impl From<HttpsSvcParam> for HttpsSvcParamDto {
    fn from(p: HttpsSvcParam) -> Self {
        Self {
            key: p.key,
            value: p.value,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ContentRangeDto {
    pub start: i64,
    pub end: i64,
    pub total: Option<i64>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ImageRouteSampleDto {
    pub candidate: String,
    pub cost: f64,
    pub failed: bool,
    pub at_ms: i64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ImageRouteScoreEntryDto {
    pub candidate: String,
    pub cost: f64,
    pub weight: f64,
    pub failure_share: f64,
    pub at_ms: i64,
    pub serves_ranges: bool,
}

#[frb(opaque)]
pub struct NativeImageRouteScores {
    inner: Mutex<ImageRouteScores>,
}

#[frb(sync)]
pub fn net_is_local_network_ip(raw_bytes: Vec<u8>) -> bool {
    is_local_network_raw(&raw_bytes)
}

#[frb(sync)]
pub fn net_is_public_network_ip(raw_bytes: Vec<u8>) -> bool {
    is_public_network_raw(&raw_bytes)
}

#[frb(sync)]
pub fn net_canonical_https_host(url: String) -> Option<String> {
    canonical_https_host(&url)
}

#[frb(sync)]
pub fn net_parse_content_range(value: String) -> Option<ContentRangeDto> {
    let parsed = parse_content_range(&value)?;
    let start = i64::try_from(parsed.start).ok()?;
    let end = i64::try_from(parsed.end).ok()?;
    let total = match parsed.total {
        Some(v) => Some(i64::try_from(v).ok()?),
        None => None,
    };
    Some(ContentRangeDto { start, end, total })
}

#[frb(sync)]
pub fn net_dns_encode_query(
    id: i32,
    name: String,
    qtype: u16,
    recursion_desired: bool,
) -> Result<Vec<u8>, DnsFfiError> {
    let id = u16::try_from(id).map_err(|_| DnsFfiError {
        kind: DnsFfiErrorKind::InvalidArgument,
        message: "outside 0..65535".to_owned(),
    })?;
    encode_query(id, &name, qtype, recursion_desired).map_err(Into::into)
}

#[frb(sync)]
pub fn net_dns_decode_response(bytes: Vec<u8>) -> Result<DnsResponseDto, DnsFfiError> {
    decode_response(&bytes).map(Into::into).map_err(Into::into)
}

#[frb(sync)]
pub fn net_dns_parse_https_svc_params(
    rdata: Vec<u8>,
) -> Result<Vec<HttpsSvcParamDto>, DnsFfiError> {
    parse_https_svc_params(&rdata)
        .map(|params| params.into_iter().map(Into::into).collect())
        .map_err(Into::into)
}

#[frb(sync)]
pub fn net_dns_ech_config_from_https_rdata(rdata: Vec<u8>) -> Result<Option<Vec<u8>>, DnsFfiError> {
    ech_config_from_https_rdata(&rdata).map_err(Into::into)
}

#[frb(sync)]
pub fn net_dns_ipv4_hints_from_https_rdata(rdata: Vec<u8>) -> Result<Vec<Vec<u8>>, DnsFfiError> {
    ipv4_hints_from_https_rdata(&rdata)
        .map(|addrs| addrs.into_iter().map(|ip| ip.octets().to_vec()).collect())
        .map_err(Into::into)
}

#[frb(sync)]
pub fn net_image_route_sample_cost(headers_us: i64, total_us: i64, bytes: i64) -> f64 {
    ImageRouteSample::load("", headers_us, total_us, bytes, 0).cost
}

#[frb(sync)]
pub fn net_image_route_scores_new() -> NativeImageRouteScores {
    NativeImageRouteScores {
        inner: Mutex::new(ImageRouteScores::new()),
    }
}

#[frb(sync)]
pub fn net_image_route_scores_chosen(board: &NativeImageRouteScores) -> Option<String> {
    let guard = board.inner.lock().unwrap_or_else(|e| e.into_inner());
    guard.chosen().map(str::to_owned)
}

#[frb(sync)]
pub fn net_image_route_scores_order(
    board: &NativeImageRouteScores,
    candidates: Vec<String>,
    background: bool,
    now_ms: i64,
) -> Vec<String> {
    let mut guard = board.inner.lock().unwrap_or_else(|e| e.into_inner());
    guard.order(&candidates, background, now_ms)
}

#[frb(sync)]
pub fn net_image_route_scores_record(
    board: &NativeImageRouteScores,
    sample: ImageRouteSampleDto,
    now_ms: i64,
) {
    let mut guard = board.inner.lock().unwrap_or_else(|e| e.into_inner());
    guard.record(
        &ImageRouteSample {
            candidate: sample.candidate,
            cost: sample.cost,
            failed: sample.failed,
            at_ms: sample.at_ms,
        },
        now_ms,
    );
}

#[frb(sync)]
pub fn net_image_route_scores_release(board: &NativeImageRouteScores, candidate: String) {
    let mut guard = board.inner.lock().unwrap_or_else(|e| e.into_inner());
    guard.release(&candidate);
}

#[frb(sync)]
pub fn net_image_route_scores_note_ranges(
    board: &NativeImageRouteScores,
    candidate: String,
    served: bool,
) {
    let mut guard = board.inner.lock().unwrap_or_else(|e| e.into_inner());
    guard.note_ranges(&candidate, served);
}

#[frb(sync)]
pub fn net_image_route_scores_serves_ranges(
    board: &NativeImageRouteScores,
    candidate: String,
) -> bool {
    let guard = board.inner.lock().unwrap_or_else(|e| e.into_inner());
    guard.serves_ranges(&candidate)
}

#[frb(sync)]
pub fn net_image_route_scores_snapshot(
    board: &NativeImageRouteScores,
    now_ms: i64,
) -> Vec<ImageRouteScoreEntryDto> {
    let mut guard = board.inner.lock().unwrap_or_else(|e| e.into_inner());
    guard
        .snapshot(now_ms)
        .into_iter()
        .map(|(candidate, s)| ImageRouteScoreEntryDto {
            candidate,
            cost: s.cost,
            weight: s.weight,
            failure_share: s.failure_share,
            at_ms: s.at_ms,
            serves_ranges: s.serves_ranges,
        })
        .collect()
}

#[frb(sync)]
pub fn net_image_route_scores_seed(
    board: &NativeImageRouteScores,
    scores: Vec<ImageRouteScoreEntryDto>,
    now_ms: i64,
) {
    let entries: Vec<(String, ImageRouteScore)> = scores
        .into_iter()
        .map(|s| {
            (
                s.candidate,
                ImageRouteScore {
                    cost: s.cost,
                    weight: s.weight,
                    failure_share: s.failure_share,
                    at_ms: s.at_ms,
                    serves_ranges: s.serves_ranges,
                },
            )
        })
        .collect();
    let mut guard = board.inner.lock().unwrap_or_else(|e| e.into_inner());
    guard.seed(&entries, now_ms);
}
