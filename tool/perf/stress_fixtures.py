"""High-entropy, real-scale Pixiv stress fixtures for --profile perf lab.

Generates and disk-caches realistic JPEG artworks across extreme aspect ratios,
a 60-frame 500x500 JPEG Ugoira ZIP, a 30-page manga, a 50,000-character
multilingual/Emoji novel, 240 illusts (8 pages x 30), 200 comments, and
150 muted tags + 50 muted users so image decode, SkParagraph font shaping,
staggered grid layout, and store/SQLite load match real-world Pixiv sessions.
"""

from __future__ import annotations

import hashlib
import io
import json
import math
import random
import urllib.parse
import zipfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from PIL import Image, ImageDraw

DEFAULT_MEDIA_CACHE = Path(__file__).resolve().parents[2] / ".dart_tool" / "parfait_perf" / "media_cache"

_FEED_ASPECT_SPECS: list[tuple[int, int, str]] = [
    (540, 760, "portrait_std"),
    (600, 880, "portrait_tall"),
    (820, 540, "landscape_std"),
    (600, 600, "square"),
    (600, 2100, "extreme_tall_comic"),
    (1180, 420, "extreme_wide_banner"),
    (720, 1080, "master_portrait"),
    (1080, 720, "master_landscape"),
    (560, 1540, "tall_strip"),
    (1200, 800, "hi_wide_card"),
    (800, 1200, "hi_portrait"),
    (640, 1920, "long_vertical"),
]

_DETAIL_SPECS: list[tuple[int, int]] = [
    (1200, 1800),
    (1600, 1100),
    (1400, 2000),
    (1800, 2600),
    (1500, 2100),
    (1720, 1200),
]

_ORIGINAL_SPECS: list[tuple[int, int]] = [
    (3000, 4200),
    (4000, 3000),
    (3200, 4000),
    (3600, 2700),
]

_PNG_SPECS: list[tuple[int, int]] = [
    (720, 1024),
    (960, 720),
    (640, 1600),
    (1024, 1024),
]

_FEED_JPEG_COUNT = 60
_DETAIL_JPEG_COUNT = 24
_ORIGINAL_JPEG_COUNT = 8
_PNG_COUNT = 4
_AVATAR_COUNT = 12
_BANNER_COUNT = 6
_STAMP_COUNT = 10

# Multilingual + CJK (Simplified & Traditional) + Japanese Kana/Kanji + Emoji + rare glyphs
# to exercise real SkParagraph font fallback and shaping instead of cached ASCII templates.
_TITLE_POOL: list[str] = [
    "黄昏の港湾都市・残響メモワール ✨🌆",
    "深海軌道エレベーター第玖区画の記録 🌊🚀",
    "繁花與星塵：冬夜美術館漫遊記 🎨❄️",
    "雨上がりの踏切で君を待っていた（全30P）☔🚃",
    "蒼穹の機械仕掛け風車 — Ugoira 60fps 試作 ⚙️🌀",
    "霧島駅・終電後の静寂と蛍光灯 💡🌙",
    "古書店街の猫と珈琲、あるいは夏の記憶 ☕🐱📚",
    "Cybernetic Shrine Maiden // サイバー巫女 ver.2.4 ⚡🦊",
    "翡翠色の渓谷と廃線鉄橋のスケッチ 🌿🏞️",
    "龍宮城の回廊・極彩色装飾画稿 🐉🏮",
    "暁光の観測所：彗星接近前夜 ☄️🔭",
    "白磁の庭園で交わす無言の約束 🕊️🌸",
]

_TAG_POOL: list[tuple[str, str | None]] = [
    ("オリジナル", "原创"),
    ("風景", "风景"),
    ("背景", "背景"),
    ("サイバーパンク", "赛博朋克"),
    ("女の子", "女孩"),
    ("夕焼け", "晚霞"),
    ("幻想的", "幻想"),
    ("水彩画", "水彩"),
    ("建築", "建筑"),
    ("漫画", "漫画"),
    ("うごイラ", "动图"),
    ("創作男女", "原创男女"),
    ("星空", "星空"),
    ("メカ", "机甲"),
    ("厚塗り", "厚涂"),
    ("夏空", "夏空"),
    ("廃墟", "废墟"),
    ("学園", "校园"),
]

_AUTHOR_NAMES: list[tuple[str, str]] = [
    ("蒼井アトリエ / Aoi Studio", "atelier_aoi"),
    ("黒羽工房・イラスト", "kuroha_studio"),
    ("湊川スケッチ部", "minato_works"),
    ("翡翠亭＠新刊委託中", "hisuitei_art"),
    ("白夜の観測者", "byakuya_obs"),
    ("雨音イラスト室", "amaoto_room"),
    ("星屑デザイン舎", "hoshikuzu_dsn"),
    ("鉄橋と雲の記録", "ironbridge_log"),
    ("月光アーカイブ", "moonlight_arc"),
    ("東雲ピクセル", "shinonome_px"),
    ("紅蓮堂画房", "gurendo_paint"),
    ("銀杏並木ラボ", "ginkgo_lab"),
    ("深緑の図書館", "deepgreen_lib"),
    ("琥珀色ノスタルジア", "amber_nostalgia"),
    ("霧雨スタジオ", "kirisame_st"),
]

_COMMENT_SNIPPETS: list[str] = [
    "光の透け感と水面の反射が本当に素晴らしいです！保存させていただきました✨",
    "配色太高级了，远景建筑的空气透视拿捏得死死的👏🔥",
    "构图很有电影感，第 12 页转场那一格直接起鸡皮疙瘩！",
    "Incredible brushwork on the clouds and wet pavement reflections. Instant bookmark!",
    "細部の描き込みが凄まじい…拡大してずっと眺めています🔍🎨",
    "背景里的招牌文字细节满满，连繁体字和霓虹灯倒影都没糊弄！",
    "動いた瞬間の滑らかさが最高です、色味も優しくて癒やされました🌸",
    "這系列的氛圍一貫地迷人，期待下一回更新～",
]


_EMOJI_POOL: tuple[str, ...] = (
    "✨", "🌆", "🌊", "🚀", "🎨", "❄", "☔", "🚃", "⚙", "🌀", "💡", "🌙",
    "☕", "🐱", "📚", "⚡", "🦊", "🌿", "🏞", "🐉", "🏮", "☄", "🔭", "🕊",
    "🌸", "👏", "🔥", "🔍", "🎬", "🎵", "💎", "🌈", "🦋", "🍁", "🌌", "🎭",
    "🧩", "🪐", "📸", "🎧", "🍵", "🍰", "🎐", "🏔", "🌅", "🌧", "⭐", "🎯",
)


def _build_unique_text_corpora(seed: int = 20261226) -> tuple[list[str], list[tuple[str, str | None]], list[tuple[str, str]], list[str]]:
    """Generate deterministic unique corpora spanning >= 1,500 distinct CJK/Kana/Hangul + Emoji."""
    rng = random.Random(seed)
    # 1,600 common-range CJK Unified Ideographs (U+4E00..U+543F) + Hiragana + Katakana + Hangul
    cjk_chars = [chr(cp) for cp in range(0x4E00, 0x5440)]
    hiragana = [chr(cp) for cp in range(0x3041, 0x3094)]
    katakana = [chr(cp) for cp in range(0x30A1, 0x30F7)]
    hangul = [chr(0xAC00 + i * 58) for i in range(120)]
    rng.shuffle(cjk_chars)
    rng.shuffle(hiragana)
    rng.shuffle(katakana)
    rng.shuffle(hangul)

    def take(pool: list[str], start: int, count: int) -> str:
        n = len(pool)
        return "".join(pool[(start + i) % n] for i in range(count))

    # 240 distinct titles (spreads 1,200+ distinct CJK + Kana + Hangul + Emoji across feed cards)
    titles: list[str] = []
    for i in range(240):
        base = _TITLE_POOL[i % len(_TITLE_POOL)]
        glyphs = take(cjk_chars, i * 6, 6)
        kana = take(hiragana if i % 2 == 0 else katakana, i * 2, 2)
        ko = hangul[i % len(hangul)] if i % 4 == 0 else ""
        em = _EMOJI_POOL[i % len(_EMOJI_POOL)]
        titles.append(f"{base}・{glyphs}{kana}{ko} {em} [{i + 1:03d}]")

    # 300 distinct tags (keep first 18 curated tags intact for search/filter consistency)
    tags: list[tuple[str, str | None]] = list(_TAG_POOL)
    for i in range(len(_TAG_POOL), 300):
        k = i - len(_TAG_POOL)
        jp = f"{take(cjk_chars, 1440 + k * 2, 2)}{take(katakana, k, 2)}_{k + 1:03d}"
        zh = f"{take(cjk_chars, 300 + k * 2, 2)}标{k + 1:03d}"
        tags.append((jp, zh))

    # 120 distinct authors (distinct display names and distinct accounts)
    authors: list[tuple[str, str]] = []
    for i in range(120):
        base_name, base_acct = _AUTHOR_NAMES[i % len(_AUTHOR_NAMES)]
        glyphs = take(cjk_chars, 700 + i * 3, 3)
        kana = take(hiragana, i, 2)
        authors.append((f"{base_name}・{glyphs}{kana} {i + 1:03d}", f"{base_acct}_{i + 1:03d}"))

    # 200 distinct comments (rich multilingual strings exercising SkParagraph fallback + atlas)
    comments: list[str] = []
    for i in range(200):
        base = _COMMENT_SNIPPETS[i % len(_COMMENT_SNIPPETS)]
        glyphs = take(cjk_chars, 950 + i * 4, 4)
        ko = take(hangul, i, 2)
        em = _EMOJI_POOL[(i * 3) % len(_EMOJI_POOL)]
        comments.append(f"{base} {glyphs}／{ko} {em} (#{i + 1:03d})")

    return titles, tags, authors, comments


_GENERATED_TITLES, _GENERATED_TAGS, _GENERATED_AUTHORS, _GENERATED_COMMENTS = _build_unique_text_corpora()


def _render_high_entropy_image(
    width: int,
    height: int,
    seed: int,
    *,
    fmt: str = "JPEG",
    quality: int = 86,
) -> bytes:
    """Fast C-backed high-entropy textured artwork generator with authentic decode/RSS cost."""
    rng = random.Random(seed)
    # Build textured noise base via Pillow C ops (orders of magnitude faster than Python pixel loops).
    grad_h = Image.linear_gradient("L").resize((width, height), Image.Resampling.BILINEAR)
    grad_v = grad_h.transpose(Image.Transpose.ROTATE_90).resize((width, height), Image.Resampling.BILINEAR)
    # Noise tile at half-size upscaled keeps crisp high-frequency DCT/PNG entropy and fast runtime.
    nw = max(64, min(width, max(width // 2, 256)))
    nh = max(64, min(height, max(height // 2, 256)))
    noise = Image.effect_noise((nw, nh), rng.uniform(28.0, 52.0)).resize(
        (width, height), Image.Resampling.BILINEAR
    )
    r_ch = Image.blend(grad_h, noise, 0.55)
    g_ch = Image.blend(grad_v, noise, 0.50)
    b_ch = Image.blend(grad_h.transpose(Image.Transpose.FLIP_LEFT_RIGHT), noise, 0.60)
    img = Image.merge("RGB", (r_ch, g_ch, b_ch))
    draw = ImageDraw.Draw(img)
    for _ in range(48):
        x0 = rng.randint(0, width)
        y0 = rng.randint(0, height)
        x1 = rng.randint(0, width)
        y1 = rng.randint(0, height)
        col = (rng.randint(10, 250), rng.randint(10, 250), rng.randint(10, 250))
        if rng.random() < 0.45:
            draw.line((x0, y0, x1, y1), fill=col, width=rng.randint(1, 6))
        else:
            lx, rx = min(x0, x1), max(x0, x1)
            ty, by = min(y0, y1), max(y0, y1)
            draw.ellipse((lx, ty, rx, by), outline=col, width=rng.randint(1, 4))

    buf = io.BytesIO()
    if fmt == "PNG":
        img.save(buf, format="PNG", compress_level=6)
    else:
        img.save(buf, format="JPEG", quality=quality, subsampling=1)
    return buf.getvalue()


def _render_high_entropy_jpeg(width: int, height: int, seed: int, quality: int = 86) -> bytes:
    return _render_high_entropy_image(width, height, seed=seed, fmt="JPEG", quality=quality)


class MediaDiskCache:
    """Disk-backed deterministic media generator for fast repeated perf runs."""

    def __init__(self, cache_dir: Path = DEFAULT_MEDIA_CACHE) -> None:
        self.cache_dir = cache_dir
        self.cache_dir.mkdir(parents=True, exist_ok=True)
        self._mem: dict[str, bytes] = {}

    def get_jpeg(self, key: str, width: int, height: int, quality: int = 86) -> bytes:
        cached = self._mem.get(key)
        if cached is not None:
            return cached
        path = self.cache_dir / f"{key}.jpg"
        if path.is_file():
            data = path.read_bytes()
            self._mem[key] = data
            return data
        seed = int(hashlib.blake2b(key.encode("utf-8"), digest_size=4).hexdigest(), 16)
        data = _render_high_entropy_image(width, height, seed=seed, fmt="JPEG", quality=quality)
        tmp = path.with_suffix(".jpg.tmp")
        tmp.write_bytes(data)
        tmp.replace(path)
        self._mem[key] = data
        return data

    def get_png(self, key: str, width: int, height: int) -> bytes:
        cached = self._mem.get(key)
        if cached is not None:
            return cached
        path = self.cache_dir / f"{key}.png"
        if path.is_file():
            data = path.read_bytes()
            self._mem[key] = data
            return data
        seed = int(hashlib.blake2b(key.encode("utf-8"), digest_size=4).hexdigest(), 16)
        data = _render_high_entropy_image(width, height, seed=seed, fmt="PNG")
        tmp = path.with_suffix(".png.tmp")
        tmp.write_bytes(data)
        tmp.replace(path)
        self._mem[key] = data
        return data

    def get_ugoira_zip(self, frame_count: int = 60, size: int = 500) -> bytes:
        key = f"ugoira_{frame_count}f_{size}x{size}"
        cached = self._mem.get(key)
        if cached is not None:
            return cached
        path = self.cache_dir / f"{key}.zip"
        if path.is_file():
            data = path.read_bytes()
            self._mem[key] = data
            return data
        # Generate 15 distinct high-entropy frames and cycle smoothly across 60 frames
        # (real ugoira ZIPs are stored uncompressed with 60 individual JPEG entries).
        unique_frames = [
            _render_high_entropy_jpeg(size, size, seed=7700 + i, quality=80)
            for i in range(15)
        ]
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, mode="w", compression=zipfile.ZIP_STORED) as zf:
            for idx in range(frame_count):
                zf.writestr(f"{idx:06d}.jpg", unique_frames[idx % len(unique_frames)])
        data = buf.getvalue()
        tmp = path.with_suffix(".zip.tmp")
        tmp.write_bytes(data)
        tmp.replace(path)
        self._mem[key] = data
        return data

    def prewarm(self) -> dict[str, int]:
        """Pre-generate the realistic multi-resolution texture pool before live perf runs."""
        total_bytes = 0
        # 60 distinct high-entropy feed JPEGs (540..1200px incl. tall comics)
        for idx in range(_FEED_JPEG_COUNT):
            w, h, _tag = _FEED_ASPECT_SPECS[idx % len(_FEED_ASPECT_SPECS)]
            total_bytes += len(self.get_jpeg(f"feed_{idx:02d}_{w}x{h}", w, h, quality=84))
        # 24 distinct detail JPEGs (1200x1800..1800x2600)
        for i in range(_DETAIL_JPEG_COUNT):
            dw, dh = _DETAIL_SPECS[i % len(_DETAIL_SPECS)]
            total_bytes += len(self.get_jpeg(f"large_{i:02d}_{dw}x{dh}", dw, dh, quality=88))
        # 8 distinct full-resolution originals (3000x4200..4000x3000)
        for i in range(_ORIGINAL_JPEG_COUNT):
            ow, oh = _ORIGINAL_SPECS[i % len(_ORIGINAL_SPECS)]
            total_bytes += len(self.get_jpeg(f"orig_{i:02d}_{ow}x{oh}", ow, oh, quality=88))
        # 4 real PNG artworks (slow PNG decode path)
        for i in range(_PNG_COUNT):
            pw, ph = _PNG_SPECS[i % len(_PNG_SPECS)]
            total_bytes += len(self.get_png(f"feed_png_{i:02d}_{pw}x{ph}", pw, ph))
        # Avatars, profile banners, & comment stamps
        for i in range(_AVATAR_COUNT):
            total_bytes += len(self.get_jpeg(f"avatar_{i:02d}_170x170", 170, 170, quality=85))
        for i in range(_BANNER_COUNT):
            total_bytes += len(self.get_jpeg(f"banner_{i:02d}_1200x400", 1200, 400, quality=84))
        for i in range(_STAMP_COUNT):
            total_bytes += len(self.get_jpeg(f"stamp_{i:02d}_160x160", 160, 160, quality=84))
        # 1 real 60-frame 500x500 ugoira zip
        ugoira = self.get_ugoira_zip(frame_count=60, size=500)
        total_bytes += len(ugoira)
        return {
            "media_files": (
                _FEED_JPEG_COUNT
                + _DETAIL_JPEG_COUNT
                + _ORIGINAL_JPEG_COUNT
                + _PNG_COUNT
                + _AVATAR_COUNT
                + _BANNER_COUNT
                + _STAMP_COUNT
                + 1
            ),
            "feed_jpegs": _FEED_JPEG_COUNT,
            "detail_jpegs": _DETAIL_JPEG_COUNT,
            "original_jpegs": _ORIGINAL_JPEG_COUNT,
            "png_files": _PNG_COUNT,
            "total_bytes": total_bytes,
        }


def _build_long_novel_body(novel_id: int, title: str) -> str:
    paragraphs: list[str] = []
    chapter_titles = [
        "第一章・霧の軌道港",
        "第二章・消えた信号灯",
        "第三章・白磁の書庫と残響",
        "第四章・境界線の観測記録",
        "第五章・雨音と旧市街の電信柱",
        "第六章・翡翠色の回廊を越えて",
        "第七章・夜明け前の最終便",
        "第八章・星図の余白に記された名前",
    ]
    sample_blocks = [
        "午前三時のホームには湿った潮風と微かなオゾンの匂いが漂っていた。[[rb:軌道>きどう]]エレベーターの支柱が低い唸りを上げるたび、ガラス越しに滲む蛍光灯の帯がわずかに揺れる。ポケットの端末を開くと、未読の通信ログが二十七件も溜まっていた。",
        "「本当にこの時間帯に出発するんですか？」と彼女は少し困ったように笑い、鞄から古い紙の地図を取り出した。角が擦り切れた地図の上には、赤鉛筆でいくつもの小さな印と注釈が書き込まれており、まるで誰かの長い旅の軌跡をそのまま閉じ込めたようだった。",
        "穿过拱形石桥后，远处的铁塔在细雨中只剩下一道淡灰色的剪影。旧城区路灯的暖黄光线倒映在积水里，随着脚步踩过碎成一片细密的金箔。空气里混着烤栗子、湿润苔藓与旧书纸张的味道，让人一时分不清究竟身在哪个季节。",
        "The telemetry console blinked softly in amber and cyan as the wind picked up outside the observatory dome. Every frame of the horizon sweep carried tiny atmospheric distortions—ghosts of distant harbour lights refracted across forty kilometres of cold mist.",
        "手帖の余白には、漢字と仮名と数字が入り混じった走り書きがびっしりと並んでいた。「観測点B-14、湿度87%、視程1.2km、異常なし✨」。ところどころに小さなスケッチまで添えられていて、書いた本人の几帳面さと少しのユーモアが伝わってくる。",
    ]
    for c_idx, ch in enumerate(chapter_titles):
        paragraphs.append(f"[chapter:{ch}]")
        if c_idx % 2 == 0:
            paragraphs.append(f"[uploadedimage:{(c_idx % 4) + 1}]")
        for p_idx in range(18):
            base = sample_blocks[(c_idx + p_idx + novel_id) % len(sample_blocks)]
            paragraphs.append(f"{base}（記録番号 #{novel_id}-{c_idx + 1}-{p_idx + 1:02d}）")
        if c_idx < len(chapter_titles) - 1:
            paragraphs.append("[newpage]")
    return "\n\n".join(paragraphs)


def _user_obj(uid: int, name: str, account: str, *, followed: bool = False) -> dict[str, Any]:
    return {
        "id": uid,
        "name": name,
        "account": account,
        "profile_image_urls": {
            "medium": f"https://s.pximg.net/user-profile/avatar_{uid}.jpg",
        },
        "is_followed": followed,
    }


@dataclass
class StressPixivState:
    """Real-scale Pixiv API + high-entropy media fixture backend."""

    media: MediaDiskCache = field(default_factory=MediaDiskCache)
    illust_count: int = 240
    page_size: int = 30
    authors: list[dict[str, Any]] = field(default_factory=list)
    illusts: list[dict[str, Any]] = field(default_factory=list)
    novels: list[dict[str, Any]] = field(default_factory=list)
    comments: list[dict[str, Any]] = field(default_factory=list)
    muted_tags: list[dict[str, str]] = field(default_factory=list)
    muted_users: list[dict[str, Any]] = field(default_factory=list)
    ai_show: bool = True
    restricted_mode: bool = False
    _comment_seq: int = 80000
    _dev_user: dict[str, Any] = field(
        default_factory=lambda: _user_obj(900001, "Parfait Dev", "parfait_dev")
    )

    def __post_init__(self) -> None:
        self.media.prewarm()
        self.authors = [
            _user_obj(910001 + i, name, acct, followed=(i % 3 == 0))
            for i, (name, acct) in enumerate(_GENERATED_AUTHORS)
        ]
        series_ref = {"id": 8801, "title": "極彩色スケッチ集・完全版"}
        self.illusts = []
        for idx in range(self.illust_count):
            iid = 900001 + idx
            author = self.authors[idx % len(self.authors)]
            w, h, _kind = _FEED_ASPECT_SPECS[idx % len(_FEED_ASPECT_SPECS)]
            is_png_work = (idx >= 6 and idx % 15 == 6)
            ext = "png" if is_png_work else "jpg"
            # Guarantee key specialized works near the top so CUJs hit them reliably:
            # 900001: crisp single illust, 900002: 30-page manga, 900003: 60-frame ugoira,
            # 900004: extreme tall comic, 900005: muted work (for blur mode stress),
            # 900006..: rich realistic mix across 240 works incl. real PNG artworks.
            if idx == 1:
                work_type, page_count, w, h = "manga", 30, 900, 1280
            elif idx == 2:
                work_type, page_count, w, h = "ugoira", 1, 500, 500
            elif idx == 3:
                work_type, page_count, w, h = "illust", 1, 600, 2100
            elif is_png_work:
                work_type, page_count = "illust", 1
                w, h = _PNG_SPECS[(idx // 15) % _PNG_COUNT]
            else:
                if idx % 17 == 2:
                    work_type, page_count, w, h = "ugoira", 1, 500, 500
                elif idx % 7 == 1:
                    work_type, page_count = "manga", 6 + (idx % 12)
                else:
                    work_type = "illust"
                    page_count = 1 if (idx % 4 != 0) else (2 + (idx % 5))

            tags: list[dict[str, Any]] = []
            for t_off in range(10):
                t_name, t_tr = _GENERATED_TAGS[(idx * 5 + t_off) % len(_GENERATED_TAGS)]
                tags.append({"name": t_name, "translated_name": t_tr})
            if idx == 4 or (idx > 8 and idx % 10 == 4):
                tags.append({"name": "muted_stress_tag", "translated_name": "屏蔽测试标签"})

            title = _GENERATED_TITLES[idx]
            img_urls = {
                "square_medium": f"https://i.pximg.net/c/360x360_70/img-master/img/{iid}_p0.{ext}",
                "medium": f"https://i.pximg.net/c/540x540_70/img-master/img/{iid}_p0.{ext}",
                "large": f"https://i.pximg.net/img-master/img/{iid}_p0.{ext}",
            }
            if page_count == 1:
                meta_single: dict[str, Any] = {
                    "original_image_url": f"https://i.pximg.net/img-original/img/{iid}_p0.{ext}"
                }
                meta_pages: list[dict[str, Any]] = []
            else:
                meta_single = {}
                meta_pages = [
                    {
                        "image_urls": {
                            "square_medium": f"https://i.pximg.net/c/360x360_70/img-master/img/{iid}_p{p}.{ext}",
                            "medium": f"https://i.pximg.net/c/540x540_70/img-master/img/{iid}_p{p}.{ext}",
                            "large": f"https://i.pximg.net/img-master/img/{iid}_p{p}.{ext}",
                            "original": f"https://i.pximg.net/img-original/img/{iid}_p{p}.{ext}",
                        },
                        "width": w,
                        "height": h,
                    }
                    for p in range(page_count)
                ]

            self.illusts.append({
                "id": iid,
                "title": title,
                "type": work_type,
                "image_urls": img_urls,
                "caption": (
                    f"{title}<br />制作ツール：Clip Studio Paint / Blender。"
                    "高密度テクスチャと長文キャプションの折り返し・展開負荷を検証するための説明文です。"
                    "感想やブックマークありがとうございます！✨🎨<br />"
                    "https://www.pixiv.net/artworks/900001"
                ),
                "restrict": 0,
                "user": author,
                "tags": tags,
                "tools": ["Clip Studio Paint", "Photoshop"],
                "create_date": f"2026-12-{(idx % 20) + 1:02d}T{(idx % 24):02d}:15:00+09:00",
                "page_count": page_count,
                "width": w,
                "height": h,
                "sanity_level": 2,
                "x_restrict": 0,
                "series": series_ref if idx % 12 == 0 else None,
                "meta_single_page": meta_single,
                "meta_pages": meta_pages,
                "total_view": 4500 + (idx * 317) % 90000,
                "total_bookmarks": 320 + (idx * 73) % 12000,
                "is_bookmarked": (idx % 9 == 0),
                "visible": True,
                "is_muted": False,
                "illust_ai_type": 2 if (idx % 19 == 0) else 1,
            })

        novel_series = {"id": 6601, "title": "鏡越しの信号・長編連作"}
        self.novels = []
        for n_idx in range(12):
            nid = 800001 + n_idx
            author = self.authors[n_idx % len(self.authors)]
            title = f"霧の軌道港と白磁の書庫 第{n_idx + 1}話 ✨"
            body = _build_long_novel_body(nid, title)
            self.novels.append({
                "id": nid,
                "title": title,
                "caption": f"長編小説パフォーマンステスト #{nid}（約{len(body)}文字・ルビ/挿絵/改ページ含む）",
                "restrict": 0,
                "x_restrict": 0,
                "is_original": True,
                "image_urls": {
                    "square_medium": f"https://i.pximg.net/novel-cover/{nid}_sq.jpg",
                    "medium": f"https://i.pximg.net/novel-cover/{nid}_m.jpg",
                    "large": f"https://i.pximg.net/novel-cover/{nid}_l.jpg",
                },
                "create_date": "2026-12-10T09:30:00+09:00",
                "tags": [
                    {"name": "オリジナル", "translated_name": "原创", "added_by_uploaded_user": True},
                    {"name": "SF", "translated_name": "科幻", "added_by_uploaded_user": True},
                    {"name": "長編", "translated_name": "长篇", "added_by_uploaded_user": False},
                ],
                "page_count": 8,
                "text_length": len(body),
                "user": author,
                "series": novel_series,
                "is_bookmarked": (n_idx % 3 == 0),
                "total_bookmarks": 240 + n_idx * 17,
                "total_view": 3800 + n_idx * 190,
                "total_comments": 45,
                "visible": True,
                "is_muted": False,
                "is_mypixiv_only": False,
                "is_x_restricted": False,
                "novel_ai_type": 1,
                "content": body,
            })

        self.comments = [
            {
                "id": 70001 + i,
                "comment": _GENERATED_COMMENTS[i],
                "date": f"2026-12-15T{(i % 24):02d}:{(i % 60):02d}:00+09:00",
                "user": self.authors[i % len(self.authors)],
                "has_replies": (i % 5 == 0),
                "parent_comment_id": None,
                "stamp": None,
            }
            for i in range(200)
        ] + [
            {
                "id": 70201 + i,
                "comment": "",
                "date": f"2026-12-15T{(i % 24):02d}:{(i % 60):02d}:00+09:00",
                "user": self.authors[(i * 3) % len(self.authors)],
                "has_replies": False,
                "parent_comment_id": None,
                "stamp": {
                    "stamp_id": 301 + (i % _STAMP_COUNT),
                    "stamp_url": f"https://s.pximg.net/common/images/stamp/generated-stamps/{301 + (i % _STAMP_COUNT)}_s.jpg",
                },
            }
            for i in range(50)
        ]

        self.muted_tags = [{"tag": "muted_stress_tag"}] + [
            {"tag": f"perf_muted_tag_{i:03d}"} for i in range(149)
        ]
        self.muted_users = [
            {
                "user": _user_obj(990000 + i, f"Muted Author {i}", f"muted_u_{i}"),
                "is_access_blocking_user": False,
            }
            for i in range(50)
        ]

    def _find_illust(self, illust_id: int) -> dict[str, Any] | None:
        idx = illust_id - 900001
        if 0 <= idx < len(self.illusts) and self.illusts[idx]["id"] == illust_id:
            return self.illusts[idx]
        for item in self.illusts:
            if item["id"] == illust_id:
                return item
        return None

    def _find_novel(self, novel_id: int) -> dict[str, Any]:
        for item in self.novels:
            if item["id"] == novel_id:
                return item
        return self.novels[0]

    def _find_author(self, user_id: int) -> dict[str, Any]:
        for author in self.authors:
            if author["id"] == user_id:
                return author
        if user_id == 900001:
            return self._dev_user
        return _user_obj(user_id, f"User {user_id}", f"user_{user_id}")

    @staticmethod
    def _next_url_for(
        path: str,
        params: dict[str, list[str]],
        offset: int,
        total: int,
        page_size: int,
    ) -> str | None:
        if offset + page_size >= total:
            return None
        merged = {k: v[-1] for k, v in params.items() if v}
        merged["offset"] = str(offset + page_size)
        return f"https://app-api.pixiv.net{path}?{urllib.parse.urlencode(merged)}"

    def _serve_media(self, path: str) -> tuple[int, str, bytes]:
        if path.endswith(".zip"):
            return 200, "application/zip", self.media.get_ugoira_zip(frame_count=60, size=500)
        h = int(hashlib.blake2b(path.encode("utf-8"), digest_size=4).hexdigest(), 16)
        if path.endswith(".png"):
            idx = h % _PNG_COUNT
            pw, ph = _PNG_SPECS[idx]
            return 200, "image/png", self.media.get_png(f"feed_png_{idx:02d}_{pw}x{ph}", pw, ph)
        if "stamp" in path:
            return 200, "image/jpeg", self.media.get_jpeg(f"stamp_{h % _STAMP_COUNT:02d}_160x160", 160, 160, 84)
        if "avatar" in path or "user-profile" in path:
            return 200, "image/jpeg", self.media.get_jpeg(f"avatar_{h % _AVATAR_COUNT:02d}_170x170", 170, 170, 85)
        if "banner" in path or "background" in path:
            return 200, "image/jpeg", self.media.get_jpeg(f"banner_{h % _BANNER_COUNT:02d}_1200x400", 1200, 400, 84)
        if "/img-original/" in path:
            i = h % _ORIGINAL_JPEG_COUNT
            ow, oh = _ORIGINAL_SPECS[i % len(_ORIGINAL_SPECS)]
            return 200, "image/jpeg", self.media.get_jpeg(f"orig_{i:02d}_{ow}x{oh}", ow, oh, 88)
        if "/c/540x540" in path or "/c/360x360" in path or "/novel-cover/" in path:
            stem = path.rsplit("/", 1)[-1].split("_")[0]
            raw_idx = (int(stem) - 900001) if stem.isdigit() else h
            idx = raw_idx % _FEED_JPEG_COUNT
            w, h_px, _ = _FEED_ASPECT_SPECS[idx % len(_FEED_ASPECT_SPECS)]
            return 200, "image/jpeg", self.media.get_jpeg(f"feed_{idx:02d}_{w}x{h_px}", w, h_px, 84)
        # Detail large image (24 distinct high-res assets)
        i = h % _DETAIL_JPEG_COUNT
        dw, dh = _DETAIL_SPECS[i % len(_DETAIL_SPECS)]
        return 200, "image/jpeg", self.media.get_jpeg(f"large_{i:02d}_{dw}x{dh}", dw, dh, 88)

    def handle_request(
        self,
        method: str,
        target_host: str,
        path: str,
        query: str,
        body: bytes,
    ) -> tuple[int, str, bytes]:
        params = urllib.parse.parse_qs(query, keep_blank_values=True)
        form = urllib.parse.parse_qs(body.decode("utf-8", errors="replace")) if method == "POST" else {}

        if target_host in ("i.pximg.net", "s.pximg.net") or path.endswith((".png", ".jpg", ".jpeg", ".zip")):
            return self._serve_media(path)

        if target_host == "www.pixivision.net" or path.startswith(("/a/", "/en/a/", "/zh/a/")):
            html_doc = (
                "<!doctype html><html><head><title>Spotlight</title></head><body><article>"
                "<h1 class='am__title'>黄昏の港湾都市・特集</h1>"
                "<p class='am__description'>高精細イラスト特集ページ。</p>"
                "<div class='am__body'>"
                + "".join(
                    f"<p><a href='https://www.pixiv.net/artworks/{900001 + i}'>Artwork #{i + 1}</a></p>"
                    f"<img src='https://i.pximg.net/img-master/img/{900001 + i}_p0.jpg' />"
                    for i in range(6)
                )
                + "</div></article></body></html>"
            )
            return 200, "text/html; charset=utf-8", html_doc.encode("utf-8")

        if path == "/auth/token":
            return self._json(200, {
                "access_token": "dev-loopback-access",
                "expires_in": 3600,
                "token_type": "bearer",
                "scope": "",
                "refresh_token": "dev-loopback-refresh",
                "user": {
                    "id": "900001",
                    "name": "Parfait Dev",
                    "account": "parfait_dev",
                    "mail_address": "dev@example.invalid",
                    "is_premium": True,
                    "profile_image_urls": {
                        "px_16x16": "https://s.pximg.net/user-profile/avatar_900001.jpg",
                        "px_50x50": "https://s.pximg.net/user-profile/avatar_900001.jpg",
                        "px_170x170": "https://s.pximg.net/user-profile/avatar_900001.jpg",
                    },
                },
            })

        if path == "/v1/illust/prime":
            return self._json(200, {"illusts": []})

        if path in (
            "/v1/illust/recommended",
            "/v1/illust/ranking",
            "/v2/illust/follow",
            "/v1/illust/new",
            "/v2/illust/mypixiv",
            "/v2/illust/related",
            "/v1/user/illusts",
            "/v1/user/bookmarks/illust",
            "/v1/search/illust",
            "/v1/search/popular-preview/illust",
        ):
            offset = int((params.get("offset") or ["0"])[0] or "0")
            items = self.illusts
            word = (params.get("word") or [""])[0].strip().lower()
            if word:
                filtered = [
                    it for it in items
                    if word in str(it["title"]).lower()
                    or any(word in str(t["name"]).lower() for t in it["tags"])
                ]
                items = filtered or items
            if path == "/v1/user/illusts":
                uid = int((params.get("user_id") or ["0"])[0] or "0")
                if uid:
                    by_user = [it for it in items if it["user"]["id"] == uid]
                    if by_user:
                        items = by_user * 4  # Ensure multi-page profile scrolling
            page = items[offset : offset + self.page_size]
            next_url = self._next_url_for(path, params, offset, len(items), self.page_size)
            extra = {"ranking_illusts": self.illusts[:6]} if path == "/v1/illust/recommended" else {}
            return self._json(200, {"illusts": page, "next_url": next_url, **extra})

        if path == "/v1/illust/detail":
            iid = int((params.get("illust_id") or ["900001"])[0])
            illust = self._find_illust(iid)
            if illust is None:
                return self._json(404, {"error": {"user_message": "Artwork not found"}})
            return self._json(200, {"illust": illust})

        if path.startswith("/ajax/illust/") and path.endswith("/pages"):
            parts = [p for p in path.split("/") if p]
            iid = int(parts[2]) if len(parts) >= 4 and parts[2].isdigit() else 900001
            illust = self._find_illust(iid)
            if illust is None:
                return self._json(404, {"error": True, "message": "Not found", "body": []})
            count = int(illust["page_count"])
            w, h = int(illust["width"]), int(illust["height"])
            pages = [
                {
                    "width": w,
                    "height": h,
                    "urls": {"original": f"https://i.pximg.net/img-original/img/{iid}_p{idx}.jpg"},
                }
                for idx in range(count)
            ]
            return self._json(200, {"error": False, "message": "", "body": pages})

        if path == "/v1/ugoira/metadata":
            iid = int((params.get("illust_id") or ["900003"])[0])
            return self._json(200, {
                "ugoira_metadata": {
                    "zip_urls": {
                        "medium": f"https://i.pximg.net/img-zip-ugoira/img/{iid}_ugoira600x600.zip",
                    },
                    "frames": [
                        {"file": f"{i:06d}.jpg", "delay": 66}
                        for i in range(60)
                    ],
                },
            })

        if path == "/v1/illust/series":
            series_works = [i for i in self.illusts if i.get("series")][:20]
            return self._json(200, {
                "illust_series_detail": {
                    "id": 8801,
                    "title": "極彩色スケッチ集・完全版",
                    "caption": "連載イラスト集。",
                    "user": self.authors[0],
                    "series_work_count": len(series_works),
                    "watchlist_added": False,
                    "is_concluded": False,
                },
                "illust_series_first_illust": series_works[0],
                "illust_series_latest_illust": series_works[-1],
                "illusts": series_works,
                "next_url": None,
            })

        if path == "/v1/illust-series/illust":
            series_works = [i for i in self.illusts if i.get("series")][:20]
            return self._json(200, {
                "illust_series_detail": {
                    "id": 8801,
                    "title": "極彩色スケッチ集・完全版",
                    "user": self.authors[0],
                    "series_work_count": len(series_works),
                },
                "illust_series_context": {
                    "series_id": 8801,
                    "content_order": 1,
                    "prev": None,
                    "next": series_works[1] if len(series_works) > 1 else None,
                },
            })

        if path == "/v1/user/illust-series":
            return self._json(200, {
                "illust_series_details": [
                    {
                        "id": 8801,
                        "title": "極彩色スケッチ集・完全版",
                        "user": self.authors[0],
                        "series_work_count": 20,
                    },
                ],
                "next_url": None,
            })

        if path in (
            "/v1/novel/recommended",
            "/v1/novel/ranking",
            "/v1/novel/follow",
            "/v1/novel/new",
            "/v1/novel/mypixiv",
            "/v1/user/novels",
            "/v1/user/bookmarks/novel",
            "/v1/search/novel",
            "/v1/search/popular-preview/novel",
        ):
            return self._json(200, {"novels": self.novels, "next_url": None})

        if path == "/v2/novel/detail":
            nid = int((params.get("novel_id") or ["800001"])[0])
            return self._json(200, {"novel": self._find_novel(nid)})

        if path == "/webview/v2/novel":
            nid = int((params.get("id") or ["800001"])[0])
            novel = self._find_novel(nid)
            bootstrap = json.dumps({
                "novel": {
                    "id": str(novel["id"]),
                    "title": novel["title"],
                    "text": novel["content"],
                    "images": {
                        str(k): {
                            "urls": {
                                "1200x1200": f"https://i.pximg.net/img-master/img/{nid}_uploaded_{k}.jpg",
                            },
                        }
                        for k in range(1, 5)
                    },
                    "illusts": {},
                    "seriesNavigation": {},
                    "marker": {"page": 1},
                }
            }, ensure_ascii=False)
            html_doc = (
                "<!doctype html><html><head><title>Novel</title></head><body>"
                f"<script>Object.defineProperty(window, 'pixiv', {{ value: {bootstrap} }});</script>"
                "</body></html>"
            )
            return 200, "text/html; charset=utf-8", html_doc.encode("utf-8")

        if path == "/v2/novel/series":
            return self._json(200, {
                "novel_series_detail": {
                    "id": 6601,
                    "title": "鏡越しの信号・長編連作",
                    "caption": "長編小説シリーズ。",
                    "is_original": True,
                    "is_concluded": False,
                    "content_count": len(self.novels),
                    "total_character_count": sum(len(str(n["content"])) for n in self.novels),
                    "user": self.authors[0],
                    "watchlist_added": False,
                },
                "novel_series_first_novel": self.novels[0],
                "novel_series_latest_novel": self.novels[-1],
                "novels": self.novels,
                "next_url": None,
            })

        if path == "/v2/novel/markers":
            return self._json(200, {
                "marked_novels": [
                    {"novel": n, "novel_marker": {"page": 1}}
                    for n in self.novels[:5]
                ],
                "next_url": None,
            })

        if path == "/v1/user/detail":
            uid = int((params.get("user_id") or ["910001"])[0])
            author = self._find_author(uid)
            return self._json(200, {
                "user": author,
                "profile": {
                    "webpage": "https://example.invalid/portfolio",
                    "twitter_url": None,
                    "pawoo_url": None,
                    "background_image_url": f"https://s.pximg.net/background/banner_{uid}.jpg",
                    "total_follow_users": 128,
                    "total_mypixiv_users": 4,
                    "total_illusts": 64,
                    "total_manga": 18,
                    "total_novels": 12,
                    "total_illust_bookmarks_public": 420,
                    "total_illust_series": 2,
                    "total_novel_series": 1,
                },
            })

        if path in (
            "/v1/user/recommended",
            "/v1/user/following",
            "/v1/user/follower",
            "/v1/user/mypixiv",
            "/v1/search/user",
        ):
            previews = [
                {
                    "user": author,
                    "illusts": self.illusts[(i * 3) : (i * 3) + 3],
                    "novels": [],
                    "is_muted": False,
                }
                for i, author in enumerate(self.authors)
            ]
            return self._json(200, {"user_previews": previews, "next_url": None})

        if path == "/v1/user/follow/detail":
            uid = int((params.get("user_id") or ["910001"])[0])
            author = self._find_author(uid)
            return self._json(200, {
                "follow_detail": {
                    "is_followed": bool(author.get("is_followed", False)),
                    "restrict": "public",
                },
            })

        if path in ("/v1/user/follow/add", "/v1/user/follow/delete") and method == "POST":
            uid = int((form.get("user_id") or ["0"])[0])
            self._find_author(uid)["is_followed"] = path.endswith("/add")
            return self._json(200, {})

        if path in ("/v2/illust/bookmark/detail", "/v2/novel/bookmark/detail"):
            return self._json(200, {
                "bookmark_detail": {
                    "is_bookmarked": False,
                    "restrict": "public",
                    "tags": [
                        {"name": t[0], "is_registered": (i < 2)}
                        for i, t in enumerate(_TAG_POOL[:8])
                    ],
                },
            })

        if path in ("/v1/user/bookmark-tags/illust", "/v1/user/bookmark-tags/novel"):
            return self._json(200, {
                "bookmark_tags": [{"name": t[0], "count": 20 - i} for i, t in enumerate(_TAG_POOL[:12])],
                "next_url": None,
            })

        if path in (
            "/v2/illust/bookmark/add",
            "/v1/illust/bookmark/delete",
            "/v2/novel/bookmark/add",
            "/v1/novel/bookmark/delete",
        ) and method == "POST":
            if "illust_id" in form:
                item = self._find_illust(int(form["illust_id"][0]))
                if item is not None:
                    item["is_bookmarked"] = path.endswith("/add")
            return self._json(200, {})

        if path == "/v2/search/autocomplete":
            word = (params.get("word") or ["風景"])[0]
            return self._json(200, {
                "tags": [
                    {"name": word, "translated_name": "匹配标签"},
                    {"name": f"{word}_背景", "translated_name": "背景扩展"},
                    {"name": f"{word}_オリジナル", "translated_name": "原创"},
                    {"name": f"{word}_漫画", "translated_name": "漫画"},
                    {"name": f"{word}_うごイラ", "translated_name": "动图"},
                ],
            })

        if path in ("/v1/trending-tags/illust", "/v1/trending-tags/novel"):
            return self._json(200, {
                "trend_tags": [
                    {
                        "tag": _TAG_POOL[i % len(_TAG_POOL)][0],
                        "translated_name": _TAG_POOL[i % len(_TAG_POOL)][1],
                        "illust": self.illusts[i],
                    }
                    for i in range(18)
                ],
            })

        if path == "/v1/spotlight/articles":
            return self._json(200, {
                "spotlight_articles": [
                    {
                        "id": 4401 + i,
                        "title": f"{_TITLE_POOL[i % len(_TITLE_POOL)]} 特集",
                        "pure_title": f"特集 #{i + 1}",
                        "category": "spotlight",
                        "article_url": f"https://www.pixivision.net/en/a/{4401 + i}",
                        "thumbnail": f"https://i.pximg.net/c/540x540_70/img-master/img/{900001 + i}_p0.jpg",
                        "publish_date": "2026-12-15T00:00:00+09:00",
                        "subcategory_label": "Illustration",
                    }
                    for i in range(15)
                ],
                "next_url": None,
            })

        if path in ("/v3/illust/comments", "/v3/novel/comments"):
            offset = int((params.get("offset") or ["0"])[0] or "0")
            page = self.comments[offset : offset + 30]
            next_url = self._next_url_for(path, params, offset, len(self.comments), 30)
            return self._json(200, {
                "total_comments": len(self.comments),
                "comments": page,
                "next_url": next_url,
            })

        if path in ("/v2/illust/comment/replies", "/v2/novel/comment/replies"):
            return self._json(200, {"comments": self.comments[:6], "next_url": None})

        if path in ("/v1/illust/comment/add", "/v1/novel/comment/add") and method == "POST":
            self._comment_seq += 1
            return self._json(200, {
                "comment": {
                    "id": self._comment_seq,
                    "comment": (form.get("comment") or [""])[0],
                    "date": "2026-12-20T12:00:00+09:00",
                    "user": self._dev_user,
                    "has_replies": False,
                    "parent_comment_id": None,
                    "stamp": None,
                },
            })

        if path == "/v1/watchlist/manga":
            return self._json(200, {"series": [], "next_url": None})
        if path == "/v1/watchlist/novel":
            return self._json(200, {"series": [], "next_url": None})

        if path == "/v1/mute/list":
            return self._json(200, {
                "muted_tags": self.muted_tags,
                "muted_users": self.muted_users,
                "mute_limit_count": 500,
            })

        if path == "/v1/user/ai-show-settings":
            return self._json(200, {"show_ai": self.ai_show})
        if path == "/v1/user/restricted-mode-settings":
            return self._json(200, {"is_restricted_mode_enabled": self.restricted_mode})
        if method == "POST":
            return self._json(200, {})
        return self._json(404, {"error": {"message": f"unknown stress loopback path: {path}"}})

    @staticmethod
    def _json(status: int, obj: object) -> tuple[int, str, bytes]:
        return status, "application/json; charset=utf-8", json.dumps(obj, ensure_ascii=False).encode("utf-8")
