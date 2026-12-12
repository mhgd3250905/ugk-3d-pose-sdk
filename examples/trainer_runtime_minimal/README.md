# Minimal Android asset gate for r2-v44

Run the gate from the SDK checkout with a new output directory under `build/`.
It generates three local Flutter hosts and builds arm64 release APKs with the
example signing configuration. It requires no emulator, device or App checkout.

```powershell
python -X utf8 tool/verify_trainer_runtime_bundle.py --out build/g44
```

For a staged run, choose a separate output directory. The local pack root must
contain `media/s-butterfly/r2-v23/` with the original MP4, cover and thumbnail.

```powershell
python -X utf8 tool/verify_trainer_runtime_bundle.py --out build/g44-local --media-root "F:\path\to\pack" --prepare-only
python -X utf8 tool/verify_trainer_runtime_bundle.py --out build/g44-local --resume
```

Without `--media-root`, preparation downloads those three files from the pinned
catalogue. Both paths verify SHA-256 and byte length. `--prepare-only` stops
before generating the closure or building APKs. Use `--resume` only for a run
created by this checkout. Start a fresh run if the source or pack changes.

## What the three packages include

The shared projection contains exactly one action, `s-butterfly`. It uses
`pose-hub-delivery@1`, `voicePolicy: silent` and `kitPolicy: none`. The policy
covers the host projection. Dependencies can add assets of their own.

| Variant | SDK assets in addition to the host projection |
| --- | --- |
| `scoped` | Nine common playback resources only. This is the strict single-action package. |
| `runtime` | The common resources plus 485 offline action-name clips and their manifest. |
| `legacy` | The default runtime, compatibility resources, bundled catalogues and standing images. |

The gate generates the scoped runtime automatically. For a separate host, run
`python -X utf8 tool/prepare_scoped_trainer_runtime.py --out build/scoped/ugk_trainer_runtime`
and point its `ugk_trainer_runtime` path dependency at the generated package.
Use the [scope generator](../../docs/trainer-assets-closure.md) to supply the host's
approved media and explicit asset list. Keep the checkout available for the
relative `ugk_coach` dependency. Adding the legacy package also adds its assets.

`main.dart.template` uses the shared player and the selected action's media.
`asset_probe_test.dart.template` reads the host bundle. The gate decodes each
APK's `AssetManifest.bin`, checks ZIP entries and closure hashes, and verifies
the native plugin and service registration. Read `summary.json` together with
the per-variant reports. These checks cover packaging. Playback quality and
phone behavior require separate testing.

See the [build gate](../../docs/runtime-split-build-gate.md) for prerequisites,
evidence and the historical R1 two-package comparison.
