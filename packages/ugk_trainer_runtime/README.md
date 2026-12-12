# ugk_trainer_runtime

本包实现训练播放，提供 `SessionBuilder`、`SessionEngine`、`SessionResult`、语音、媒体、
训练 UI、`TrainerSlideRoute` 和 Android/iOS 插件。默认包包含 9 项公共资源和离线动作名。
r2-v46 的 491 个动作名使用 981 个音频文件（英文 491 个、中文 490 个）及一份清单。需要严格限定动作范围时，
请使用下方的[白名单包](#严格限制到指定动作)。动作目录、封面、视频和 action-kit 由宿主或兼容包提供。

依赖方向为 `ugk_trainer → ugk_trainer_runtime → ugk_coach`。旧包保留历史全量资源，
转导出这里的类型；同时导入新旧入口得到的是同一个类型、静态状态和插件，不需要转换 DTO。
`ugk_coach_ui` 引用 `ugk_coach` 的展示更新进度类型。对话模块见 [ugk_coach_chat](../ugk_coach_chat/README.md)。

## 接入

```yaml
dependencies:
  ugk_trainer_runtime:
    git:
      url: https://github.com/mhgd3250905/ugk-3d-pose-sdk.git
      path: packages/ugk_trainer_runtime
      ref: <审核后的完整提交 SHA>
```

```dart
import 'package:ugk_trainer_runtime/ugk_trainer_runtime.dart';
// 纯 Dart 的执行时间线、Result、节奏和语音调度：
// import 'package:ugk_trainer_runtime/engine.dart';
```

SDK 内部使用相对路径指向同一 Git 树的兄弟包；宿主仍固定完整 Git SHA，不跟踪可变分支。
若宿主还直接依赖 `ugk_coach`，应固定到同一 SDK 提交。

训练器的构造参数、生命周期、计时、语音和路由语义沿用旧包。`startGate`、
`chromeAnimation`、`beforeExitPop`、`onExitStarted` 无需重新实现。
入口详见[旧训练器接入文档](../ugk_trainer/README.md)。

示范视频的 HUD、宿主下载状态、`onTiming` 运行日志及当前动作优先队列见
[下载进度与提速接入说明](../../docs/media-progress-r1.md)。
`TrainerPlayer.showMediaDownloadIndicator` 默认 `true`；宿主自行下载时可提供
`mediaDownloadState`（`ValueListenable<CatalogMediaDownloadState>`）和 `onMediaDownloadRetry`，
自定义媒体视图还须绑定 `request.playbackHandle`：下载 ready 和当前视频首帧均到达后 HUD 才完成。
`TrainingActionMedia.prefetchWhenIdle` 默认 `false`，SDK 仅为播放器当前动作开启；
列表、详情和其它未播放预览不提前下载。`onTiming` 由宿主接入既有日志存储，SF 接入另单处理。

### iOS 透明示范视频

iOS 15.0 起提供与 Android 相同的 packed alpha 通道；要求 Flutter ≥3.44.0、
Dart ^3.12.0 和支持 `ImageFilter.shader` 的 Impeller（iOS 使用 Metal）。
SPM 与 CocoaPods 共用 `ios/ugk_trainer_runtime/Sources/ugk_trainer_runtime` 下的 Swift。
RGB 位于视频上半、alpha 位于下半；视频尺寸必须是 `width × 2*width`。

随包资源、已校验缓存文件和 HTTPS MP4 不需要新增 Info.plist 权限。HTTP 仍受宿主
现有 ATS 策略约束；插件不自动放宽网络限制。透明示范视频静音，不设置 AVAudioSession、不自行常亮。训练语音和系统媒体控制
沿用训练播放器的音频生命周期。
解码失败由训练页下载 HUD 的重试状态承接，不影响训练计时。

原生测试在 Flutter 宿主完成 `flutter pub get` 后运行（需要 Ruby `xcodeproj`，
CocoaPods 已包含此 gem）：

```bash
ruby tool/run_ios_packed_alpha_tests.rb /absolute/path/to/Flare/app <simulator-UDID>
```

测试临时把原生源文件加入宿主 `RunnerTests`，结束后恢复原 Xcode 工程文件；
测试生成自己的 H.264 视频，不打包动作素材。真机 Metal 方向、边缘、主题、语音及
前后台验收须另做，不能由模拟器或 widget 测试替代。见
[首次验证记录](../../docs/ios-packed-alpha-20261104/verification.md)；
新基线迁移、测试期望变更、App 接入及后台差距见
[r2 迁移记录](../../docs/ios-packed-alpha-r2-20261107/verification.md)。

### 训练系统控制

开启训练保活并启用语音或提示音时，Android 前台通知显示当前动作、组数、侧别和阶段进度。
分段计次显示整组目标。休息时保留刚完成的动作，并提示下一项。
通知、锁屏和耳机共用播放器的暂停、继续、上一项和下一项逻辑。
展开动作要点、填写不适反馈或确认退出时，播放器忽略系统按键，避免改变正在反馈的动作。
确认提前退出后立即释放播放控制与音频，保存结果仍由宿主完成。无引导的保活沿用普通通知。

### iOS 锁屏和控制中心

启用训练保活与引导音频时，训练播放器通过同一 `ugk_trainer/training_session` 通道
发布当前动作、阶段、封面及段落进度。系统播放、暂停、切换播放状态、前后跳转与
耳机媒体键进入训练播放器现有控制逻辑。训练结束或退出时清除媒体信息与命令，
语音输出在收尾提示播放完毕后停用音频会话。

系统要求 Now Playing 使用非混音音频会话，因此这类 iOS 训练可能暂停其他 App 的音频。
锁屏后持续播放依赖宿主已有的 `UIBackgroundModes` 中的 `audio`。

## 动作资源由宿主明确提供

runtime 没有默认动作库。`PoseHubActionLibrary.load()` 和 `PoseHubStandingImage`
保留的历史默认 URI 属于旧包兼容契约；runtime-only 宿主必须传自己的目录和海报。
动作资源缺失时返回原有加载错误，不补全库、不自动下载、不把空名单解释成全量。

### 严格限制到指定动作

仅在宿主清单里选 `voicePolicy: silent` 仍会打包默认 runtime 预置的 485 个动作名音频文件。
需要严格白名单的宿主应同时限制 SDK 包和宿主素材。请在固定到审核提交的 SDK 根目录执行

```powershell
python -X utf8 tool/prepare_scoped_trainer_runtime.py --out build/scoped/ugk_trainer_runtime
```

将宿主的 `ugk_trainer_runtime` 依赖改为指向输出目录的本地 `path`，同时检查依赖覆盖项。
使用期间保留 SDK 目录。若宿主直接依赖 `ugk_coach`，也要将其指向同一 SDK 根目录，
与生成包的相对依赖保持一致。不要同时依赖会带入完整目录的
`ugk_trainer`。生成器保留 Dart、Android、iOS 代码和公共资源，去掉离线动作名和清单。
输出必须位于 SDK 的 `build/` 下。相同内容可以复用，内容不同须选择新目录。

再用[白名单闭包生成工具](../../docs/trainer-assets-closure.md)投影宿主获批的动作清单，
将生成的资源放到宿主对应路径，在 pubspec 合并 `pubspec-assets.yaml` 的逐文件声明。
加载时使用投影后的目录、海报和 `DrillMedia` 路径。宿主还须单独限制远端下载和计划准入。

[最小构建模板](../../examples/trainer_runtime_minimal/README.md)以单动作 `s-butterfly`
演示这一流程。在 SDK 根目录运行
`python -X utf8 tool/verify_trainer_runtime_bundle.py --out build/g44`
即可依次核验默认、白名单和兼容三种 APK 的资产范围。脚本会自动生成白名单包。

## 公共资源与兼容键

`TrainerRuntimeAssets` 提供公共资源常量：`playerPrefix`、`poseHubPlayer`、`silence`、
`shader`。`resolveAsset(String key, {AssetBundle? bundle})` 只解析已知公共资源的旧键：

| 入口 | 兼容行为 |
| --- | --- |
| 依赖旧 `ugk_trainer` | 继续加载实际存在的 `packages/ugk_trainer/...` 字节；默认海报保留 |
| 仅依赖 runtime | 内部公共资源加载转到 `packages/ugk_trainer_runtime/...` |
| 动作专属或任意未知路径 | 不改写，不尝试全库兜底 |

旧公开常量值保持不变。为维持 rootBundle 兼容，旧包也保留少量公共文件原字节；
这不产生第二份 Dart/Kotlin 实现，也不会再注册一次插件。

公共资源共 9 项，包含上述 7 个历史兼容文件和 2 个倒计时文件。
中英文倒计时直接读取 `packages/ugk_trainer_runtime/assets/countdown/zh.wav`
和 `packages/ugk_trainer_runtime/assets/countdown/en.wav`，无需使用旧键解析。

历史拆包记录及当前打包验收方法分别见
[第 1 批交付记录](../../docs/trainer-runtime-split.md)及
[构建门禁](../../docs/runtime-split-build-gate.md)。
