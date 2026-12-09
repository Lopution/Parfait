//! Standalone CLI proving `parfait-core` runs cleanly with zero Flutter dependency.
//!
//! Usage:
//!   parfait-cli ugoira inspect <zip-path>
//!   parfait-cli ugoira verify <zip-path>

use std::env;
use std::path::Path;
use std::process::ExitCode;

use parfait_core::ugoira::{UgoiraArchiveHandle, UgoiraLimits};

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
    if args.len() != 3 || args[0] != "ugoira" {
        return Err(usage());
    }
    let subcommand = args[1].as_str();
    let path = Path::new(&args[2]);
    match subcommand {
        "inspect" => inspect_ugoira(path),
        "verify" => verify_ugoira(path),
        _ => Err(usage()),
    }
}

fn usage() -> String {
    "usage: parfait-cli ugoira <inspect|verify> <zip-path>".to_owned()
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_invalid_cli_arguments() {
        assert!(run(&[]).is_err());
        assert!(run(&["ugoira".to_owned()]).is_err());
        assert!(run(&[
            "ugoira".to_owned(),
            "unknown".to_owned(),
            "a.zip".to_owned()
        ])
        .is_err());
    }
}
