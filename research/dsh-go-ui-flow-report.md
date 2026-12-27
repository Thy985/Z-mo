# dsh-Go 2.3.3 UI 与全流程拆解 · 对照 Z-mo 的调整清单

> 性质：**只读调研**。不改应用代码、不动 main、不复制 AGPL 源码；文中只引用文件路径 + 行号与极短界面文案（用于对齐口径）。
> 对应源码：`/home/trae/research/dsh-Go`（dsh-Go 2.3.3，commit `da15c4d`，AGPL-3.0）。
> 对照对象：`/workspace/Z-mo-q3f7mx08/design/zmo-design-baseline.md`（v1.0）与 `zmo-demo.html`。
> 产品约束：`/home/trae/dsh-go-research/ZCode-Android本机版-P0产品方案-v1.3.md`（下称《P0 方案》）。
> 已有综述：`/home/trae/dsh-go-research/DSH-Go-产品调研与ZCode复刻参考.md`（本文不重复仓库定位与生态综述）。
> 版本：2026-12-27。

---

## 0. 十条结论（先看这里）

1. dsh-Go 的导航是**两层面板 + 无底栏**：对话页恒在底层，左滑/右滑各拉出一块玻璃面板（会话抽屉 320、快捷入口 260），840dp 以上才变成侧栏 + 详情栏（`home_shell.dart:67-81`、`144-157`、`404-415`）。Z-mo 基线用"抽屉式整页"是合理的手机化降级，但缺**右侧面板语义**的替代入口。
2. 首启是 **8 步、且"边解包边设置"**：运行位置 → 精简 → 外观 → 权限 → 连接 → 等待，最后一步只等剩余解包，1400ms 后自动进首页（`onboarding_flow.dart:21`、`root_gate.dart:239-287`、`runtime_setup_page.dart:141-148`）。Z-mo 基线是串行"设备检查 → 准备 → 工作区 → 模型"，体验更慢但实现更简单，需要显式取舍。
3. **三种运行位置只在首启出现一次**：This phone / Remote host / Tavern only，且"推荐"会按内存与存储自动切换（`runtime_choice.dart:19`、`64-92`）。Z-mo P0 只做本机，但要保留"首启一次选择"的信息结构，否则后续接远程会重排首启。
4. 引擎状态不是 7 种而是 **10 种以上**：安全模式、试验期、整理文件、启动失败、崩溃、被系统杀、空间不足各自有文案（`engine_status.dart:26-77`、`runtime_bridge.dart:50-76`）。基线 7 态不够，且"连续失败"阈值 dsh 是 **2 次**，基线写的是 3 次。
5. 视觉是"**低饱和 + 玻璃分层 + 细线骨架**"：强调色彩度上限 0.13、页面中性色 < 0.025（`accent.dart:339-341`、`docs/design/polish-guide.md:36-40`），四层玻璃 chrome σ18 / sheet σ24 / card / pill，0.5px 发丝（`themes/surfaces.dart:21`、`241-260`）。基线禁玻璃是对的（性能），但**分层必须用别的手段补回来**：顶栏/输入条/弹层不能和卡片同色同描边。
6. 圆角、间距、动效主档与基线**几乎完全一致**（6/10/14/20/28 + pill；4 基数；90/160/240/280/340）。真正要补的是：stagger 30ms×8、rise 8dp、sheetIn 380/sheetOut 260、page 300（`motion.dart:18-46`、`154-159`）。
7. 字重口径冲突：dsh 只用 400/600（AOSP 无 Medium，`typography.dart:19-25`），基线用 400/500/600。**Android 上 500 不可靠**，需要明确"500 在无 Medium 字重的 ROM 上退化为 400"，或直接改成 400/600 两档。
8. 正文口径偏小：dsh 聊天正文 16/1.65（`typography.dart:262`），基线 15/23。手机上 16/26 更接近 dsh 的"可读优先"，代价是消息更长。
9. 组件层面 dsh 比基线多三类东西：**三行定高思考窗口**（`thinking_pill.dart:333-398`）、**按类聚合的完成摘要**（`turn_summary.dart:44-70`）、**失败卡**（`safe_mode/engine_failure_card.dart:24-47`）。这三个是"读得懂 Agent 在干什么"的核心，P0 必须补。
10. 设置 IA 是**六组 + 顶部搜索 + 概览卡 + 每行右值**（`settings_screen.dart:92-96`、`166-400`）。基线的五组需要重排；"行右现值"是低成本高收益的信息密度手段，建议直接采纳。

---

## 1. 方法与边界

| 项 | 说明 |
|---|---|
| 读法 | 只读 `app/lib` 与 `docs/`；按"入口 → 状态 → 页面 → 组件 → token"顺序通读，不运行 App、不改代码 |
| 证据 | 全部给 `文件:行号`；界面文案引用 `app/lib/l10n/app_zh.arb` 行号；截图素材在 `docs/assets/` |
| 不做 | 不评估 AGPL 合规、不复制实现、不评价功能价值，只拆"界面如何组织与表达" |
| 局限 | ① 未跑真机，动效时长与手势手感来自代码常量与注释；② 未逐页读完全部 40+ 设置子页；③ 伙伴/酒馆/宠物/远程/多 backend 只做"跳过理由"级别的确认 |

---

## 2. 信息架构与导航

### 2.1 顶层只有一个"三态根"

`RootGate` 在设置、运行时、引导偏好三者都加载完之前只画启动页；加载完成后在 **onboarding** 与 **home** 之间二选一，并用 `AnimatedSwitcher`（page=300ms）切换（`root_gate.dart:388-536`、`527-535`）。启动页品牌标识 400ms 后才淡入，避免闪一下（`root_gate.dart:566-600`）。

```mermaid
flowchart TD
  A[进程启动 / 启动画面] --> B{设置·运行时·引导偏好已加载?}
  B -- 否 --> A2[_Splash 品牌标 400ms 淡入]
  B -- 是 --> C{initialOnboardingStep}
  C -- null --> H[ModeHome]
  C -- step --> O[OnboardingFlow]
  H --> N[原生 HomeShell]
  H --> W[网页版 WebHome]
  N --> D[对话 ChatScreen]
  N --> DR[左：SessionsDrawer]
  N --> QP[右：QuickPanel]
  N --> P[二级页 push]
  P --> P1[引擎 EngineScreen]
  P --> P2[设置 SettingsScreen]
  P --> P3[远程 RemoteScreen]
  P --> P4[插件 PluginsScreen]
  P --> P5[全部功能 AllFeaturesPage]
```

### 2.2 页面 / 路由清单

dsh-Go 用命名路由只覆盖三种情况：`mode:<name>`（模式页）、`dshgo://open/<id>`（设置深链）、其余全部 `Navigator.push(MaterialPageRoute)`（`mode_switch.dart:35`、`55-61`、`settings/index/settings_pages.dart:98-118`）。

| # | 页面 | 进入方式 | 返回落点 | 层级 | 证据 |
|---|---|---|---|---|---|
| 1 | 启动页 `_Splash` | 进程启动 | 自动 | 替换 | `root_gate.dart:541-601` |
| 2 | 欢迎页 Welcome | 首启 | 下一步 | 引导 | `onboarding_flow.dart:100` |
| 3 | 官方渠道说明 | 首启（欢迎后/升级后） | 运行时选择 | 引导 | `root_gate.dart:77-79` |
| 4 | 运行位置选择 | 首启 / 升级 / 重置 | 本机→精简 或 远程→精简 | 引导 | `runtime_choice.dart:19`、`root_gate.dart:477-500` |
| 5 | 运行时准备（进度） | 选本机后 | 自动进首页 | 引导 | `runtime_setup_page.dart:24`、`113-130` |
| 6 | 精简模式 Slim | 运行位置后 | 外观 | 引导（带步骤条） | `onboarding_flow.dart:122-132` |
| 7 | 外观 Appearance | 精简后 | 权限 | 引导 | 同上 |
| 8 | 权限 Access | 外观后 | 连接 | 引导 | 同上 |
| 9 | 连接（账号/Key） | 权限后 / 无模型时 | 首页 或 等待 | 引导 | `root_gate.dart:199-213` |
| 10 | 等待解包 Finishing | 设置完成但解包未完 | 自动进首页 | 引导 | `root_gate.dart:269-287` |
| 11 | 首页（对话） | 引导完成 | — | 根 | `web/mode_home.dart:38-68` |
| 12 | 会话抽屉 | ≡ / 右滑 | 关闭回对话 | 覆盖层 | `home_shell.dart:510-528` |
| 13 | 快捷入口面板 | 左滑（对话页） | 关闭回对话 | 覆盖层 | `home_shell.dart:529-550` |
| 14 | 会话搜索页 | 抽屉搜索框 | 回抽屉 | 页 | `app/lib/ui/shell/session_search_page.dart`（调用见 `home_shell.dart:203-207`） |
| 15 | 引擎页 | 抽屉底部本机入口 / 设置 › 主机 | 返回 | 页 | `home_shell.dart:245-267`、`engine/engine_screen.dart:82-140` |
| 16 | 设置中心 | 抽屉底部 ⚙ / 长按直达搜索 | 返回 | 页 | `settings/settings_screen.dart:97-166` |
| 17 | 设置子页（40+） | 设置行 | 返回 | 页 | `settings/index/settings_pages.dart:54-96` |
| 18 | 远程主机页 | 抽屉主机胶囊 / 设置 | 返回 | 页 | `home_shell.dart:248-250` |
| 19 | 插件页 / 全部功能页 | 抽屉 / 设置 | 返回 | 页 | `home_shell.dart:250-255` |
| 20 | 模式页（伙伴/酒馆） | 模式弹层 / 启动直达 | pop 回首页 | 全屏页（水波转场） | `mode_switch.dart:29-66` |
| 21 | 网页版 | 模式弹层"切换到网页界面" | 同会话 | 替换根 | `mode_switch.dart:149-164` |

> 表内路径以 `app/lib/ui/` 为基准简写（如 `home_shell.dart` 即 `app/lib/ui/shell/home_shell.dart`）；标注 `app/lib/` 的为完整路径。

> 返回语义：`PopScope` 先关右面板 → 再退多选 → 再关抽屉，三层都关了才退页面（`home_shell.dart:432-446`）。这是"面板不是页面"的关键实现口径。

### 2.3 首启三种运行位置 + 精简模式

`RuntimeOption { local, remote, tavern }`（`runtime_choice.dart:19`），标题随场景变化：首次是「想怎么用 dsh-Go？」，之后是「DSH 在哪里运行？」（`runtime_choice.dart:99`、`onboarding_flow.dart:99-108`、l10n `10893`/`10975`）。

| 选项 | 卡片副文案 | 选中后果 | 证据 |
|---|---|---|---|
| 本机 This phone | 解包后体积 + 引擎内存（例："约 750 MB 存储 · …"），空间不足转警告色 | 后台解包，同时进入精简/外观/权限/连接，最后等剩余 | `runtime_choice.dart:80-120`、`root_gate.dart:239-246` |
| 远程主机 Remote host | "连接电脑或服务器上的 DSH"；内存/存储紧张时带「推荐」标 | 打开主机列表；选中即结束首启（`localDeclined=true`），未选回选择页 | `root_gate.dart:297-320` |
| 和角色聊天 Tavern only | "不装运行时、不填 Key" | 直接进首页，启动模式设为酒馆 | `root_gate.dart:326-336` |
| 精简模式 Slim | 五个可收起的部分 | 收起后：入口消失、后台服务停、数据保留 | `slim_mode_state.dart:20-59` |

精简模式可收起 `companion / tavern / pets / whaleIsland / community` 五项（`slim_mode_state.dart:20-36`）；收起"伙伴"会顺带停"她一直在"与社区同步（`slim_mode_state.dart:112-124`）。对 Z-mo 的含义：**这是"功能开关影响 IA"的样板**——P0 不做这五个功能，但"设置项收起后入口消失、数据保留"这条规则可以复用（例如隐藏未配置的模型来源）。

### 2.4 首页结构：一块对话 + 两块玻璃

```
┌──────────────────────────────────────────────┐
│ 对话页（ChatScreen，恒在底层，不随面板重建）      │
│  顶栏：≡  标题胶囊（含状态行）  模型胶囊  ＋       │
│  …消息流…                                     │
│  输入条（chrome 玻璃，28 圆角）                  │
└──────────────────────────────────────────────┘
  ←右滑拉出 320 会话抽屉       左滑拉出 →  260 快捷入口
  （同一 AnimationController 跟手，1:1 跟手指，覆盖 14% 视差）
```

- 抽屉宽度 `min(320 + 左安全区, 屏宽 - 56)`，快捷面板 `min(260 或 360 + 右安全区, 屏宽 - 56)`（`home_shell.dart:144-157`）。
- 跟手实现：拖动直接改 `AnimationController.value`，松手按速度决定落位，速度够大用弹簧（bounce 0.15）（`home_shell.dart:215-243`）。
- 对话下层有 14% 的**平移视差**（只平移不缩放，避免玻璃重采样），`home_shell.dart:614-646`。
- 面板移动时关闭背景模糊（"移动的玻璃每帧重采样"是最贵的一步），`sessions_drawer.dart:120-124`。
- 840dp 以上：左侧变侧栏/导轨，右侧变详情栏；≡ 从"拉抽屉"变成"折叠侧栏"（`home_shell.dart:186-201`、`409-415`）。

### 2.5 两个正交维度：模式（做什么）× 界面（怎么画）

| 维度 | 取值 | 作用 | 证据 |
|---|---|---|---|
| 模式 AppMode | 工作（首页）/ 伙伴 / 酒馆 | 决定启动进哪个页；伙伴与酒馆是**压在首页上的整页** | `app_mode_state.dart:15`、`mode_switch.dart:29-66` |
| 启动模式 | 持久化 `app_mode.startup` | 下次启动直达；被精简的模式的启动值回落为"工作" | `app_mode_state.dart:25-52`、`mode_switch.dart:249-254` |
| 界面 UiMode | 原生 / 网页 | 决定"工作"用哪套实现；切换时带同会话交接 | `web/mode_home.dart:45-58` |

Z-mo 只有"工作"一种模式，所以 **P0 可以整块跳过模式系统**；但要注意 dsh 的"模式弹层里还藏着网页版切换 + 启动时进入"（`mode_switch.dart:149-181`），说明"低频但重要的偏好"被放进了一个二级弹层，而不是塞进设置——这是信息架构上的取舍，值得借鉴（Z-mo 可把"启动时打开哪个会话/是否恢复上次"放同类弹层）。

---

## 3. 全流程

### 3.1 首启决策树（可复现的判定顺序）

`initialOnboardingStep` 的判定顺序（`root_gate.dart:59-102`）是**先特殊后一般**，Z-mo 若照抄要注意顺序，否则会出现"升级后又被要求欢迎":

```mermaid
flowchart TD
  S[读取 运行时状态 + 是否有Key/自定义模型 + 引导偏好] --> D{桌面端?}
  D -- 是 --> H0[直接进首页]
  D -- 否 --> N{需要运行时?<br/>未安装/安装中/出错且非当前版本}
  N -- 是 --> F{全新安装?<br/>未选远程 且 无断点 且 未看过欢迎}
  F -- 是 --> W[欢迎页]
  F -- 否 --> OC{官方渠道说明看过?}
  N -- 否 --> OC
  OC -- 否 且 非安装中 --> OC1[官方渠道页]
  OC -- 是 --> R{有断点 setupStep?<br/>且 未放弃本机 且 版本合适}
  R -- 是 --> RB[回到断点：精简/外观/权限/Key/等待]
  R -- 否 --> N2{需要运行时?}
  N2 -- 是 --> RT{安装中?}
  RT -- 是 --> RT1[继续安装页]
  RT -- 否 --> RT2{已放弃本机?}
  RT2 -- 是 --> H1[进首页]
  RT2 -- 否 --> RT3[运行位置选择]
  N2 -- 否 --> K{无 Key 且 无自定义模型 且 未跳过}
  K -- 是 --> K1[连接页]
  K -- 否 --> H2[进首页]
```

关键细节：

- **"放弃本机"是一个持久状态**（`localDeclined`），选了远程或酒馆就会写下；它让后续启动不再纠缠安装（`root_gate.dart:97`、`312-314`、`330`）。
- **断点续跑**：每一步都写 `setupStep`，重启后回到那一步；解包死了会从头再来（Android 行为）（`root_gate.dart:361-386`）。
- **重置运行环境**会把用户送回安装页，但"卸载运行环境"不会（`root_gate.dart:404-416`）。
- 首启阶段引擎会**提前启动**：解包一完成就 `ensureStarted`，用户填 Key 时引擎已经在起（`root_gate.dart:199-206`、`229-236`、`419-423`）。

### 3.2 分步状态表（首启 → 首页）

| 步骤 | 页面主元素 | 状态 | 转场 | 失败 / 恢复 |
|---|---|---|---|---|
| 启动 | 品牌标（慢加载才淡入） | 加载 | 300ms 交叉淡变 | 一直转圈即异常；无显式错误出口（线索仅日志） |
| 欢迎 | 一句定位 + 「开始」 | 静态 | 步骤切换 | — |
| 官方渠道 | 说明 + 「继续」 | 静态 | 步骤切换 | 返回键回到欢迎（`leading` 控制） |
| 运行位置 | 2–3 张选项卡 + 「继续」 | 选中态描边 2px + 单选标记；本机不可用时置灰 45% | 卡片→进度页"像一步"滑入（`runtime_setup_page.dart:164-176`） | 不可用（无原生运行时）自动改选远程；空间不足显示警告色副文案 |
| 解包进度 | 光环 + 百分比 + 一句状态 + 预计剩余 | choose / waiting / installing / done / failed 五态（`runtime_setup_page.dart:24`） | done 后停 1400ms 自动前进 | failed：光环转危险色 + 图标；动作=看日志 / 重试 /（保留文件失败时）继续不带保留 / 改用远程（`282-352`） |
| 精简 | 五个开关 + 「完成」 | 已收起项即时从 IA 消失 | 步骤条 +1 | 无失败态（本地偏好，写失败静默） |
| 外观 | 明暗/配色/字号预览 | 即时预览 | 步骤 +1 | 同上 |
| 权限 | 能力清单 + 系统权限跳转 | 每项：未授权/已授权/去设置 | 步骤 +1 | 拒绝→后续功能降级（不进死路） |
| 连接 | 账号登录 / API Key 二选一 | 登录中 / 成功 / Key 校验失败 | 成功→首页（或等待页） | 失败保留原配置；可"稍后设置"（`keySkipped`） |
| 等待 | 与进度页同一套视觉，文案改为"完成后自动进入" | waiting | 解包完成→自动 | 通知不可用时提示"需留在本页"（`runtime_setup_page.dart:206-216`、`306-325`） |
| 首页 | 对话空态 + 输入条 | 引擎启动中/运行中/异常 | 300ms 交叉淡变 | 见 §3.6 |

### 3.3 引擎生命周期状态机

`RuntimePhase`：`notInstalled / installing / installed / starting / running / stopping / error`（`runtime_bridge.dart:8-21`）；叠加 `EngineMode {normal, safe}`、`SafeModeState {off, on, probation}`、`FailureKind`（6 类，`runtime_bridge.dart:50-76`）。

```mermaid
stateDiagram-v2
  [*] --> notInstalled
  notInstalled --> installing: 用户选本机
  installing --> installed: 解包+校验通过
  installing --> error: 校验失败/空间不足/包损坏
  error --> installing: 重试（可丢弃保留文件）
  installed --> starting: 启动/自动启动
  starting --> running: 拿到 token 且端口可用
  starting --> error: 180s 无 token / 端口不通 / 启动即崩
  running --> stopping: 用户停止/重启前
  running --> error: 崩溃/被杀/磁盘满
  stopping --> installed: 正常退出
  stopping --> error: 停止失败（停在停止中）
  error --> starting: 重试/安全模式
  running --> running: 安全模式试验期内再次失败→回安全模式
  note right of error
    连续 2 次启动期失败 → 自动进安全模式
    autoSafe 关闭且 strikes≥2 → 失败卡等待用户，不再自动启动
  end note
```

证据：`engine_control.dart:96-111`（`shouldAutoStart` / `startsAtLaunch`）、`113-125`（进/出安全模式）、`runtime_bridge.dart:32-47`（试验期）、`engine_status.dart:79-119`（原生错误 → 一句人话）。

状态文案映射（`engine_status.dart:26-77`，中文见 `app_zh.arb`）：

| phase / 修饰 | 胶囊文案 | 色调 | 备注 |
|---|---|---|---|
| notInstalled | 未安装 | idle | 空态给"去准备" |
| installing（有进度） | 安装中 62% | busy | 百分比取整，等宽数字 |
| installed | 已停止 / 已停止（安全模式） | idle | |
| starting | 启动中 / 正在整理文件 / 安全模式启动中 | busy | |
| running | 运行中 / 运行中（试验期）/ 安全模式 | ok / warn | |
| stopping | 停止中 / 启动失败，正在停止 | busy / error | |
| error | 启动失败 / 已崩溃 / 被系统结束 / 存储空间不足 / 引擎异常 | error | 6 类 FailureKind 各有文案 |

### 3.4 会话流程

**列表结构**（`sessions_drawer.dart:94-98`、`176-266`）：品牌行 + 新对话 → 安全模式/维护/自动恢复/账号提示条 → 搜索栏 → 引擎条 → 伙伴小屋行 → 工作区切换 + 列表选项 → 状态筛选胶囊 → 列表（置顶 / 文件夹 / 按天）→ 底部身份条（本机胶囊 + 全部功能 + 设置）。

- 筛选：全部 / 运行中 / 待确认 / 未读，带计数（`drawer/drawer_filter_bar.dart:1-2`、`41-50`）。
- 骨架：5 行、40 高、呼吸 2400ms（`sessions_drawer.dart:875-944`）。
- 空态按引擎 phase 分支 6 种：运行中无会话 / 启动中 / 未运行（给「启动引擎」）/ 未安装（给「去准备」）/ 维护模式 / 失败卡（`sessions_drawer.dart:990-1056`）。
- 长按会话 → 操作表：置顶/取消置顶、重命名、移到文件夹、分享、多选、归档（说明"会停止本轮"）、删除（`sessions_drawer.dart:619-686`、`700-737`）。
- 多选：底部身份条换成动作条（移动/置顶/归档/删除），返回键先退多选（`sessions_drawer.dart:296-350`、`home_shell.dart:432-446`）。

**对话（一轮）**：发送 → 思考（三行窗口）→ 工具行（按类图形）→ 审批卡（原位）→ 提问卡（原位）→ diff 卡 → 完成摘要 → 失败/中断块。发送时可长按选择三种落地方式（`send_mode.dart:18-19`、`39-64`）：

| 模式 | 文案（中） | 含义 | 视觉 |
|---|---|---|---|
| Steer | 插话 · "不打断，AI 下一步会看到" | 下一步生效 | 主色高亮 |
| Interrupt | 停下先处理 · "停止当前回合后发送" | 停后立即发 | 警告色 |
| Queue | 排队 · "本轮结束后发送" | 回合结束发 | 中性 |

### 3.5 设置与救援

设置中心 = 搜索胶囊 + 概览卡（账号/余额/引擎）+ 六组（`settings_screen.dart:92-96`、`166-400`）：

| 组 | 行（P0 相关） | 右值示例 |
|---|---|---|
| AI | 模型来源、Agent 后端、权限、个性化 | 现值/警告色 |
| 能力 | 手机操控、联网搜索、生成媒体、插件 | 开启/一步之遥/默认 |
| 外观 | 主题外观、聊天字号、折叠已完成回合、宠物 | 开关态 |
| 通用 | 界面（原生/网页）、语言、通知、语音、性能、后台保活、系统权限、隐私 | 现值 |
| 主机 | 引擎（带状态 chip）、远程主机、引擎参数 | 运行中/主机名 |
| 帮助与关于 | 更新、诊断、关于 | 新版本标 |

救援 = 引擎页里的失败卡 + 安全模式卡 + 诊断导出 +（设置）重置/卸载/文件共享维护锁（`engine/engine_screen.dart:96-140`、`safe_mode/engine_failure_card.dart:24-47`）。

### 3.6 空 / 错态地图

| 场景 | 表现 | 出口 | 证据 |
|---|---|---|---|
| 会话列表加载 | 骨架 5 行 | — | `sessions_drawer.dart:875-944` |
| 会话列表失败 | 图标 + "对话列表加载失败" + 「重试」 | 重试 | `sessions_drawer.dart:519-529` |
| 无会话（引擎运行中） | "还没有对话" + "新对话会出现在这里" | 输入框（无按钮） | `sessions_drawer.dart:1015-1020`、l10n `17046`/`17167` |
| 引擎未启动 | "引擎未运行" + 「启动引擎」 | 启动 | `sessions_drawer.dart:1027-1034` |
| 引擎启动中 | "引擎正在启动" + 说明 | 等 | `sessions_drawer.dart:1021-1026` |
| 运行时未安装 | 按可用性给"去准备/去设置" | 安装页 | `sessions_drawer.dart:1035-1046` |
| 引擎失败 | 失败卡（标题/原因/可疑插件/主次动作） | 安全模式/重置/诊断 | `safe_mode/engine_failure_card.dart:24-47` |
| 远程不可达 | "连不上 <主机>" + 原因 + 「重试」 | 重试 | `sessions_drawer.dart:1091-1098` |
| 安装失败 | 光环转红 + 图标 + 日志/重试/改用远程 | 3 个出口 | `runtime_setup_page.dart:282-352` |
| 空间不足 | 警告条 + 「清理」；启动时若磁盘满，FailureKind.noSpace 单独文案 | 存储页 | `runtime_bridge.dart:66-67`、`engine_status.dart:71` |

---

## 4. 视觉系统

### 4.1 颜色：OKLCH 推导，不是调色板拍脑袋

整套颜色都在 OKLCH 里推：同一明度在任何色相上看起来一样亮，换配色只换色相与彩度，对比度不变（`themes/oklch.dart:9-13`、`100-109`）。强调色推导表（`accent.dart:18-39`）：

| 角色 | 明度 L | 彩度（× 强调彩度） | 浅色例（雾蓝） |
|---|---|---|---|
| seed / pressed | 0.53 / 0.47 | 1 / 0.95 | `#4B67B4` / `#3D569D` |
| container / onContainer | 0.93 / 0.33 | 0.26 / 0.70 | `#DEE8FF` / `#213262` |
| 用户气泡 / 光晕 | 0.918 / 0.819 | 0.29 / 0.68 | `#D9E4FD` / `#ABC3FC` |
| seedDark / pressedDark | 0.764 / 0.704 | 0.76 | `#97B1F0` / `#859EDC` |
| onSeedDark | 0.231 | 0.39 | `#121C34` |
| containerDark / onContainerDark | 0.361 / 0.909 | 0.51 / 0.24 | `#2E3C5F` / `#D8E1F6` |

六套预设（雾蓝/黛青/暮紫/松石/琥珀/石墨），顺序即设置页顺序（`accent.dart:124-263`）；强调彩度上限 0.13（`accent.dart:339-341`）。

中性色不走这套推导，而是"整条色阶换色相、明度不动"（`palette.dart:217-230`、`368-429`）：浅色页面渐变 `#EBF1FE → #F6F7FC`、文字 `#1E232E / #4F5562 / #646974`、细线 `#DCE0E8`；深色页面 `#1D222C → #1B1C23`、文字 `#E6E9F0 / #B6BBC5 / #9A9EA9`、细线 `#343841`（`palette.dart:34-122`）。

语义色**不随配色变**（色相即语义，`semantic_colors.dart:37-45`）：

| 语义 | 浅色 | 浅色容器 | 深色 | 深色容器 |
|---|---|---|---|---|
| 成功 | `#337250` | `#D9F0E1` | `#8BCCA6` | `#233F2F` |
| 警告 | `#936123` | `#F9E9CE` | `#E6BD7C` | `#4C371D` |
| 危险 | `#A54743` | `#FFE2E0` | `#E69089` | `#542C29` |
| 信息 | `#2971A7` | `#DBECFC` | `#8CBDE8` | `#253C4F` |
| 代码井 | `#EDF0F6` | 标题条 `#E7EBF3` | `#14171E` | `#1A1E26` |
| diff 增 / 删 | `#DCF4E3` / `#FFE4E2` | 前景 `#1F613C` / `#923A37` | `#1C3424` / `#422423` | |

另外两套固定色板：8 组身份色（会话头像、设置分组图标，FNV-1a 稳定取模，`semantic_colors.dart:168-180`）与 8 类工具色（terminal/read/edit/search/web/agent/plan/neutral，`semantic_colors.dart:10-35`）。

**色彩预算**（`docs/design/polish-guide.md:36-40`、`palette.dart:24-28`）：70% 中性面、25% 文字与细线、≤5% 强调色；强调色只出现在主操作、发送键、选中态、链接、进度。

### 4.2 字阶

系统无衬线负责一切，等宽只给代码；不打包中文字体（ROM 自带 MiSans/OPPO Sans/HarmonyOS Sans 更好）；**字重只用 400/600**，因为 AOSP 只带 Regular，500 会被就近映射（`typography.dart:8-25`）。打包 JetBrains Mono 只给代码（`typography.dart:26-30`、`186-198`）。

| 角色 | 字号 / 行高 | 字重 | 用途 |
|---|---|---|---|
| displaySmall | 28 / 1.25 | 300 | 欢迎语、安装完成大字（`typography.dart:271`） |
| headlineMedium | 22 / 1.3 | 600 | 页面标题 |
| headlineSmall | 20 / 1.35 | 600 | 对话框标题、进度页标题 |
| titleLarge | 18 / 1.4 | 600 | 弹层标题、展开态会话名 |
| titleMedium | 16 / 1.45 | 600 | 卡片/列表标题、正文小标题 |
| titleSmall | 14 / 1.45 | 600 | 工具行名、分组名 |
| bodyLarge | 16 / 1.65 | 400 | **聊天正文** |
| bodyMedium | 14 / 1.55 | 400 | 界面正文 |
| bodySmall | 12 / 1.5 | 400 | 说明、元信息 |
| labelLarge | 14 / 1.4 | 600 | 按钮 |
| labelMedium | 12 / 1.35 | 600 | Chip、胶囊 |
| labelSmall | 11 / 1.35 | 400 | 时间戳、角标 |

辅助样式：`mono` 13/1.55、`monoSmall` 12/1.5、`monoLabel` 12/1.35（`typography.dart:186-205`）；`chatBody` 可缩放 0.85–1.3、行高 1.5–1.9（`typography.dart:207-214`）；`display` 28 w300（`typography.dart:216-224`）；`eyebrow` 12 w600 字距 0.8，用作"最近对话/引擎"这类分区标题（`typography.dart:236-245`）；数字一律 `AppType.tabular`（`typography.dart:247-248`）。

### 4.3 间距与布局

4 基数（`shapes.dart:59-70`）：`2 / 4 / 8 / 12 / 16 / 20 / 24 / 32`。特殊常量：页面水平留白 16、同轮内 8、换轮 24、阅读列宽 720（平板居中，与官方 Web 748 同档）、浮层控件离阅读列 12（`shapes.dart:72-90`）。抽屉自身的行网格是"高亮边缘 10、图标文字线 20"（`sessions_drawer.dart:126-128`、`184-186`）。

### 4.4 圆角

五档 + 胶囊，全部连续曲率（squircle / RoundedSuperellipseBorder）（`shapes.dart:9-57`）：

| 档 | 值 | 用途 |
|---|---|---|
| xs | 6 | 行内代码、角标、进度端头 |
| sm | 10 | Chip、工具图标块、命令井、菜单项高亮 |
| md | 14 | 卡片、代码井、输入框、主按钮 |
| lg | 20 | 用户气泡、审批卡、设置分组卡 |
| xl | 28 | 输入条、底部弹层顶、对话框 |
| pill | — | 顶栏胶囊、模型胶囊、发送键、思考胶囊 |

### 4.5 玻璃层级与描边阴影

四层玻璃（`themes/surfaces.dart:21`、`223-320`）：

| 层 | 用在哪 | 浅色填充 | 模糊 σ | 发丝 | 阴影 |
|---|---|---|---|---|---|
| chrome | 顶栏、输入条 | 白 70% | 18（饱和 1.3） | 墨 8% | 24/8 + 3/1 |
| sheet | 抽屉、底部面板 | `#F6F9FE` 82% | 24（饱和 1.4） | 墨 7% | 32/8 |
| card | 卡片、列表块 | 白 62%（无模糊时 72%） | 0 | 墨 6% | — |
| pill | 胶囊 | 白 55% | 0 | 墨 6% | — |

配套规则（`docs/design/polish-guide.md:8-16`、`app_theme.dart:118-125`）：层次靠材质不靠阴影；elevation 一律 0、`surfaceTint` 透明；唯一阴影在玻璃外沿且很淡；关掉模糊时用"接近不透明"的兜底填充（否则背后的字会透出来干扰阅读，`surfaces.dart:40-42`）。

### 4.6 图标

- **Phosphor Regular，1.5 描边、圆端**；选中/点亮/开启用同骨架 Fill；实心圆键里的停止/播放用 Fill；行和胶囊里的操作一律描边（`docs/design/polish-guide.md:14`）。
- 只经 `AppIcons.<角色>` 使用，禁止直接写 `Icons.*`（有测试拦）。
- 尺寸：设置行 32 圆底 18 图标；浮层圆钮 44 / 图标 22；回复操作栏 20 / `textTertiary`；同一列图标同尺寸。

### 4.7 动效

| token | 时长 | 用途 | 证据 |
|---|---|---|---|
| press | 90 | 按压 0.97、水波起始 | `motion.dart:19-20`、`161-162` |
| quick | 160 | 淡入淡出、图标切换 | `motion.dart:22-23` |
| standard | 240 | 小块展开、列表进出 | `motion.dart:25-26` |
| collapse | 280 | 思考/工具行折叠 | `motion.dart:28-29` |
| emphasized | 340 | 胶囊变形、抽屉落位 | `motion.dart:31-32` |
| sheetIn / sheetOut | 380 / 260 | 底部弹层进/出 | `motion.dart:34-36` |
| slow | 480 | 页面级过场、安装步骤切换 | `motion.dart:41-42` |
| page / push | 300 | 引导步骤、二级页推入 | `motion.dart:145-150` |
| breath | 2400 | 进度光晕、状态点呼吸 | `motion.dart:44-45` |
| stagger | 30 ×8 项 | 列表首次出现错开 | `motion.dart:154-159` |

曲线：标准 `Easing.standard`；进入 `emphasizedDecelerate`；退出 `emphasizedAccelerate`；折叠 `easeInOutCubic`；滑行 `Cubic(0.32,0.72,0,1)`（`motion.dart:47-60`）。弹簧：按压 150ms（bounce 0）、布局 350ms、弹层 500ms、甩出 500ms bounce 0.15（`motion.dart:62-76`）。**"移除动画"系统开关下时长一律取 0**，循环动画停在静止帧（`motion.dart:198-202`）。

流式输出规则（`polish-guide.md:82-86`）：匀速、新字淡入、只重建尾部、无光标、停顿时下方呼吸点；列表"滑过去"而不是跳过去；思考窗口连续上滑；工具运行中是细圆弧；成功先画对勾再归于安静；**不做逐字弹跳、模糊、扫光与庆祝动画**。

### 4.8 短文案规范

规则（`docs/design/polish-guide.md:88-108`）：

| 规则 | 例 |
|---|---|
| 短、确定、像产品 | ✗「点这里可以查看本轮的详细轨迹信息」→ ✓「本轮轨迹」 |
| 副标题 ≤ 16 字，说明性长句删掉或放"了解更多" | 设置项副标题只写"这是什么" |
| 少用"你可以/请/将会/进行" | ✗「请点击下方按钮进行登录」→ ✓「登录」 |
| 不出现内部术语 | 不写 rootfs/RPC/flavor；DSH/SSH/API Key 照写 |
| 报错 = 发生了什么 + 怎么办 | 堆栈/错误码进"详情" |
| 标点 | 全角；单行标签与副标题末尾不加句号；省略号用「…」 |
| 按钮 | 动词开头、2–4 字：「开始」「重试」「去设置」 |

术语表（界面统一）：对话（不用"会话"）/ 本机 · 远程主机（不用 Host）/ 引擎（不用 DSH 进程、runtime）/ 思考深度（不用推理强度）/ 插件 · 技能（不用扩展）/ 网页版。

实测文案（`app_zh.arb`）：审批三键「拒绝」「允许本次」「本对话都允许」/ 外部 Agent 为「本对话全部放行」（`4148-4160`）；发送三模式「插话」「停下先处理」「排队」（`3883-3888`）；运行环境「正在准备运行环境」「准备就绪」「安装未完成」（`16920-16922`）；空态「还没有对话」「新对话会出现在这里」（`17046`、`17167`）；首启「DSH 在哪里运行？」「之后可以在设置里更改」（`10893-10894`）。

---

## 5. 组件清单

| 组件 | 文件 | 用途 | 使用场景 | 状态/变体 |
|---|---|---|---|---|
| `GlassSurface` / `GlassIconButton` | `ui/common/glass*`、`theme/glass.dart` | 四层玻璃容器与圆钮 | 顶栏、输入条、抽屉、弹层、身份条圆键 | 四 tier；模糊开关；`stadium`/`circle` |
| `EngineStatusChip` | `engine/engine_status.dart:121-165` | "● 本机 · 运行中"玻璃胶囊 | 抽屉身份条、设置行 | 7 phase × safe/probation |
| `EngineRing` | `engine/engine_status.dart:171-271` | 状态环（呼吸/转圈） | 引擎页 hero | ok/busy/warn/error/idle |
| `ProgressHalo` + `SetupFigure` | `ui/common/progress_halo.dart`、`setup_progress.dart` | 确定进度光环 + 大数字 | 解包、连接等待 | 0–100、done 打勾 |
| `SettingsTile` / `SettingsSection` / `SettingsSwitchTile` | `settings/settings_widgets.dart` | 设置行/分组/开关 | 设置中心与全部子页 | 右值、警告色、图标染色 |
| `SheetGroup` / `SheetTitleBar` / `SheetHeader` | `ui/common/app_sheet.dart`、`sheet_title_bar.dart` | 弹层分组与标题 | 模式、发送模式、会话操作、模型 | — |
| `EmptyView` | `ui/common/empty_view.dart` | 图标 + 标题 + 说明 + 至多一个动作 | 会话空、搜索空、远程空 | compact |
| `ApprovalCard` | `ui/chat/widgets/approval_card.dart` | 审批决策 | 对话内原位 | 2–3 键；busy 交叉淡变 |
| `QuestionCard` | `ui/chat/widgets/question_card.dart` | 提问（选项 + 自由输入） | 对话内原位 | 待答/已回答 |
| `ThinkingPill` + `ThinkingTicker` | `ui/chat/widgets/thinking_pill.dart` | 思考行 + 三行实时窗口 | 对话内进程区 | 思考中/收起预览/展开全文 |
| `ToolRow` / `CommandRow` / `ChangeCard` | `ui/chat/widgets/tool_row.dart`、`command_row.dart`、`change_card.dart` | 工具行、命令行、改动卡 | 对话内进程区 | 运行/成功/失败/拒绝 |
| `TurnSummary` | `ui/chat/turn_summary.dart` | 按类聚合（命令/改文件/读文件/搜索…） | 回合结束 | 缺项隐藏 |
| `StreamRow` 系列 | `ui/chat/widgets/stream_row.dart` | 过程行统一解剖（lead 图标 + 标签 + 预览 + chevron） | 思考、工具、摘要 | — |
| `Composer` | `ui/chat/composer.dart` | 输入条 | 每个对话 | 1–6 行、发送/停止/麦克风共键、全屏草稿 |
| `SendModeSheet` / `SendModeToolbar` | `ui/chat/widgets/send_mode.dart` | 三种发送落地方式 | 长按发送 | 弹层 / 浮动工具条 |
| `ChatHeader` | `ui/chat/chat_header.dart` | 浮动件顶栏 | 对话页 | 标题胶囊 + 状态行 + 模型胶囊 + ＋ |
| `SessionTile` / `DrawerConversationList` | `ui/shell/drawer/session_tile.dart`、`drawer_list.dart` | 会话行与分组列表 | 抽屉/侧栏 | 运行/待确认/未读/中断 |
| `CapsuleChoiceChip` | `ui/common/capsule_chip.dart` | 筛选胶囊 | 抽屉筛选 | 选中/计数 |
| `ModeSheet` / `ModeKey` | `ui/modes/mode_switch.dart` | 模式切换 | 抽屉品牌行 | 当前项打勾 + 启动项分段 |
| `IdentityBar` | `ui/shell/sessions_drawer.dart:1120-1264` | 抽屉底部身份条 | 抽屉 | 主机胶囊 + 两圆键 |
| `EngineFailureCard` | `ui/safe_mode/engine_failure_card.dart` | 失败卡 | 引擎页、会话空态 | 6 类失败 × 主次动作 |
| `StatusDot` | `ui/common/status_dot.dart` | 状态点（从不单独表意） | 全站 | idle/busy/ok/warn/error |

---

## 6. P0 复刻取舍

### 6.1 必须对齐（八项，按优先级）

| # | 主题 | dsh-Go 的做法 | Z-mo P0 要做到什么 |
|---|---|---|---|
| 1 | 对话工作台 | 过程行统一解剖：lead 图形（20）+ 标签（14/600）+ 预览（一行、右端渐隐）+ chevron；思考/工具/摘要同一套（`thinking_pill.dart:143-191`、`stream_row.dart`） | 思考、工具、diff、摘要共用同一行高与同一图标列；展开/收起 280ms 且不跳布局 |
| 2 | Composer | chrome 玻璃 28 圆角、1–6 行、单行 48 高、36 圆键作端盖、有草稿时长按可"接着说"（`composer.dart:37-46`、`199-200`） | 28 圆角 + 48 起 + 6 行封顶 + 发送/停止同键位；单行时发送键与胶囊同心，多行时独占一行 |
| 3 | 审批 / 提问 | 拒绝(outlined) / 允许本次(filled) / 更宽授权降为文字且居中（`approval_card.dart:201-291`）；命令用等宽井（`300-351`） | 三键层级不变；命令/路径必须等宽井；处理中按钮内交叉淡变 16 环；结果留原位 |
| 4 | 会话抽屉 | 品牌 + 新对话、搜索、引擎条、筛选（带计数）、按天分组、底部身份条（`sessions_drawer.dart:176-266`） | 保留"抽屉式整页"，但补：筛选计数、按天分组标题、长按操作表、多选、归档撤销 |
| 5 | 设置 IA | 搜索 + 概览卡 + 六组 + 行右现值（`settings_screen.dart:166-400`） | 重排为六组，加搜索（本地过滤）与行右现值；"行右值用警告色"表达"需处理" |
| 6 | 主题与动效 | OKLCH 推导 + 六预设 + 对比度守卫（`accent.dart:353-441`）+ 90–340ms 五档 | P0 只做明暗 + 字号 + 动效开关；但**动效五档与曲线口径照抄**，补 stagger 30×8、rise 8dp、sheetIn 380/out 260 |
| 7 | 空 / 错态 | 空态按引擎 phase 分支 6 种；失败卡给"一句原因 + 主次动作 + 可疑插件" | 补空态矩阵与失败卡；每个错误必须有"重试/日志/导出/改用其他"之一 |
| 8 | 状态可见 | 状态点 + 文字成对出现，颜色从不单独表意（`engine_status.dart:17-19`） | 胶囊、状态点、警告条都必须带文字；禁止只靠颜色 |

### 6.2 明确跳过（写清理由，避免被反复讨论）

| 跳过项 | 理由 | 若要做的最早时点 |
|---|---|---|
| 伙伴小屋 / 酒馆 | 独立内容域，与"本机 Agent 工作台"无关；数据模型与 IA 都要重开 | 不进 P0/P1 |
| 宠物（浮窗 + 栖息） | 需要系统悬浮窗权限与跨 App 渲染，与 P0 验收（流式掉帧 <5%）冲突 | 不做 |
| 鲸屿 / 社区 | 社区是服务端产品，本机版没有账号体系支撑 | 不做 |
| 远程主机 / 多主机切换 | P0 只做本机，远程是 P1；但**首启"运行位置"三选一的信息结构**建议保留占位（本机/远程灰置），避免 P1 重排首启 | P1 |
| 网页版界面（UiMode） | 桌面与 Web 产物，与 Flutter 手机端并行维护成本高 | 不做 |
| 多 backend（Claude Code/Codex…） | 需要另一套会话与审批语义；P0 只有 DSH 本机引擎 | 不做 |
| 玻璃模糊 / 壁纸染色 / 六套配色 | 中低端机模糊掉帧；P0 只需明暗 + 品牌蓝 | 不做（用分层替代） |
| QuickPanel（右侧快捷入口） | 手机单手不可达，且它的条目（网页/远程/插件/引擎/设置）Z-mo 已由顶栏与设置覆盖 | 不做，用"顶栏 ⋯ 菜单"替代 |
| 840dp 自适应三栏 | 手机竖屏 360–430，无场景 | P1（平板） |
| 模式系统（工作/伙伴/酒馆） | P0 只有工作 | 不做 |

### 6.3 对照 Z-mo 基线的差异清单（要改的页面/组件）

标记：**P0-必改**（M2 主路径前）· **P1-建议**（可放 M3）· **不采纳**（明确保留现状）。

| # | 对象（基线位置） | 现状 | dsh-Go 口径 | 建议 | 优先级 |
|---|---|---|---|---|---|
| 1 | 颜色 · 语义色（基线 §2.1.2） | 成功 `#147F44` / 警告 `#97600B` / 危险 `#C02A2A` | `#337250` / `#936123` / `#A54743`，且容器色成套 | 危险与成功降饱和到 dsh 档（危险 `#A54743` + 底 `#FFE2E0`；成功 `#337250` + 底 `#D9F0E1`）。理由：大面积状态卡不刺眼，且与"安静仪表盘"定位一致 | P0-必改（如已冻结视觉则列 P1） |
| 2 | 颜色 · 强调色（基线 §2.1.1） | 单档 `#2F55D4` + `accentSoft` + `accentPressed` | 六件套：seed / pressed / container / onContainer / bubble / glow | 补 `onAccentSoft`（强调弱底上的文字）与 `bubble`（用户气泡底，`#EBEFFC` 可直接用）；写清"用户气泡底 = accentSoft、文字 = text，不用白字" | P0-必改 |
| 3 | 表面（基线 §2.5） | 三层：bg / surface / surfaceRaised；禁玻璃 | 四层：chrome / sheet / card / pill（σ18/24/0/0 + 0.5px 发丝） | 不模糊，但**加两层语义**：`surfaceChrome`（顶栏 + 输入条，比 surface 亮 2–3%）与 `surfaceSheet`（抽屉 + 弹层）。否则顶栏、卡片、输入条全同色，一屏没有层次 | P0-必改 |
| 4 | 页面底（基线 §2.5） | 纯色 `#F5F6F8`，禁渐变 | 竖向渐变 `#EBF1FE → #F6F7FC` + 两团光晕 42%/38% | 维持禁渐变（性能），但把 dsh 的"70/25/≤5 色彩预算"写进基线作为硬约束，并在深色下用"surface 提亮 + 1px 描边"补层级 | P0-必改（只改文档约束） |
| 5 | 字重（基线 §2.2） | 400 / 500 / 600 | 只用 400 / 600（AOSP 无 Medium） | 二选一：①改两档；②保留三档但注明"500 在仅 Regular 的 ROM 上退化为 400，列表标题层级由字号与颜色保证"。建议 ②（改动小），并给 `listTitle` 用 600 的用例 | P0-必改（补规则） |
| 6 | 正文（基线 §2.2 / §4.5） | 消息正文 15/23 | 16/1.65（≈26.4） | 对话正文改 **16/26**；设置与说明保持 14/21、13/18。理由：手机上 15/23 偏密，dsh 的"可读优先"更接近目标体验 | P0-必改 |
| 7 | 动效（基线 §2.7） | 90/160/240/280/340 + 300 route + 2400 breath | 追加 sheetIn 380 / sheetOut 260 / slow 480 / stagger 30×8 / rise 8dp / press spring 150 | 补 `motion.sheetIn 380`、`motion.sheetOut 260`（弹层高度大时用）、`motion.stagger 30`（首屏列表错开，仅前 8 项）、`motion.rise 8` | P0-必改 |
| 8 | 引擎状态（基线 §2.1.3） | 7 态（未准备/准备中/启动中/运行中/已停止/异常/离线） | 10+ 态（+安全模式/试验期/整理文件/停止中/启动失败/崩溃/被系统杀/空间不足） | 扩表为 10 态，胶囊文案 ≤8 汉字；"安全模式/试验期"用警告色而非危险色；失败细分文案按 FailureKind 映射 | P0-必改 |
| 9 | 失败阈值（基线 §4.8 救援） | "连续 3 次启动失败"进救援 | 连续 **2 次**进安全模式；autoSafe 关闭且 strikes≥2 时启动不自动起 | 需产品决策：建议与 dsh 对齐 **2 次进安全模式**、**3 次进救援页**（两级，语义更清楚）。写进基线状态表 | P0-必改（决策项） |
| 10 | 顶栏（基线 §2.3 / §4.5） | 56 高单条：返回 + 标题 + ≤2 图标 | 无整条色带，浮动件：≡ / 标题胶囊（标题 + 状态行）/ 模型胶囊 / ＋ | 保留单条（Android 习惯、成本低），但把"状态行"做成标题下方第二行（12/17 次级 + 状态点），右侧放模型胶囊 + 新对话图标。即"两行标题"降级 | P0-必改 |
| 11 | 会话列表（基线 §4.4） | 置顶 / 最近两组；筛选带数字；长按四操作 | 置顶 / 文件夹 / 按天（今天/昨天/更早）；筛选四胶囊带计数；长按七操作 + 多选 | 补：按天分组标题、多选动作条（移动/置顶/归档/删除）、归档 SnackBar 撤销、行右侧"更多"；文件夹与分享跳过；"待处理"统一改称"待确认" | P0-必改 |
| 12 | 对话空态（基线 §4.5） | 一句引导 + 2×2 建议卡 | 按引擎 phase 分支的空态矩阵（6 种） | 建议卡保留，但空态要先过引擎状态判定：未运行→「启动引擎」；启动中→骨架 3 块 + 禁发；未准备→「去准备」 | P0-必改 |
| 13 | 思考块（基线 §4.5） | 折叠行 44 + 展开段落 + 左 2px 线 | 三行定高实时窗口（高度恒定，文字从底部进、写满一行整段上滑）+ 收起取首行预览 + 单一槽位切换 | 补"三行定高窗口"规格（`height = 3 × 行高`，只做位移），避免思考越长列表越抖；"思考 12 秒"改为"思考 · 首行预览"两态 | P0-必改 |
| 14 | 完成摘要（基线 §4.5） | "12 步 · 1 分 24 秒 · 8.2K tokens" | 按类聚合："执行 3 条命令 · 改了 2 个文件 · 读了 4 个文件"（失败数另计） | 两种摘要都要：过程类用 dsh 的按类计数（更有信息量），统计类（步数/耗时/tokens）作为次级；缺项隐藏 | P0-必改 |
| 15 | 设置 IA（基线**没有**设置中心整页，只有 §4.3 模型设置） | 五组：引擎/模型/权限/存储/关于（散落在页面稿与待确认项里） | 六组：AI / 能力 / 外观 / 通用 / 主机 / 帮助与关于；顶部搜索 + 概览卡 + 行右值 | 映射为：模型与账号→AI；权限/工具→能力；外观→外观；通用（界面/字号/动效/后台）→通用；引擎与存储→主机；关于/诊断→帮助与关于。补搜索（本地过滤）与行右现值 | P0-必改 |
| 16 | 引擎页（基线 §4.1） | 胶囊 + 端口/模型/release + 启停 | 状态环 + DSH/Node 版本 + 启停重启 + 终端日志卡（等宽、可复制、可导出）+ 诊断导出 + 重置/卸载 | 补"版本行（release · hash8）"、只读日志卡（折叠、复制、导出）、诊断导出入口；启停/重启沿用基线 | P0-必改 |
| 17 | 审批卡（基线 §4.7 / §5.3） | 拒绝 / 允许一次 / 本会话允许（§5.3 也写作"允许一次"） | 拒绝 / 允许本次 / 本对话都允许（文字降级、居中） | 术语统一为「允许本次」「本对话都允许」；补"命令井 + 理由三级 + 处理中 16 环 + 回执常驻" | P0-必改（术语） |
| 18 | 图标（基线 §2.6） | Material outlined（约 2.0 描边） | Phosphor Regular 1.5 描边 + Fill 选中 | 不改图标库；用"20/24 尺寸 + 圆端近似图标 + 统一角色映射"对齐观感；若要真 1.5 需打包 Material Symbols 变量字体（P1 评估） | P1-建议 |
| 19 | 手势（基线 §7 手势） | 抽屉从左缘 20 起手；左滑归档 | 抽屉跟手 1:1 + 速度落位弹簧；面板打开时返回键先关面板 | 补"返回键优先级：右面板 → 多选 → 抽屉 → 页面"；抽屉跟手用 `AnimationController.value` 直接改，不用预设动画 | P0-必改 |
| 20 | 精简模式 / 模式系统 | 无 | 五项可收起 + 模式弹层（含启动项） | 不采纳；但把"设置项收起后入口消失、数据保留"作为规则写入基线，供未来功能开关复用 | 不采纳 |

### 6.4 需要在基线上新增的 token / 状态（落地清单）

1. 颜色：`surfaceChrome`、`surfaceSheet`、`onAccentSoft`、`bubble`（或明确"用户气泡 = accentSoft"）。
2. 字阶：`type.chatBody`（16/26）、`type.statusLine`（12/17 + 状态点）、`type.eyebrow`（12/600/字距 0.8）。
3. 动效：`motion.sheetIn`（380）、`motion.sheetOut`（260）、`motion.stagger`（30，前 8 项）、`motion.rise`（8dp）。
4. 状态：引擎 10 态表（含 safe/probation/tidying/stopping/startFailure/crashed/killed/noSpace）；会话 5 态（运行中/待确认/未读/中断/普通）；审批 6 态（待处理/处理中/已允许/已拒绝/提交失败/已失效）。
5. 空态矩阵：会话 6 种（见 §3.6），模型 4 种（加载/空/失败/引擎停止），设置搜索 2 种（无结果/加载）。
6. 页面：**设置中心整页**（基线目前只有模型设置子页，缺"六组 + 搜索 + 概览卡 + 行右现值"的整页规格）。
7. 组件：`ZmoFailureCard`（失败卡）、`ZmoEmptyState` 的 phase 变体、`ZmoTurnSummary`（按类计数）、`ZmoThinkingTicker`（三行定高）、`ZmoFilterCapsule`（带计数）、`ZmoSelectionBar`（多选动作条）。

---

## 7. 证据索引（按主题）

> 路径相对仓库根 `/home/trae/research/dsh-Go`。行号对 commit `da15c4d` 有效。

| 主题 | 证据 |
|---|---|
| 首启判定 | `app/lib/ui/shell/root_gate.dart:59-102`、`404-416`、`477-505` |
| 引导步骤与步骤条 | `app/lib/ui/onboarding/onboarding_flow.dart:21`、`99-132` |
| 运行位置选择卡 | `app/lib/ui/onboarding/runtime_choice.dart:19`、`64-92`、`152-276` |
| 解包进度与失败 | `app/lib/ui/onboarding/runtime_setup_page.dart:24`、`113-130`、`141-148`、`178-355` |
| 首页与面板 | `app/lib/ui/shell/home_shell.dart:67-81`、`144-157`、`191-201`、`341-560`、`614-704` |
| 会话抽屉 | `app/lib/ui/shell/sessions_drawer.dart:94-98`、`176-266`、`397-465`、`493-596`、`619-738`、`875-944`、`990-1056`、`1120-1264` |
| 筛选胶囊 | `app/lib/ui/shell/drawer/drawer_filter_bar.dart:1-2`、`22-90` |
| 快捷面板 | `app/lib/ui/shell/quick_panel.dart:45-141`、`144-190` |
| 模式与启动模式 | `app/lib/state/app_mode_state.dart:15-53`、`app/lib/ui/modes/mode_switch.dart:29-66`、`89-191`、`221-269` |
| 精简模式 | `app/lib/state/slim_mode_state.dart:1-8`、`20-59`、`112-124` |
| 运行时状态 | `app/lib/runtime/runtime_bridge.dart:8-76`、`175-320`；`runtime_state.dart:54-96` |
| 引擎控制（重启/安全模式/自动启动） | `app/lib/state/engine_control.dart:17-35`、`84-111`、`113-125` |
| 引擎状态文案与环 | `app/lib/ui/engine/engine_status.dart:17-77`、`79-119`、`121-165`、`171-271`；`app/lib/ui/engine/engine_screen.dart:48-140` |
| 失败卡 | `app/lib/ui/safe_mode/engine_failure_card.dart:24-47` |
| 输入条 | `app/lib/ui/chat/composer.dart:37-46`、`199-200` |
| 发送三模式 | `app/lib/ui/chat/widgets/send_mode.dart:18-19`、`23-70`、`74-174` |
| 审批卡 | `app/lib/ui/chat/widgets/approval_card.dart:44-60`、`145-155`、`172-296`、`300-351` |
| 思考块 | `app/lib/ui/chat/widgets/thinking_pill.dart:31-54`、`134-192`、`259-293`、`333-398` |
| 完成摘要 | `app/lib/ui/chat/turn_summary.dart:12-41`、`44-70` |
| 顶栏 | `app/lib/ui/chat/chat_header.dart:34-57`、`116-128` |
| 设置中心 | `app/lib/ui/settings/settings_screen.dart:82-96`、`166-182`、`185-400`、`405` |
| 设置页表 | `app/lib/ui/settings/index/settings_pages.dart:54-118` |
| 主题 / token | `app/lib/themes/oklch.dart:9-13`、`100-109`；`accent.dart:18-39`、`124-263`、`353-441`；`palette.dart:34-122`、`217-430`；`semantic_colors.dart:10-45`、`182-360`；`surfaces.dart:21`、`223-320`；`app/lib/ui/theme/shapes.dart:9-90`；`motion.dart:10-76`、`141-202`；`typography.dart:8-36`、`186-302` |
| 打磨规范（视觉/动效/文案） | `docs/design/polish-guide.md:1-119`（视觉 8-40、动效 41-87、文案 88-108、组件 109-113、验收 114-119） |
| 主题包 token 全表 | `docs/design/theme-packs.md:40-120`（palette 令牌）、`120-190`（surfaces 材质参数） |
| 中文文案 | `app/lib/l10n/app_zh.arb:3817-3888`（发送）、`4135-4160`（审批）、`10074`/`10301-10305`（设置分组）、`10893-10975`（首启）、`11654-11660`（模式）、`16920-16922`（运行环境）、`17034-17168`（筛选/空态）、`17528`（快捷入口）、`24382`（网页界面） |

### 截图 / 素材路径

`docs/assets/` 下是功能宣传图（浅/深 × 中/英），**不是逐屏截图**，可用于对齐密度与配色观感：

- 自适应/宽屏：`docs/assets/f-adaptive-zh-light.webp`、`f-adaptive-zh-dark.webp`
- 远程主机：`f-remote-zh-light.webp`、`f-remote-zh-dark.webp`
- 网页版：`f-web-zh-light.webp`、`f-web-zh-dark.webp`
- 主题配色：`f-theme-zh-light.webp`、`f-theme-zh-dark.webp`
- 插话（发送模式）：`f-steer-zh-light.webp`、`f-steer-zh-dark.webp`
- 手机操控：`f-phone-zh-light.webp`、`f-phone-zh-dark.webp`
- 伙伴 / Hive / 分享：`f-companion-*`、`f-hive-*`、`f-share-*`（P0 跳过，仅作对比）

---

## 8. 未覆盖项与建议下一步

| 未覆盖 | 原因 | 建议 |
|---|---|---|
| 40+ 设置子页逐页走查 | 与 P0 无关的子页（宠物、语音、伙伴、插件席位、Hive）占比过半 | P0 只走「模型/权限/外观/引擎/存储/关于/诊断」7 页 |
| 真机手感（跟手、弹簧、键盘） | 只读源码，未运行 | M2 做"抽屉跟手 + 输入条增高 + 弹层"三项真机对照测试 |
| 无障碍细节（Semantics 全覆盖） | 仅抽查 | 抽 5 个页面做 TalkBack 走查（胶囊、审批、思考行） |
| 网页版与伙伴/酒馆视觉 | 已判定跳过 | 不做 |
| dsh-Go 的插件 UI 协议（`UI_PLUGIN*.md`） | 与 P0 无关 | 不做 |

---

## 9. 交付物

- 本报告：`research/dsh-go-ui-flow-report.md`
- 可浏览流程图：`research/dsh-go-flow-map.html`（单文件、无外链，含主流程 / 首启决策 / 状态机 / IA 树 / 对照清单 / 证据索引）
- 对照基线：`design/zmo-design-baseline.md`、`design/zmo-design-baseline.html`
- 交互 demo：`zmo-demo.html`
