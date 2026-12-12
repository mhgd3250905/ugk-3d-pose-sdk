# Runtime 拆包的 APK 构建门禁

> 本页保留 r2-v44 的 APK 实测。主线已切换到 r2-v46，本轮仅验证源码和资源，尚未重测 APK 体积与资源清单。

## r2-v44 的验收范围

**严格单动作包选 `scoped`。** 三个宿主都只声明 `s-butterfly`，但最终 APK 还会包含依赖包声明的资源。
`tool/verify_trainer_runtime_bundle.py` 使用同一份 Flutter 模板、媒体和编译参数，按下表构建三个 Android arm64 APK。

| 变体 | 直接依赖 | 应当包含的 SDK 资源 |
| --- | --- | --- |
| `runtime` | 默认 `ugk_trainer_runtime` | 9 项公共资源、485 个离线动作名音频文件及一份清单 |
| `scoped` | 自动生成的同名本地包 | 仅 9 项公共资源，排除动作名音频和清单 |
| `legacy` | `ugk_trainer` | 默认 runtime 的资源，另含兼容资源、完整目录、340 张站姿图和 `standing/index.json` |

公共资源为一条静音音轨、两套网页播放器的 5 个文件、一个 packed-alpha shader 和中英文倒计时各一条。
离线动作名按内容哈希存放，英文 243 个、中文 242 个，覆盖 243 个动作。它们是动作专属资源。
`voicePolicy: silent` 只约束宿主投影，无法排除依赖包自带的资源。

## 复现

从固定提交的 SDK 根目录运行。Windows 需要 Python 3.10 或更高版本、项目兼容的 Flutter、
Dart 和 JDK，已缓存的 Flutter 依赖，以及 `ANDROID_SDK_ROOT` 或 `ANDROID_HOME`
所指向的 Android SDK。清单检查使用 Build Tools 36.0.0 的 `aapt2.exe`。
脚本只使用 Python 标准库和仓库内工具。先运行工具测试，再选用一个新的构建目录。

```powershell
python -X utf8 -m unittest discover -s tool -p test_prepare_scoped_trainer_runtime.py -v
python -X utf8 -m unittest discover -s tool -p test_verify_trainer_runtime_bundle.py -v
python -X utf8 tool/verify_trainer_runtime_bundle.py --out build/g44
```

默认从目录记录的地址下载获批动作的原始视频、封面和缩略图。已有文件时，也可分两步运行。
将示例中的本地目录改为包含 `media/` 的包根目录，保留 `media/s-butterfly/r2-v23/` 下的原始相对路径。

```powershell
python -X utf8 tool/verify_trainer_runtime_bundle.py --out build/g44-local --media-root "F:\path\to\pack" --prepare-only
python -X utf8 tool/verify_trainer_runtime_bundle.py --out build/g44-local --resume
```

`--prepare-only` 只准备和校验原始输入，生成 `scope.json` 及 `source-provenance.json`。
`--resume` 只接受同一 checkout 创建且带所有权标记的目录。已存在的投影会与新生成的收据和
资产声明比较。源码、清单或媒体改变时请另选 `build/` 下的新目录。失败日志和重试日志分别编号。

每个宿主依次执行以下命令。Gradle 的 1,536 MiB 堆上限、768 MiB metaspace、1 个 worker、
2 个 JVM 逻辑处理器、串行垃圾回收、禁用常驻 daemon 和进程内 Kotlin 编译只配置在生成的宿主中。
一次性宿主另设 `kotlin.incremental=false`，避免跨盘的插件增量缓存写入失败。

```text
flutter pub get --offline
flutter test --no-pub --reporter expanded test/asset_probe_test.dart
flutter build apk --release --target-platform android-arm64 --no-pub
```

[最小宿主](../examples/trainer_runtime_minimal/README.md)沿用 Flutter 示例调试签名，
仅用于包内容验收。流程无需启动模拟器或连接真机。真机语音、视频解码、训练体验和商店签名须单独验证。

## 严格单动作投影

脚本根据兼容包 pubspec 中唯一的动作目录确定输入位置，并核对
`PoseHubActionLibrary.catalogSha256`、包版本、站姿图索引与 `s-butterfly` 的可训练状态。
本次历史测试的输入目录为 `packages/ugk_trainer/assets/pose_hub/app-pack-r2-v44/`。
所选动作复用 r2-v23 媒体，下载与本地读取均校验原始 SHA-256 和字节数。

| r2-v44 输入 | 字节 | SHA-256 |
| --- | ---: | --- |
| `catalog.json` | 7233960 | `aebb8ff664054fe9e0247d76cdb070ab7dcfa9866be0f8be6b1bb843284a8317` |
| `catalog/catalog.json` | 443197 | `54cbb5b6d96a69d0e22cfd87e61aa580a06e38515850961585d2fc51e57d4a94` |
| `standing/s-butterfly.webp` | 22266 | `9442a86f83d39e3ad12bb016bf701e754b45fbbaac7ec2d26383b8101be1b08d` |
| `s-butterfly.rgb-alpha.mp4` | 239876 | `07d2560d39a762e24389ab69c0f1571534555a9d84e0f5c00c4f4c9b636bbd8d` |
| `s-butterfly.cover.alpha.webp` | 20122 | `48d4623d671ccd8a5c28e5318c2c1ed0e14e1dd85353afa31985009674d1d3c6` |
| `s-butterfly.thumbnail.alpha.webp` | 5068 | `1bfd9f8c52dcc34b0d81fd888d32083d6fa370ffa8cf44635ab88212ba3813c5` |

宿主采用 `pose-hub-delivery@1`、`voicePolicy: silent` 和 `kitPolicy: none`。
[白名单工具](trainer-assets-closure.md)将两份目录投影到所选动作，连同站姿图及三份媒体，
形成 6 个文件。宿主按 `closure/pubspec-assets.yaml` 逐项声明。
本样例的授权只覆盖指定动作，其他 App 需要自己的获批清单。

门禁自动在输出目录的 `scoped-package/ugk_trainer_runtime/` 生成独立包。需要单独生成时运行

```powershell
python -X utf8 tool/prepare_scoped_trainer_runtime.py --out build/scoped/ugk_trainer_runtime
```

生成器保留运行时代码和公共资源，去掉三条动作名资源声明及对应文件，调整 `ugk_coach` 相对路径。
相同内容可以复用，拒绝覆盖不同输出。将宿主依赖及已有的 `dependency_overrides` 一同指向
生成包，保留同一份 SDK 目录。再添加宿主自己的获批素材，避免依赖树重新引入兼容包。
详见[白名单接入](../packages/ugk_trainer_runtime/README.md#严格限制到指定动作)。

## 判定与证据

- 宿主测试通过 `rootBundle` 读取资产并核对投影哈希，核实旧资源键的解析、两条倒计时及各变体的动作名清单范围。
- APK 审计解码实际的 `assets/flutter_assets/AssetManifest.bin`，同时检查 ZIP 文件和所有 variant 的目标。
  `assets/trainer/` 必须与 `closure/asset-closure.json` 的路径、字节数、SHA-256 一致。
  每个变体的 runtime 资源集合分别检查。编译后的 shader 可以不出现在普通资产清单中，仍须存在于 APK。
- `runtime` 与 `scoped` 禁止旧包资产并核查名单外动作 ID。`scoped` 还要排除按哈希命名的离线动作名。
  `runtime` 与 `legacy` 的动作名须匹配内置清单和可训练动作的语言、哈希及字节数。
  `legacy` 另核对完整站姿图 ID 集合、兼容包全部非 shader 资源的清单和原字节，以及编译后的 shader。
- 每个 APK 对应的依赖图和 Android 注册类须只有一份 Trainer 插件。
  用 `aapt2 dump xmltree` 核对前台训练服务只有一份。各变体构建前后还须核对 SDK 生产源码指纹。

以本次命令退出码、`summary.json` 的 `gatePassed` 和三个变体的 `*-metrics.json` 共同判断结果。
`scopedFileCount` 描述宿主投影。判断整包是否带入动作名还要看 `bundledNameFileCount`。
`*-asset-manifest.json`、`*-apk-files.json`、`*-asset-sha256.json` 和
`*-android-manifest.txt` 分别保留清单解码结果、ZIP 索引、资源哈希和原生声明。
`dependency-provenance/` 中的 `*.snapshot` 保存各宿主锁文件与配置原字节，`receipt.json` 记录校验信息。
`logs/` 保存命令及退出状态。

## 2026-12-12 实测结果

Flutter 3.47.8、Dart 3.13.7、JDK 17.0.21.1。使用相同的 Android arm64 release 参数和示例签名。三个宿主探针均通过。下表中的体积和 SHA 只代表这次构建，重建时签名和工具链可能影响结果。

| 变体 | APK 字节 | Flutter 资源解压字节 | 清单键数 | 动作名音频 | 兼容站姿图 | APK SHA-256 |
|---|---:|---:|---:|---:|---:|---|
| runtime | 23,692,578 | 7,828,850 | 503 | 485 | 0 | `4a3d9209229a053b0bf1623b3d76ee722ac5f5bcabee2ef7fb907e170a54b4b0` |
| scoped | 16,829,393 | 1,018,146 | 17 | 0 | 0 | `394ecaf94d17e88993bcaa55c7a804adf39518f1bf96434ef8c1965f6ec631d5` |
| legacy | 32,089,671 | 22,775,463 | 853 | 485 | 340 | `f70fb6b80f83d0ef1c1f11df47d6b3f8fa554e7eae1d72b152b92b6360fba1f3` |

三份 APK 逐项通过 6 个宿主文件共 310,962 字节的校验，均有 9 项公共资源。各有 1 次训练插件注册、1 份训练服务声明。兼容包另核对了 349 个原始资源的文件集合、清单及字节和编译后的着色器。三次构建前后的 SDK 生产源码指纹一致。

这里的 arm64 指 Flutter 构建目标。实际 `libapp.so`、`libflutter.so` 都只在 `arm64-v8a/` 中，依赖附带的 `libdartjni.so` 还提供了 `armeabi-v7a/` 与 `x86_64/` 文件。

本机第一次尝试在两个插件的 Kotlin 增量缓存关闭时失败。第二次 JVM 报原生内存分配失败。第三次在其他构建结束、内存恢复后，按上面的单 worker 限制串行完成。全程未操作设备。

## 历史记录 · 2026-11-01 的 R1 双包验收

以下是当时 `app-test-pack-r1` 和两种构建的原始记录。R1、R2、R3 在这段记录中指三轮试跑。
旧目录已移除，历史数字不能作为 r2-v44 的门禁结论。下列路径均相对于当时的工作树。

原始目录来自兼容包的 `assets/pose_hub/app-test-pack-r1`：

| 输入 | 字节 | SHA-256 |
| --- | ---: | --- |
| `catalog.json` | 2896158 | `75881cf91621c967f80732f0219f23e85b35e8bde5d1a51ee75dec5f7c5edd36` |
| `s-butterfly.rgb-alpha.mp4` | 855104 | `2df21e9aaf2dea5acfd16b4cb601563db909fdf0891aad80fef7037b4831418e` |
| `s-butterfly.cover.alpha.webp` | 27214 | `635d6606847d5d1efdae82e1ad07c12e556b414f317ee00c67f67ba2c4917b35` |
| `s-butterfly.thumbnail.alpha.webp` | 5432 | `8fa2db79be34b0c27d7c94c112f1b9f0166e74ba98b2f9ca31b4589c721b5949` |

三个媒体文件按原 catalog 的 `downloadUrl` 下载并按原 `sha256` / `bytes` 严格核验。
standing 图按本地原文件生成显式 manifest integrity receipt。未转码、重绘或用
占位素材替换。catalog / semantic 投影由同一白名单闭包工具生成；全部输出文件
及收据见 `closure/asset-closure.json`，显式 Flutter 资源列表见
`closure/pubspec-assets.yaml`。

### 当时的检查范围

检查的是 APK 内实际 `assets/flutter_assets/AssetManifest.bin`，用严格的
`StandardMessageCodec` 解码器解析；解码器有固定字节样本、扩展长度、对齐及
错误输入单测。不会用源码 pubspec、文件名搜索或旧 JSON manifest 替代它。

检查同时覆盖：

- 每个 manifest variant 指向实际 ZIP 文件；每个白名单文件在 manifest 和 APK 中
  都存在，内容 SHA-256 / 字节数与闭包收据一致，白名单目录没有额外文件。
- runtime-only 包不存在旧 `packages/ugk_trainer/` 资源；所有打包 JSON 的 action
  引用和所有资源路径均不出现库内名单外 ID。runtime 包资源只允许明确列出的公共项。
- legacy 比较包的动作 ID 集合必须与完整目录一致：219 张 standing 图，加两个
  standing 索引；全部 230 个历史非 shader 资源逐字节等于原文件，防止不完整旧包作对照。
- 实际宿主 bundle 可以加载白名单 catalog / semantic / 媒体；公共静音音轨和两个
  HTML 播放器可加载；旧 common key 在 runtime-only 中解析到新 key，在 legacy 中
  仍使用原 key。legacy 默认 standing 海报原 key 也可加载。
- `.flutter-plugins-dependencies` 和生成的 `GeneratedPluginRegistrant` 中 Trainer
  插件各一份；`aapt2 dump xmltree` 解析 APK 的 AndroidManifest，训练服务声明一份。

`runtime-asset-manifest.json` / `legacy-asset-manifest.json` 是实际二进制 manifest
解码结果；`*-apk-files.json` 是完整 ZIP 索引；`*-asset-sha256.json` 是实际资源
哈希；`dependency-provenance/` 保留两个依赖图、锁文件、Gradle 配置及哈希。
工具链版本、每条命令、退出码和耗时均有单独日志。最终 `summary.json` 只在两次
构建和全部检查通过后生成。

后续的依赖凭证统一按原字节保存成 `*.snapshot`，例如
`pubspec.yaml.snapshot`、`analysis_options.yaml.snapshot` 和
`.dart_tool/package_config.json.snapshot`，避免凭证副本被 Dart 当成另一份
可运行 package。每个归档的 `receipt.json` 列出 `originalPath`、`snapshotPath`、
`bytes`、`sha256` 及原宿主目录；原始路径可追溯，原始字节及换行不改动。若归档
目录已存在，重试使用编号新目录，不移动、删除或覆盖旧凭证。

R1/R2/R3 旧存档仍按当时的原样保留，其 pubspec 中的相对资产路径并不属于凭证
目录；失败试跑宿主的分析依赖也可能尚未齐备。它们不是可直接分析运行的项目副本。
这次只修正凭证输出格式，另加 3 条 Python 归档测试（与解码器共 11/11），没有
重新构建或改动既有 APK。源码最终门禁在同 SHA 的全新干净验证 worktree 中执行
四包完整 analyze，不增加排除规则，也不把存档的依赖/路径问题作为源码通过的证据。

### 当时的结果与边界

2026-11-01 正式 R3 运行完整退出码为 0；两个变体前后生产源码指纹一致：
`28ba19d4ecec29cf69a870b6ba337141b2418c298d7e284d625955572b81d67c`。

工具链为 Flutter 3.47.8（`737ba8f885dc774b53b442759999a312c9461e4e`）、
Dart 3.13.7、Android Studio JBR 17.0.11、Gradle 9.3.1、AGP 9.1.0、
Kotlin 2.4.0；两个 release 构建分别用时 113.4 / 105.2 秒。时间用于定位本次
构建，不作为性能对比。Python 解码器测试 8/8；两个真实宿主的 Flutter bundle
probe 各 1/1。全部资源/插件/服务断言通过，无剩余未通过项。

| 实际 APK 指标 | runtime-only | legacy 兼容入口 |
| --- | ---: | ---: |
| APK 字节 | 17176180 | 23805071 |
| Flutter assets ZIP 内未压缩字节 | 1394114 | 12721482 |
| Flutter assets ZIP 内压缩字节 | 1179901 | 7742822 |
| Flutter asset 文件 | 22 | 253 |
| 实际 manifest key | 15 | 246 |
| 唯一动作 ID | 1 | 219 |
| Trainer 插件注册 / 服务声明 | 1 / 1 | 1 / 1 |

runtime-only 少 **6628891 APK 字节**、**11327368 asset 字节**；白名单实际输出
6 文件、936898 字节，名单外动作资源及目录引用为 0。legacy 全部 230 个历史非
shader 资源原字节不变，219 张图和两个 standing 索引均在包内。公共资源清单包括
静音音轨、media-player HTML/JS/CSS、PoseHub HTML/JS 和 packed-alpha shader；
字体及 Flutter 生成的元数据不计作动作资源。

实际 APK SHA-256：

```text
runtime e791823812e4f475677011b54fa1c71fb64f785933d35c81fc6626073a45d793
legacy  55dc5b8f367dfeb1724b610d34ea2012cfc32ad6ba8da5c099a1f71efdfc0186
```

实际 `AssetManifest.bin` SHA-256：

```text
runtime 6198c677fb2154f09c8a71fc3a56f33246906bac2b98a10845b0885f6822cfbb
legacy  fa3de13efd2cc832a6bb00d945d2531add7f09c32bf404fa13dbd88a797aeea0
```

本 checkout 的完整收据及 APK 保留在
`build/runtime-split/gate-r3-20261101/`，主收据为 `summary.json`；闭包 proof SHA-256
为 `bd558ec6955d9c33cd56a42abef722757cd631a13e9045369c5c793a58e3ba86`。
R1/R2 也保留在同级目录，未删除或用新结果覆盖。

首次试跑的两个 release APK 均构建成功。初版审计把 standing 目录两个索引文件
也计入动作数，因 `221 != 219` 返回失败；保留该轮日志和产物，随后改为精确
动作 ID 集合校验，并增加全部 230 个历史非 shader 资源逐字节比较。没有通过
删除历史文件或放宽阈值绕过失败。正式结果使用新目录重新跑完整链路。

第二轮 runtime 构建及审计通过；legacy 构建中 JVM 报 native allocation 无法分配
192937984 字节，Gradle daemon 退出，`hs_err_pid6832.log` 保留在该宿主 Android
目录。这是工作站内存提交不足；后续仅按上面的示例宿主进程资源上限重跑，所有
测试、资源断言、构建版本和目标保持不变。
另外核对并停止了该已崩溃 Gradle PID 6832 遗留的两个 idle Kotlin daemon
（39004、77388）：父 PID 与 Kotlin main class 均匹配，CPU 采样增量为 0，父
daemon 的四个构建工作目录全部属于本门禁 R1/R2。只停止这两个精确 PID，未使用
全局 `--stop` 或按进程名批量终止；凭证见 R3 的 `owned-*-provenance.json` 与
`owned-daemon-retirement.json`。

本最小宿主明确没有启用命名语音或 action-kit；它验证静音播放资产闭包及公共资源。
命名语音、kit 的引用闭包由生成器的专门 fixture 测试覆盖，不能把这个静音 APK
描述成语音、kit、视频解码、真机性能或 App 页面验收。
