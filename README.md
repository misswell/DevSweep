# DevSweep

DevSweep 是一个原生 SwiftUI macOS 开发者缓存清理工具，面向 Xcode、Rust/Tauri、Node、SwiftPM、Cargo、Gradle、Maven、Python、Go、Flutter、VS Code、Cursor 以及 OpenAI Codex、OpenCode、Claude Code、Goose 等 AI agent 开发环境。

当前版本为 0.1.93-beta.1

## 当前功能

- 在「磁盘发现 → 系统数据」选好分组，点「检查本组」即可只读查看占用，在 Finder 中定位可访问的目录。切换分组会保留本次结果，不会自动扫描。DevSweep 不会提权、重建索引或把这些结果加入清理。[系统数据总量](https://support.apple.com/zh-cn/guide/mac-help/mchl3d437fbc/mac)请在「系统设置 → 通用 → 储存空间」查看。
  - 「常用位置」包括录屏暂存、通用剪贴板归档和聚焦索引。请先另存需要的录屏，不要整目录删除剪贴板数据。
  - 「备份与固件」分别统计 [iPhone 和 iPad 本地备份](https://support.apple.com/zh-cn/108809)、iPhone 和 iPad 的固件下载目录。备份请通过 Finder 的「管理备份」处理。
  - 「系统运行」包括系统诊断报告、统一日志和虚拟内存文件。部分目录需要额外权限，无法读取时会显示原因。
  - 「壁纸与更新」包括个人和共享航拍壁纸、macOS 更新下载。不同系统版本的壁纸存放位置可能不同。
- 开启「深度扫描项目目录」后，「测试产物」会在已识别的私有验收工作区内单列 Go 编译缓存、有构建记录的 Go 测试程序、重复下载的 DMG 和重复的打包或验收 App。这些条目默认不勾选，支持按原路径加入常用清理。目录剩余大小扣除已单列项目，工作区本身、源码、Git 工作树、验收日志与发布原件保留。
- 清理前会复核缓存结构、程序标识或副本内容。DMG 必须同时匹配原件和 SHA-256 记录，App 会逐个比对文件和权限。占用不明、文件正在使用或镜像已挂载时自动跳过。为保护编译中的数据，检测到 Go 命令或该工作区仍在使用时会跳过 Go 缓存。清理后文件移到废纸篓，首次重新编译可能变慢。

- 「测试产物」支持勾选和批量清理已核实的 Xcode 模块缓存、索引与编译中间文件，例如 `SDKExplicitPrecompiledModules`。这些项目默认不勾选，可按原路径加入常用清理，开启定时清理后也会处理。请先退出 Xcode 并结束构建或测试。缓存会移入废纸篓，下次构建或索引可能变慢。测试报告、完整构建输出及基准数据仍需逐项确认，工作区的其余内容只显示占用。

- 「Chrome 本地 AI」可单独检测 Google Chrome 稳定版默认用户数据目录中的设备端生成式模型。普通扫描也会把已核实的版本列在「浏览器缓存」，不会加入批量、常用或定时清理。退出 Chrome 后可逐个版本移入废纸篓，下载偏好保持原样，浏览器仍可能重新下载。
- 要停止下载，推荐在 Chrome 地址栏打开 `chrome://settings/ai`，关闭「设备端 AI」。根据 [Google 说明](https://support.google.com/chrome/answer/16961953)，Chrome 会移除这些模型，关闭期间不会重下。重新开启后可按需下载，依赖本地生成式模型的功能会恢复。
- DevSweep 也提供可选的「禁止重新下载」开关。确认后直接修改该安装共享的 `Local State` 中[设备端 AI 用户偏好](https://chromium.googlesource.com/chromium/src/+/refs/heads/main/components/optimization_guide/core/model_execution/on_device_prefs.cc)。这是非官方方式，限定 Chrome 150 及以上、已识别的配置结构。写入结果不代表 Chrome 已执行，启动后请在浏览器中核对。发现管理策略、配置不可读或 Chrome 未完全退出时不会写入。不会自动修改系统策略、退出浏览器或申请权限。

- 普通扫描新增微信月度缓存、网易云音乐在线播放缓存、部分应用的网络与模型编译缓存，以及微信、QQ、腾讯电脑管家和 Codex 等应用超过 24 小时未修改的日志。默认不勾选，清理前复查文件占用。聊天附件和下载歌曲不在这些规则内。用户日志目录混有归档、符号链接或未知文件时，仅允许逐项检查。
- 深度扫描识别自托管 GitHub Actions Runner 的 Cargo 中间目录，以及构建日志目录中的 Xcode 缓存。普通扫描识别 T3 Code 的 Codex 下载缓存。这些项目默认不勾选。DeepSeek Harness 升级备份仅显示占用。

- 新增「磁盘发现」页：一次 `fts` 遍历为选中的根目录建立完整层级快照，内存中以扁平数组保存节点和父子索引，目录占用在后序汇总，硬链接按 (device, inode) 去重；本层列表、嵌套树图、类型统计和详情都读取同一份快照，切换图表或下钻不会重新扫描文件系统。按空间从大到小排列；包含隐藏目录，但不跟随符号链接、不跨卷遍历。默认阈值为 100 MB，可调整为 10 MB–10 GB；不完整的统计也不会被阈值隐藏。每个条目展示分类（已知缓存、项目生成物、开发环境、AI 模型、系统管理、未识别）、识别证据、修改时间和「≥ 实际占用」提示，并汇总隐藏项、被过滤项、符号链接、跨卷跳过与权限诊断。可以逐层进入或返回上级查看，路径与阈值会持久化，也可以临时忽略条目后恢复；低于列表阈值的条目仍进入图表和类型统计，保证面积与合计不被阈值截断。
- 磁盘发现页默认展示多层嵌套矩形树图：子目录和文件直接嵌套在父图块内，最多 5 层（可调 2–8 层），面积严格按分配大小计算；过小的图块合并为「其他」，达到图块预算后剩余子树总量仍完整保留。布局使用归一化坐标，在后台线程计算，窗口缩放、切换深度会取消旧请求并丢弃过期结果；悬停和选中只更新覆盖层，不重新布局。命中测试使用 32×24 空间分桶，优先命中最深层图块；单击选择、双击进入目录、方向键在可见图块间移动，进入和返回都在同一份快照内完成。搜索高亮匹配图块但保持面积比例，不会把搜索结果当成真实占用比例。配色按分支分配色相、按深度降低亮度，分类只作为辅助标识。还提供「当前层」矩形树图和多层环形图：面积和角度严格按本层直接子项的分配大小计算；环形图每层占用独立半径，子层扇区严格落在父层被展开图块的角度范围内，父目录与子目录不会重复累计，下钻时把离开的层压成内圈、回跳时按层截断。超出 300 项的部分合并为「其他」，只保留真实总量和成员数，明细按占用降序分页显示（默认 50 项，可在组内搜索），不为超大目录常驻整尾成员 ID。图表数据是一份按扫描结果构建的快照，悬停、选中只改画布内部状态，不会重新排序整层目录；支持搜索、单击选择、双击进入目录和面包屑返回。文件类型分布可在「当前层」与「整层递归」之间切换，并在占用与数量之间切换：递归模式覆盖子树内全部常规文件，包目录（`.app`、`.xcarchive`、`.mlpackage` 等）整体归类为对应类型并继续遍历，使包内文件与包外文件共享同一份 inode 去重，包数量单独计数；普通目录自身不计数，不跟随符号链接、不跨卷，跨卷跳过和取消都会标记为不完整，有条目上限且可取消。图表使用 SwiftUI Canvas 绘制，不会为每个文件创建视图。
- 磁盘发现页默认只读：未知、系统管理、开发环境和 AI 模型条目无法加入清理。只有内置缓存规则或项目生成物规则明确识别的条目，才能在详情中显式加入本次清理；加入后仍需在清理列表确认，执行前会重新验证路径、白名单和文件身份。清理完成后自动重新测量当前发现目录。
- 新增「后台进程」页：扫描运行中的 iOS Simulator、独立的 agent-browser/无头测试浏览器、旧版 Codex 崩溃报告，以及运行超过一小时的 mas 查询任务；展示运行时间、PID、进程树、RSS 合计和识别依据。默认不勾选，用户确认后关闭或结束所选任务；模拟器通过单设备 `simctl shutdown` 正常关机并保留数据，进程树只发送 SIGTERM。执行前重新核验进程启动时间、用户、可执行文件和进程树，状态变化时跳过；构建/测试期间保护模拟器，安装任务、当前应用及其祖先进程受保护，不按运行时长清理一般 Node/Python/MCP 服务。
- 按 Xcode、CoreSimulator、XCTest、Docker、项目生成物、包管理器、语言工具链、CI/CD、AI/ML、JVM、IDE、数据库工具和 API/调试工具分类展示占用，并按空间从大到小排列。
- 「项目构建物」把同一 Git 仓库中的生成物按子目录展开，未使用 Git 的项目按项目标识归组。父级复选框可以选择当前结果中整组可批量清理的条目，折叠的子项也会选中，部分选中用短横线表示。Git 跟踪的文件及其目录显示为受保护，清理前再次核对索引。
- 深度扫描识别 `/private/tmp` 直属的自定义 Xcode DerivedData 和独立 `.xcresult`。缓存、编译输出和测试结果可以分别确认，保留归档目录，检测到 Xcode、构建或测试活动时跳过。
- 扫描常见开发者缓存白名单，不扫描照片、文档、邮件或整个磁盘；目录占用使用 macOS `du` 校准，避免只读到目录元数据而漏报大缓存。
- 默认发现 `~/Code`、`~/Projects`、`~/Developer`、`~/Development`、`~/Work`、`~/src`、`~/workspace`、`~/www`、`~/GitHub` 以及存在时的 `~/.codex/worktrees`、`~/.claude/worktrees`，也支持添加多个项目根目录并持久化保存；不会把整个 `~/.codex` 或 `~/.claude` 当作项目根。
- 深度扫描项目目录，查找 `target`、`node_modules`、`.build`、`Pods`、`build`、`build-*`、`dist`、`output`、`release-v<版本>`、带版本号的项目发布包、`.next`、`.turbo`、`.dart_tool`、Python 缓存、测试产物等生成物；Xcode 自定义 `build-*` 目录必须同时位于 Xcode 项目根目录并具备多个 DerivedData 特征，避免按名称误报。
- Rust `cargo` 的 `target` 不再只报一个巨大条目，而是按 artifact 拆分：`deps`、`incremental`、`build`、`.fingerprint`、`examples`、`doc`、`package`、`bundle`，并区分 `target/<profile>` 与交叉编译的 `target/<triple>/<profile>`，标题形如 `deps · debug · pdfcraft`；`incremental`/`doc` 视为可直接清理，其余按「建议确认」处理。拆分用一次 `du` 批量测量并利用 macOS du 的硬链接去重，避免 `deps` 与 `incremental` 共享 inode 时重复计算空间；`target` 下的自定义输出目录（如打包暂存）仍单独列出，不会消失。扫描和删除前都会用 cargo 的 `.cargo-lock` flock 二次确认：构建进行中整组标为「正在构建」并禁止勾选，删除侧遇到构建中的 target 会直接跳过该项。
- Rust/Tauri profile 顶层的静态库（`.a`）、Rust 库（`.rlib`）、动态库和可执行文件也会独立列出，解决 `src-tauri/target/debug` 只剩最终输出时漏扫；均标为“建议确认”，支持加入常用清理。扫描和删除同时检查 `.cargo-lock`、`.cargo-build-lock`、`.cargo-artifact-lock`，有构建锁时禁止清理。Electron 的 `node_modules/electron/dist` 计入外层 `node_modules`，不重复列出或计数；清理后需恢复依赖才能运行 Electron。
- 修正 `target` 的分类优先级：cargo 会写入 `CACHEDIR.TAG`，具名规则现在优先于该标签，`target` 始终按 Rust 项目归类，不再被误判为「其他开发缓存 / 可直接清理」；同名目录按内容判归属：有 cargo 证据（`.rustc_info.json`、cargo 签名 `CACHEDIR.TAG`、profile 下的 `.cargo-lock`/`.fingerprint`）或同级有 `Cargo.toml` 才归 Rust；有 `classes`/`generated-sources` 等 Java 构建输出特征的归 JVM；同级有其他项目标志的归「项目生成物」；无证据时不按名字误报。
- 识别 Xcode `ModuleCache`、`SourcePackages`、Preview、源码控制缓存，以及按 UUID 拆分的 XCTest 克隆设备和 CoreSimulator 设备。
- 读取 npm、Cargo、Go、pip、uv、Poetry、Gradle 等自定义环境变量和 npm 配置，尽量覆盖不在默认路径的缓存。
- 覆盖 Docker 官方 CLI 可回收的未使用镜像、已停止容器、未使用卷和 Build Cache，并显示 Docker Desktop 虚拟磁盘占用；虚拟磁盘只读，Docker CLI 清理需单独确认且不能从废纸篓恢复。
- 覆盖 Deno、Corepack、Playwright、Puppeteer、rustup、Conda、Bazel、Android SDK、NuGet、mise、asdf、ccache/sccache、Hugging Face、PyTorch、Whisper、Keras、TensorFlow Hub、Ollama、LM Studio 及 JetBrains/Android Studio 日志等常见开发工具数据；同时识别各工具的自定义缓存环境变量。
- 增加 AI Agent 分类：识别 OpenAI Codex 日志数据库、OpenCode 的 XDG 缓存/日志及 macOS Library 兼容路径、Claude Code 调试日志，以及 Goose updater 缓存；支持 `CODEX_HOME`、`XDG_CACHE_HOME`、`XDG_DATA_HOME` 和 `CLAUDE_CONFIG_DIR` 自定义位置；只清理可重建缓存、日志和更新下载，不触碰 Codex 目标/记忆/队列/线程历史、OpenCode 数据/配置/状态/仓库、Claude Code 项目/历史/凭据/任务状态或 Cline 的 VS Code globalStorage。
- 增加 Claude Code Router 请求日志分类：识别 `~/.claude-code-router/app-data` 下按 UUID 分片的 `request-log-bodies` 和 `request-logs.sqlite`，按 24 小时保留窗口就地裁剪——删除过期日志行及其正文、清理已无任何日志引用的残留正文，并执行 VACUUM 回收 SQLite 空闲页和 WAL；不把目录整体移入废纸篓，最近 24 小时的日志和仍被引用的正文都会保留，默认不勾选且不能从废纸篓恢复。
- 补充 npx、Ruby/Bundler、node-gyp、VS Code/Cursor 扩展安装包、前端工具链、云 CLI、Terraform/Helm、Cypress/Selenium 和多平台 Xcode DeviceSupport；系统级 CoreSimulator/Xcode 缓存只读展示为手动处理。
- 补充 nvm、Volta、SonarQube、pnpm registry 元数据、SwiftPM XDG/旧缓存、Scala/sbt/Ivy/Coursier/Metals，以及 Instruments、SourceKitService 和 Xcode Previews 缓存；同时覆盖 Lingma、Trae CN、Windsurf、Zed、OpenCode Desktop、Nova 等开发工具的明确缓存叶子，并识别 NVM_DIR、VOLTA_HOME、SONAR_USER_HOME、COURSIER_CACHE 和 CocoaPods 自定义目录。
- 「Xcode 空间」按可重建、需确认和手动处理展示 13 类占用。点「查看设备」可优先核对设备名称、系统版本、上次使用时间、占用和删除影响。近 7 天用过或占用不足 100 MiB 的设备建议保留，闲置满 30 天或不可用的设备提示核对。没有使用记录不会被当作闲置。删除设备会永久移除其中的 App 和数据。仅需释放内存时，可在「后台进程」中关机并保留数据。
- 普通列表和「Xcode 空间」支持仅选可重建缓存。分类清理只处理已选项，设备、运行时、归档与 DeviceSupport 要逐项确认。运行中、未登记或状态无法核实的设备受保护。设备与运行时共用扫描清单，运行时单独计量，保留平台最新版、有关联设备或依赖不明的版本。清理使用单个标识符调用 simctl，执行前复核、执行后验证，绝不直接删除设备目录或镜像。
- 参考 PureMac 与 dusty 补齐扫描盲区：Safari / Brave / Arc 浏览器缓存，Slack / Discord / Signal / Telegram / Teams / Zoom / Spotify / Obsidian 的可重建缓存与更新安装包，Unity 导入缓存，以及 `~/Library/Mail Downloads` 邮件附件；Spotify 离线缓存与邮件附件标为「建议确认」，不默认勾选。Go 模块缓存仍由既有 `go/pkg/mod` 规则整体覆盖。
- 新增「清空内容」清理语义：`~/Library/Caches`、`~/Library/Logs`、`~/.Trash`、`~/Downloads` 以清空子项的方式处理，目录本身保留，子项逐个移入废纸篓；一律默认不勾选，执行前重新核验目录身份与白名单，身份变化或目标不是目录时拒绝。
- Time Machine 本地快照：扫描 `tmutil listlocalsnapshots`，逐条列出并可用 `tmutil deletelocalsnapshots` 删除；只处理 `com.apple.TimeMachine.*`，`com.apple.os.update-*` 更新回滚点永不进入候选；删除后重新列举确认真正消失（tmutil 可能返回 0 却没删），日期参数严格校验，永不默认勾选。
- 展示 APFS 可清除空间：磁盘栏在「可用 / 已用」后追加「可清除 X GB」（`volumeAvailableCapacityForImportantUsage` 与 `volumeAvailableCapacity` 的差额），这类空间由系统按需回收，只做展示、不参与清理。
- 新增只读的大文件 / 旧文件发现：按大小阈值与「超过 N 天未修改」两个独立条件筛选，跳过系统目录与废纸篓、不跟随符号链接、有数量上限并可取消；结果在「磁盘发现」页勾选「大文件 / 旧文件」后以纯只读列表展示（只提供在 Finder 中显示，不提供删除按钮），永不默认勾选、不进定时清理。
- 动态发现 Electron / Chromium 系应用缓存：扫描 `~/Library/Application Support/<App>/{Cache, Code Cache, GPUCache, DawnGraphiteCache, DawnWebGPUCache, ShaderCache}`（含 `session/` 子目录），覆盖 QQ、钉钉、飞书、网盘、各类桌面客户端等无统一命名的应用；`Local Storage`、`IndexedDB`、`Session Storage`、`databases`、`Service Worker` 一律不碰，IDE 宿主与系统容器目录跳过。
- 覆盖 Edge、Firefox、Google 应用、媒体分析、剪映和自定义 Chromium 资料目录缓存；跨 Caches、Application Support、Containers、Group Containers、HTTPStorages 和临时目录识别 Sparkle/Squirrel 等软件升级残留，系统级位置仅展示为手动项；存在项目标志时识别项目运行日志与 Nacos 日志。
- 项目扫描覆盖 `.terragrunt-cache`、`.astro`、`zig-out`、`.cxx`、项目内 DerivedData、monorepo marker 和有效 `CACHEDIR.TAG`；如果扫描根自身是 `node_modules`、`target`、`build`、`dist`、`vendor` 等生成物容器，会跳过其内部项目发现。对 Composer `vendor`、.NET `bin`/`obj` 和通用 `build` 必须先验证项目标志，避免按同名目录误报源码或运行时文件。
- 识别项目内模型缓存：`tools/models/cache`、`models/`、`checkpoints/`、`weights/` 等目录只有在包含 HF 下载回执（`.cache/huggingface` + `config.json`）或 `config.json` + 权重文件（safetensors、gguf、onnx、pt、mlpackage 等）时才归入 AI/ML「建议确认」；为这类容器把默认扫描深度放宽到第 7 层，普通 `cache` 目录不会按名称误报，删除后模型需要重新下载或重新转换。
- 识别 CoreSimulator 设备，通过 `xcrun simctl delete` 删除，避免直接破坏设备注册。
- XCTest 克隆设备按动态状态展示：明确 UUID 命名的 clone 在未检测到 XCTest/UI 测试运行时显示「可安全清理」并默认勾选；检测到 `xcodebuild test`、`test-without-building`、`xctest`、`XCTRunner` 或 `XCTestAgent` 进程时显示「正在测试」并禁止勾选清理；无法确认进程状态时保守显示「无法确认状态」，同样禁止自动清理。标题只显示 8 位短 UUID，完整路径放在详情中；XCTestDevices 根目录或未识别内容永远保持「建议确认」不默认勾选。
- 清理 XCTestDevices 项目前会重新检测一次测试进程（TOCTOU 二次确认，一次批量清理只检测一次）：扫描后启动的测试同样会阻止删除，被阻止的 clone 不影响同批次普通缓存继续清理；CoreSimulator 设备独立通过 simctl 管理，删除前同样检查设备与构建/测试状态。
- 提供 `deploy/ios-project-template/`（`scripts/test-ios.sh`、`scripts/ensure-scheme-serial.sh` 与 Agent 规则文本），用于在 iOS 项目内固定单 Simulator 测试：自动探测 workspace/project/scheme，固定 `-parallel-testing-enabled NO`、`-maximum-parallel-testing-workers 1`，只复用已有 Simulator、绝不 `simctl create`，从源头避免并行测试持续制造 XCTest clone。
- 对 Xcode Archives、iOS DeviceSupport、SourcePackages、XCTest 克隆设备、项目生成物、自定义 `build-*` DerivedData 和版本化 Release 暂存目录标记为“建议确认”或“手动处理”；包含 Release App/归档或安装包的目录不会默认勾选。
- 扫描过程中显示当前路径、已检查数量、跳过数量和权限异常；扫描完成后可查看实际扫描范围和诊断详情。
- 目录占用统计会检查 `du` 的退出状态、超时和错误输出：存在无法读取的子树时，列表显示「≥ 至少占用」并标注原因，扫描摘要和详情给出统计不完整项数，不再把部分结果当成精确值；`du` 的错误按路径归属到具体目录，一个目录读不到不会把同批次的其他目录一起降级，只有无法归属时才保守按下限处理；单个文件缺少 `fileAllocatedSize` 时退回 `lstat` 的磁盘块数，两者都读不到才记为「无法统计」，真正的 0 字节文件仍是有效的完整测量结果；统计超时只保留已测到的部分，不会退回更慢的逐文件遍历；`du` 不可用时回退遍历会按 inode 去重硬链接并记录跳过项。
- 图表不掩盖统计缺口：测量不完整的图块用虚线描边、合计与所属分类标注「≥」下限，「其他」分组内的下限项会把整块标为下限；「0 B 的空条目」与「无法统计的条目」分开展示，后者在详情里逐项给出原因。真实磁盘验证：`~/Library/Caches` 的 9 个受保护目录按「无法统计」列出而不是被算成 0 B。
- Cargo 已解压源码、Cargo Git、NuGet、Dart/Flutter 依赖目录和自定义 `DENO_DIR` 按 `review` 展示，默认不勾选；近期刚修改的低风险缓存也不会自动勾选。
- 普通目录清理前会重新检查目标是否仍存在、是否发生 symlink/路径替换、是否落在危险根目录或当前白名单中；检查失败只记录该项失败并继续处理其他项目。
- GitHub CLI、pnpm 和 uv 优先使用官方清理命令，并在执行前检查工具进程、白名单、缓存根目录和超时；命令型清理不会进入废纸篓，默认不勾选。
- 每个项目都提供操作下拉菜单，可加入白名单/常用清理、在 Finder 中打开目录、复制完整路径或单独清理；加入白名单后条目立即从当前结果消失并清除勾选状态，不需要重新扫描；移出白名单会立即从最近一次扫描结果恢复；长路径可悬浮查看。
- Yarn 和 Maven 缓存通过「按包清理」预览每个版本。在「白名单 → 依赖保护规则」添加 Yarn scope（`@company`）或包名（`@company/ui`），也可以添加 Maven groupId（`com.company`，含子组）或坐标（`com.company:sdk`）。规则覆盖今后下载的各版本。Maven 本地安装的制品及 Git 跟踪的依赖自动保留；来源待确认的版本默认不勾选。只处理确认选中的版本，执行时复核白名单、文件身份、Git 跟踪和包管理器活动状态。
- 批量保护依赖时，搜索包名或下载来源，点击「全选当前结果」和「加入白名单」。同一包的多个版本合并成一条规则。「待确认」中已识别的包也能加入白名单，清理仍需单独确认。
- 「常用清理」区分收藏与清理授权：node_modules、DerivedData 等可再生成目录、已识别的软件更新安装包及 Rust 编译输出可长期授权移入废纸篓；清理后同一路径重新生成仍可一键清理，每次执行前重新捕获 FileIdentity。模拟器设备可按 UDID 收藏，每次必须单独确认永久删除；不会进入「一键清理缓存」，删除前重新核验设备登记、目录身份、关机状态及构建/测试活动，状态不明时跳过。设备删除后收藏保留并标记失效，同名新设备不会继承授权。系统级模拟器和 Xcode 文档缓存仅收藏供查看及手动处理，不会自动提权或清理。白名单与常用清理互斥，加入白名单后移除冲突的固定收藏，智能规则跳过受保护的路径。
- 侧栏新增「概览」（全部项目 / 常用清理 / 白名单）与分类两级导航；白名单拥有独立页面，可逐条移出；常用清理页面无需完整扫描即可即时刷新快照。刷新默认按占用大小排序（可切回按加入时间，选择会记住），还没量到的行排在最后，逐批到达时只补大小不变的顺序，列表不会反复跳动；目录占用合并成少量 `du` 调用、单个文件直接读属性，可清理项先发布、模拟器登记在其后查询，15 秒内重复进入不重新遍历目录树；刷新只是核对磁盘占用，删除自己会重新核验路径与身份，因此刷新或普通扫描进行中清理按钮依旧可用。
- 侧栏分类默认按「可清理容量」从大到小排列，分类标题右侧显示该分类排除手动处理项后的可清理大小，副标题同时给出总项数与可清理项数；通过分类标题右侧的排序菜单可以在「按可清理容量」和「默认顺序」之间切换，选择会记住。相同容量按固定分类顺序排列，避免扫描后同容量分类来回跳动。
- 常用清理支持扫描识别的软件更新安装包（例如 `update.zip` 和 updater 目录中的版本化 ZIP），以及已确认 Cargo target/profile 中的编译输出文件：只授权所选文件的完整路径，不清理整个父目录；同一路径重新生成可继续清理；旧版收藏保留原行为，安装包升级导致版本号变化时，会自动匹配同一更新目录中唯一的新版本文件（父目录必须一致，多个候选时不自动选择，旧文件仍存在时保持精确路径）。普通文档、数据库和其他未识别文件不支持加入，旧目录授权不会自动扩展到文件。
- 在「应用缓存」中加入常用清理时，默认只收藏当前路径。可预览并授权「智能收藏」，匹配同渠道 Edge 更新包、同一更新器目录中仅版本变化的安装包，以及微信开发者工具不同标识下的同类编译缓存（可能跨账号）。普通目录和未识别的路径仍按原路径处理。
- 在「常用清理」的 ⋯ 菜单中可升级已有收藏。同一规则下的固定收藏会合并，展开可排除或恢复单条路径。移除规则不会删除文件。清理后规则保留，菜单栏和定时清理也使用这些规则。智能匹配会跳过相关应用或更新程序运行中、最近 30 分钟创建或修改、无法核验或受白名单保护的项目。开启定时清空废纸篓时，移入废纸篓的文件也可能被永久清除。
- 「全选当前显示」只作用于当前可见条目（列表头提供三态 checkbox）。侧栏分类决定清理范围：「全部项目」覆盖全部，分类页只覆盖该分类勾选的项目，概览卡、列表头计数、底部「已选 N 项 · 大小」与「清理 N 项」按钮、以及「加入常用清理 / 加入白名单」都跟着当前分类切换，避免在分类页一键清理到没看到的其它分类；切换分类不会取消其它分类的勾选，底部会提示「其它分类还有 M 项保持勾选」。列表过滤器（只看已选 / 常用清理 / 只看大于指定大小，阈值 100 MB～1 GB 下拉可选、默认 1 GB，勾选状态与阈值会记住）只决定显示内容，永远不改变清理范围。迷你模式没有侧栏，清理范围是所有分类里勾选的项目。
- 重新扫描期间保留上一次结果并在顶部显示进度，勾选与清理操作暂时禁用，新报告完成后一次性替换，避免界面闪空。
- 支持迷你模式：以 360×640 的手机式竖屏窗口隐藏侧栏和说明卡，只保留扫描进度、缓存列表、选择、扫描和清理操作，并记住上次模式；从迷你模式切回普通模式时会根据窗口所在屏幕边缘向内展开，避免超出屏幕。
- 设置页新增显示方式：可以隐藏 Dock 图标并继续在菜单栏运行，也可以单独关闭菜单栏图标；隐藏 Dock 图标时菜单栏图标会自动保留且不能关闭，避免应用失去入口。菜单栏菜单可打开主窗口、立即扫描、清理常用项、查看下次 / 上次自动清理时间和退出，窗口关闭后应用仍驻留菜单栏。
- 设置页新增开机启动：开启后通过系统登录项在登录时静默启动，只驻留菜单栏，不自动创建主窗口；手动打开应用仍会正常显示窗口。登录项状态始终以系统为准，需要批准时会显示提示并可直接打开系统登录项设置。
- 设置页新增定期自动清理：可按 1–24 小时的时间间隔，或每天指定时间自动扫描并清理「常用清理」中已长期授权的项目。只处理普通缓存、可重建的测试缓存、已核实的验收产物、Rust 编译输出和更新安装包，不会自动删除模拟器设备、手动项目或白名单路径；自动执行需要应用保持运行，错过的计划会在下次启动后补跑，也可以在设置中立即运行一次。扫描与清理仍会重新核验文件身份、白名单和删除安全规则。还可选择清空废纸篓，并指定「扫描前清空」或「清理后清空」：默认关闭，开启时先二次确认，执行时永久删除本机及外接磁盘上属于当前用户的废纸篓内容（包括手动删除的文件），废纸篓目录本身保留；符号链接废纸篓会被拒绝，单个项目删除失败不会阻塞其余项目。
- 勾选仅用于批量清理；设置页支持显示方式、开机启动、定期自动清理，以及手动检查和执行在线更新。设置窗口由应用直接托管，菜单栏的「设置…」与 `Cmd+,` 都能稳定打开，不依赖 SwiftUI `Settings` 场景或主窗口是否可见。
- 会按目录完整路径记住上次的勾选状态，下次扫描或启动后可以直接继续清理。
- 普通目录优先移入 macOS 废纸篓，便于恢复。
- 支持从 GitHub Releases 检查在线更新；只接受带 SHA-256 digest、Developer ID 签名并通过 Gatekeeper 校验的安装包，由独立更新程序原子替换、重启和失败回滚。验证阶段的外部命令会边执行边读取 stdout/stderr，并统一带 120 秒超时；不会因为 `codesign` 等系统工具输出填满管道而永久停在「正在验证并准备安装」。

## 构建

要求 macOS 13+、Swift 5.9+：

```bash
swift build
swift test
```

本地验证只运行 SwiftPM 测试和编译，不生成或交付临时签名 App。正式发布需要 Developer ID 签名和 Apple 公证，由 GitHub Actions 完成：

```bash
git tag v<version>
git push origin v<version>
```

`scripts/build_app.sh` 默认拒绝没有 Developer ID 的构建，避免误把临时签名包上传到 Release。发布前必须确认 `codesign` 显示 `Developer ID Application`、`spctl` 通过且 `xcrun stapler validate` 成功。在线更新要求 Release 资产使用 `DevSweep-<version>-macos.zip` 文件名，并保留 GitHub 自动生成的 SHA-256 digest。包含在线更新功能的首个版本之前，旧安装需要手动安装一次。

依赖缓存回归可用 `swift test --filter DependencyCacheCleanupTests`。覆盖同包多版本批量保护、规则持久化、相邻命名空间、未来版本、本地安装或缺少下载记录的 Maven 制品、预览后变更的下载状态、Git 跟踪变化、活动进程和包含白名单子项的整目录删除。测试只使用临时仓库；真实私有仓库和已安装版本升级需另行验证。

用 `swift test --filter FileDistributionTests` 检查发现页的 20 万条目快照。分批筛选后的排序、同名同大小条目的顺序及「其他」的数量、大小和下限标记应与完整排序一致。

Chrome 回归可用 `swift test --filter ChromeModel`。覆盖新旧模型目录、版本与权重校验、未知文件、链接、白名单、运行状态、配置变更和开关往返。仅在临时目录验证写入与移动。真实浏览器重启后的设置生效、模型移除、重新下载和系统权限切换需另行验证。

模拟器回归可用 `swift test --filter "Simulator|XcodeSelection|XcodeStorageOverview|XCTestActivity"`。覆盖旧勾选恢复、分类与逐项计划、活动变化、目录重定向、设备关联不明、镜像重复统计和删除后仍有登记等情况。测试使用临时目录与模拟命令，真实设备删除和镜像卸载未做破坏性验证。

用 `swift test --filter 'AppResidue|TrashContentsCleanupTests'` 检查应用缓存与日志。微信月份或账号不匹配、日志近期写入、缓存混入其他文件、文件在用或占用未知时应跳过。用户日志目录混有发布 ZIP 或链接时，清空操作必须在移动第一项前拒绝。真机另需在具备容器读取权限的环境核对微信与网易云音乐的实际目录。

应用缓存漏扫和误报回归可用 `swift test --filter ScannerCoverageTests`。覆盖应用多资料目录、更新包和解包目录、视频渲染中间帧、Colima 虚拟磁盘及开发临时工作区。账户存储、离线数据和符号链接保留原有保护。

发版前用 `swift test --filter 'RunnerCacheTests|ScannerCoverageTests'` 检查以下场景。系统将 `/private/tmp` 标准化为 `/tmp` 时仍能发现 Xcode 缓存，两种路径报告的进程占用都应阻止清理。Runner 缺少构建锁或 Git 已跟踪产物时应拒绝清理。构建日志中的归档、发布成品和验收证据不作为缓存列出。真实环境另需在深度扫描中核对目录和占用，自动化测试不删除真实构建文件。

使用 `swift test --filter Acceptance` 检查验收工作区。存在 Go 编译缓存、测试程序及重复打包文件时只列出证据齐全的子项。检查混入未知文件、Git 工作树、硬链接和符号链接、原件缺失、签名内容不同、目录身份变化、常用清理重启恢复、镜像已挂载与同批部分占用。可将 `DEVSWEEP_INSPECT_ACCEPTANCE` 设为一个实际验收工作区的绝对路径做只读核验。实机列表交互、移入废纸篓与还原需另行验证。

使用 `swift test --filter ScannerCoverageTests` 检查「测试产物」。深度扫描发现自定义 DerivedData 中的模块缓存时，应可勾选、加入常用清理并在重启后保留原路径。缓存标记失效、目录被替换、命中白名单、Xcode 运行中、工作区在用或活动状态不明时应拒绝清理。发布成品和测试报告不得通过缓存授权清理。真实环境还需验证列表交互、移入废纸篓和重新构建。

项目清理失败和清空废纸篓失败时可分别选择「下次不再提醒」，也可在设置中重新开启对应提醒。关闭一种提醒不会隐藏另一种失败，偏好会跨重启保存。回归测试位于 `AutoCleanupScheduleTests`。

正式 Release 使用 `.github/workflows/release.yml` 在 GitHub Actions 上完成，不依赖发布电脑的钥匙串。该 workflow 复用现有项目的仓库 Secrets：`APPLE_CERTIFICATE_P12`、`APPLE_CERTIFICATE_PASSWORD`、`APPLE_ID`、`APPLE_APP_SPECIFIC_PASSWORD`、`APPLE_DEVELOPER_ID` 和 `APPLE_TEAM_ID`。推送符合版本格式的 tag 后，Actions 会自动测试、签名、公证、装订票据、校验并创建 Release。

GitHub Actions 的 tag 发布还需要配置仓库 Secrets：`APPLE_CERTIFICATE_P12`、`APPLE_CERTIFICATE_PASSWORD`、`APPLE_DEVELOPER_ID`、`APPLE_ID`、`APPLE_APP_SPECIFIC_PASSWORD` 和 `APPLE_TEAM_ID`。workflow 会导入 Developer ID 证书，完成签名、公证、staple 和 Release 资产上传。

也可以直接在 Xcode 中打开 `Package.swift`。

## 设计依据

本项目的路径白名单和交互策略参考了公开项目：

- [k-angama/macOS-dev-cache-cleaner](https://github.com/k-angama/macOS-dev-cache-cleaner)：SwiftUI 分类扫描、白名单路径、工作区生成物和安全访问思路。
- [MacPaw/cleanmymac-cli](https://github.com/MacPaw/cleanmymac-cli)：分析/预览/交互确认、按年龄和风险处理项目生成物的思路。
- [jemishavasoya/dev-cleaner](https://github.com/jemishavasoya/dev-cleaner)：开发工具缓存覆盖范围。
- [riponcm/Jharu](https://github.com/riponcm/Jharu)：Docker、AI/ML 模型、Playwright/Puppeteer、Conda 等开发者数据覆盖，以及按安全等级解释清理后果。
- [georgekhananaev/spark-clean](https://github.com/georgekhananaev/spark-clean)：Docker/Ollama 使用官方 CLI、命令型清理不可恢复的安全提示和 review-first 流程。
- [tw93/Mole](https://github.com/tw93/Mole)：多语言工具链、系统级 Xcode 缓存和带项目标志保护的生成物覆盖思路。
- 系统数据的只读检查范围参考了 [Mole 的设备固件目录](https://github.com/tw93/Mole/blob/2ef41e552133b6d9fdd543529f65f90f5f002e9d/lib/clean/user.sh)、[macos-sysdata 的系统目录](https://github.com/Jarvis322/macos-sysdata/blob/f572721757dbe8c9906607f4ca127925fa1f3a7f/Sources/SysDataMenu/Probes/SystemProbes.swift)和 [LiveDesk 记录的航拍视频路径](https://github.com/yoshidan/LiveDesk#readme)。
- [momenbasel/PureMac](https://github.com/momenbasel/PureMac)：IDE、语言工具链和可重建缓存分类思路。
- [openai/codex](https://github.com/openai/codex/blob/82099786163f3c05facf09078136679e18b64279/codex-rs/state/src/sqlite.rs)：区分 `logs_2.sqlite` 日志数据库与目标、记忆、队列、状态和线程历史数据库。
- [anomalyco/opencode](https://github.com/anomalyco/opencode/blob/dev/packages/core/src/global.ts)：确认 XDG cache/data/log 路径，数据、配置、状态和仓库目录保持不清理。
- [anthropics/claude-code](https://github.com/anthropics/claude-code) 与 [Claude Code 设置文档](https://code.claude.com/docs/en/settings)：参考 `~/.claude/debug-logs` 调试日志边界及 `CLAUDE_CONFIG_DIR` 自定义目录。
- [aaif-goose/goose](https://github.com/aaif-goose/goose/blob/4ad43df42d8e6f5c9dae962d4cf4cbad2aadf3de/ui/desktop/src/app-update.yml)：确认 Goose updater cache 目录名为 `goose-updater`。
- [cline/cline](https://github.com/cline/cline/blob/main/apps/vscode/package.json)：确认扩展 ID；其 globalStorage 主要是任务和 agent 状态，因此不作为清理目标。

DevSweep 的清理目录和安全策略依据各开发工具公开文件结构、官方文档、实际运行行为及公开项目的功能思路独立实现。项目不复制、移植或翻译其他清理工具的源代码；上面的链接仅用于透明说明设计依据。

## 安全边界

DevSweep 不会直接删除 Docker 虚拟磁盘、用户源码、Git 仓库、照片或文档，也不会把 `/`、`$HOME`、`$HOME/Library`、Desktop、Documents、Downloads 等危险根目录作为自动删除目标。Docker 镜像、容器、卷和 Build Cache 通过官方 CLI 清理，不能移入废纸篓，必须由用户逐项确认；只允许当前 Docker CLI 指向本机 Unix socket 或 localhost，拒绝远程 context；Docker.raw 只展示占用。AI Agent 只纳入可重建缓存、调试日志和更新下载，所有会话、项目、凭据、记忆、队列、配置、状态和仓库数据都排除在扫描规则之外。Claude Code Router 的请求日志只在原地按 24 小时窗口裁剪，清理范围始终由 `$HOME` 推导、不采用扫描结果里的路径，只接受 UUID 命名的正文文件，读不到日志库时直接跳过而不是按空结果删除。开发工具的 Electron 数据也只按明确应用和缓存叶子白名单识别，不扫描整个 Application Support，不触碰 IDE 用户数据、会话历史或工作区状态。清理项目生成物后，下次构建可能需要重新下载依赖。重新创建设备不会恢复原有模拟器数据。运行测试、模拟器、Docker 构建或 agent 更新时，请先停止相关进程再处理对应资源。XCTestDevices 只自动清理明确以 UUID 命名的克隆设备：实际删除前会重新检测一次测试进程，空闲才放行，正在测试或状态不可知时一律拒绝；CoreSimulator 真实设备永远只通过 `xcrun simctl delete` 管理。

---

## 👨‍💻 作者的其他开源项目

**[MacPilot](https://github.com/misswell/MacPilot)** —— 开源 macOS 菜单栏效率工具箱（Swift 原生 · 零第三方依赖）：应用自动退出规则、BLE 靠近解锁、窗口切换器、剪贴板历史、平滑滚动、画中画、录屏、截图贴图等 11 合 1，Apple 公证签名，[免费下载](https://github.com/misswell/MacPilot/releases/latest)。觉得有用欢迎点个 Star ⭐
