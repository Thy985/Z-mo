# ZCode Mobile

ZCode 手机端客户端，Flutter 工程，**当前只做 Android**（iOS 暂不实现）。

## 项目定位

- ZCode 是 AI 编程工作台；本仓库承载其手机端，目标是让开发者在手机上直接继续桌面端的 Agent 工作流。
- **Android 优先**：只生成并维护 `android/` 宿主工程，iOS 待后续用 `flutter create --platforms=ios .` 补齐。
- **P0 聚焦「本机运行 Agent」**：Agent 运行时跑在手机本地进程，而不是云端。因此 `lib/engine/` 先预留引擎桥接边界（进程拉起、端口发现、会话与事件流），UI 不直接依赖平台通道。

## 当前状态

M0 前三批（运行时安装、启动、L2 会话验证）已实现。

- **E1 运行时安装**：官方 `zcode-server-cli` 的 linux-arm64 运行时（Node 22.16.0 + `server-cli.js` / `server-core.js` + 生产依赖闭包）与 Ubuntu rootfs 打进 APK assets（Stored 不压缩），首启解压到 `filesDir/zcode-server/releases/<releaseId>`；三层校验（归档 sha256 → `releaseId=版本-target-sha12` → 目录树哈希），`current.json` 原子切换，只保留两份 release。
- **E2 启动与 L0 健康**：PRoot（`libproot.so` 从 `nativeLibraryDir` 执行）内跑 `node runtime/server-cli.js serve --prepare-credentials`，等到 `run/status.json` 报 `state=ready` 且端口有效；完整输出进 logcat（tag `ZmoEngine`）。
- **E4 Agent bundle 与 L2 RPC**：`apps/zcode-cli` 构建出的 `zcode.cjs`（含 `bundled-skills/dynamic-workflows`、`licenses/agent`）按官方 stage 约定进 `runtime/`，manifest `entrypoints.agent` 指向它、`m0.agentStaged=true`；Core 用随包 Node 自动拉起 `zcode.cjs app-server --stdio`。Dart 侧新增 `lib/engine/l2_rpc_client.dart`：直连 `ws://127.0.0.1:<port>/ws?token=`，实现 `helloConversationV4` → `initializeConversationV4` → `subscribeConversationV4` / `sendConversationCommandV4`（`createSession` / `sendText` / `stop`），并解析 `v4/conversation/frame`（`complete` 与 base64+crc32 的 `fragment`）。
- **E5 前台服务保活**：引擎生命周期改由 `EngineService`（`specialUse` 前台服务）托管，通知渠道 `IMPORTANCE_LOW` + 「停止引擎」按钮；`startForegroundService` 启动、`START_STICKY` 恢复、`stopWithTask=false` + 不响应 `onTaskRemoved`，因此切后台、锁屏、划掉最近任务都不会结束引擎。Activity 只绑定 `zmo/engine` 通道并从服务取状态，`start`/`stop` 都转给服务；控制器仍是进程内单例，重复调用幂等，不会拉起第二个 supervisor。Android 13+ 在 `MainActivity` 运行时申请 `POST_NOTIFICATIONS`。停止时 `EngineLauncher` 按 `/proc/<pid>/stat` 的 PPID 关系自底向上结束整棵进程树（SIGTERM → 兜底 SIGKILL/按 cmdline 清理），再用 TCP 探测确认端口真正释放；`EngineController` 用 `stopRequested` + `busy` 互斥，停止未完成时再次启动会排队，不会撞旧实例。
- **E6 工具链路收口**：引擎启动时用 `EnginePaths.ensureWorkspace` 建好默认工作区并写一份最小 `README.md`（不覆盖已有内容）；会话工作区改走官方远端序列 `project.readTree` → `saveProject` → `prepareSession` → `createSession(workspaceId=路径/identity)`，不再碰 host-only 的 `cwd` 字段；首页在 `not_installed` / `stopped` 状态补「启动引擎」按钮，停止后状态是 `stopped`（已安装、未运行）而不是 `not_installed`，不必冷启应用即可恢复；启动审计记录 guest 里 `bash/sh/ls/cat/echo` 的实际存在情况。
- **M1 首启引导与设备检查**：首启先看分发与数据说明（侧载 APK、数据在应用私有目录、卸载即删本机会话与工作区），再进设备检查。检查项：Android 版本（API 29+ 硬性）、CPU 架构（arm64-v8a 硬性）、可用存储（< 350 MB 失败、< 500 MB 警告并提示清理）、内存（< 2 GB 只警告）。通过后写原生完成标记，之后启动直接进首页；首页底部「设备检查」可随时回看并重新检查。检查逻辑由 Dart 判定（有单测），原生 `zmo/device` 只提供 `sdkInt / abis / availableBytes / totalMemBytes` 与 `isOnboarded / markOnboarded`。minSdk 保持 24，由首启门禁挡低版本系统。
- **M1 BYOK 模型配置**：首页「模型设置」可填 Base URL / API Key / 多模型 / 协议类型，先「测试连接」（`GET /models`，失败退化 chat），再「保存并生效」——Key 走 Android Keystore AES-GCM 加密，配置生成到 `<serverRoot>/.zcode/v2/provider_config.json` 并自动重启引擎等 ready。`/sdcard` 导入保留为兜底，应用内保存后以应用内为准。
- **M2 引擎生命周期（第一批）**：状态机统一为未准备 / 准备中 / 就绪 / 启动中 / 运行中 / 停止中 / 已停止 / 异常（旧 `not_installed`、`installing`、`ready` 仍映射到同一套枚举）；异常带稳定原因码与一句人话。启动只挑 `127.0.0.1` 随机端口并经 `ZMO_FORCE_PORT` 固定，Core 报 `EADDRINUSE` 时自动换端口，连续 3 次失败进入 `port_unavailable`。非用户停止的 proot supervisor 退出按 1s、3s 自动重启（最多 2 次），仍失败进入 `crash_restart_exhausted`；官方 Supervisor 内部的 Core 崩溃继续按其 1/2/4/8/16s 预算自愈，耗尽后报 `core_crash_loop`（不在应用层重复拉起，避免抢 data-root 锁）。前后台由 `MainActivity.onResume/onPause` 驱动：原生轮询官方 `run/status.json` 的 `runningTaskCount`（1s 粒度），有回合时保持 specialUse 前台服务与「ZCode 正在执行任务」通知（含停止入口）；无回合切后台满 5 分钟停引擎并清除通知。5 分钟计时已从 `EngineService` 移到进程级 `EngineIdleTimer`（`EngineController` 持有），`onDestroy` 不取消并会补一次计时；服务被系统回收时，前台或有回合先尝试重建服务，后台无回合不提前停引擎，继续由进程级计时在满 5 分钟停止（避免把「后台 5 分钟」缩短成更短）。应用被强停后重开只认 `current.json` 与 release 文件，状态回到「就绪 / 未准备」，不假设上次运行中。进程被 SIGKILL 时 Java 回调不可靠，无主 proot 依赖 `--kill-on-exit` 让 guest 随 proot 退出；无法保证双 fork 守护进程等极端场景。回合中断只标 `turnInterrupted` 提示重新发送，客户端不重放命令。救援模式、诊断导出、7 天日志留存、运行时增量准备/回滚不在本批。
- **首页**接真实生命周期状态：未准备 / 准备中 / 就绪 / 启动中 / 运行中（含端口与 releaseId）/ 停止中 / 已停止 / 异常（含原因码、一句人话与重试）；运行中可进入「会话验证（E4）」最小页面（输入框 + 消息流 + 协议日志）。

已验证：

| 命令 | 结果 |
|---|---|
| `flutter analyze` | 通过，0 issue |
| `flutter test` | 通过，116 个测试（设备检查/首启门禁、BYOK、账号登录 URL 解析/脱敏/提取顺序/状态机/启动即失败/CLI 错误透传与 3004·timeout 过期映射/重新获取授权链接（旧 flow 取消、新 URL、openBrowser）/flowId 旧事件隔离/canceled 与失败区分/失败清理进程树/5 分钟时效/备份恢复、后台登录不立即重启/回到前台补重启/前台立即重启/重启失败重试、已登录重新登录/取消仍已登录/旧 flow 终态隔离、账号展示口径（凭据存在/缺失/解析失败、账号默认优先于 BYOK、首页与模型卡一致）、引擎状态映射与 M2 新状态/原因码/中断标记/回前台自动启动与手动停止抑制） |
| `./gradlew :app:testDebugUnitTest` | 通过，55 个原生单测（proot env key 集合、引擎/登录 env 一致性、argv 形状与 `--kill-on-exit`、ZMO_FORCE_PORT 注入、授权 URL 实体还原与结构指纹、credentials v2 密文解密与 user_info 解析、provider_config 账号 Provider 判定、登录失败摘要筛选与脱敏、M2 状态机迁移与原因码、回环端口 3 次重试与端口冲突识别、崩溃重启 1s/3s 预算、前后台 5 分钟空闲策略、进程级计时在 service detach 后仍到点、服务缺失纠正（前台重建/后台无回合继续计时）、运行时落盘状态探测） |
| `dart format --output=none --set-exit-if-changed lib test` | 通过 |
| `flutter build apk --release --target-platform android-arm64` | 上一轮 M1 产物 `dist/zcode-m1-account-auth-r6-arm64-release.apk`（115,542,011 B，sha256 `8c45c7ca…c5ff4b`，minSdk 24 / targetSdk 36，releaseId `4.2.0-linux-arm64-ddbada1ae795`）；本轮 M2 未重新打包，需真机验证前补跑 |
| rootfs 可执行文件校验 | `tool/m0_assets.py --userland` 输出「补入 0 项」（base 已自带），并断言 `usr/bin/{bash,sh,env,ls,cat,echo,sed,grep,find,tar,mkdir,rm,cp,mv,ln,chmod,date,sleep}` 全在归档内；rootfs sha256 未变（29,050,592 B），设备上不会重复解压 |
| Manifest 校验（aapt2） | `FOREGROUND_SERVICE` / `FOREGROUND_SERVICE_SPECIAL_USE` / `POST_NOTIFICATIONS` 已声明；`EngineService` 为 `specialUse`(0x40000000)、`stopWithTask=false`、带 `PROPERTY_SPECIAL_USE_FGS_SUBTYPE` |
| APK 资产校验 | 两个 `.bin` 均为 Stored；运行时归档 sha256 与清单一致；按官方 `hashReleaseTree` 算法复算目录树哈希一致（`192600d4…`, 8745 文件） |
| L2 协议宿主替身验证 | 同一份 release + 同构 `current.json`（`runtime/node` 换成本机 x64 Node）跑 `serve` 到 ready 后，用官方 `@zcode/rpc` 序列化复刻手机端调用：`createSession accepted` → `subscribe snapshot` → `sendText` 收到 `row.appended` / `state.updated` 帧 → `stop accepted` |

未验证：真机安装、启动与 L2 回帧（构建环境无连接设备）。宿主替身使用不可达的假 API Key，只验证了会话创建与帧管道，`sendText` 后是引擎真实的重试/停止帧，没有模型输出。

### 模型凭据（BYOK）

本地模式没有内置账号，Agent 需要一份个人供应商配置：

- 读取位置：`<dataBaseDir>/.zcode/v2/provider_config.json`，手机上是
  `/data/data/com.zcode.mobile/files/zcode-server/.zcode/v2/provider_config.json`。
- 便捷入口：把同一份文件 push 到外部应用目录
  `/sdcard/Android/data/com.zcode.mobile/files/zmo-provider/provider_config.json`，下次启动引擎时会自动同步到上面的位置（内容相同则跳过，日志只记路径与字节数）。
- 最小内容（`apiKey` 换成自己的，`api.type` 支持 `openai-chat-completions` / `anthropic-messages`）：

```json
{
  "schemaVersion": 1,
  "config": {
    "providerConfigRules": {
      "providerRules": [{
        "providerId": "my-openai",
        "providerName": "My OpenAI",
        "config": {
          "group": "standard-personal",
          "personalModelIds": ["gpt-4o-mini"],
          "access": { "type": "api-key", "apiKey": "sk-..." },
          "api": { "type": "openai-chat-completions", "baseUrl": "https://api.openai.com/v1" }
        }
      }]
    },
    "modelConfigRules": { "providerModelRules": [], "manualProviderModelRules": [] },
    "defaultModelSelection": { "providerId": "my-openai", "modelId": "gpt-4o-mini" }
  }
}
```

未配置时 `createSession` 会被 Core 直接拒绝（「当前没有可用的模型供应商和模型」），L2 页面会显示这条 ACK 错误。

### 真机验证步骤

```bash
adb install -r dist/zcode-m1-byok-arm64-release.apk
# 首启：清除数据模拟首次安装（卸载重装同样可以）
adb shell pm clear com.zcode.mobile
# 可选：投递模型凭据（pm clear 之后，否则会被一起清掉）
adb shell mkdir -p /sdcard/Android/data/com.zcode.mobile/files/zmo-provider
adb push provider_config.json /sdcard/Android/data/com.zcode.mobile/files/zmo-provider/
adb logcat -c && adb logcat -s ZmoEngine
#   引导页应说明侧载分发 / 私有目录 / 卸载即删本机数据，只有一个「继续」
#   设备检查四项从「检查中」变为结果；存储 < 500MB 显示清理提示但仍可继续
#   拒绝场景：低版本或非 arm64 设备上对应项红色失败，「继续」禁用，改环境后「重新检查」可恢复
#   通过后进首页；再杀进程重开（不清数据）应直接进首页，不再拦
# 回看：首页底部「设备检查」→ 只读模式，只有「重新检查」，没有「继续」
# BYOK：首页「模型设置」
#   Base URL 填 https://developer.amd.com.cn/radeon/api/v1，协议保持 openai-chat-completions
#   模型 ID 依次「添加」Hy4.1-flash、Qwen3.8-Flash-Next（列表里可删）；API Key 在界面输入（默认遮蔽）
#   「测试连接」：显示阶段（GET /models 或 POST /chat/completions）+ HTTP 状态 + 耗时
#   「保存并生效」：自动 stop→start，状态回到「引擎运行中」；logcat 里能看到新的 [start] 审计
#   之后进「会话验证（E4）」建会话，发 `Read README.md and run echo ok.`，期望 Read/Bash 工具成功并带回正文
# 错误 Key：填入一个错误 Key 再「测试连接」，应提示 HTTP 401 / 鉴权失败；
#   同时确认 UI 与 logcat 都不出现该 Key 明文（provider_config.json 里的明文属引擎要求）
# 账号登录：设置页顶部「ZCode 账号」→ 登录 → 授权页应在浏览器打开（平板）→ 完成后自动返回
#   官方授权链接 5 分钟内有效；等待中的「重新获取授权链接」会取消旧 flow 并重新生成 URL，不会重开旧链接
#   adb logcat -s ZmoAuth 可看 CLI 的 stdout；登录失败时账号卡显示脱敏后的 CLI 最后一条 Error/timeout，
#   3004/timeout 统一提示「授权链接已过期（5 分钟），请重新获取」；完整 logcat 输出（已脱敏）用于定位
#   成功后应自动重启引擎并回到「引擎运行中」，首页模型行显示「账号：<邮箱> / <默认模型>」；登录取消/失败会恢复原 provider_config.json
#   后台完成授权（应用在后台、浏览器在前台）时不执行 stop→start：账号卡显示「登录成功（…），返回应用后自动重启引擎」，
#   旧引擎继续跑；回到应用（resumed）后自动重启并刷新账号/默认模型
#   重启失败（含 Android 12+ 后台 FGS 被拒）时账号卡显示原因和「重启引擎」按钮，引擎状态是「引擎已停止」而不是「引擎未准备」
# 之后照旧：停止→启动、建会话、发 `Read README.md and run echo ok`
# 打开应用 → 等首页显示「引擎运行中」→ 进入「会话验证（E4）」→ 创建会话 → 看到 snapshot 帧
# 保活验证：无回合时 Home/返回桌面/锁屏 30s 后回到应用，状态仍是「引擎运行中」；
#   有回合运行时（E4 页发消息）adb shell dumpsys activity services com.zcode.mobile 可看到 EngineService 为前台且有「ZCode 正在执行任务」通知
# 划掉最近任务后重新打开应用，应直接显示「引擎运行中」（进程未重启）；首页「停止引擎」按钮可真正结束引擎
#   （无任务时通知会清除，只有运行中回合才常驻「停止引擎」通知入口）
# 停止→启动：首页点「停止引擎」，状态回到「引擎已停止」后点「启动引擎」，
#   不用杀应用、不用冷启就能重新到「引擎运行中」；logcat 里应有新的 [start] 审计与 guestBins=5/5
# M2 状态机：adb shell am force-stop com.zcode.mobile 后重开，状态先「运行时已就绪」再「引擎启动中」→「引擎运行中」，
#   不会沿用上次的「运行中」；首页异常卡会显示原因码与人话
# M2 端口：adb shell run-as com.zcode.mobile cat files/zcode-server/run/status.json
#   期望 host 为 127.0.0.1、port 为随机高位端口；日志里有「分配本机端口 127.0.0.1:<port>」
# M2 后台：无回合时按 Home，满 5 分钟 logcat 应出现「进程级计时到点：应用在后台且无运行中回合」，
#   EngineService 停止、端口释放、通知消失；回到应用自动启动到「引擎运行中」
#   有回合时切后台，通知应变为「ZCode 正在执行任务」且带「停止引擎」按钮
# M2 服务回收兜底：无回合按 Home 后 adb shell am stopservice com.zcode.mobile/.engine.EngineService，
#   service 消失但进程级计时继续；满 5 分钟 logcat 应出现「进程级计时到点」并停引擎，端口释放
#   回到应用应自动启动并重建服务；引擎运行中、应用在前台时 am stopservice，
#   logcat 应出现「尝试重建服务」，dumpsys 仍能看到 EngineService
# M2 崩溃恢复：开发包用 run-as 结束 proot 子进程（或 adb shell kill -9 <pid>），
#   logcat 应出现 1s、3s 两次「自动重启」；两次仍失败后首页显示「引擎异常」+ crash_restart_exhausted
# M2 无主 proot：adb shell am force-stop com.zcode.mobile 后，ps 不应再看到该应用的 proot/node；
#   依赖 ProotSpec 的 --kill-on-exit；若厂商双 fork 守护进程绕过，需在系统层限制后台
# 建会话：协议日志应出现 projectId / 「会话工作区: …/.zcode/workspace/default」，createSession ACK 不再报
#   worktree.host-only-field；随后 subscribe 收到 snapshot 帧
# 工具链路：发送 `Read README.md and run echo ok`
#   期望 Read 命中默认工作区的 README.md（不再报 File does not exist），Bash 输出 ok 并带回正文
```

> **EMUI / HarmonyOS 限制**：在华为机型上从最近任务划掉应用会直接杀掉整个进程（含前台服务），
> 这是厂商策略，代码层无法绕过。建议在系统「应用启动管理」里把本应用设为手动管理并允许后台活动，
> 同时给最近任务加锁（下拉卡片点锁图标）、必要时在电池设置里关闭对本应用的省电优化；
> 未做白名单时，划卡后引擎需要重新安装/启动（状态会回到安装流程），属于预期行为。

### 首启引导与设备检查

- 门禁顺序：`OnboardingGate` 读原生完成标记 → 未完成先显示引导页 → 「继续」进入设备检查 → 硬性项全过后「继续」才写标记并进首页；桌面/测试没有原生通道时按「已完成」放行，不会卡在启动转圈（2s 超时同样放行）。
- 阈值与判定都在 `lib/features/onboarding/device_check.dart`（可单测）：API ≥ 29、abis 含 `arm64-v8a`、可用存储 ≥ 500 MB 通过（≥ 350 MB 仅警告并提示清理，< 350 MB 失败）、内存 ≥ 2 GB 通过（低于只警告）。
- 原生 `zmo/device`（`android/app/src/main/kotlin/com/zcode/mobile/DeviceCheck.kt`）：`facts` 返回 `Build.VERSION.SDK_INT` / `Build.SUPPORTED_ABIS` / `StatFs(filesDir).availableBytes` / `ActivityManager.MemoryInfo.totalMem`；`isOnboarded`、`markOnboarded` 用 SharedPreferences（`zmo_onboarding`）。
- 存储取的是应用私有目录所在分区（rootfs 与运行时都解压到这里），不用 `/data` 总量，避免给出过于乐观的结论。
- 清除数据即模拟首启：`adb shell pm clear com.zcode.mobile`。

### ZCode 账号登录

- 设置页顶部「ZCode 账号」卡：未登录 / 等待授权 / 已登录（账号名从 `credentials.json` 的 `user_info` 读，读不到显示「已登录」），登录与取消都在这里。
- 登录走的仍是官方实现：原生 `zmo/auth` 在 proot 里跑 `runtime/zcode.cjs login zai --no-browser`，stdout 回传给 Flutter 解析 `authorize_url`，再用 Custom Tabs / 系统浏览器打开；device flow 由 CLI 自己轮询，不做自研 OAuth。
- 运行时随包带 CLI 的内置 provider 配置 `runtime/provider/zcode-builtin.json`（官方源 `config/provider/zcode-builtin.json`）：CLI 的 `login`/`app-server` 按入口目录解析该文件，缺失会报「无法定位 CLI ZCode Built-in Provider Config」。staging 缺文件直接失败，复制后校验 sha256；`m0_assets.py` 还会解归档复核该文件存在且 sha256 与清单一致。
- 登录进程不经过 `/usr/bin/env`（rootfs 里没有它）：proot 内直接执行运行时 `node` 绝对路径 + `zcode.cjs login zai --no-browser`。proot 的环境与参数由 `ProotSpec` 统一构造，引擎与登录共用同一份（`PROOT_LOADER`/`PROOT_TMP_DIR`/`PROOT_L2S_DIR`/`PROOT_NO_SECCOMP`/`ANDROID_ROOT`/`ANDROID_DATA`、`-r rootfs`、`-w /`、`-b filesDir` 同路径 bind），启动时只打印 `[login] env=` 的 key 列表便于和引擎 `[start] env=` 对照。
- 授权链接的实体还原：官方 CLI 打印 URL 时不做 HTML 转义（`login-command.ts` 直接 `target.write`），但服务端返回的 `authorize_url` 可能带 `&amp;`，会让 chat.z.ai 报 422 `missing query.response_type`。打开浏览器前统一把 `&amp;`/`&#38;`/`&#x26;` 还原成 `&`（参数值不变），并打一条结构指纹日志 `[login] authorize-url params=… len=… amp=… ampEntity=… pct26=… redirect=…`（只有参数名与计数，没有参数值）。
- `redirect_uri` 形态只看 scheme/host 类型（回环 / http / 自定义 scheme），日志里不出现值；官方 CLI 的登录靠轮询完成，不监听本地回调端口，因此不需要深链。
- 等授权链接最多 60s：进程提前退出（如 CLI 起不来）或超时会立刻把账号卡切到失败并显示脱敏原因，不会停在「等待浏览器授权…」；「取消」结束登录进程、恢复登录前配置并回到未登录。
- 登录前把 `provider_config.json` 备份成同目录 `provider_config.json.zmo-backup`：失败/取消恢复（原来没有就删掉新文件），成功保留官方写入并提示默认模型已切换；BYOK 仍可切回。备份/恢复可重入。
- 成功后自动 stop→start 引擎并等 ready；应用不在前台时只记「待重启」并保留旧引擎，回到前台（resumed）后再补做重启并刷新账号/默认模型。重启失败（含 Android 12+ 后台 FGS 被拒）时账号卡显示原因与「重启引擎」按钮，引擎状态停在 `stopped`；若账号没有可用模型（没有 Coding Plan），会如实提示「未检测到默认模型」。
- 账号态与默认模型来自已落盘文件：原生只读 `<serverRoot>/.zcode/v2/credentials.json` 的 `oauth:*:user_info`（兼容官方 `enc:v2:env` 密文，key = sha256 同目录 `credential-secret` 原文）与 `provider_config.json` 的 `defaultModelSelection`。账号卡显示「已登录：<身份> · 默认 <模型>」；无凭据才显示未登录，凭据存在但读不出来单独显示「账号状态读取失败：…」，不误判。首页模型行账号优先（`账号：<身份> / <默认模型>`），未登录才退回 BYOK；模型配置卡在账号生效时显示「当前使用：ZCode 账号（<身份>）」与账号默认模型，不再给 BYOK 模型挂「默认模型」标签（内部 provider id 只写 logcat）。
- 失败体验：原生保留 CLI 最后一条 `Error:`/timeout 行并脱敏（URL query、token、授权码、长 hex）后随 status 回传；账号卡显示具体原因，3004/timeout 统一为「授权链接已过期（5 分钟），请重新获取」。等待授权文案标注「链接 5 分钟内有效」，等待上限 5.5 分钟；等待中可「重新获取授权链接」——先取消旧进程，再重跑完整 login 获取新的 poll token/state/URL，不能重开旧 URL。登录成功仍以 CLI 结果为唯一依据，浏览器回调页报错不影响成功态。
- 取消与竞态：原生 cancel 状态为 `canceled`（文案「已取消登录（仍保持已登录）」），与 `failed` 分开；每次 start 返回 `flowId`，行/状态事件都带该代次，Dart 只接受当前代次（旧原生的无 flowId 事件保持兼容），并丢弃旧流程晚到的 failed/超时；start 结果返回前的迟到事件先排队再按代次过滤。失败/超时/AuthStartException 路径都会调用原生 cancel 结束进程树，避免 UI 判失败但 proot 残留。
- 重新登录：已登录账号卡始终提供「重新登录」（zai 无 refresh token，401 后必须能重登），走完整 login（备份 → CLI → 新授权链接 → 等待）；等待态可「取消」。成功刷新身份与默认模型；失败/取消恢复 `provider_config.json` 备份并保留原凭据与已登录身份，不误显示未登录。旧 flow 的终态/超时按代次丢弃，不覆盖新流程。退出登录暂未做。
- 脱敏：stdout 行在 Dart 侧统一打码（JWT / Bearer / access_token / code / 32 位以上 hex），日志与 UI 不出现 token 或授权码。
- 提取与脱敏的顺序：先 `extractAuthorizeUrl(原文缓冲)` 拿到完整 URL（交给实体还原与 `openBrowser`），再用 `redactSecrets(行)` 生成只用于日志/UI 的展示副本。反过来先脱敏会把 32 位 hex state 换成 `<token>`，而 `extractAuthorizeUrl` 为防日志注入排除 `<`/`>`，URL 会停在 `state=`、丢掉 `response_type=code`（真机 422 的根因）；单测同时锁定正例与这个反例。
- 退出登录的完整清理（清 `oauth:*` 与 `zcodejwttoken`）本轮未做，留 TODO。

### 应用内模型配置（BYOK）

- 入口：首页「模型设置」。设置页显示当前配置状态（已配置/未配置、provider、模型、默认模型）与引擎实时状态。
- 表单：Base URL、API Key（默认遮蔽，可切换显示）、模型 ID（可添加多个，列表展示，每项可「设为默认」）、协议类型（`openai-chat-completions` 默认 / `anthropic-messages`）、供应商名称（留空按域名自动生成）。
- 保存成功后清空 API Key 输入框；重开设置页会按已保存配置回填 Base URL、模型列表、协议、供应商名与默认模型，Key 留空并提示「已保存，留空则沿用」。
- 首页状态卡展示「模型：provider / 默认模型」（如 `developer.amd.com.cn / Hy4.1-flash`），未配置时显示「未配置模型」。
- 保存成功会删除 `/sdcard/Android/data/com.zcode.mobile/files/zmo-provider/provider_config.json` 及变空的目录（清理失败不阻断生效，提示里如实说明）；「检测到外部导入」只在该文件真实存在时显示。
- 「测试连接」：先 `GET {base}/models`，401/403 直接提示鉴权失败；其它失败退化一次极小 chat（OpenAI 走 `/chat/completions`，Anthropic 走 `/messages`），展示阶段、HTTP 状态、耗时与错误摘要。任何日志与 UI 都不回显 API Key。
- 「保存并生效」：校验表单 → Key 交原生加密保存 → 生成并写入 `<serverRoot>/.zcode/v2/provider_config.json` → 用 `EngineController` 走 stop→start 重启引擎并等 ready；重启失败会把引擎真实 `detail` 显示出来。
- 生成结构（每个模型都显式关推理，避免 E4 的 `reasoning_effort` + `reasoning.effort` 双写 400）：`modelConfigRules.providerModelRules[].config.optionSpecs` 为
  `reasoningLevel = {values:["disabled"], map:'{"reasoning_effort": "none"}'}`、
  `maxOutputTokens = {max:8192, map:'{"max_tokens": maxOutputTokens}'}`；
  `defaultModelSelection` 指向所选默认模型（未选则第一个）且 `options.reasoningLevel='disabled'`。
- 安全：API Key 用 Android Keystore 的 AES-256-GCM 密钥加密，SharedPreferences 只存 IV 与密文；**`provider_config.json` 是引擎读取的正式文件，必须明文落盘**（`access.apiKey`），这是官方约定，不是本应用额外引入的明文。
- `/sdcard` 导入（`files/zmo-provider/provider_config.json`）仍是兜底通道；应用内保存过配置后，引擎启动会跳过外部导入，以应用内为准（设置页会提示检测到外部导入）。
- Keystore 加解密只在原生侧（`ByokStore.kt`），Dart/JVM 单测拿不到 AndroidKeyStore Provider，所以 round-trip 不放进 Dart 单测；真机验证方式：保存后不重填 Key 直接「测试连接」应成功（证明解密可用），杀进程重开后再测一次同样应成功。Dart 单测覆盖表单校验、配置生成与连接测试（本地 HttpServer 假端点）。

### 默认工作区与工具可执行文件

- 默认会话工作区是 `<dataBaseDir>/.zcode/workspace/default`（官方 `getConversationWorkspaceDir()` 同款）。引擎启动时会 `mkdirs` 并写入一份最小 `README.md`（不覆盖已有内容）。
- 会话 cwd 不能由远端指定：`createSession.cwd` / `forkAssistant.targetCwd` / `worktreeCreation` 是 Host worktree 服务的 host-only 字段（`packages/services/src/zcode-agent/zcodeAgentService.ts:1410` 的 `assertNoHostOnlyWorktreeFields` 会以 `worktree.host-only-field` 拒绝；符号键 `HOST_WORKTREE_COMMAND` 无法经 RPC 伪造）。
- 远端合法序列（手机端按此实现，见 `lib/engine/l2_rpc_client.dart` 的 `prepareWorkspaceProject`）：
  1. `project.readTree` 找单 root 项目；
  2. 没有就 `project.saveProject`（`roots=[默认工作区]`，远端只允许恰好一个 root）；
  3. `project.prepareSession({projectId})` 拿权威 `workspacePath`（Core 复检主目录，空项目会创建默认目录）；
  4. `createSession.payload.workspaceId = workspaceIdentity || workspacePath`，不带 `cwd`。
  Host 的 `prepareSessionCreation` → `reserveCreatedTask` 用项目主目录固化任务行 `root_path`，它就是会话 cwd；`assertRemoteTaskDirectories` 要求 cwd 等于项目唯一 root（受管 worktree 任务走 `worktreeRoot` 例外）。
- 之前 Read 报 `File does not exist`、Bash 报 `spawn /usr/bin/bash ENOENT`（Node 对「可执行文件不存在」和「cwd 不存在」都抛 ENOENT），根因是 `workspaceId` 传了 projectId 而不是真实工作区路径。
- rootfs 是 Ubuntu base，本身已带 bash/coreutils。`tool/m0_assets.py` 现在会校验 `usr/bin/{bash,sh,env,ls,cat,echo,sed,grep,find,tar,mkdir,rm,cp,mv,ln,chmod,date,sleep}` 是否在归档里，缺失则从 `--userland`（缺省 `<cache>/userland`）里的 noble arm64 deb 补齐，仍然缺就构建失败。当前 base 这些文件全都有，补入 0 项，rootfs 体积不变。
- `git` 未打进 rootfs：它需要 libcurl/libexpat/perl 一整套依赖闭包，体积与维护成本都不低，而 M0 的工具链路验证（Read/Bash/echo）用不到，暂不纳入。
- **工具行状态语义**：Bash 起不来时，工具结果里是 `status=spawn_error` + stderr 文案，但会话流的 row 仍投影成 `status=success`（官方 `bash-output.ts` 只把执行结果映射到工具结果，row 层按「工具已执行」投影，`spawn_error` 只进 telemetry）。这是官方行为，手机端未改写；判断工具成败看工具结果正文与 stderr，不要只看 row 的 status。

### 重新生成 APK 内的运行时与 rootfs

```bash
# 0) 官方源码树先装依赖并构建（Node 24 环境）
pnpm install
pnpm --filter @zcode/shared-types build
pnpm --filter @zcode/contracts build
pnpm --filter @zcode/dynamic-workflow build
pnpm --filter @zcode/dynamic-workflow-runtime build
pnpm --filter @zcode/core build
pnpm --filter @zcode/adapters build
pnpm --filter @zcode/i18n build
pnpm --filter @zcode/telemetry build
pnpm --filter @zcode/bootstrap build
pnpm --filter @zcode/tui build
pnpm --filter @zcode/cli build:desktop-agent     # 产出 apps/zcode-cli/packages/cli/dist/zcode.cjs
pnpm --filter @zcode/server-cli build

# 1) 组装 server + agent 运行时（含 arm64 node-pty/koffi/keyring）
node --import tsx tool/m0_stage_runtime.mjs --repo-root <官方zcode源码> --out <暂存目录> \
  --node-bin <node-v22.16.0-linux-arm64/bin/node>

# 2) proot → jniLibs，rootfs 与运行时归档 → assets（含 zmo-assets.json 校验清单）
#    --userland 指向 bash/coreutils 的 arm64 deb 目录（缺省 <缓存目录>/userland），只补 rootfs 缺失项
python3 tool/m0_assets.py <缓存目录含 proot.deb 等> android/app/src/main --runtime-stage <暂存目录> \
  --userland <缓存目录>/userland
```

`zcode.cjs` 变化会改变归档 sha256，`releaseId`、`zmo-assets.json` 与三层校验期望值随之重建；设备上已装的旧 release 会按保留策略自然淘汰。

## 环境要求

- Flutter **3.50.4**（stable，Dart 3.14.4）。Material 组件自 Flutter 3.47 起由官方 `material_ui` 包提供，低于该版本无法解析依赖。
- JDK 17（构建实测 Temurin 17.0.21.1）。
- Android SDK：cmdline-tools、platform-tools、`platforms;android-36`、`build-tools;36.1.0`（AGP 还会按需取 `build-tools;36.0.0`），并已接受 licenses。
- 跑真机还需连接设备；模拟器需 KVM 支持。


安装 Flutter（官方 stable 包）：

```bash
git clone https://github.com/flutter/flutter.git -b stable <flutter-sdk-dir>
export PATH="<flutter-sdk-dir>/bin:$PATH"
flutter --version   # 确认 3.50.4
```

国内网络可加官方镜像环境变量：`PUB_HOSTED_URL=https://pub.flutter-io.cn`、`FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn`。

## 本地运行

```bash
flutter pub get                 # 拉依赖
flutter analyze                 # 静态分析
flutter test                    # 单元 + Widget 测试
dart format lib test            # 格式化（CI 校验用 --output=none --set-exit-if-changed）

flutter devices                 # 需要 Android SDK + 已连接的设备/模拟器
flutter run -d <device-id>      # 调试运行
flutter build apk --debug       # 产物：build/app/outputs/flutter-apk/
```

## 目录说明

```
android/                  Android 宿主工程（Kotlin）：MainActivity、Manifest、Gradle 配置
lib/
  main.dart               入口，只做 runApp
  app/                    应用壳：MaterialApp、主题装配、首页挂载与依赖注入点
  core/                   跨功能基础设施
    config/               应用标识与固定文案（应用名、包名、定位语）
    theme/                设计令牌与 ThemeData
  features/               业务功能，按 feature 分目录平铺
    home/                 首页：应用定位 + 引擎状态机
    conversation/         会话验证页（最小 L2 验证：输入框 + 消息流 + 协议日志）
    selfcheck/            原生桥接自检页
  engine/                 本机 Agent 引擎桥接：EngineBridge 契约、安装/启动、L2 RPC 客户端
test/                     单元与 Widget 测试，目录结构与 lib/ 对齐
analysis_options.yaml     静态分析规则（flutter_lints + 严格类型）+ 格式化规则（行宽 100）
pubspec.yaml              依赖与版本
```

分层约定：`features/` 依赖 `core/` 与 `engine/` 的抽象，`engine/` 不反向依赖 UI；具体引擎实现后续以注入方式接入 `app/`。

## 应用名与包名

当前默认值（可按需调整）：应用名 **ZCode**，包名 **com.zcode.mobile**。

改名需同步四处：

1. [app_config.dart](lib/core/config/app_config.dart) 中的 `appName`、`applicationId`；
2. [build.gradle.kts](android/app/build.gradle.kts) 中的 `namespace` 与 `applicationId`；
3. [AndroidManifest.xml](android/app/src/main/AndroidManifest.xml) 中的 `android:label`；
4. Kotlin 包目录 `android/app/src/main/kotlin/<包路径>/MainActivity.kt` 的 `package` 声明（包名变化时同步移动目录）。

## 参考

- 官方 ZCode 源码（Apache-2.0）：产品形态与交互参考，不复制其代码。
- DSH Go：Flutter 移动端分层与「本机 Agent 运行时」方案的参考实现（AGPL-3.0，仅作思路参考）。

## 许可

见 [LICENSE](LICENSE)。
