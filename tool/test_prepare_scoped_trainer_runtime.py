"""Scoped package generation tests. No Flutter tools or downloads required."""
import tempfile
import unittest
from pathlib import Path

from prepare_scoped_trainer_runtime import prepare_scoped_runtime


class ScopedRuntimeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="ugk-scoped-runtime-")
        self.addCleanup(temp.cleanup)
        self.sdk = Path(temp.name).resolve()
        self.source = self.sdk / "packages/ugk_trainer_runtime"
        self.out = self.sdk / "build/scoped/ugk_trainer_runtime"
        self.spec = self.source / "pubspec.yaml"
        self.source.mkdir(parents=True)
        upstream = Path(__file__).resolve().parents[1] / "packages/ugk_trainer_runtime"
        self.spec.write_bytes((upstream / "pubspec.yaml").read_bytes())
        self.files = [
            "lib/ugk_trainer_runtime.dart", "android/src/main/AndroidManifest.xml",
            "ios/ugk_trainer_runtime.podspec", "shaders/packed_alpha.frag",
            "assets/countdown/en.wav", "assets/countdown/zh.wav", "assets/silence.m4a",
            "assets/media_player/player.html", "assets/media_player/player.js",
            "assets/media_player/player.css", "assets/pose_hub_player/player.html",
            "assets/pose_hub_player/player.js",
        ]
        for rel in self.files + ["assets/catalog_voice_names/manifest.json",
                                 "assets/catalog_voice_names/zh/name.other.m4a"]:
            path = self.source / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(rel.encode() + b"\0\r\n")

    def test_only_common_resources_and_identical_runtime_code_are_emitted(self):
        original = self.spec.read_bytes()
        self.assertEqual(prepare_scoped_runtime(self.sdk, self.out), self.out)
        actual = {p.relative_to(self.out).as_posix() for p in self.out.rglob("*") if p.is_file()}
        self.assertEqual(actual, {*self.files, "pubspec.yaml"})
        for rel in self.files:
            self.assertEqual((self.out / rel).read_bytes(), (self.source / rel).read_bytes())
        projected = (self.out / "pubspec.yaml").read_bytes()
        self.assertEqual(projected, b"".join(
            line for line in original.splitlines(keepends=True)
            if b"assets/catalog_voice_names/" not in line
        ).replace(b"path: ../..", b"path: ../../.."))
        self.assertEqual(self.spec.read_bytes(), original)

    def test_reuse_never_overwrites_an_existing_tree(self):
        prepare_scoped_runtime(self.sdk, self.out)
        self.assertEqual(prepare_scoped_runtime(self.sdk, self.out), self.out)
        path = self.out / "assets/countdown/en.wav"
        path.write_bytes(b"keep this")
        with self.assertRaises(ValueError):
            prepare_scoped_runtime(self.sdk, self.out)
        self.assertEqual(path.read_bytes(), b"keep this")

    def test_undeclared_file_is_not_silently_bundled(self):
        (self.source / "assets/countdown/other.m4a").write_bytes(b"not shared")
        with self.assertRaises(ValueError):
            prepare_scoped_runtime(self.sdk, self.out)
        self.assertFalse(self.out.exists())

    def test_existing_output_with_an_extra_recording_is_refused(self):
        prepare_scoped_runtime(self.sdk, self.out)
        extra = self.out / "assets/countdown/other.m4a"
        extra.write_bytes(b"not shared")
        with self.assertRaises(ValueError):
            prepare_scoped_runtime(self.sdk, self.out)
        self.assertEqual(extra.read_bytes(), b"not shared")

    def test_invalid_or_expanded_asset_declarations_fail_before_writing(self):
        original = self.spec.read_bytes()
        for label, invalid in {
            "extra": original + b"    - assets/other/\n",
            "duplicate": original.replace(b"  assets:", b"  assets: [assets/other/]\n  assets:"),
            "expanded": original.replace(b"catalog_voice_names/en/", b"catalog_voice_names/"),
            "dependency": original.replace(b"path: ../..", b"path: ../elsewhere"),
        }.items():
            with self.subTest(label=label):
                self.spec.write_bytes(invalid)
                with self.assertRaises(ValueError):
                    prepare_scoped_runtime(self.sdk, self.out / label)
                self.assertFalse((self.out / label).exists())

    def test_output_must_be_a_new_package_inside_sdk_build(self):
        for out in (self.sdk / "build", self.sdk / "other", self.sdk / "build/../other"):
            with self.subTest(out=out), self.assertRaises(ValueError):
                prepare_scoped_runtime(self.sdk, out)
        self.assertFalse((self.sdk / "other").exists())


if __name__ == "__main__":
    unittest.main()
