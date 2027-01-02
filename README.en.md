<div align="center">

<img src=".github/readme/banner.en.webp" width="100%" alt="Parfait: an unofficial pixiv client for Android">

[![Latest release](https://img.shields.io/github/v/release/Lopution/Parfait?label=release)](https://github.com/Lopution/Parfait/releases/latest)
[![Android 10+](https://img.shields.io/badge/Android-10%2B-3DDC84?logo=android&logoColor=white)](#download)
[![License](https://img.shields.io/github/license/Lopution/Parfait)](LICENSE)
[![CI](https://img.shields.io/github/actions/workflow/status/Lopution/Parfait/ci.yml?branch=main&label=CI)](https://github.com/Lopution/Parfait/actions/workflows/ci.yml)
[![Last commit](https://img.shields.io/github/last-commit/Lopution/Parfait)](https://github.com/Lopution/Parfait/commits/main)
[![Code size](https://img.shields.io/github/languages/code-size/Lopution/Parfait)](https://github.com/Lopution/Parfait)
[![Downloads](https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FLopution%2FParfait%2Fbadges%2Fdownloads.json)](https://github.com/Lopution/Parfait/releases)

**[⬇️ Download the latest release](https://github.com/Lopution/Parfait/releases/latest)** · **[FAQ](#faq)** · **[Contact](#contact)**

[简体中文](README.md) | English

</div>

> [!NOTE]
> Parfait is an unofficial client and is not affiliated with pixiv Inc. All works belong to their creators; downloads are for your personal collection, so please do not re-upload them or use them commercially.

Parfait is an unofficial pixiv client for Android, rewritten from the discontinued open-source Pixiv Func. It lets you browse artwork, read novels, discover works with on-device personalization, and batch-download in mainland China without keeping a proxy on.

- **No proxy needed**: daily browsing and downloads work without a proxy; only the first sign-in needs one (see [Signing in](#signing-in)). A unified Rust networking core picks the fastest image route automatically, and the built-in **Layered connectivity probe** pinpoints where a connection fails. When offline, a non-blocking status pill tracks queued bookmarks, follows, and watchlist updates for automatic replay.
- **Viewing, reading & on-device personalization**: supports illustrations, manga, ugoira (native Rust GIF export), and novels (inline illustrations, chapter jumps, pixiv bookmark sync, offline library, single-work and series TXT export, and local TXT import). Illustration and manga recommendations include an on-device **Personalized** mode with tunable exploration balance and **Not interested** controls—all kept strictly on device.
- **Bulk downloads**: download selected works or an artist's entire gallery (including ugoira as GIF), organize into artist/series/multi-page subfolders, zero-pad page numbers, and customize file names; when saving to a folder, captions can be exported as TXT alongside each work, and novel TXT exports can use a dedicated folder.
- **Smooth UI & zero tracking**: built on custom Parfait UI primitives tuned for 120Hz responsiveness, with drag-to-dismiss canvas gestures on Android and adaptive layouts for phones in landscape, tablets, foldables, and wide windows. No ads, analytics, or telemetry—only the permissions the features need (see [FAQ](#faq)).

## Screenshots

<!-- The no-break spaces under the last row keep every column as wide as a screenshot: on a phone the table scrolls sideways instead of shrinking them. -->
<table align="center">
<tr>
<td align="center" valign="top"><img src=".github/readme/home.webp" width="200" alt="Recommended"><br><b>Recommended</b><br><sub>Illustrations, manga, novels &<br>on-device personalization</sub></td>
<td align="center" valign="top"><img src=".github/readme/detail.webp" width="200" alt="Artwork"><br><b>Artwork</b><br><sub>Details, comments and<br>related works</sub></td>
<td align="center" valign="top"><img src=".github/readme/search.webp" width="200" alt="Search"><br><b>Search</b><br><sub>Features, trending tags,<br>reverse image search</sub></td>
<td align="center" valign="top"><img src=".github/readme/profile.webp" width="200" alt="Artist"><br><b>Artist</b><br><sub>Works, bookmarks, tag filter<br>and following</sub></td>
</tr>
<tr>
<td align="center" valign="top"><img src=".github/readme/ranking.webp" width="200" alt="Rankings"><br><b>Rankings</b><br><sub>33 categories,<br>browse by date</sub><br>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</td>
<td align="center" valign="top"><img src=".github/readme/novel.webp" width="200" alt="Novel reader"><br><b>Novel reader</b><br><sub>Font, offline library &<br>one-tap translation</sub><br>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</td>
<td align="center" valign="top"><img src=".github/readme/viewer.webp" width="200" alt="Viewer"><br><b>Viewer</b><br><sub>Scrub through pages,<br>save and share</sub><br>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</td>
<td align="center" valign="top"><img src=".github/readme/downloads.webp" width="200" alt="Downloads"><br><b>Downloads</b><br><sub>Grouped by work, filters,<br>pause and resume</sub><br>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</td>
</tr>
</table>

## More features

- **Search and filtering**: per-keyword autocomplete, tag exclusions (`-tag`), `OR` insertion, and pinned history; minimum-bookmark, date, and AI-work filters even on free accounts; tag filtering on artist pages; reverse image search via SauceNAO, IQDB, ascii2d, and TinEye.
- **Bookmarks, history, and watchlists**: quick-bookmarking with automatic artwork tags, uncategorized filter, watch later, searchable and filterable browsing history, and manga/novel series watchlists with reading progress; inspect, retry, or clear queued offline actions anytime.
- **On-device personalization & local mutes**: switch between **Official** and **Personalized** recommendations under **Me → Taste profile**, inspect/remove/rebuild/clear your local taste profile and dislikes; tag, artist, and single-work mutes are persisted locally per account (offline-ready with no free-tier cap), alongside local R-18 and AI-work hiding.
- **Comments and translation**: post comments with emojis and stamps on artwork pages; translate comments and novels via Google, Baidu, Index Translate (2B / 9B / 35B-A3B), or a custom OpenAI-compatible endpoint.
- **Theme Studio & customization**: live interactive preview with 6 curated palettes, 4 color styles (Vivid / Tinted / Soft / Mono), a Custom Accent picker with live WCAG contrast checks, system wallpaper dynamic color, and OLED pure-black dark mode; optional GPU-native Liquid Glass capsules, selectable tab transitions, and customizable bottom bar, start page, and grid density; available in English, 简体中文, 日本語, and Русский.
- **Accounts and backup**: switch between multiple isolated accounts; export settings, mute lists, taste profiles, and history to back up or move to another device.

## Download

Download an APK from [Releases](https://github.com/Lopution/Parfait/releases/latest) (**Android 10** or later):

| File | For |
|---|---|
| `parfait-v<version>-github-arm64-v8a.apk` | Almost every phone; pick this if unsure |
| `parfait-v<version>-github-armeabi-v7a.apk` | Older 32-bit devices |

Parfait is released on GitHub Releases only. Copies on cloud drives, in group chats, or elsewhere are third-party reposts; the [FAQ](#faq) shows how to check the signature. Later updates are under **Me → About → Check for updates** in the app (Automatic mode tries GitHub directly first and falls back to built-in mirrors when unreachable, with custom HTTPS mirror support and one-tap latency probing—every manifest and APK is verified offline), or track this repository with [Obtainium](https://github.com/ImranR98/Obtainium).

A Windows build is in preparation and will ship as a preview.

## Signing in

pixiv accepts sign-ins through its own web page only. That page and its bot checks open in the system WebView over the system network, not Parfait's direct-access layer, so **your first sign-in or registration still needs a proxy**. Once signed in, daily browsing and downloads work without one.

If Parfait is already signed in on another device, export the account credential or copy its `refresh_token` under **Me → Accounts** and paste it on the sign-in screen—no proxy needed. If the built-in sign-in page stalls, you can finish signing in with the system browser and paste the callback link back.

## FAQ

<details>
<summary>Pages or images load slowly or not at all?</summary>

1. Open **Me → Settings → Network** and run **Layered connectivity probe**, then pick the network mode it suggests.
2. If pages open but images are slow, go to **Me → Settings → Network → Image source** and set it to **Auto**, try another mirror, or enter a custom reverse proxy.

</details>

<details>
<summary>Where are downloaded files saved?</summary>

In the system gallery's **Parfait** album by default. Change this under **Me → Settings → Downloads → Save to** to pick another album or any folder via the system folder picker; file naming templates and an optional separate folder for novel TXT exports are also in **Downloads** settings.

</details>

<details>
<summary>How do I verify an APK is official?</summary>

Every APK is signed with the same certificate. On your phone, check the package name and SHA-256 fingerprint with [AppVerifier](https://github.com/soupslurpr/AppVerifier):

```text
io.github.lopution.parfait
D0:B4:1A:FC:87:B7:D2:07:51:1A:52:BD:8C:CC:A6:56:3C:67:3C:2D:F1:0A:67:71:D1:C3:38:4A:B6:5C:B1:12
```

On a computer, verify with Android SDK's `apksigner`:

```bash
apksigner verify --print-certs parfait-v<version>-github-arm64-v8a.apk
# Expected output includes:
# Signer #1 certificate SHA-256 digest: d0b41afc87b7d207511a52bd8ccca6563c673c2df10a6771d1c3384ab65cb112
```

When installing an update through **Check for updates** (whether directly from GitHub or via a mirror), the app verifies the manifest's offline ECDSA signature along with the APK's file size, SHA-256 hash, package name, and signing certificate before handing it to the system installer.

</details>

<details>
<summary>Which permissions does Parfait ask for, and where does data go?</summary>

Network, vibration (haptics), and installing apps (in-app updates only). From Android 17, Parfait also asks for **Nearby devices**, and only when an image source, DoH, translation endpoint, or system proxy you set is on your local network.

Login credentials stay in the system's secure storage; personalized taste profiles, mute lists, browsing history, and logs stay on the device. Text or images go to the service you chose only when you translate or search by image.

- **Image source set to Auto (default)**: the app requests a test image from pixiv's own servers and from the public mirrors pixiv.re, pixiv.nl, and pixiv.cat, then loads images through the fastest. All three mirrors receive the test request, and once a mirror is chosen, its operator can see your IP address and which images you load. To keep images off third-party mirrors, choose **Official** under **Me → Settings → Network → Image source**.
- **Update source set to Auto (default)**: update checks connect to GitHub directly first and fall back to built-in mirrors only if GitHub is unreachable; all manifests and APKs still pass offline signature and hash verification so mirrors cannot tamper with packages. To disable mirrors, choose **GitHub direct** under **Me → About → Update source**.

</details>

## Contact

- Bug reports and feature requests: [GitHub Issues](https://github.com/Lopution/Parfait/issues). Attaching the log from **Me → About → Export logs** helps; check it for anything you would rather keep private before uploading.
- Please report security issues privately as described in [SECURITY.md](SECURITY.md), not in a public issue.
- Email: [fuyian533@gmail.com](mailto:fuyian533@gmail.com)

## Contributing and acknowledgements

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for how to build and the project conventions.

<details>
<summary>How it works</summary>

The interface and interactions are built with Flutter (Riverpod + go_router + custom Parfait UI primitives), while networking, local storage, personalized scoring, and media codecs are unified in a cross-platform Rust core compiled into a single native library (`parfait_native`) via `flutter_rust_bridge`:

- **Native networking (`parfait-net`: `hyper` + `rustls` + `tokio`)**: handles pixiv OAuth, App API requests, multi-route image fetching, and resumable downloads. It tries ECH (through Cloudflare), DoH then connect, and a handshake without SNI (image servers only) in turn and remembers what works; with **Network mode** set to **Direct only**, it uses the system network alone. This layer handles pixiv domains only and never touches other apps' traffic; `rustls` verifies the full certificate chain and domain against bundled trusted roots on every route, with no way to turn verification off.
- **Image routes & connectivity probe**: for each network (carrier or Wi-Fi), the app records how fast and smoothly each route loads images, uses the fastest, and samples alternatives lightly during preloading (stored strictly on device). The layered connectivity probe checks system DNS, DoH, TCP reachability, and each TLS handshake step to isolate failures and recommend settings.
- **Native storage & media (`parfait-storage` + `parfait-core`)**: all 6 local SQLite databases (with bundled SQLite), on-device recommendation scoring, ugoira ZIP validation and GIF export, and reverse-image JPEG encoding run in native Rust to keep the UI thread responsive and the binary compact.

</details>

- **Pixiv Func** by git-xiaocao. The original repository is no longer available; the source archive this project referred to is [svenfuss/pixiv_func_mobile](https://github.com/svenfuss/pixiv_func_mobile). See [NOTICE](NOTICE) for attribution and changes.
- **[PixEz](https://github.com/Notsfsssf/pixez-flutter)** and **[Pixiv-Shaft](https://github.com/CeuiLiSA/Pixiv-Shaft)**: references for design and implementation.
- **[LinuxDo community](https://linux.do/)**: thanks for the support and testing feedback.

<a href="https://linux.do/" aria-label="LinuxDo community">
  <img src="https://img.shields.io/badge/COMMUNITY-LINUXDO-008ACB?style=for-the-badge&labelColor=555555" alt="LinuxDo community">
</a>

## License

[AGPL-3.0-only](LICENSE)
