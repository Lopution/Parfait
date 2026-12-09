//! Standalone CLI proving `parfait-core` and `parfait-net` run cleanly with
//! zero Flutter dependency.
//!
//! Usage:
//!   parfait-cli ugoira inspect <zip-path>
//!   parfait-cli ugoira verify <zip-path>
//!   parfait-cli ugoira export-gif <zip-path> <out-gif-path> [delay-ms]
//!   parfait-cli net resolve <host> [--system] [--doh <url>]
//!   parfait-cli net ech [front-host] [--doh <url>]
//!   parfait-cli net probe <url> [--purpose api|oauth|image|web] [--mode auto|compat|direct]
//!   parfait-cli auth pkce [--lang <tag>]
//!   parfait-cli auth headers [--lang <tag>] [--timestamp-ms <ms>]

use std::env;
use std::fs;
use std::path::Path;
use std::process::ExitCode;
use std::sync::Arc;

use parfait_core::media::GifExportSession;
use parfait_core::net::destination::{NetworkMode, PixivDestinationPurpose};
use parfait_core::ugoira::{UgoiraArchiveHandle, UgoiraLimits};
use parfait_net::pixiv::{
    pixiv_api_headers, system_now_ms, OAuthService, OAuthServiceConfig, DEFAULT_LANGUAGE_TAG,
};
use parfait_net::policy::{ParfaitNetworkPolicy, PolicyConfig, PolicyHttpRequest};
use parfait_net::resolver::{
    DohResolver, DohResolverConfig, NetworkRevision, SecureResolver, SystemSecureResolver,
};

fn main() -> ExitCode {
    let args: Vec<String> = env::args().skip(1).collect();
    match run(&args) {
        Ok(output) => {
            print!("{output}");
            ExitCode::SUCCESS
        }
        Err(err) => {
            eprintln!("error: {err}");
            ExitCode::FAILURE
        }
    }
}

fn run(args: &[String]) -> Result<String, String> {
    if args.len() < 2 {
        return Err(usage());
    }
    match args[0].as_str() {
        "ugoira" => run_ugoira(&args[1..]),
        "net" => run_net(&args[1..]),
        "auth" => run_auth(&args[1..]),
        _ => Err(usage()),
    }
}

fn run_ugoira(args: &[String]) -> Result<String, String> {
    if args.len() < 2 {
        return Err(usage());
    }
    let subcommand = args[0].as_str();
    let path = Path::new(&args[1]);
    match (subcommand, args.len()) {
        ("inspect", 2) => inspect_ugoira(path),
        ("verify", 2) => verify_ugoira(path),
        ("export-gif", 3 | 4) => {
            let out_path = Path::new(&args[2]);
            let delay_ms: u32 = if args.len() == 4 {
                args[3]
                    .parse()
                    .map_err(|_| "invalid delay-ms value".to_owned())?
            } else {
                80
            };
            export_ugoira_gif(path, out_path, delay_ms)
        }
        _ => Err(usage()),
    }
}

fn run_net(args: &[String]) -> Result<String, String> {
    if args.is_empty() {
        return Err(usage());
    }
    let rt = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .map_err(|e| format!("failed to start tokio runtime: {e}"))?;

    match args[0].as_str() {
        "resolve" => {
            if args.len() < 2 {
                return Err(usage());
            }
            let host = args[1].clone();
            let mut use_system = false;
            let mut doh_override: Option<String> = None;
            let mut i = 2;
            while i < args.len() {
                match args[i].as_str() {
                    "--system" => {
                        use_system = true;
                        i += 1;
                    }
                    "--doh" if i + 1 < args.len() => {
                        doh_override = Some(args[i + 1].clone());
                        i += 2;
                    }
                    _ => return Err(usage()),
                }
            }
            rt.block_on(net_resolve(host, use_system, doh_override))
        }
        "ech" => {
            let mut front = "cloudflare-ech.com".to_owned();
            let mut doh_override: Option<String> = None;
            let mut i = 1;
            while i < args.len() {
                if args[i] == "--doh" && i + 1 < args.len() {
                    doh_override = Some(args[i + 1].clone());
                    i += 2;
                } else if !args[i].starts_with("--") && i == 1 {
                    front = args[i].clone();
                    i += 1;
                } else {
                    return Err(usage());
                }
            }
            rt.block_on(net_ech(front, doh_override))
        }
        "probe" => {
            if args.len() < 2 {
                return Err(usage());
            }
            let url = args[1].clone();
            let mut purpose = PixivDestinationPurpose::AppApi;
            let mut mode = NetworkMode::Automatic;
            let mut i = 2;
            while i < args.len() {
                match args[i].as_str() {
                    "--purpose" if i + 1 < args.len() => {
                        purpose = match args[i + 1].as_str() {
                            "api" => PixivDestinationPurpose::AppApi,
                            "oauth" => PixivDestinationPurpose::OAuth,
                            "image" => PixivDestinationPurpose::Image,
                            "web" => PixivDestinationPurpose::PixivWeb,
                            _ => return Err(usage()),
                        };
                        i += 2;
                    }
                    "--mode" if i + 1 < args.len() => {
                        mode = match args[i + 1].as_str() {
                            "auto" => NetworkMode::Automatic,
                            "compat" => NetworkMode::CompatPrefer,
                            "direct" => NetworkMode::DirectOnly,
                            _ => return Err(usage()),
                        };
                        i += 2;
                    }
                    _ => return Err(usage()),
                }
            }
            rt.block_on(net_probe(url, purpose, mode))
        }
        _ => Err(usage()),
    }
}

async fn net_resolve(
    host: String,
    use_system: bool,
    doh_override: Option<String>,
) -> Result<String, String> {
    let rev = NetworkRevision::initial();
    let resolved = if use_system {
        SystemSecureResolver::default()
            .resolve(host, rev, None)
            .await
            .map_err(|e| e.to_string())?
    } else {
        let mut cfg = DohResolverConfig::default();
        if let Some(url) = doh_override {
            cfg.endpoint_urls = vec![url];
        }
        let resolver = DohResolver::new(cfg).map_err(|e| e.to_string())?;
        let res = resolver
            .resolve(host, rev, None)
            .await
            .map_err(|e| e.to_string())?;
        resolver.dispose();
        res
    };
    let addrs: Vec<String> = resolved.addresses.iter().map(ToString::to_string).collect();
    Ok(format!(
        "host: {}\nsource: {}\nttl_s: {}\naddresses: {}\n",
        resolved.host,
        resolved.dns_source.as_str(),
        resolved.ttl.as_secs(),
        addrs.join(", ")
    ))
}

async fn net_ech(front_host: String, doh_override: Option<String>) -> Result<String, String> {
    let mut cfg = DohResolverConfig::default();
    if let Some(url) = doh_override {
        cfg.ech_endpoint_urls = vec![url];
    }
    let resolver = DohResolver::new(cfg).map_err(|e| e.to_string())?;
    let ech = resolver
        .lookup_ech_config(front_host.clone(), NetworkRevision::initial(), None)
        .await
        .map_err(|e| e.to_string())?;
    resolver.dispose();
    let fronts: Vec<String> = ech
        .front_addresses
        .iter()
        .map(ToString::to_string)
        .collect();
    Ok(format!(
        "front: {front_host}\nech_bytes: {}\nttl_s: {}\nfront_hints: {}\n",
        ech.ech_config.len(),
        ech.ttl.as_secs(),
        fronts.join(", ")
    ))
}

async fn net_probe(
    url: String,
    purpose: PixivDestinationPurpose,
    mode: NetworkMode,
) -> Result<String, String> {
    let resolver: Arc<dyn SecureResolver> =
        Arc::new(DohResolver::new(DohResolverConfig::default()).map_err(|e| e.to_string())?);
    let cfg = PolicyConfig {
        mode,
        bootstrap_no_sni_enabled: true,
        ..PolicyConfig::default()
    };
    let policy = ParfaitNetworkPolicy::new(cfg, resolver);
    let outcome = policy
        .execute_buffered(
            PolicyHttpRequest {
                purpose,
                method: "GET".to_owned(),
                url,
                headers: Vec::new(),
                body: Vec::new(),
                background: false,
                pin: None,
                track: None,
            },
            None,
        )
        .await
        .map_err(|e| e.to_string())?;
    let diagnostics = policy.diagnostics_events().len();
    policy.dispose();
    Ok(format!(
        "status: {}\nroute: {:?}\nbody_bytes: {}\ndiagnostic_events: {diagnostics}\n",
        outcome.response.status_code,
        outcome.route.kind,
        outcome.response.body.len()
    ))
}

fn run_auth(args: &[String]) -> Result<String, String> {
    if args.is_empty() {
        return Err(usage());
    }
    match args[0].as_str() {
        "pkce" => {
            let mut lang = DEFAULT_LANGUAGE_TAG.to_owned();
            let mut i = 1;
            while i < args.len() {
                if args[i] == "--lang" && i + 1 < args.len() {
                    lang = args[i + 1].clone();
                    i += 2;
                } else {
                    return Err(usage());
                }
            }
            let service = OAuthService::new(
                OAuthServiceConfig {
                    language_tag: lang,
                    ..OAuthServiceConfig::default()
                },
                None,
            )
            .map_err(|e| e.to_string())?;
            let begin = service.begin_session().map_err(|e| e.to_string())?;
            service.dispose();
            Ok(format!(
                "session_id: {}\nauthorize_url: {}\n",
                begin.session_id, begin.authorize_url
            ))
        }
        "headers" => {
            let mut lang = DEFAULT_LANGUAGE_TAG.to_owned();
            let mut now_ms: Option<i64> = None;
            let mut i = 1;
            while i < args.len() {
                match args[i].as_str() {
                    "--lang" if i + 1 < args.len() => {
                        lang = args[i + 1].clone();
                        i += 2;
                    }
                    "--timestamp-ms" if i + 1 < args.len() => {
                        now_ms = Some(
                            args[i + 1]
                                .parse::<i64>()
                                .map_err(|_| "invalid timestamp-ms value".to_owned())?,
                        );
                        i += 2;
                    }
                    _ => return Err(usage()),
                }
            }
            let headers = pixiv_api_headers(&lang, None, now_ms.unwrap_or_else(system_now_ms));
            let mut out = String::new();
            for (k, v) in headers {
                out.push_str(&format!("{k}: {v}\n"));
            }
            Ok(out)
        }
        _ => Err(usage()),
    }
}

fn usage() -> String {
    concat!(
        "usage:\n",
        "  parfait-cli ugoira <inspect|verify> <zip-path>\n",
        "  parfait-cli ugoira export-gif <zip-path> <out-gif-path> [delay-ms]\n",
        "  parfait-cli net resolve <host> [--system] [--doh <url>]\n",
        "  parfait-cli net ech [front-host] [--doh <url>]\n",
        "  parfait-cli net probe <url> [--purpose api|oauth|image|web] [--mode auto|compat|direct]\n",
        "  parfait-cli auth pkce [--lang <tag>]\n",
        "  parfait-cli auth headers [--lang <tag>] [--timestamp-ms <ms>]"
    )
    .to_owned()
}

fn inspect_ugoira(path: &Path) -> Result<String, String> {
    let handle = UgoiraArchiveHandle::open_file_unfiltered(path, UgoiraLimits::default())
        .map_err(|e| e.to_string())?;
    let index = handle.index();
    let mut out = format!(
        "archive: {}\nsize_bytes: {}\nentries: {}\ncompressed_total: {}\nuncompressed_total: {}\nratio: {:.2}x\n",
        path.display(),
        index.archive_length,
        index.entries.len(),
        index.total_compressed_bytes,
        index.total_uncompressed_bytes,
        index.compression_ratio(),
    );
    for (i, entry) in index.entries.iter().enumerate() {
        let method = match entry.compression_method {
            0 => "stored",
            8 => "deflate",
            other => {
                out.push_str(&format!(
                    "  [{i}] {} method={other} compressed={} uncompressed={} crc32={:#010x}\n",
                    entry.name, entry.compressed_size, entry.uncompressed_size, entry.crc32
                ));
                continue;
            }
        };
        out.push_str(&format!(
            "  [{i}] {} method={method} compressed={} uncompressed={} crc32={:#010x}\n",
            entry.name, entry.compressed_size, entry.uncompressed_size, entry.crc32
        ));
    }
    handle.dispose();
    Ok(out)
}

fn verify_ugoira(path: &Path) -> Result<String, String> {
    let handle = UgoiraArchiveHandle::open_file_unfiltered(path, UgoiraLimits::default())
        .map_err(|e| e.to_string())?;
    let headers = handle.verify_all_frames().map_err(|e| e.to_string())?;
    let mut out = format!(
        "ok: {} ({} frames verified)\n",
        path.display(),
        headers.len()
    );
    for (i, (entry, header)) in handle.entries().iter().zip(headers.iter()).enumerate() {
        out.push_str(&format!(
            "  [{i}] {} {} {}x{} crc32={:#010x}\n",
            entry.name, header.format, header.width, header.height, entry.crc32
        ));
    }
    handle.dispose();
    Ok(out)
}

fn export_ugoira_gif(path: &Path, out_path: &Path, delay_ms: u32) -> Result<String, String> {
    let limits = UgoiraLimits::default();
    let handle =
        UgoiraArchiveHandle::open_file_unfiltered(path, limits).map_err(|e| e.to_string())?;
    let delay_cs = ((delay_ms.saturating_add(5)) / 10).clamp(1, u32::from(u16::MAX)) as u16;
    let mut session = GifExportSession::new(limits).map_err(|e| e.to_string())?;
    for i in 0..handle.frame_count() {
        session
            .add_archive_frame(&handle, i, delay_cs)
            .map_err(|e| e.to_string())?;
    }
    let bytes = session.finish().map_err(|e| e.to_string())?;
    let frames = handle.frame_count();
    handle.dispose();
    fs::write(out_path, &bytes).map_err(|e| e.to_string())?;
    Ok(format!(
        "exported: {} ({frames} frames, {} bytes)\n",
        out_path.display(),
        bytes.len()
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_invalid_cli_arguments() {
        assert!(run(&[]).is_err());
        assert!(run(&["ugoira".to_owned()]).is_err());
        assert!(run(&["net".to_owned()]).is_err());
        assert!(run(&["net".to_owned(), "unknown".to_owned()]).is_err());
        assert!(run(&[
            "net".to_owned(),
            "probe".to_owned(),
            "https://evil.example.com/".to_owned(),
            "--purpose".to_owned(),
            "api".to_owned(),
        ])
        .is_err());
        assert!(run(&[
            "ugoira".to_owned(),
            "unknown".to_owned(),
            "a.zip".to_owned()
        ])
        .is_err());
        assert!(run(&["auth".to_owned()]).is_err());
        assert!(run(&["auth".to_owned(), "unknown".to_owned()]).is_err());
    }

    #[test]
    fn auth_subcommands_generate_pkce_and_signed_headers() {
        let pkce = run(&["auth".to_owned(), "pkce".to_owned()]).expect("pkce");
        assert!(pkce.contains("authorize_url: https://app-api.pixiv.net/web/v1/login?"));
        assert!(pkce.contains("code_challenge_method=S256"));

        let headers = run(&[
            "auth".to_owned(),
            "headers".to_owned(),
            "--lang".to_owned(),
            "ja".to_owned(),
            "--timestamp-ms".to_owned(),
            "1700000000000".to_owned(),
        ])
        .expect("headers");
        assert!(headers.contains("Accept-Language: ja\n"));
        assert!(headers.contains("X-Client-Time: 2023-11-14T22:13:20+00:00\n"));
        assert!(headers.contains("X-Client-Hash: "));
    }
}
