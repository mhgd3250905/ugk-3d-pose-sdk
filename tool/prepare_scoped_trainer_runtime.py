"""Project the SDK runtime without any action-specific name recordings."""
import argparse
import os
from pathlib import Path


COMMON_RESOURCES = {
    "assets/silence.m4a",
    "assets/countdown/en.wav", "assets/countdown/zh.wav",
    "assets/media_player/player.html", "assets/media_player/player.js",
    "assets/media_player/player.css",
    "assets/pose_hub_player/player.html", "assets/pose_hub_player/player.js",
    "shaders/packed_alpha.frag",
}
_NAMES = (
    "    - assets/catalog_voice_names/manifest.json",
    "    - assets/catalog_voice_names/en/",
    "    - assets/catalog_voice_names/zh/",
)


def _pubspec(data: bytes, coach_path: str) -> bytes:
    # Match the reviewed declaration exactly. Never treat an unknown asset
    # directory as common, or silently discard a new SDK asset requirement.
    lines = data.decode("utf-8").splitlines(keepends=True)
    spec = [line.rstrip("\r\n") for line in lines]
    assets = ["  assets:", "    - assets/silence.m4a", "    - assets/media_player/",
              "    - assets/pose_hub_player/", *_NAMES, "    - assets/countdown/"]
    flutter = [
        "flutter:", "  shaders:", "    - shaders/packed_alpha.frag",
        "  plugin:", "    platforms:", "      android:",
        "        package: com.ugk.trainer", "        pluginClass: UgkTrainerPlugin",
        "      ios:", "        pluginClass: UgkTrainerPlugin", *assets,
    ]
    if (spec[:1] != ["name: ugk_trainer_runtime"] or spec.count("flutter:") != 1
            or spec[-len(flutter):] != flutter):
        raise ValueError("Unexpected runtime pubspec.yaml asset or shader declarations")
    if (spec.count("  ugk_coach:") != 1
            or spec[spec.index("  ugk_coach:") + 1] != "    path: ../.."):
        raise ValueError("Unexpected runtime ugk_coach dependency")
    path_line = spec.index("  ugk_coach:") + 1
    lines[path_line] = lines[path_line].replace("../..", coach_path)
    first = spec.index(_NAMES[0], len(spec) - len(assets))
    del lines[first:first + len(_NAMES)]
    return "".join(lines).encode()


def _files(root: Path, *, source: bool = False) -> dict[str, bytes]:
    files = {}
    for directory in (("lib", "android", "ios", "assets", "shaders") if source else (".",)):
        base = root / directory
        if not base.is_dir() or base.resolve() != base:
            raise ValueError(f"Missing or redirected package directory: {directory}")
        for path in base.rglob("*"):
            rel = path.relative_to(root).as_posix()
            if source and rel.startswith(("assets/catalog_voice_names/", "android/build/",
                                          "android/.gradle/")):
                continue
            if path.is_symlink() or path.resolve() != path:
                raise ValueError(f"Redirected package entry: {rel}")
            if path.is_file():
                files[rel] = path.read_bytes()
    return files


def prepare_scoped_runtime(sdk: Path, target: Path) -> Path:
    """Create or verify an identical local package under this SDK's build/."""
    sdk = sdk.resolve()
    target = target.absolute()
    build = sdk / "build"
    if (build not in target.parents or ".." in target.parts
            or build.resolve() != build or target.resolve() != target):
        raise ValueError("Expected a new package path inside the SDK build/ directory")
    source = sdk / "packages/ugk_trainer_runtime"
    files = _files(source, source=True)
    actual = {key for key in files if key.startswith(("assets/", "shaders/"))}
    if actual != COMMON_RESOURCES:
        raise ValueError(f"Unexpected or missing runtime resources: {sorted(actual ^ COMMON_RESOURCES)}")
    spec = source / "pubspec.yaml"
    if not spec.is_file() or spec.is_symlink():
        raise ValueError("Missing or redirected runtime pubspec.yaml")
    files["pubspec.yaml"] = _pubspec(spec.read_bytes(), Path(os.path.relpath(sdk, target)).as_posix())
    if target.exists():
        if _files(target) != files:
            raise ValueError(f"Refusing to overwrite different scoped runtime: {target}")
        return target

    target.mkdir(parents=True)
    for key, data in files.items():
        path = target / key
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("xb") as output:
            output.write(data)
    return target


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True, help="Package directory under SDK build/")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    try:
        print(prepare_scoped_runtime(root, root / args.out))
    except (OSError, ValueError) as error:
        parser.error(str(error))
