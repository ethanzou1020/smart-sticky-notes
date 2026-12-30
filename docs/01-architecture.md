# 智能便纸签 · 技术架构（0.2）

日期：2026-12-30  
版本：0.2.5（自由纸面 + 数字/计算结果活引用 + 行尾计算 / @AI 双模式 + 按张置顶）

## 1. 0.2 的架构变化

0.1 把演示重心放在公式行；0.2 改成“纸面优先”：

- 主编辑器是 AppKit `NSTextView`（通过 SwiftUI `NSViewRepresentable` 包装），整张便签是一篇可自由编辑的富文本文档。
- 正文不是纯字符串：它由普通文字 run 与内联引用对象 run 组成，既能任意输入，也能把“边改字、边实时更新引用”做稳。
- 数字来源不依赖整行表达式，而是正文扫描出的数字锚点；引用指向锚点 UUID，不是行号或文本偏移。
- 公式/Excel/AI 仍用 0.1 的确定性引擎，但 UI 收进 `showCalculator` 抽屉，默认关闭。

## 2. 选型

| 层 | 选型 | 说明 |
|---|---|---|
| 外壳 | SwiftUI + AppKit（NSPanel / NSStatusItem） | macOS 自用、轻量；无 Electron |
| 主文本编辑 | AppKit `NSTextView` / TextKit 1 | 原生中文输入、选区、撤销；支持自定义拖拽源/目标。必须显式建立 `NSTextStorage → NSLayoutManager → NSTextContainer → NSTextView`，传 nil container 会得到“能聚焦却不显示、不接收文字”的空壳 |
| 全局快捷键 | KeyboardShortcuts 1.10.0 | CLT 环境可编译；`⌥⌘N` / `⌥⌘E` 固定 |
| 主要持久化 | 版本化 JSON | 正文 runs、数字锚点、引用、窗口 frame、Excel 快照 |
| API Key | macOS Keychain（Security.framework） | 仅显式保存/发出 AI 请求时读取 secret；设置页只查属性是否存在 |
| 数学引擎（可选） | mathjs 15.3 浏览器 bundle + JavaScriptCore | 表达式、单位、日期、Excel 聚合；不开放任意 JS 桥 |
| Excel | CoreXLSX 只读；AppleScript 实时 | 旧能力保留；只读不写回 |
| AI | OpenAI 兼容 Chat Completions（URLSession） | 计算题只生成公式计划；开放题返回短文本；本地校验与预览 |

## 3. 源文件地图

```text
Sources/
  SmartStickyCore/
    Models.swift                 # StickyNote / BodyRun / InlineReference / NumberAnchor / InlineCalculationAnchor / 旧 CalcLine
    InlineReferences.swift       # 数字扫描、正文视图串与 UTF-16 长度
    InlineCalculations.swift     # 行尾算式识别、代入活引用、@AI 输出安全校验
    NoteStore.swift              # CRUD、锚点调和、插入活引用、持久化、公式重算（旧）
    AIConfiguration.swift        # 预设、Keychain、迁移、metadata 读取
    FormulaEngine.swift          # 旧公式引擎
    AIClient.swift, AIFormulaValidator.swift
    TableData.swift, ExcelFileReader.swift, ExcelLiveReader.swift
  SmartSticky/
    AppDelegate.swift            # 菜单栏、窗口、快捷键、迁移、AI/Settings
    NoteWindowController.swift   # NSPanel 层级、按张置顶订阅、最小尺寸、frame 持久化
    NoteTextView.swift           # InlineNoteTextView（拖源/放点）、Coordinator、富文本渲染
    DragSupport.swift            # 旧 LineRefItem + 新 InlineAnchorPayload/PasteboardWriter
    SnapshotMode.swift           # --snapshot 离屏样张
    SelfTestMode.swift           # --self-test
    Views/NoteView.swift         # 纸面主视图；header / Excel 源栏 / 正文 / 轻 footer / 可选计算抽屉
    Views/LineRowView.swift      # 旧公式行，仅在可选抽屉显示
    Views/SettingsView.swift     # 引导式 AI 配置
  SmartStickyChecks/main.swift   # 34 套件 327 项（无 XCTest 环境）
```

## 4. 数据模型

```swift
struct StickyNote {
  var id, ordinal, kind, frame, colorIndex, createdAt
  var lines: [CalcLine]          // 0.1 旧公式；保留给可选“计算”抽屉
  var excel: ExcelBinding?
  var bodyRuns: [BodyRun]        // 0.2 主正文
  var numberAnchors: [NumberAnchor]
  var calculationAnchors: [InlineCalculationAnchor]
  var isPinned: Bool             // 0.2.4 默认 false
}

struct BodyRun {
  enum Kind { case text, reference }
  var kind
  var text: String               // text run 的文字
  var reference: InlineReference? // reference run；在 NSTextView 中占一个 U+FFFC
}

struct InlineReference {
  var id, sourceNoteID, sourceAnchorID: UUID
  var sourceCalculationID: UUID? // 非 nil：来源是行尾结果，不是普通数字
}
struct NumberAnchor { var id: UUID; var rawText: String; var utf16Location, utf16Length: Int }
struct InlineCalculationAnchor { var id: UUID; var equalsUTF16Location: Int }
```

- `schemaVersion` 当前为 4。`StickyNote.init(from:)` 对缺失的 `bodyRuns`/两个锚点数组默认 `[]`、`isPinned` 默认 `false`，使 schema 1–3 可读；`InlineReference.sourceCalculationID` 缺失时为 `nil`。
- 旧便签加载时：如果没有 `bodyRuns` 但有非空 `lines`，把非空表达式逐行拼为正文；旧 `lines` 不删除，仍可在可选抽屉看到。
- 加载时用编辑映射补全数字锚点与行尾计算锚点；schema < 4 的已有行尾 `=` 行获得稳定的 `InlineCalculationAnchor` UUID。旧便签默认不置顶。
- `state.json` 权限 0600、目录 0700；保存前 0.35 秒去抖，退出强制保存。状态是明文 JSON，不含 Key。

## 5. 锚点调和与实时引用

### 5.1 数字扫描

`InlineNumberScanner` 用 `NSRegularExpression` 扫描连续文本 run，识别带符号的数字、千分位、小数、`%` 与 `万/亿` 后缀；字母/数字标识符边界不误拆。返回位置为 UTF-16 code unit，与 `NSTextView`/`NSString` 同坐标。

### 5.2 编辑时保持身份

每次正文变更：

1. 取旧 view 字符串（文字 + U+FFFC）与新 runs；扫描新数字 token。
2. 对旧字符串与新字符串计算最长公共前缀、最长公共后缀，形成旧区间到新区间的投影。
3. 旧锚点区间投影到新位置；与某个新 token 有重叠时复用旧 UUID（重叠最大优先），否则新建 UUID。
4. 无重叠但相同原样数字重打时可按最近位置兜底；被删掉的 token 不再进入锚点列表，下游自动变“已失效”。

这允许在数字内部改字符、在它前面插入数字、在引用前插入另一引用而不丢来源身份。匹配不是基于行号或纯文本内容。

### 5.3 插入引用对象

- 每个活引用以 `NSAttributedString.Key.attachment` 的 `NSTextAttachment` 显示；外观是按当前来源值绘制的圆角描边数字图。
- 文档串中它占一个 `\u{FFFC}`，所以正文位置不会因来源值从 `1200` 变 `100000` 而移动。
- `Coordinator.serialize` 从 textStorage 扫描对象字符、`referenceID` 属性与映射表还原 `[BodyRun]`；粘贴重复对象时重分配 occurrence UUID，保留同一来源。
- 用户正文输入触发 `textDidChange` → 串行化 → `store.updateBodyRuns` → 同步锚点；Coordinator 在本地编辑时原地刷新高亮/附件，不重建 textStorage，避免光标跳动和破坏撤销栈。
- 外部变化（来源便签编辑、drop 插入引用）通过 `updateNSView` 重建富文本文档并保留/定位选区；来源值变化只刷新 attachment 图像。

### 5.4 拖拽源与目标

- 源是 `InlineNoteTextView`：鼠标按在带底纹的数字锚点，或按在有效的行尾结果小签 `pillRect` 内，移动超过阈值后启动原生 `NSDraggingSession`。载荷仍是自定义 pasteboard UTI `com.ethanzou.smartsticky.inline-number-ref`；0.2.4 起 token 为 `smartsticky-inline:<number|calculation>:<noteID>:<anchorID>`，旧的两段数字 token 仍可解析。拖拽预览是数字文本图。
- 单击数字仍只是放光标，双击沿用 NSTextView 选词，因此数字仍可编辑/选择。结果小签是绘制在 `=` 右侧的非文本 overlay，不占字符、不可选字，但有自己的 hit-test 与拖拽手势。
- 已拖到正文里的带边框引用是 `NSTextAttachment`，当前作为显示值/算式操作数，并不是新的拖拽源；可作为新拖拽源的是普通数字与有效的行尾结果小签。
- 目标也是 `InlineNoteTextView`：注册该 UTI，`performDragOperation` 把 `draggingLocation` 映射成 `characterIndexForInsertion`。`payload.source == .number` 调 `store.insertInlineReference`；`.calculation` 调 `store.insertInlineCalculationReference`，并在 `InlineReference.sourceCalculationID` 保存来源算式 UUID。后者拒绝把结果拖进生成它的同一行算式。
- 被插入的结果引用不是快照：`inlineValue` 递归追踪 `sourceCalculationID` 并带 visit 集合；来源算式变化时值随之改变，错误/失效给出“算式有误”/“已失效”，成环给出“循环引用”。删除来源便签后的撤销会恢复同一计算锚点与下游引用。
- 0.2.4 实机验证同张结果小签拖拽与来源修改传播；跨两张独立窗口的鼠标手势仍受自动化操作工具的目标窗口限制，见验收文档。跨便签存储、插入、传播与循环检查均有自动检查覆盖，两种拖拽源共用同一个接收与序列化路径。

## 6. AI 配置的安全与引导

- `AIProviderPreset`：DeepSeek（`https://api.deepseek.com/v1`, `deepseek-chat`）、OpenAI、自定义。
- `SettingsView` 只调用 `AIConfiguration.loadWithoutReadingKey`：从 UserDefaults 读端点/模型，用 `SecItemCopyMatching` 请求 `kSecReturnAttributes`，仅判断 Key 条目存在，Secret 不读取。
- 保存时 `save(preserveExistingKeyIfEmpty:true)`：空输入框保留原钥匙串条目，只更新端点模型；显式清除或输入新 Key 才写/删钥匙串。
- 0.2.1 钥匙串写入：`SecItemUpdate` 优先，只有 `errSecItemNotFound` 才 `SecItemAdd`；不再删除旧条目后新增。新 Key 写到新账户 `ai.apiKey.v2`，旧版 `ai.apiKey` 保持不动；读取/存在性优先 v2，缺失时才回退旧账户。清除时只删除 v2 并标记忽略旧条目，避免为删除旧项触发阻塞授权；旧项保留在钥匙串供用户自行管理。
- 迁移：`migrateLegacyMisconfigurationIfNeeded` 识别旧网页聊天地址（`chat.deepseek.com` 等）并替换为 DeepSeek API 预设；其他自定义不覆盖。启动时调用，UserDefaults 标记一次；设置页显示说明后清除标记。
- `endpointURL` 直接拒绝网页聊天主机（chat.deepseek.com、chatgpt.com、chat.openai.com、claude.ai、gemini.google.com），避免把聊天网页误当 API。
- Keychain 访问控制绑定代码签名；本版本每次重编译 ad-hoc 签名变化，首次读取真实 Key 时 macOS 可能弹出授权，用户允许即可。设置页不触发解密。

## 7. 行尾自动计算与句内 @AI（0.2.5）

### 7.1 行尾 `=`

- `InlineCalculationDetector` 扫描 `bodyRuns` 的视图文本（引用仍占一个 UTF-16 单位）。每行去尾空白后若最后字符为 `=`/`＝`，则取等号左侧：从首个数字向左吸收属于表达式的前导函数调用、分组括号、小数点和一元正负号，纯正文前缀被忽略（因此 `sum(...) =`、`-1200 + 200 =`、`（100 + 200）× 2 =` 都能识别）。要求至少有一个数字，并含 `+ - * / ^ %`、函数括号或 ` to `，因此编号 `A1200 =` 不会误触发。
- 引用值代入：检测器建立 `view UTF-16 location → InlineReference` 映射；等号左侧每个 `U+FFFC` 通过 `NoteStore.inlineValue` 递归解析成当前显示值，再转换为数值字面量（去千分位、百分数除100、万/亿展开）。若引用失效、来源算式错误或成环，则该行仍保留候选与锚点，但代入不可求值占位，由本地引擎报错，界面显示“算式有误”而不是静默消失或伪造旧结果；来源恢复后同一锚点继续可算。普通数字的千分位逗号只在整个“数字-逗号”串形状合法（首组 1–3 位、后续每组恰好 3 位）时去除；不合法为分组串的逗号保留为函数参数分隔符，避免把 `sum(12000,345,678,901,23,456)` 误并成一个大数。
- `NoteStore.inlineCalculations` 为每个候选附上 `InlineCalculation.id`（来自 `calculationAnchors`），把规范化算式交给 `FormulaEngine`（临时单行 engine input）求值。数值本身是运行时派生数据，不写回正文、不进入状态 JSON；稳定 ID 与 `=` 的位置随锚点持久化。
- `InlineNoteTextView.draw(_:)` 在文字绘制之后，按 `=` 字符的 glyph bounding rect 在右侧画圆角结果签（成功为等宽数字字重，失败为红色“算式有误”）。它不占字符、不改变光标索引；0.2.4 起有效结果小签可按住拖动，载荷 `source: .calculation` 与结果 ID，拖到别处后成为 `InlineReference.sourceCalculationID` 引用。算式或来源改变时经 store 发布/本地编辑后的 `refreshInlineCalculations` 立即重绘。结果可能在窄宽度换行后显示在等号所在行尾部。
- `updateBodyRuns` 与加载迁移同时调和数字锚点和行尾计算锚点：用同一 `TextEditMap` 投影旧 `=` 位置，新文档中仍为行尾算式的候选复用旧 UUID，否则移除；新建的算式获新 UUID。这样修改算式中的数字、在其前后插入文本不会把“结果身份”变成另一行，下游引用继续跟随。删除来源后，失效引用仍留住 `sourceCalculationID`；撤销恢复原便签与锚点即恢复引用。

### 7.2 `@AI` / `#AI`

- `InlineNoteTextView.insertNewline` 先调用 Coordinator 的命令检测。仅当光标位于当前行末尾且该行（trim 前导空白）以 `@AI` 或 `#AI` 开头时消费回车；否则走正常换行。`@AI` 后必须不是 ASCII 字母/数字/下划线，以降低误触。
- 无要求：直接给本地提示，不发请求。无配置：只做 `loadWithoutReadingKey` 元数据检查并显示错误条。有配置且指令非空：读取钥匙串配置（首次触发系统授权是预期行为），创建可取消 Task，状态显示 loading。
- `AIClient.translateInline` 用单独系统提示；请求为 `AIInlineRequest(instruction, noteText)`，其中正文由当前 BodyRuns 渲染（引用用当前值替换）。模型先判断请求类型并只输出 JSON：计算题 `{"kind":"formula","expression":"..."}`、评审/建议类开放题 `{"kind":"answer","answer":"..."}`、无法处理 `{"kind":"error","error":"..."}`。提示要求计算题不返回结果/等式/@列/$旧引用/正文外数字，并要求函数参数用逗号加空格分隔（如 `sum(12000, 345, 678)`）；开放题 1–4 句纯文本，基于上下文和可靠常识，不编造性能数据、市场价、真实体验或新计算，证据不足要说明边界。即使模型没加空格，本机 0.2.5 也会把整段不合法的分组串保留为参数，而不是折成千分位。
- `translateInline` 解析为 `AIInlinePlan.formula(String)` 或 `.answer(String)`。计算分支 `InlineAIExpressionValidator` 复核：既有语法/函数白名单，又拒绝等号、最终常数、改写数字（允许正文数字去千分位、百分数/万/亿变体）、@/$，本地引擎试算。开放分支 `InlineAIAnswerValidator` 限制非空、≤1200 字、≤12 行、拒绝代码围栏（```）和控制字符；它只是普通便签文本，不作为代码执行。
- 本地替换前再次确认原命令行未被用户改动（NSRange 文本相等）。formula 分支通过 `shouldChangeText` + `textStorage.replaceCharacters` + `didChangeText` 把整行换为 “规范化算式 + =”，光标放末尾，derived 计算 overlay 自动显示本地结果；answer 分支保留原问题并在下一行写入“AI：回答”，同样可编辑。Cancel/错误/返回时行已变化均保留原句或显示错误提示，不写入部分结果。
- 安全与隐私：仅用户按回车发起；不自动轮询，不后台重试；错误信息显示在便签底部，Key 不进日志/状态。

## 8. 窗口层级与按张置顶（0.2.4）

- 早期原型的 `NSPanel` 默认 `level = .floating`。0.2.4 改为默认 `level = .normal`，保留 `hidesOnDeactivate = false` 与跨 Space 的 collection behavior：便签仍在桌面上，但其他应用的普通窗口可以正常盖住它。
- `StickyNote.isPinned` 是每张便签持久化的字段，默认 `false`。`NoteWindowController` 创建时订阅 `store.$state` 中本张便签的 `isPinned` 并 `removeDuplicates()`，将 `panel.level` 在 `.floating` 与 `.normal` 之间切换。初始已钉住的便签也会收到当前值并浮起。
- 运行时只改 `panel.level`，不再改 `panel.isFloatingPanel`；后者在 SwiftUI 窗口布局更新时曾被观察到把 `minSize` 重置到 108×106。最小尺寸同时由 `panel.minSize` 和 `windowWillResize(_:to:)` delegate 钳制为至少 320×180。
- `NoteView` 标题栏右侧的图钉按钮调用 `store.setPinned`：未置顶是空心图钉，置顶为蓝色实心图钉；help/accessibility label 分别表示“钉在最前：只固定这张便签”与“取消置顶：回到普通窗口层”。它只影响这一张便签。
- 运行期自检覆盖默认 `.normal`、钉住后 `.floating`、取消后 `.normal` 与 resize 最小尺寸；数据检查覆盖置顶持久化、取消置顶和旧数据默认不置顶。`CGWindowListCopyWindowInfo` 实机核对：钉住窗口层为 3，取消后为 0。

## 9. 旧公式/Excel 引擎（继承 0.1）

- `CalcLine.expression` 支持 mathjs、单位（`65 kg to lb`）、日期、`$n` 旧值引用、Excel `@列` 聚合；`FormulaEngine` 用 JSC 调自研 `engine.js`，屏蔽任意 JS 能力。
- `$n` 仍按旧行节点图求值、检测环/失效/休眠；与 0.2 正文内联引用是独立机制，不在 UI 默认出现。
- Excel 源三阶段：剪贴板 TSV → `.xlsx` 文件 + 手动刷新 → AppleScript 当前选区 2 秒轮询。数据表、源错误、上次成功快照都保留在 binding。
- AI 入口在公式行：只生成并校验单行公式，预览采用后写回旧 CalcLine；请求不落盘。
- 自动检查仍完整覆盖这些回归面。

## 10. 构建、自检与交付

- 环境：macOS 26.3 arm64、Swift 6.3.3、Command Line Tools，无 XCTest；测试是可执行的 `SmartStickyChecks`。
- `./scripts/check.sh` 34/34、327/327；`--self-test` 25 项；`--snapshot` 更新桌面、Excel、结果引用三张离屏样张（AI 设置图保留既有真机截图）。
- `./scripts/build_app.sh` 生成 ad-hoc 签名 `.app`；0.2.5 (build 7) 安装到应用程序目录的副本通过 `codesign --verify --deep --strict`。
- 资源不通过 SwiftPM `Bundle.module`，打包脚本把 mathjs/engine/licenses 放入 `Contents/Resources`，避免破坏签名。
- 运行时故障经验：NSTextView 必须显式构造 TextKit 三件套；SwiftUI 离屏缓存若只看到占位/空白要检查 textStorage 是否非 nil。当前 snapshot 实际渲染正文与引用，用于回归视觉。
