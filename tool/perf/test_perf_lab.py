#!/usr/bin/env python3
"""Unit tests for Tier 3 structural budgets and CLI options in run_perf_lab.py."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

PERF_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(PERF_DIR))

import run_perf_lab  # noqa: E402


def _make_clean_cuj(
    name: str,
    *,
    resting_opacity: int = 0,
    save_layer: int = 0,
    bulk_atlas: int = 0,
    create_glyph_atlas: int = 0,
    dyn_offscreen: int = 0,
    elements_start: int = 1000,
    elements_end: int = 1010,
    peak_cache_bytes: int = 32 * 1024 * 1024,
) -> dict:
    return {
        "cuj": name,
        "layers": {
            "peak": {"opacity": 0, "backdrop": 0, "shaderMask": 0, "clipPath": 0},
            "dynamicOffscreenFrames": dyn_offscreen,
        },
        "restingLayers": {"opacity": resting_opacity},
        "engineMetrics": {
            "saveLayer": {"count": save_layer, "totalMs": 0.0, "p95Ms": 0.0, "maxMs": 0.0},
            "bulkUpdateAtlasBitmap": {"count": bulk_atlas, "totalMs": 0.0, "p95Ms": 0.0, "maxMs": 0.0},
            "createGlyphAtlas": {"count": create_glyph_atlas, "totalMs": 0.0, "p95Ms": 0.0, "maxMs": 0.0},
        },
        "memory": {
            "elementsStart": elements_start,
            "elementsEnd": elements_end,
            "peakImageCacheBytes": peak_cache_bytes,
            "peakImageCacheMb": round(peak_cache_bytes / (1024 * 1024), 2),
        },
    }


class StructuralBudgetsTest(unittest.TestCase):
    def setUp(self) -> None:
        self.budgets = run_perf_lab.load_structural_budgets(run_perf_lab.DEFAULT_BUDGETS_PATH)

    def test_budgets_json_schema_is_valid_and_excludes_gpu_wall_clock(self) -> None:
        self.assertTrue(run_perf_lab.DEFAULT_BUDGETS_PATH.is_file())
        raw = json.loads(run_perf_lab.DEFAULT_BUDGETS_PATH.read_text(encoding="utf-8"))
        self.assertIsInstance(raw, dict)
        self.assertIn("defaults", raw)
        self.assertIn("cujs", raw)
        self.assertIsInstance(raw["defaults"], dict)
        self.assertIsInstance(raw["cujs"], dict)
        self.assertIsInstance(raw.get("impeller_only"), list)
        self.assertEqual(
            set(raw["impeller_only"]),
            {"max_bulk_update_atlas_bitmap", "max_create_glyph_atlas"},
        )
        defaults = raw["defaults"]
        for required in (
            "max_resting_opacity_layers",
            "max_save_layer_events",
            "max_bulk_update_atlas_bitmap",
            "max_create_glyph_atlas",
            "max_dynamic_offscreen_frames",
            "max_element_leak",
            "max_peak_image_cache_mb",
        ):
            self.assertIn(required, defaults)
            val = defaults[required]
            self.assertIsInstance(val, (int, float))
            self.assertNotIsInstance(val, bool)
            self.assertGreaterEqual(val, 0)
        for cuj_name, cfg in raw["cujs"].items():
            self.assertIsInstance(cuj_name, str)
            self.assertIsInstance(cfg, dict)
            for k, v in cfg.items():
                if k == "note":
                    self.assertIsInstance(v, str)
                    continue
                self.assertIn(k, defaults, f"unknown override key {k!r} in {cuj_name}")
                self.assertIsInstance(v, (int, float))
                self.assertNotIsInstance(v, bool)
                self.assertGreaterEqual(v, 0)
        self.assertEqual(defaults["max_resting_opacity_layers"], 0)
        self.assertEqual(defaults["max_bulk_update_atlas_bitmap"], 0)
        self.assertEqual(raw["cujs"]["cuj_18_cold_tab_sweep"]["max_save_layer_events"], 0)
        all_keys = set(defaults.keys())
        for cfg in raw["cujs"].values():
            all_keys.update(cfg.keys())
        for key in all_keys:
            self.assertNotIn("raster", key.lower())
            self.assertNotIn("queuepresent", key.lower())

    def test_passes_clean_android_report(self) -> None:
        report = {
            "label": "clean",
            "renderer": "impeller-android",
            "cujs": [
                _make_clean_cuj("cuj_07_branch_and_tab_rapid_switch", save_layer=1, create_glyph_atlas=2),
                _make_clean_cuj("cuj_17_cjk_atlas_and_savelayer_burst", save_layer=3, create_glyph_atlas=6),
                _make_clean_cuj("cuj_18_cold_tab_sweep", save_layer=0, create_glyph_atlas=3, elements_end=3500),
            ],
        }
        self.assertEqual(run_perf_lab.evaluate_structural_budgets(report, self.budgets), [])

    def test_fails_empty_report(self) -> None:
        failures = run_perf_lab.evaluate_structural_budgets({"renderer": "impeller-android", "cujs": []}, self.budgets)
        self.assertEqual(len(failures), 1)
        self.assertIn("0 CUJs", failures[0])

    def test_fails_on_resting_opacity(self) -> None:
        report = {
            "renderer": "impeller-android",
            "cujs": [_make_clean_cuj("cuj_07_branch_and_tab_rapid_switch", resting_opacity=1)],
        }
        failures = run_perf_lab.evaluate_structural_budgets(report, self.budgets)
        self.assertTrue(any("resting_opacity_layers=1" in f for f in failures), failures)

    def test_fails_on_save_layer(self) -> None:
        report = {
            "renderer": "impeller-android",
            "cujs": [_make_clean_cuj("cuj_18_cold_tab_sweep", save_layer=1)],
        }
        failures = run_perf_lab.evaluate_structural_budgets(report, self.budgets)
        self.assertTrue(any("saveLayer=1" in f for f in failures), failures)

    def test_fails_on_bulk_update_atlas_bitmap(self) -> None:
        report = {
            "renderer": "impeller-android",
            "cujs": [_make_clean_cuj("cuj_18_cold_tab_sweep", bulk_atlas=2)],
        }
        failures = run_perf_lab.evaluate_structural_budgets(report, self.budgets)
        self.assertTrue(any("BulkUpdateAtlasBitmap=2" in f for f in failures), failures)

    def test_fails_on_dynamic_offscreen_frames(self) -> None:
        limit = self.budgets["defaults"]["max_dynamic_offscreen_frames"]
        report = {
            "renderer": "impeller-android",
            "cujs": [_make_clean_cuj("cuj_18_cold_tab_sweep", dyn_offscreen=limit + 1)],
        }
        failures = run_perf_lab.evaluate_structural_budgets(report, self.budgets)
        self.assertTrue(any("dynamicOffscreenFrames=" in f for f in failures), failures)

    def test_fails_on_create_glyph_atlas(self) -> None:
        report = {
            "renderer": "impeller-android",
            "cujs": [_make_clean_cuj("cuj_17_cjk_atlas_and_savelayer_burst", create_glyph_atlas=12)],
        }
        failures = run_perf_lab.evaluate_structural_budgets(report, self.budgets)
        self.assertTrue(any("CreateGlyphAtlas=12" in f for f in failures), failures)

    def test_fails_on_element_leak(self) -> None:
        report = {
            "renderer": "impeller-android",
            "cujs": [_make_clean_cuj("cuj_07_branch_and_tab_rapid_switch", elements_start=1000, elements_end=1150)],
        }
        failures = run_perf_lab.evaluate_structural_budgets(report, self.budgets)
        self.assertTrue(any("elementLeak=150" in f for f in failures), failures)

    def test_fails_on_peak_image_cache_bytes(self) -> None:
        report = {
            "renderer": "impeller-android",
            "cujs": [_make_clean_cuj("cuj_18_cold_tab_sweep", peak_cache_bytes=165 * 1024 * 1024)],
        }
        failures = run_perf_lab.evaluate_structural_budgets(report, self.budgets)
        self.assertTrue(any("peakImageCacheMb=165.00" in f for f in failures), failures)

    def test_skia_linux_skips_impeller_only_but_enforces_cross_renderer_budgets(self) -> None:
        clean_linux = {
            "renderer": "skia-linux",
            "cujs": [
                _make_clean_cuj(
                    "cuj_18_cold_tab_sweep",
                    bulk_atlas=99,
                    create_glyph_atlas=99,
                ),
            ],
        }
        self.assertEqual(run_perf_lab.evaluate_structural_budgets(clean_linux, self.budgets), [])

        bad_linux = {
            "renderer": "skia-linux",
            "cujs": [
                _make_clean_cuj(
                    "cuj_07_branch_and_tab_rapid_switch",
                    resting_opacity=2,
                    save_layer=5,
                    bulk_atlas=99,
                    create_glyph_atlas=99,
                    elements_start=500,
                    elements_end=700,
                    peak_cache_bytes=200 * 1024 * 1024,
                ),
            ],
        }
        failures = run_perf_lab.evaluate_structural_budgets(bad_linux, self.budgets)
        joined = "\n".join(failures)
        self.assertIn("resting_opacity_layers=2", joined)
        self.assertIn("saveLayer=5", joined)
        self.assertIn("elementLeak=200", joined)
        self.assertIn("peakImageCacheMb=200.00", joined)
        self.assertNotIn("BulkUpdateAtlasBitmap", joined)
        self.assertNotIn("CreateGlyphAtlas", joined)

    def test_resting_opacity_falls_back_to_resting_layer_owners(self) -> None:
        cuj = _make_clean_cuj("cuj_18_cold_tab_sweep")
        del cuj["restingLayers"]
        cuj["restingLayerOwners"] = {"owners": [{"kind": "OpacityLayer"}, {"kind": "ClipPathLayer"}]}
        failures = run_perf_lab.evaluate_structural_budgets({"renderer": "skia-linux", "cujs": [cuj]}, self.budgets)
        self.assertTrue(any("resting_opacity_layers=1" in f for f in failures), failures)

    def test_analyze_cuj_result_reports_peak_image_cache_and_live_count(self) -> None:
        summary = run_perf_lab.analyze_cuj_result(
            {
                "cuj": "cuj_18_cold_tab_sweep",
                "durationMs": 1000.0,
                "frames": [],
                "peakImageCacheBytes": 90 * 1024 * 1024,
                "peakLiveImageCount": 42,
                "startEnv": {"imageCacheBytes": 10 * 1024 * 1024, "liveImages": 5, "elements": 100},
                "endEnv": {"imageCacheBytes": 20 * 1024 * 1024, "liveImages": 8, "elements": 120},
            },
            k_cpu=1.0,
            platform="linux",
        )
        self.assertEqual(summary["memory"]["peakImageCacheBytes"], 90 * 1024 * 1024)
        self.assertEqual(summary["memory"]["peakImageCacheMb"], 90.0)
        self.assertEqual(summary["memory"]["peakLiveImageCount"], 42)
        self.assertIn("Linux desktop Skia", summary["rasterMs"]["note"])


class CliArgsTest(unittest.TestCase):
    def test_cli_flags_parse_defaults_and_overrides(self) -> None:
        parser = run_perf_lab.build_arg_parser()

        args_default = parser.parse_args([])
        self.assertEqual(args_default.platform, "android")
        self.assertFalse(args_default.avd_4x_dpr)
        self.assertIsNone(args_default.assert_budgets)
        self.assertEqual(args_default.only, "all")

        args_linux = parser.parse_args(["--platform", "linux", "--only", "cuj18", "--assert-budgets"])
        self.assertEqual(args_linux.platform, "linux")
        self.assertEqual(args_linux.only, "cuj18")
        self.assertEqual(args_linux.assert_budgets, str(run_perf_lab.DEFAULT_BUDGETS_PATH))

        args_custom = parser.parse_args(["--avd-4x-dpr", "--assert-budgets", "/tmp/custom.json"])
        self.assertTrue(args_custom.avd_4x_dpr)
        self.assertEqual(args_custom.assert_budgets, "/tmp/custom.json")

    def test_avd_4x_dpr_rejected_on_linux(self) -> None:
        import contextlib
        import io

        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as ctx:
            run_perf_lab.main(["--platform", "linux", "--avd-4x-dpr"])
        self.assertEqual(ctx.exception.code, 2)

    def test_diagnose_with_assert_budgets_rejected(self) -> None:
        import contextlib
        import io

        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as ctx:
            run_perf_lab.main(["--diagnose", "--assert-budgets"])
        self.assertEqual(ctx.exception.code, 2)

    def test_resolve_linux_profile_bin_by_arch(self) -> None:
        self.assertEqual(
            run_perf_lab._resolve_linux_profile_bin("x86_64").parts[-5:],
            ("linux", "x64", "profile", "bundle", "parfait"),
        )
        self.assertEqual(
            run_perf_lab._resolve_linux_profile_bin("aarch64").parts[-5:],
            ("linux", "arm64", "profile", "bundle", "parfait"),
        )

    def test_wait_for_linux_client_fails_fast_with_log_tail(self) -> None:
        import tempfile
        from unittest import mock

        with tempfile.TemporaryDirectory() as td:
            log_path = Path(td) / "linux.log"
            log_path.write_text("missing libfoo.so\n", encoding="utf-8")
            fake_proc = mock.Mock()
            fake_proc.poll.return_value = 127
            fake_broker = mock.Mock()
            with self.assertRaises(RuntimeError) as ctx:
                run_perf_lab._wait_for_linux_client(fake_broker, fake_proc, log_path, timeout=5.0)
            self.assertIn("code=127", str(ctx.exception))
            self.assertIn("missing libfoo.so", str(ctx.exception))
            fake_broker.wait_for_client.assert_not_called()

    def test_run_cuj_prefers_view_layer_resting_layers(self) -> None:
        from unittest import mock

        fake_srv = mock.Mock()
        fake_srv.broker.send_command.side_effect = [
            {"ok": True, "startEnv": {"errorCount": 0}},  # perfStart
            {
                "ok": True,
                "cuj": "cuj_18_cold_tab_sweep",
                "durationMs": 100.0,
                "frames": [],
                "startEnv": {"elements": 100, "imageCacheBytes": 0},
                "endEnv": {"elements": 120, "imageCacheBytes": 0, "errorCount": 0},
            },  # perfStop
            {
                "owners": [],  # RenderObject.layer misses LayerHandle<OpacityLayer>
                "restingLayers": {"opacity": 2, "backdrop": 0, "total": 5},
            },  # dumpLayerOwners
        ]
        summary = run_perf_lab.run_cuj(
            fake_srv,
            "linux-perf_lab-1",
            None,
            "linux-local",
            "cuj_18_cold_tab_sweep",
            1.0,
            lambda: None,
            platform="linux",
        )
        self.assertEqual(summary["restingLayers"]["opacity"], 2)
        failures = run_perf_lab.evaluate_structural_budgets(
            {"renderer": "skia-linux", "cujs": [summary]},
            run_perf_lab.load_structural_budgets(run_perf_lab.DEFAULT_BUDGETS_PATH),
        )
        self.assertTrue(any("resting_opacity_layers=2" in f for f in failures), failures)

    def test_main_assert_budgets_exit_code(self) -> None:
        from unittest import mock

        clean_report = {
            "label": "unit",
            "renderer": "skia-linux",
            "cujs": [_make_clean_cuj("cuj_18_cold_tab_sweep")],
        }
        failing_report = {
            "label": "unit",
            "renderer": "skia-linux",
            "cujs": [_make_clean_cuj("cuj_18_cold_tab_sweep", save_layer=3)],
        }
        with mock.patch.object(run_perf_lab, "run_suite", return_value=clean_report):
            self.assertEqual(
                run_perf_lab.main(["--platform", "linux", "--only", "cuj18", "--assert-budgets"]),
                0,
            )
        with mock.patch.object(run_perf_lab, "run_suite", return_value=failing_report):
            self.assertEqual(
                run_perf_lab.main(["--platform", "linux", "--only", "cuj18", "--assert-budgets"]),
                1,
            )


if __name__ == "__main__":
    unittest.main()
