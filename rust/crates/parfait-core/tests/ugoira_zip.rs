use std::io::Write;
use std::sync::Arc;
use std::thread;

use flate2::write::DeflateEncoder;
use flate2::Compression;
use parfait_core::ugoira::{
    inflate_capped, is_safe_entry_name, UgoiraArchiveError, UgoiraArchiveHandle, UgoiraFrameHeader,
    UgoiraImageFormat, UgoiraLimits,
};

const EOCD_SIG: u32 = 0x0605_4b50;
const CD_SIG: u32 = 0x0201_4b50;
const LOCAL_SIG: u32 = 0x0403_4b50;

#[derive(Clone)]
struct ZipEntrySpec<'a> {
    name: &'a [u8],
    data: Vec<u8>,
    method: u16,
    flags: u16,
    override_crc: Option<u32>,
}

impl<'a> ZipEntrySpec<'a> {
    fn stored(name: &'a str, data: Vec<u8>) -> Self {
        Self {
            name: name.as_bytes(),
            data,
            method: 0,
            flags: 0,
            override_crc: None,
        }
    }

    fn deflated(name: &'a str, data: Vec<u8>) -> Self {
        Self {
            name: name.as_bytes(),
            data,
            method: 8,
            flags: 0,
            override_crc: None,
        }
    }
}

fn build_zip(specs: &[ZipEntrySpec<'_>]) -> Vec<u8> {
    let mut archive = Vec::new();
    let mut central = Vec::new();
    for spec in specs {
        let local_offset = archive.len() as u32;
        let crc = spec
            .override_crc
            .unwrap_or_else(|| crc32fast::hash(&spec.data));
        let compressed = match spec.method {
            0 => spec.data.clone(),
            8 => {
                let mut enc = DeflateEncoder::new(Vec::new(), Compression::default());
                enc.write_all(&spec.data).unwrap();
                enc.finish().unwrap()
            }
            _ => spec.data.clone(),
        };
        let uncompressed_len = spec.data.len() as u32;
        let compressed_len = compressed.len() as u32;
        let name_len = spec.name.len() as u16;

        archive.extend_from_slice(&LOCAL_SIG.to_le_bytes());
        archive.extend_from_slice(&20u16.to_le_bytes());
        archive.extend_from_slice(&spec.flags.to_le_bytes());
        archive.extend_from_slice(&spec.method.to_le_bytes());
        archive.extend_from_slice(&0u16.to_le_bytes());
        archive.extend_from_slice(&0u16.to_le_bytes());
        archive.extend_from_slice(&crc.to_le_bytes());
        archive.extend_from_slice(&compressed_len.to_le_bytes());
        archive.extend_from_slice(&uncompressed_len.to_le_bytes());
        archive.extend_from_slice(&name_len.to_le_bytes());
        archive.extend_from_slice(&0u16.to_le_bytes());
        archive.extend_from_slice(spec.name);
        archive.extend_from_slice(&compressed);

        central.extend_from_slice(&CD_SIG.to_le_bytes());
        central.extend_from_slice(&20u16.to_le_bytes());
        central.extend_from_slice(&20u16.to_le_bytes());
        central.extend_from_slice(&spec.flags.to_le_bytes());
        central.extend_from_slice(&spec.method.to_le_bytes());
        central.extend_from_slice(&0u16.to_le_bytes());
        central.extend_from_slice(&0u16.to_le_bytes());
        central.extend_from_slice(&crc.to_le_bytes());
        central.extend_from_slice(&compressed_len.to_le_bytes());
        central.extend_from_slice(&uncompressed_len.to_le_bytes());
        central.extend_from_slice(&name_len.to_le_bytes());
        central.extend_from_slice(&0u16.to_le_bytes());
        central.extend_from_slice(&0u16.to_le_bytes());
        central.extend_from_slice(&0u16.to_le_bytes());
        central.extend_from_slice(&0u16.to_le_bytes());
        central.extend_from_slice(&0u32.to_le_bytes());
        central.extend_from_slice(&local_offset.to_le_bytes());
        central.extend_from_slice(spec.name);
    }

    let central_offset = archive.len() as u32;
    let central_size = central.len() as u32;
    let count = specs.len() as u16;
    archive.extend_from_slice(&central);

    archive.extend_from_slice(&EOCD_SIG.to_le_bytes());
    archive.extend_from_slice(&0u16.to_le_bytes());
    archive.extend_from_slice(&0u16.to_le_bytes());
    archive.extend_from_slice(&count.to_le_bytes());
    archive.extend_from_slice(&count.to_le_bytes());
    archive.extend_from_slice(&central_size.to_le_bytes());
    archive.extend_from_slice(&central_offset.to_le_bytes());
    archive.extend_from_slice(&0u16.to_le_bytes());
    archive
}

fn read_u32_le(bytes: &[u8], offset: usize) -> u32 {
    u32::from_le_bytes([
        bytes[offset],
        bytes[offset + 1],
        bytes[offset + 2],
        bytes[offset + 3],
    ])
}

fn one_pixel_png() -> Vec<u8> {
    let mut png = vec![0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
    png.extend_from_slice(&13u32.to_be_bytes());
    png.extend_from_slice(b"IHDR");
    png.extend_from_slice(&1u32.to_be_bytes());
    png.extend_from_slice(&1u32.to_be_bytes());
    png.extend_from_slice(&[8, 6, 0, 0, 0, 0x1f, 0x15, 0xc4, 0x89]);
    png
}

fn minimal_jpeg(width: u16, height: u16) -> Vec<u8> {
    let mut out = vec![0xff, 0xd8, 0xff, 0xc0];
    out.extend_from_slice(&11u16.to_be_bytes());
    out.push(8);
    out.extend_from_slice(&height.to_be_bytes());
    out.extend_from_slice(&width.to_be_bytes());
    out.extend_from_slice(&[1, 1, 0x11, 0, 0xff, 0xd9]);
    out
}

#[test]
fn orders_by_metadata_and_reads_stored_and_deflated_frames() {
    let f0 = one_pixel_png();
    let f1 = minimal_jpeg(64, 32);
    let zip = build_zip(&[
        ZipEntrySpec::deflated("000001.jpg", f1.clone()),
        ZipEntrySpec::stored("000000.png", f0.clone()),
    ]);
    let handle = UgoiraArchiveHandle::from_bytes(
        zip,
        &["000000.png", "000001.jpg"],
        UgoiraLimits::default(),
    )
    .unwrap();

    assert_eq!(handle.frame_count(), 2);
    assert_eq!(handle.entries()[0].name, "000000.png");
    assert_eq!(handle.entries()[1].name, "000001.jpg");
    assert_eq!(handle.read_frame_bytes(0).unwrap(), f0);
    assert_eq!(handle.read_frame_bytes(1).unwrap(), f1);

    let headers = handle.verify_all_frames().unwrap();
    assert_eq!(
        headers,
        vec![
            UgoiraFrameHeader {
                format: UgoiraImageFormat::Png,
                width: 1,
                height: 1,
            },
            UgoiraFrameHeader {
                format: UgoiraImageFormat::Jpeg,
                width: 64,
                height: 32,
            },
        ]
    );
}

#[test]
fn rejects_zip_bomb_ratio_and_uncompressed_caps() {
    let zip = build_zip(&[ZipEntrySpec::deflated("000000.jpg", vec![0u8; 8192])]);
    let tight_ratio = UgoiraLimits {
        max_compression_ratio: 2.0,
        ..UgoiraLimits::default()
    };
    assert_eq!(
        UgoiraArchiveHandle::from_bytes(zip.clone(), &["000000.jpg"], tight_ratio).err(),
        Some(UgoiraArchiveError::CompressionRatioExceeded)
    );

    let tight_uncompressed = UgoiraLimits {
        max_archive_compressed_bytes: 1024,
        max_archive_uncompressed_bytes: 4096,
        ..UgoiraLimits::default()
    };
    assert_eq!(
        UgoiraArchiveHandle::from_bytes(zip, &["000000.jpg"], tight_uncompressed).err(),
        Some(UgoiraArchiveError::ArchiveSizeLimitExceeded)
    );
}

#[test]
fn rejects_forged_entry_inflating_past_declared_size() {
    let mut forged = build_zip(&[ZipEntrySpec::deflated("000000.jpg", vec![0u8; 1 << 20])]);
    let central_offset = read_u32_le(&forged, forged.len() - 6) as usize;
    for pos in [22usize, central_offset + 24] {
        forged[pos..pos + 4].copy_from_slice(&4096u32.to_le_bytes());
    }
    let handle =
        UgoiraArchiveHandle::from_bytes(forged, &["000000.jpg"], UgoiraLimits::default()).unwrap();
    let err = handle.read_frame_bytes(0).unwrap_err();
    assert_eq!(err, UgoiraArchiveError::InflateExceedsDeclaredSize);
    assert!(err.to_string().contains("past its declared size"));
}

#[test]
fn rejects_path_traversal_duplicates_unknown_and_entry_count_caps() {
    let traversal = build_zip(&[ZipEntrySpec::stored("../000000.png", one_pixel_png())]);
    assert_eq!(
        UgoiraArchiveHandle::from_bytes_unfiltered(traversal, UgoiraLimits::default()).err(),
        Some(UgoiraArchiveError::UnexpectedEntryName)
    );

    let dup = build_zip(&[
        ZipEntrySpec::stored("000000.png", one_pixel_png()),
        ZipEntrySpec::stored("000000.png", one_pixel_png()),
    ]);
    assert_eq!(
        UgoiraArchiveHandle::from_bytes_unfiltered(dup, UgoiraLimits::default()).err(),
        Some(UgoiraArchiveError::UnexpectedEntryName)
    );

    let extra = build_zip(&[
        ZipEntrySpec::stored("000000.png", one_pixel_png()),
        ZipEntrySpec::stored("unexpected.txt", vec![1, 2, 3]),
    ]);
    assert_eq!(
        UgoiraArchiveHandle::from_bytes(extra.clone(), &["000000.png"], UgoiraLimits::default())
            .err(),
        Some(UgoiraArchiveError::EntryCountMismatch)
    );

    let entry_cap = UgoiraLimits {
        max_entry_count: 1,
        ..UgoiraLimits::default()
    };
    assert_eq!(
        UgoiraArchiveHandle::from_bytes_unfiltered(extra, entry_cap).err(),
        Some(UgoiraArchiveError::EntryCountMismatch)
    );
}

#[test]
fn rejects_forged_local_header_and_corrupt_eocd_or_cd() {
    let mut forged_local = build_zip(&[ZipEntrySpec::stored("000000.png", one_pixel_png())]);
    forged_local[22] = 0xff;
    forged_local[23] = 0xff;
    assert_eq!(
        UgoiraArchiveHandle::from_bytes(forged_local, &["000000.png"], UgoiraLimits::default())
            .err(),
        Some(UgoiraArchiveError::LocalAndCentralHeadersDiffer)
    );

    assert_eq!(
        UgoiraArchiveHandle::from_bytes(
            b"not a zip archive at all!!".to_vec(),
            &["000000.png"],
            UgoiraLimits::default()
        )
        .err(),
        Some(UgoiraArchiveError::ZipEndRecordMissing)
    );

    let mut bad_cd = build_zip(&[ZipEntrySpec::stored("000000.png", one_pixel_png())]);
    let central_offset = read_u32_le(&bad_cd, bad_cd.len() - 6) as usize;
    bad_cd[central_offset] ^= 0xff;
    assert_eq!(
        UgoiraArchiveHandle::from_bytes(bad_cd, &["000000.png"], UgoiraLimits::default()).err(),
        Some(UgoiraArchiveError::CentralDirectoryEntryMalformed)
    );
}

#[test]
fn rejects_compressed_limit_cd_limit_zip64_and_oversized_frame_header() {
    let zip = build_zip(&[ZipEntrySpec::stored("000000.png", one_pixel_png())]);

    let tiny_archive = UgoiraLimits {
        max_archive_compressed_bytes: 16,
        max_archive_uncompressed_bytes: 32,
        ..UgoiraLimits::default()
    };
    let err = UgoiraArchiveHandle::from_bytes(zip.clone(), &["000000.png"], tiny_archive)
        .err()
        .unwrap();
    assert_eq!(err, UgoiraArchiveError::ArchiveExceedsCompressedLimit);
    assert_eq!(err.to_string(), "archive exceeds compressed limit");

    let tiny_cd = UgoiraLimits {
        max_central_directory_bytes: 16,
        ..UgoiraLimits::default()
    };
    assert_eq!(
        UgoiraArchiveHandle::from_bytes(zip.clone(), &["000000.png"], tiny_cd).err(),
        Some(UgoiraArchiveError::CentralDirectoryExceedsLimit)
    );

    let mut multi_disk = zip;
    let eocd_start = multi_disk.len() - 22;
    multi_disk[eocd_start + 4] = 1;
    assert_eq!(
        UgoiraArchiveHandle::from_bytes(multi_disk, &["000000.png"], UgoiraLimits::default()).err(),
        Some(UgoiraArchiveError::Zip64OrMultiDiskRejected)
    );

    let oversized_png = {
        let mut p = one_pixel_png();
        p[16..20].copy_from_slice(&4096u32.to_be_bytes());
        p[20..24].copy_from_slice(&4096u32.to_be_bytes());
        p
    };
    let handle = UgoiraArchiveHandle::from_bytes(
        build_zip(&[ZipEntrySpec::stored("000000.png", oversized_png)]),
        &["000000.png"],
        UgoiraLimits {
            max_frame_dimension: 32,
            ..UgoiraLimits::default()
        },
    )
    .unwrap();
    assert_eq!(
        handle.inspect_frame(0),
        Err(UgoiraArchiveError::FrameDimensionsExceedLimit)
    );
    assert_eq!(
        handle.read_frame_bytes(1),
        Err(UgoiraArchiveError::FrameIndexOutOfBounds { index: 1, len: 1 })
    );
}

#[test]
fn validates_safe_entry_names_and_data_descriptor_flag() {
    assert!(is_safe_entry_name("000000.jpg"));
    assert!(is_safe_entry_name("frame_01.webp"));
    for bad in [
        "",
        ".",
        "..",
        "../a.jpg",
        "sub/a.jpg",
        "sub\\a.jpg",
        "a..b.jpg",
        "bad\x00name.jpg",
        "bad\x1fname.jpg",
        "bad\x7fname.jpg",
    ] {
        assert!(!is_safe_entry_name(bad), "should reject {bad:?}");
    }
    assert!(!is_safe_entry_name(&"a".repeat(256)));

    let payload = one_pixel_png();
    let mut with_dd = build_zip(&[ZipEntrySpec {
        name: b"000000.png",
        data: payload.clone(),
        method: 8,
        flags: 0x0008,
        override_crc: None,
    }]);
    for b in &mut with_dd[14..26] {
        *b = 0;
    }
    let handle =
        UgoiraArchiveHandle::from_bytes(with_dd, &["000000.png"], UgoiraLimits::default()).unwrap();
    assert_eq!(handle.read_frame_bytes(0).unwrap(), payload);
}

#[test]
fn rejects_crc32_mismatch_and_truncated_deflate() {
    let mut bad_crc = ZipEntrySpec::stored("000000.png", one_pixel_png());
    bad_crc.override_crc = Some(0xdead_beef);
    let handle = UgoiraArchiveHandle::from_bytes(
        build_zip(&[bad_crc]),
        &["000000.png"],
        UgoiraLimits::default(),
    )
    .unwrap();
    assert_eq!(
        handle.read_frame_bytes(0),
        Err(UgoiraArchiveError::EntryCrcMismatch)
    );

    let payload = vec![b'A'; 512];
    let mut enc = DeflateEncoder::new(Vec::new(), Compression::default());
    enc.write_all(&payload).unwrap();
    let mut full_deflate = enc.finish().unwrap();
    full_deflate.truncate(full_deflate.len() / 2);
    let direct_err = inflate_capped(&full_deflate, payload.len()).unwrap_err();
    assert!(
        matches!(direct_err, UgoiraArchiveError::DecompressionFailed(_))
            || matches!(direct_err, UgoiraArchiveError::EntrySizeMismatch)
    );

    let mut zip = build_zip(&[ZipEntrySpec::stored("000000.jpg", full_deflate)]);
    let central_offset = read_u32_le(&zip, zip.len() - 6) as usize;
    let payload_len = payload.len() as u32;
    let payload_crc = crc32fast::hash(&payload);
    zip[8..10].copy_from_slice(&8u16.to_le_bytes());
    zip[14..18].copy_from_slice(&payload_crc.to_le_bytes());
    zip[22..26].copy_from_slice(&payload_len.to_le_bytes());
    zip[central_offset + 10..central_offset + 12].copy_from_slice(&8u16.to_le_bytes());
    zip[central_offset + 16..central_offset + 20].copy_from_slice(&payload_crc.to_le_bytes());
    zip[central_offset + 24..central_offset + 28].copy_from_slice(&payload_len.to_le_bytes());

    let trunc_handle =
        UgoiraArchiveHandle::from_bytes(zip, &["000000.jpg"], UgoiraLimits::default()).unwrap();
    let err = trunc_handle.read_frame_bytes(0).unwrap_err();
    assert!(
        matches!(err, UgoiraArchiveError::DecompressionFailed(_))
            || matches!(err, UgoiraArchiveError::EntrySizeMismatch)
    );
}

#[test]
fn open_file_supports_concurrent_reads_and_idempotent_dispose() {
    let f0 = one_pixel_png();
    let f1 = minimal_jpeg(32, 16);
    let zip = build_zip(&[
        ZipEntrySpec::deflated("000000.png", f0.clone()),
        ZipEntrySpec::deflated("000001.jpg", f1.clone()),
    ]);
    let path = std::env::temp_dir().join(format!(
        "parfait_core_ugoira_test_{}.zip",
        std::process::id()
    ));
    std::fs::write(&path, &zip).unwrap();

    let handle = Arc::new(
        UgoiraArchiveHandle::open_file(
            &path,
            &["000000.png", "000001.jpg"],
            UgoiraLimits::default(),
        )
        .unwrap(),
    );
    let threads: Vec<_> = (0..4)
        .map(|t| {
            let h = Arc::clone(&handle);
            let expected0 = f0.clone();
            let expected1 = f1.clone();
            thread::spawn(move || {
                for _ in 0..8 {
                    if t % 2 == 0 {
                        assert_eq!(h.read_frame_bytes(0).unwrap(), expected0);
                    } else {
                        assert_eq!(h.read_frame_bytes(1).unwrap(), expected1);
                    }
                }
            })
        })
        .collect();
    for t in threads {
        t.join().unwrap();
    }

    handle.dispose();
    handle.dispose();
    assert!(handle.is_disposed());
    assert_eq!(
        handle.read_frame_bytes(0),
        Err(UgoiraArchiveError::Disposed)
    );

    let _ = std::fs::remove_file(&path);
}

#[test]
fn rejects_non_utf8_names_and_encrypted_entries() {
    let non_utf8 = ZipEntrySpec {
        name: &[0xff, 0xfe, b'.', b'j', b'p', b'g'],
        data: one_pixel_png(),
        method: 0,
        flags: 0,
        override_crc: None,
    };
    assert_eq!(
        UgoiraArchiveHandle::from_bytes_unfiltered(build_zip(&[non_utf8]), UgoiraLimits::default())
            .err(),
        Some(UgoiraArchiveError::EntryNameNotUtf8)
    );

    let encrypted = ZipEntrySpec {
        name: b"000000.png",
        data: one_pixel_png(),
        method: 0,
        flags: 0x0001,
        override_crc: None,
    };
    assert_eq!(
        UgoiraArchiveHandle::from_bytes_unfiltered(
            build_zip(&[encrypted]),
            UgoiraLimits::default()
        )
        .err(),
        Some(UgoiraArchiveError::UnsupportedEntryFeature)
    );
}
