# FFFilm

## 测试维护约定（2026-11-07）

- 修复问题不自动新增测试文件或测试用例。先检查现有覆盖，优先复用、修改已有场景；仅为缺失的关键行为、独立失败路径或边界新增用例。
- UI 测试保留控件接线和完整用户流程；数值组合留在单元测试，语言切换集中验证。避免重复启动、按语言重复业务流程、无基准性能测试，以及测试辅助工具自身的平凡检查。
- 测试职责与运行说明见 README 的“构建、运行与测试”。保留图像精度、导出防覆盖/取消恢复、持久化与窗口隔离等关键覆盖；大 TIFF 压力测试继续按需启用。

## iPhone 横拿时直方图移到照片下方（2026-12-30）

- 决策（用户确认）：横拿时直方图原来贴在胶片条的端头，那里只有 0.7 mm 宽，面板大半压着照片。现在横排在照片下方，左暗右亮，数字在下，白条朝向照片。手机顶端朝左时，这里就是竖拿时盖住的那条片边，转动后直方图在屏幕上不动。顶端朝右时换到另一条片边。竖拿和 iPad 不变。没有选照片左侧的黑边，因为基本只有 4:3 和 1:1 够宽，换画幅时会跳位置。
- 规则（`CameraHistogramPlacement.init(sideways:outside:in:)`）：照片下方的片边加黑边不少于 44 pt 时横排贴住屏幕边，最高 54 pt。下方不够而左侧够时竖排在照片左侧，可以用到取景器两端各空出的 `place.top`。两处都不够才压照片，用 44 pt 高的窄条和半透明底。片边开启时五种画幅都不压照片。片边默认关闭，所以新安装后横拿 3:2、4:3 走最后一条。
- 绘制：`HistogramScale` 按 `axis` 换算坐标，两个方向共用刻度、白条和提示线的代码。横排的标签由 `lyingLabels` 排成一行：两条提示线的标签固定在各自外侧，「18%」只在线旁放得下时显示（相距 7/3 EV 时刚好放得下），线下始终有 EV 读数。
- 测试：没有新增用例。位置规则补进 `focusGateExcludesLeaderAndRailsInBothOrientations`，横拿时贴住片边补进 `testSquareProKeepsTheApertureAndLensControlsReachableAfterRotation`。用 `-only-testing` 单跑 Swift Testing 用例时，名字后面要带 `()`，否则会跑 0 个用例并报告通过。
- 验证（iOS 26.3 模拟器）：iOS 单元测试 222 项通过，2 项按默认设置跳过。`FilmCameraUITests` 12 条全部通过，分在 iPhone 17 Pro 和 17 Pro Max 上跑。竖排的绘制另在 Mac 上离屏渲染，264 种读数和尺寸与改动前逐像素一致。截图核对了 iPhone 17 Pro Max 和 13 mini 横拿时共 19 种画幅与片边组合，以及 17 Pro 横拿专业模式下的拨盘、菜单、胶片、测光和色调页，直方图都不与升起的底栏重叠。4:3 带片边时，横竖两种姿势的 `camera-histogram` 坐标相同。测试相机只能模拟顶端朝左，顶端朝右用改过角度的副本截图确认。真机手持和 macOS 构建未验证，改动都在 iOS 专用代码里。

## iPhone 胶片相机快捷入口（2026-12-29）

- 决策：主屏幕小号和锁屏圆形、矩形、单行小组件都用 `fffilm://camera`，点击时读取当前胶卷。控制和快捷指令共用 `OpenFilmCameraIntent`，默认「当前胶卷」，也可直接指定 13 种胶卷之一。指定后和手动换卷一样保留，打开时不按快门、不改首页。需要时由系统解锁，暂不提供免解锁拍摄及机身「相机控制」按钮启动。
- 工程：`FFFilmWidgets` 只在 iOS 依赖并嵌入，`CameraShared` 由两个 target 编译。Xcode 26.3 提取快捷指令时会漏掉结果构建器里单独用 `#if` 包围的那一项，所以在 `RecordingIntents.swift` 按平台声明完整列表，两个 `AppShortcuts.xcstrings` 也按平台过滤。改动后要看产物的 `Metadata.appintents`，核对 iOS 三个快捷指令、macOS 两个和中英文短语。
- 路由：每个窗口的 `CameraLaunchScene` 持有自己的 `CameraLaunchRouter`。冷启动时 SwiftUI 的 `onOpenURL` 有时晚于首次激活，工具首页会提前挂载。窗口连接时先从 `urlContexts` 选根页面，实际链接仍由 SwiftUI 处理。iOS 26 由 `onAppIntentExecution` 接收，`perform()` 不重复投递。iOS 18 用 `CameraIntentHandoff` 选择一个活动窗口，没有可用窗口时只保留最后一次请求。相机链接冷启动以取景器为根。热启动用无动画事务覆盖原标签，普通面板收起，未保存的编辑或恢复确认先由用户处理。文件和录制配置仍可否决默认相机启动并清掉旧请求。再次打开已显示的相机复用会话，`shooting` 或 `reserving` 结束后才应用最后一次指定胶卷，「当前胶卷」取消待换卷。
- 共享：`CameraWidgetPublisher` 只在日志恢复成功、换胶卷、切换项目或 `CameraDelivery.accept()` 成功后取当前项目计数，暂存重试也走同一入口。按胶卷和位置去重，后台串行原子写入 App Group 的 `camera-widget-v1.json`。刷新合并 500 毫秒，退到后台及时发出，只有胶卷变化才刷新控制。没有有效快照时只显示静态入口。两个 iOS App ID 都需要 `group.com.rasteaks.FFFilm`，无授权可设 `FFFILM_CAMERA_APP_GROUP=NO` 构建。单元测试注入临时目录，测试计划及相机 fixture 禁用真实容器写入。
- 验证：iPhone 17 Pro 模拟器的 `FilmCameraTests` 57 项通过，默认关闭的全分辨率 DNG 压力项跳过。相机链接的两条 UI 流程在 iPhone 17 Pro 和 iPad Pro 13 英寸（M5）上通过，覆盖三种首页、相册和设置、机位草稿、配置交接及 iPad 回到原 Pro 取景器。iPhone 另验证配置冷启动、外部图片和权限拒绝。macOS 只构建，检查了桌面包不含相机扩展和相机动作。iOS 18 没有对应运行时，单窗口交接逻辑在 iOS 26 模拟器上单测。真机签名及跨进程刷新、Siri、聚焦搜索、控制中心、锁屏、操作按钮和实际相机首帧仍需设备验证。
- 图案与视图：符号 `fffilm.viewfinder` 用取景框四角包住图标的三片切片，切片比例从 `design/icon/source` 实测。`script/generate_widget_symbol.py` 生成 SF Symbols v3 可插值模板，只画 Ultralight、Regular、Black 三档。100 pt 时与系统 `viewfinder` 同框、同线宽、同基线，改动后要用 actool 编译并和系统符号并排渲染核对。小组件颜色一律是白色加透明度（不用灰色或色相），着色、透明和锁屏模式才能保持同样的层级。刻度尺拆成两层：已拍部分和指针是强调组，未拍部分是默认组。Pro Max 的小号是 170 pt，面板太矮时读数改为 40 pt，不裁刻度尺。单行放不下时先去掉胶卷名，保留计数。控制在组件库和尚无快照时显示「当前胶卷」，`previewValue` 不再拿示例胶卷顶替。13 种胶卷名放在共享的 `CameraIntents` 表并标为不翻译，避免在两个 target 的 `Localizable` 里出现未翻译条目。
- 视觉验证（iPhone 17 Pro Max 模拟器，iOS 26.3）：用临时 UI 用例经 SpringBoard 把小组件加到主屏幕和锁屏，再改写 App Group 里的快照切换状态。这个用例截图后已删除。逐张对照设计稿检查了深色、着色（浅、深）、透明、中英文、长卷名（SUPERIA X-TRA 400、EKTACHROME E100）、第 01 和 36 张、空状态、辅助功能最大字号，以及组件库和控制库。每种尺寸都是一个辅助功能元素，朗读胶卷、卷号、下一张和总张数。控制中心各尺寸、按下态、操作按钮提示、StandBy、点按后真正进入取景器和 iOS 18 均未验证。
- 合并后验证（前端提交加集成修正，iPhone 17 Pro 模拟器）：`FilmCameraTests` 57 项通过，DNG 压力项默认跳过。iOS 与 macOS 构建通过。App 和扩展的 `Metadata.appintents` 都有 14 个胶卷选项，扩展的 `Assets.car` 含 `fffilm.viewfinder`，macOS 仍只有两个快捷指令。两条相机链接 UI 流程中，首次启动那条通过。工具首页冷启动那条跑在模拟器克隆上，等快门可点超过 20 秒而失败；失败时取景器已经是根页面，快门也已可用。之后不用克隆重跑时，xcodebuild 报「Failed to prevent system sleep during UI testing」（-536870211），一个用例都没执行。原因是代理会话启动的进程都建不了防睡眠断言，`caffeinate -i -t 1` 也失败，关掉沙盒也一样，与代码无关。遇到这条报错先用 `caffeinate -i -t 1` 检查，建不了就换一个能建断言的终端跑 UI 测试。

## iPhone 横拿相机：布局不动，只转图标（2026-12-27）

- 决策（用户确认）：iPhone 相机改为系统相机的方式。原来整个界面跟着转，横屏用另一套侧栏布局，侧栏很空，转动时也卡顿。现在相机出现时用 `CameraOrientationLock` 把界面锁成竖屏（`CameraOrientationDelegate` 提供 `supportedInterfaceOrientationsFor`，相机消失时放开），iPad 仍按原来的方式整页转。
- 转角：`FilmCameraModel.turn` = 竖屏投影与当前 `finderRotation` 之差（0 / ±90 / 180），来自拍摄用的重力角，不依赖界面方向，所以图标方向和照片方向一致。前置镜头的角度映射在真机上还没验证。
- 取景：取景器（画面、片边、对焦标记）、直方图、提示和选片时的胶卷名放进一个按照片正方向排布的容器，再整体转 `turn` 放回屏幕。横拿 3:2、自动片边时画面在屏幕上占的区域和竖拿完全一样，转动时预览不动、不做动画，只有片边文字换方向。`CameraSurface` 在两种姿势下是同一个视图，Metal 层不重建。
- 图标：`cameraUpright()` 原地转（`TouchMotion.turn`，0.4 s 无回弹）。比所在栏高的内容用 `cameraUprightInHeader` / `cameraUprightTaking` 按转后的尺寸排版，往上伸进黑边，不压画面。顶栏横拿时只留返回图标、两行短状态（胶卷名 / 张数 / RAW 标记，不显示卷号）和画幅图标；专业面板的信息行改成竖排放在刻度旁；曝光页横拿时不显示说明文字；变焦轮的字转正，中间读数和焦距并排。设置、相册、胶片目录这些弹出页保持竖屏。
- 模拟器：测试相机在 UI 测试里跟随 `UIDevice` 方向（只模拟 `landscapeLeft`），`testSquarePro…AfterRotation` 改为检查快门位置不变。
- 项目删除（用户要求）：项目列表每行右侧的垃圾桶去掉，改为左滑出「删除项目」（`swipeActions`，`allowsFullSwipe: false`，之后仍弹确认）。按钮不用 destructive 角色，否则 List 会在确认前先播放删行动画。用户明确不要在列表底部加左滑提示。
- 验证（iPhone 17 Pro 模拟器）：iOS 单元测试 191 个全部通过；`FilmCameraUITests` 9 个全部通过（含横拿用例）；左滑删除改动后，相册和大字号用例又跑了一遍，通过。截图检查了横拿 3:2、1:1、65:24 的自动、菜单、曝光页、画幅页、专业快门/镜头拨盘和变焦轮，以及转回竖屏后的状态。真机（前置镜头的角度映射、手持转动的流畅度、系统旋转锁开着时的表现）、iPad 和英文界面未验证。

## 相机底栏、拍摄格式移入设置与横屏（2026-12-27）

- 拍摄格式（用户确认）：取景器右上角的格式按钮和弹出菜单删除，改到「六点菜单 → 设置」最上面的「拍摄格式」卡片。选择存为 `CameraPreferences.format`（`fffilm.camera.format`，默认 ProRAW，只接受三种静态格式），切换镜头、回到前台和重新打开都沿用；以前每次启动和每次换镜头都会回到自动顺序。请求为 `CameraSignal.fallbacks`，即从所选格式开始的 `automatic` 尾部：ProRAW 必须排在请求首位才会启用，所以选 Bayer RAW 时只会退到普通照片。`selectFormat` 只在当前镜头的实际结果变化时重连，拍摄中等交付后再重连。当前镜头不支持的行仍可选，并沿用「此镜头不支持，可切换到…」说明；实际使用的格式行显示「最高」尺寸。
- 顶栏：右侧改为 `CameraFrameBar`（画幅 + 片边），左右两侧等宽，胶卷名居中不动；窄顶栏先去掉片边文字，只留随方向转动的图标。计数后面加 ProRAW / RAW 描边标记，普通照片不显示，VoiceOver 读完整格式和尺寸（标识 `camera-format`）。`CameraPlacement` 不再为画幅条单独预留 44pt，竖屏先把空间给拨盘区再居中，iPhone 17 Pro 上的方画幅从 363pt 放大到约 380pt。六点菜单打开时画幅条移出层级（菜单里有同样的片边按钮）：只用 opacity + accessibilityHidden 时，XCUITest 仍能找到被隐藏的按钮并因点不到而失败。
- 底栏：只有快门、缩略图和激活状态（专业）是实心的，其余 `CameraDiscStyle` 只显示符号，按下时才出现圆底；整排被托到画面上时（`cameraControlsOverPicture`）恢复圆底。微距只显示带阴影的符号，档位另一侧放等宽占位，使档位对准快门中轴。竖屏下档位贴在快门排上方 8pt。
- 横屏（之后只用于 iPad，iPhone 见上一条）：侧栏顶部改为「返回 + 画幅条」，片边按钮不再压在画面右上角，格式按钮移走。画面下方放得下档位（档位高度 + 2 × 8pt）时，画面上移、档位移到画面外（全景、左右片边的 3:2）；放不下时仍盖在画面下缘。模拟器里的测试相机要设 `FFFILM_CAMERA_LANDSCAPE=1` 才会输出横向画面，只旋转设备时画面仍是竖幅。
- 测试：单元测试改为验证格式记忆与回退、偏好持久化、无效值回到 ProRAW、档位贴近快门、横屏档位下移；UI 用例改为在设置里选格式、读顶栏标记，前置镜头回退后再回到主摄仍为 Bayer RAW。设置页多了格式卡片后，片边分段可能停在标题栏下面，用例会先把它滑出来。
- 文档：README（中英）、`docs/film-camera.md`、DESIGN.md 的相机部分已同步。`camera.rawHint` 改为说明按所选格式开始。
- 验证（iPhone 17 Pro 模拟器，iOS 26.3）：iOS 单元测试全部通过；`selectFormat` 最后一次修改（拍摄中延后重连）之后又单独跑了 `FilmCameraTests`，56 个全部通过。最终代码下的整套 `FilmCameraUITests`：8 个通过；`testFirstLaunchCaptureSettingsAndReturnToPreviousTool` 在 Pro 快门刻度那一步遇到模拟器 SimRenderServer 崩溃，测试进程重启。这个用例在同一份 App 代码上单独跑过一次，通过（226 秒）。截图检查了竖屏 3:2、1:1（自动 / 专业 / 菜单 / 画幅页 / 设置页），横屏 3:2 上下片边、3:2 左右片边和 65:24（自动 / 专业 / 镜头拨盘 / 菜单）。截图用的临时 UI 用例已删除。iPad、英文与大字号截图、真机（实际镜头格式、手持横拍、触感）未验证；macOS 未构建，本次改动都在 iOS 专用文件里。

## 相机布局、片边宽度与设置页（2026-12-27）

- 直方图贴住屏幕左侧（`CameraHistogramPlacement`，x 恒为 0，宽 54pt，iPhone 横拿时见 2026-12-30 一条）。左右片边可见时盖在片边上并改用近乎不透明的底，手机上宽度取片边实际宽度，不压画面。
- 片边整体等比缩小：齿孔边 5.5 → 4 mm，另两边 1 → 0.7 mm，取景与成片一致。宽度随快门存入 `PhotoRecipe.edgeWidth`，缺字段的旧任务解码为 `.full`，重试时外观不变。齿孔数因此多于实物的 8 个，编号间距由 `Layout.advance` 放宽。
- 画面上方新增 `CameraFrameBar`（画幅与片边），位置固定，不随画面缩放移动；没有空间时只保留片边按钮。切换镜头期间保留片边，避免画面放大再缩回。
- iOS 设置按入口分开：拍摄设置（`CameraSettings`）只从相机六点菜单打开，底栏「设置」（`GeneralSettings`）只留通用项，两处互不重复。共用组件在 `SettingsComponents`，macOS 仍用原生 Form。取景方式与片边位置合并为 `FilmEdgeChoice` 四选一，底层两个偏好键不变。直方图提示线只在开关打开时出现。提示线滑杆由 `StopSlide` 只接收横向拖动，系统滑杆会吃掉落在上面的竖向滑动，使页面无法滚动。
- 动画时长集中在 `TouchMotion`，只作用于被操作的控件，页面仍即时切换。展开行时动画要加在包含相邻卡片的容器上，否则下方卡片会先跳位；片边切换的新图层延后淡入，否则会同时看到两个画框。这两处都是录屏逐帧才看得出来。
- 验证：模拟器上单元测试 178 个通过，相机、语言和标签页 UI 用例通过；检查了 iPhone 横竖屏、iPad、英文与辅助功能大字号截图。真机触感、真实画面上的直方图观感未验证。

## 审查修复、柔和拨盘声响与 16 TB 介质（2026-11-18）

- 审查修复：
  - 汇总跨窗口：`RecordingSummary` 每次写入后发出通知（带上 defaults 实例），其他窗口的实例随即重读，计数与合计不再过期。
  - 汇总表单的显示状态移到 `CalculatorWorkbench`，旋转手机时仪表与面板互换也不会关闭表单。
  - 拨盘逐格只重算不保存：`selectSensorFps/ProjectFps(_:persisting:)`、`updateShutterSettings(_:at:persisting:)` 在拨动中传 `false`，停稳（`onSettle`）时 `persistFormatSettings()` / `persistShutterChanges()` 各保存一次。
  - 读数菜单（帧率、介质）自带选择触感，不再被根视图对拨盘字段的过滤吞掉。
  - 所有“加入汇总”入口（仪表、面板、iPad 标题栏、macOS 工具栏 ⇧⌘P）共用根视图的确认：`summaryAdditions` 计数触发成功触感和辅助功能播报。
  - Siri 推荐相机改用 `CalculatorStore.favoriteCameraIDs`（含默认收藏），与 App 收藏条一致。
  - `summaryItems` 按条目缓存，合计不再每次渲染重算。
  - VoiceOver：拨盘没有可用值时，增加从第一档、减少从最后一档开始。
  - “独立 ProRes 用项目帧率”规则收敛为 `Calculation.captureFps`，复制文本、汇总条目、Siri 共用。
- 柔和声响：新增 `DialFeedback`（iOS）。每个档位播放一次合成的短促低音“嗒”声（约 1.15 kHz、14 ms、低音量；常用档位约 820 Hz 略重）加 soft 触感；ambient 音频会话跟随静音开关、与其他音频混音；间隔小于 35 ms 的档位直接跳过，快速拨动时音量与触感按速度降低；空闲 2 秒暂停引擎。横向拨盘与时长滚轮共用。
- 时长滚轮改为 SwiftUI 自绘三列（替代 `UIPickerView`，去掉系统咔哒声）：选中带横跨三列，远离选中带的行渐隐缩小，单位标签固定，点按可见行直接选中；每列一个可调节辅助功能元素；24 小时折叠分秒、停稳提交的规则不变。提交时把新值显式传给回调，避免读回 `@State` 拿到旧值（实测曾导致分钟丢失）。
- 介质：目录新增 8 TB、16 TB。
- 测试注意：iPhone 上结果仪表固定在底部，XCUITest 认为被仪表遮住的元素仍可点，`reveal()` 现在会把元素移出仪表区域，否则点击会落到仪表或其下方的拨盘上（曾因此把 RATE 帧率误存为 50 fps，进而让快门导入用例失败）。滚轮用例通过点按相邻行（36pt）逐格调整，步数刻意保持很小。
- 测试辅助：`reveal()` 的拖动改在页面左侧边距进行，从屏幕中间拖会转动时长滚轮或拨盘（曾把分钟拨回 0）；快门用例启动时额外清空相机记忆（`FFFILM_UI_RESET_CAMERA_MEMORY`），FPS 导入不再依赖前序用例留下的 RATE 帧率；启动用例在复原帧率后重启 App，确认拨盘停稳时已保存。
- 验证（用户要求后中止，未跑完整套）：iPhone 17 Pro 上 `CalculatorStoreTests` 11 个用例通过（含跨窗口汇总、拨盘停稳才保存、Siri）；最终代码下启动（含重启后帧率保持）、录制任务、时长校验、FPS 导入用例通过；语言切换在加入 `reveal` 遮挡判断后通过。底部标签、汇总、DIT 机位、时间输入、自定义帧率用例在本轮较早版本（滚轮显式提交与 `reveal` 修正之前）通过，最终代码下未重跑。macOS 只做了编译（app 与测试 target），单元测试未在 macOS 上运行；iPad 未重跑。柔和声响与触感只在模拟器上能听到声音，触感与真机音色未验证。

## 时长滚轮只能拨到合法值（2026-11-18）

- 问题：滚轮能拨出 24:30:00、00:00:00 这类无效组合，此时滚轮显示的值和结果实际使用的“上次有效值”不一致，还要配错误与待输入提示。
- 决策（用户确认）：滚轮可达位置 = 合法计划。小时为 24 时分、秒两列收成只有 0 一行（`UIPickerView` 重载这两列，当场回到 0；小时离开 24 后恢复 0–59）；00:00:00 视为合法计划（尚未录制，所需容量为 0）。`CaptureSettings.shootHoursRange` 改为 0…24，iOS 删除时长错误/待输入提示与“保留上次有效值”分支，滚轮停稳即提交。分秒归零是对 DESIGN“不静默钳制”的唯一可见例外，已写入 DESIGN。macOS 小数输入框同步允许 0，其余校验不变。Siri 仍拒绝 0（问“0 小时要多少”没有意义）。
- 显示：计划时长改用 `DisplayFormat.plannedDuration`（小时不折算成天，24 小时显示 24:00:00），用于仪表、结果面板、汇总条目、复制文本与 Siri；卡可录时长仍用 `duration`（可超过一天，如 1d 13:59:12）。
- 验证：iPhone 17 Pro 上 `CalculatorStoreTests` 10 个用例通过；UI 用例时长校验（24 小时 → 24/0/0 与 24:00:00、23:59:59、00:00:00 无错误）、录制任务、底部标签（00:00:00 跨标签保留）、语言切换（滚轮列名与仪表文案随语言切换、位置保留）和启动用例通过。

## 拇指区结果、汇总清单与 Siri（2026-11-18）

- 结果仪表：竖屏 iPhone（宽度 < 600pt 且非分栏）上，RATE 的结果改为 `RateMeter`，通过 ScrollView 的 `.safeAreaInset(edge: .bottom)` 固定在标签栏上方，滚到哪里、拨哪个拨盘答案都可见；显示任务、GB/h · Mb/s、主答案、推导行（时长 × 速率 / 卡容量 ÷ 速率）、加入汇总按钮和汇总行。沿用 `rate-results`、`plan-capacity-output`/`card-runtime-output`、`record-time-output` 标识。iPad、宽窗口、横屏手机和 macOS 保留页内结果面板。`RateView` 在两种模式下都保留 `AdaptiveWorkbenchLayout` 的第一个子视图，旋转时 `CaptureControls` 的滚轮状态不重建。删除了滚动吸顶摘要（`CompactRateSummary`、偏移量 preference、键盘可见性监听）。
- 汇总取代对比（iOS 与 macOS）：`RecordingSummary` 持久化（`fffilm.recording-summary-v1`，版本化），不去重、不设上限；每次修改前从存储刷新，多窗口合并而非覆盖；只存设置、展示时重算；目录中已不存在的相机条目在读取时丢弃；RATE 重置不清空。表单先显示合计与条数，再逐条显示完整格式与两种估算，支持单条移除（图标按钮）、复制汇总、清空（确认对话框，放在导航栏左侧，远离“完成”）。加入时用计数、成功触感和辅助功能播报确认，不用横幅，避免在页面底部操作时顶部插入内容推动页面。macOS 工具栏改为“加入汇总”，保留 ⇧⌘P。删除 `PinnedSetup`、`ComparisonAddResult` 及对比文案。
- Siri / 快捷指令：`RecordingIntents.swift` 放在主 App target，无扩展、无 App Group。“估算素材容量”取相机实体（收藏优先，按去空格/连字符匹配名称）与录制时长，使用该相机记忆的格式（`CalculatorStore.rememberedSettings`，与切换相机共用，不归一化以保留调整提示）；“汇总合计”读取持久化汇总。回答跟随系统语言（Siri 的语言），不读 App 内语言偏好，存储单位跟随设置。短语在 `AppShortcuts.xcstrings`（en / zh-Hans），构建时已为两种语言训练。`perform` 标注 `@MainActor`。启动时调用 `updateAppShortcutParameters()`。小组件与控制中心未做。
- 滚轮实测修正：`UIPickerView` 的固有高度 216pt 会溢出 116pt 的三行区域并盖住标签，改为竖向压缩阻力降低、`sizeThatFits` 采用提议尺寸，并在 SwiftUI 侧 `.clipped()`。
- 验证：iPhone 17 Pro（iOS 26.3）上 `CalculatorStoreTests` 10 个用例通过（含汇总持久化/合并/丢弃与 Siri 回答），UI 用例 `testCalculatorLaunchesWithCoreControls`（仪表不越过标签栏、滚动后仍可点）、`testSummaryAddsDuplicatesTotalsAndClears`、录制任务、时长校验/重置/撤销、底部标签、语言切换均通过；截图目视检查了仪表、汇总表单与三行滚轮。macOS `FFFilmTests` 173 个用例通过，macOS 与 iOS 构建通过。iPad Pro 13（M5，iOS 26.3）上启动、iPad 工作台与相机库、汇总、时长校验 4 个 UI 用例通过（宽布局仍为页内结果面板）。macOS UI 测试编译通过但未运行（会接管桌面）。Siri 语音、快捷指令 App 内实际运行、真机触感未验证。

## iOS 拨盘输入（2026-11-18）

- 目标：片场快速计算。iOS（含 iPad）上 RATE 传感器/项目 FPS、存储介质和 SHUTTER 相机/项目 FPS 改为横向刻度拨盘 `RulerDial`；录制时长改为竖向三列滚轮 `DurationWheel`（单个 UIPickerView：时 0–24、分/秒 0–59，单位标签固定在选中行旁）。相机、模式、分辨率、编码、快门角度/时间和整个 macOS 端不变。
- 拨盘：`ScrollView` + `viewAligned` 吸附，`ScrollPosition` 程序定位，`onScrollGeometryChange` 由偏移量换算居中档位，`onScrollPhaseChange` 区分用户拖动与程序滚动。只有用户驱动的档位变化才回写模型，所以重置、导入、键入等外部改值只移动刻度；键入的非档位值（如 37.5 fps）停靠最近档位而不被改写。点按刻度标签直接选中。整体是一个可调节辅助功能元素。
- 读数：RATE 保留原生菜单（目录值都在拨盘上，无需键入）；SHUTTER 保留 TextField，可键入任意帧率。iOS 上移除 FPS 的 `list.bullet` 菜单和快捷芯片行；角度/时间芯片保留。SHUTTER 历史在拨盘停稳时记录（`onSettle` → `rememberShutterResult`）。
- 时长：范围改为 1 秒–24 小时（`CaptureSettings.shootHoursRange`，引擎、存储和 macOS 字段共用）。滚轮停稳时提交；合计为 0 或超过 24 小时显示内联错误和待输入提示，保留上次有效结果，不静默钳制。iOS 移除小数小时键盘、步进器和 `durationInputToolbar`（及 `duration.done` 文案）。复制的容量答案改为 HH:MM:SS。
- 触感与刻度：拨盘自带档位触感，常用档位（`FrameRateNotch`：23.976/24/25/50/60，容差 0.01 以匹配 24000/1001）用更长刻度和 `.impact(weight: .medium)`，其他档位 `.selection`。原生滚轮自带刻度触感；iOS 根视图对仅涉及拨盘/滚轮字段（时长、传感器/项目 FPS、介质，见 `CaptureSettings.ignoringDialFields`）的变化不再播放 `.selection`，快捷时长按钮自带触感。时长滚轮高 116pt（3 行，随字号缩放）。
- 实测修正（iPhone 17 Pro / iOS 26.3）：拨盘外层 `.accessibilityElement` 的辅助功能 frame 会扩展到整条刻度（700pt 宽），改为在可见区域上叠加透明 overlay 承载 label/value/adjustable/identifier，内部 `accessibilityHidden`；初始 `ScrollPosition` 会在宽度两次布局后丢失，改为在 `onAppear` 和宽度变化时重新定位；只有 `.interacting` 视为用户拖动（`.tracking`、`.animating` 不选择），避免键入时的停靠滚动改写数值。`contentInsets` 确认包含 `contentMargins`；XCUITest 读取滚轮列 value 为行的 accessibilityLabel。
- 验证：macOS `FFFilmTests` 172 个用例通过；iPhone 17 Pro 上第一轮 9 个 UI 用例全部通过（启动、录制任务、时长校验/重置/撤销、语言、底部标签、DIT 机位、时间输入与有理帧率、自定义帧率与 100/3、FPS 导入），截图目视检查了快门 FPS 拨盘的常用档位与居中。测试注意：RATE 帧率按相机持久化，修改它的用例需复原；滚轮逐列停稳即提交，拨到 24 小时途经的 23 小时会成为最后有效值。iOS 上 XCUIElement 没有 increment/decrement，UI 测试按 56pt 点按相邻刻度。iPad、真机触感、大字号未实测。

## macOS 工作台切换器滑动选中（2026-11-01）

- 原生 `.segmented` 由 NSSegmentedControl 绘制，选中态只能原地切换，因此 `MacWorkbenchToolbar.swift` 改用自绘 `WorkbenchSwitcher`：单个常驻滑块 + `offset`，弹簧 response 0.3、damping 1；未用 `matchedGeometryEffect`，避免条件视图交叉淡化。动画绑定 `selection` 值，⌘1/2/3 同样滑动，工作台内容不被带动。
- 无障碍继续以原生分段 Picker 表达（`accessibilityRepresentation`，标识符 `calculator-view-picker` 不变）；Reduce Motion 下直接跳转。本轮仅做 macOS 15，macOS 26 Liquid Glass 暂不适配。
- 内容页过渡：`ContentView` 用 `ZStack` + `.id(store.activeView)` 给三个工作台独立身份，新页沿滑块方向平移 20pt 并淡入（与滑块共用 `WorkbenchMotion.travel`），旧页 0.12s 原地淡出以避免表单重影；Reduce Motion 只保留 0.15s 淡变。`previousPage` 在 `onChange` 中更新，比 `activeView` 晚一次刷新，body 才能读出方向。未加 `.clipped()`，否则会裁掉滚动到工具栏下方的内容。录制/快门不再共用滚动位置，切换后回到各自顶部。
- 验证：macOS Debug 编译通过；静态外观已看过，填充取值后未再目视确认。滑动动画本身、内容页过渡（含胶片页 HSplitView 的淡变）、`testMacWorkbenchToolbarAndKeyboardActions` 及点击切换尚未实际运行，工具栏项重建是否打断动画仍待人工确认。

## 本地临时文件整理（2026-10-05）

- 可复用的发布截图、测试脚本与合成扫描样本、诊断记录、图标设计原稿和历史签名分发包已集中到 `/Users/rasteaks/Desktop/FFFilm/未命名文件夹`。以后需要这些资料时，优先查看该目录的 `整理说明.txt` 和 `清理记录-20261005/result.json`；后者记录原路径、现路径、用途和完整性校验。此前记录中的 `/tmp/FFFilm-*` 路径仅代表当时的验证位置，不再作为现存文件位置。
- 构建缓存、过期测试结果与中间截图、空测试偏好和运行目录、重复图片及生成的 `premium-audit.json` 已移至 `/Users/rasteaks/.Trash/FFFilm-临时文件清理-20261005`，未永久删除。需要新的构建、测试或审计结果时从当前源码重新生成，不将这些产物提交到 Git。
- 主仓库、Git 历史、当前未提交的缩放实现与测试、图标正式源文件、Codex Run 配置保留原位。正式应用、真实摄影工程、用户设置、应用数据及 Xcode Organizer 签名归档保留各自正常位置。独立的 Formats & Data Rate Calculator 仓库及其临时资料不属于本次范围。
- `复用脚本与样本/FFFilm-import-delegate-project.fffilm` 的扫描路径已更新为同目录 `FFFilm-import-16bit.tiff`；旧安全书签已移除，首次在应用中打开时按原生定位提示选择该 TIFF。原始 JSON 留在清理记录中作对照；这是合成回归样本，不是真实摄影工程。
- 验证：131 个保留资料文件完成 SHA-256 校验；107 个受保护源码、配置和资源文件与整理前完全一致。移动目录核对了文件类型、大小和 inode，并保留逐项恢复清单。应用源码没有修改，本次不重新构建或运行应用测试，以免重新生成刚清理的产物。

## macOS film canvas zoom (2026-10-04)

- Confirmed the fixed 1800px canvas, absent zoom render demand, mode-switch reset, asymmetric ×1.5 button steps and missing explicit zoom accessibility identifiers. Normalized crop drag/drawing coordinates remain valid; preserve them.
- FilmStore owns independent Strip/Frame zoom and normalized viewport centers. FilmZoomScrollView wraps only the SwiftUI canvas to anchor zoom and handle native pinch, Command-scroll and double-click. Toolbar/menu actions share fixed 1/1.5/2/3/4/6/8 stops, Fit and scene-focused Command shortcuts; imported scans reset both modes.
- Canvas demand uses source geometry, viewport points, zoom and local display scale. Debounce sharper previews, reject stale/cancelled work, crop/rotate the full source before downsampling, and retain one bounded RGBAh display cache (8192px long side / 16,777,216 pixels). Keep the import/thumbnail/detection preview at 1800px and preserve full-resolution exports.
- Verification: all 38 focused macOS film/zoom/format/language tests passed (`/tmp/FFFilm-zoom-verified-tests.xcresult`), including source-pixel detail, rotated crop/export dimensions, tier reuse, source-reset cancellation, attached-window restoration and direct native Command-wheel dispatch. macOS Debug and iOS Simulator Debug builds passed. The independently named verification app on macOS 15.7.3 exercised 800% preview, Command +/−/0, two-axis scroll restoration across workbench tabs, independent mode zoom, selecting another frame without reset, double-click, 200% crop-border drag plus one-step undo, and the 820pt minimum window width. Strict UI audit, catalog validation and diff checks passed; DESIGN lint has zero errors and its 13 existing token warnings. Physical trackpad pinch and a hardware Command-wheel gesture were not exercised; the wheel unit test does not post input to the desktop.

## macOS scan drops, physical film formats and contiguous frames (2026-10-04)

- Accept a single TIFF/FFF Finder drop across the empty or loaded Film page. Reuse the existing unsaved-project prompt, input-profile selection and import gate; keep security-scoped access alive across sheets and asynchronous decoding. Reject folders, unsupported/remote URLs, multiple files and competing operations before modifying the project.
- Analyze the bounded oriented preview and explicit scan DPI for 135 / 120 / large format. Require paired periodic edge holes for a DPI-free 135 inference; do not guess a format from aspect ratio alone. Show Unknown when evidence is insufficient, and provide a native format override that persists as an optional version-1 field. Format affects geometry only; source pixels and ICC handling retain their existing behavior.
- Add frame replaces the full-scan placeholder with a suggested first slice, then joins the last frame's lower boundary (right boundary on horizontal strips). Use reliable interior gaps when available, 135 24×36 geometry, 120 square first-frame fallback, and a 5:4 large-format fallback. Per the user's explicit decision, unmeasured 120 frames default to 6×6 initially and then inherit the preceding frame's height. Preserve Draw frame as a precise placement alternative. Insufficient remaining length refuses the addition without changing selection or undo; a full-image single sheet does not repeatedly replace itself.
- Physical-size references: [Kodak 24×36 / 135 specification](https://www.kodak.com/global/plugins/acrobat/en/consumer/products/techInfo/f15/f15.pdf), [Kodak perforation pitch](https://www.kodak.com/en/motion/page/frequently-asked-questions/). DPI limits and perforation matching tolerances are app heuristics, not a calibrated scanner/film identification guarantee.
- Verification: 32 focused macOS film/import/language tests passed (`/tmp/FFFilm-film-features-final-tests.xcresult`); macOS Debug build/launch and iOS Simulator Debug build passed. Actual macOS 15.7.3 UI checks covered TIFF import, Automatic (120), sized first-frame replacement, numeric height adjustment followed by an exactly adjoining frame, and Finder drag into an edited project: Cancel preserved the two frames; Don't Save loaded the dropped scan. Inspected the native format menu and preview screenshot. Localization/format placeholders, catalog validation, strict static UI audit and diff checks passed. The macOS 26 drop API compiled but was not exercised on a macOS 26 runtime; no claim of identification accuracy for an untagged, cropped scan is made.

## macOS runtime app icon refresh (2026-10-04)

- The source artwork, 13 raster fallbacks, compiled native catalog and installed app ICNS all contain the current grayscale time-slices icon. The reported stair-step bitmap is absent from the current icon resources; refresh FFFilm's LaunchServices registration and explicitly load the compiled `CFBundleIconName` asset into `NSApp.applicationIconImage` at launch.
- Read the native asset through Bundle so platform masking, padding and appearances come from the compiled catalog. Verify the running app's icon itself, rather than only the source PNG or Finder's cached icon.
- Verification: inspected source/fallback/package icons and exported the actual `NSApp.applicationIconImage` from the independently named FFFilmVerification build; it shows the current grayscale time-slices artwork. Final focused macOS tests passed 22 cases, including packaged privacy values and window-delegate lifetime; the existing iPhone language/privacy run passed 4 cases.

## Film native-sheet delegate lifetime (2026-10-04)

- Reproduced TIFF import returning to an empty workbench with `busy == false`, `presentingSheet == true` and an idle renderer. The dismissed native file sheet had not delivered completion, leaving import, close and quit gated before decoding began.
- Retain the original `NSWindowDelegate` while FilmWindowGuard forwards callbacks. NSWindow's delegate reference is weak; a weak reference in the proxy also loses SwiftUI's sheet lifecycle owner. Restore the original delegate and release the proxy's ownership on window close, while keeping renderer teardown and unsaved-project protection.
- Add a regression that checks delegate survival beyond its creator's scope, Objective-C forwarding of `windowDidEndSheet`, and restoration/release on close. Preserve the preceding native-panel dismissal and platform privacy changes.
- Verification: 22 focused macOS film/language tests passed, including the new lifecycle regression (`/tmp/FFFilm-import-delegate-final-tests.xcresult`). Debug build/launch, strict static UI audit and diff checks passed. Native runtime checks covered 8-bit TIFF import, cancel/reopen, first import of a 33.6 MB 16-bit TIFF, three-frame detection, project save/reopen, window close and normal quit; preview was visually inspected. These checks used generated fixtures rather than the user's TIFF.

## Film import sheet dismissal and platform privacy keys (2026-10-03)

- Explicitly order out native open/save panels before releasing FilmStore's presentation gate and invoking follow-up work. AppKit can deliver completion while a panel remains onscreen; the imported scan then appears behind an empty blocking sheet. Dismiss unsaved-project and input-profile alerts before opening their next panel as well.
- Move camera and add-only Photos purpose strings from SDK-conditional generated-plist settings into `Configuration/FFFilm.iOS.plist`. Xcode was emitting those conditional keys with empty values into macOS bundles. Preserve the existing English/Simplified Chinese InfoPlist catalog; the desktop workbench continues to use selected files without camera/Photos keys.
- Add a packaged-plist regression on both platforms; reuse the existing film renderer/import regressions for image decoding. Runtime checks use the independently named FFFilmVerification app so concurrent Xcode use of the regular app does not interfere with panel actions.
- Verification completed on 2026-10-04: 22 focused macOS film/language tests and 4 iPhone 17 Pro language/privacy tests passed. Debug/Release macOS and Debug simulator/Release device builds passed; packaged privacy values and both translations were checked, with no empty-purpose-string warnings. The user's 582.9 MB, 5195 × 37403, 8-bit Adobe RGB `002.tif` imported successfully with no empty sheet; adding/undoing a crop frame and Save-prompt → save-panel → Cancel returned to an editable workbench. Temporary diagnostic output was removed. Final macOS result: `/tmp/FFFilm-import-complete-mac.xcresult`; iOS result: `/tmp/FFFilm-import-ios-tests.xcresult`.

## 100/3 camera FPS preset (2026-10-02)

- Add `33.333 (100/3)` only to the shutter Camera FPS menu using the existing native menu and draft-clearing store update. Store `100.0 / 3`, not the displayed decimal; preserve the Project FPS presets and literal decimal input.
- Rationale: [Sony's CineAltaV 2 firmware announcement](https://www.sony.com.cn/content/sonyportal/zh-cn/cms/newscenter/product/2023/20230609-1.html) explicitly associates 33.333 variable FPS with anti-flicker at 50 Hz. Under this app's ideal 100 Hz optical model, the derived frame interval is 30 ms, exactly three light periods, so successive frames sample the same light phase when timing is stable. Interpreting capture at 25 fps gives 0.75× playback and 4/3× duration.
- Distinguish frame-phase repetition from the engine's existing complete-exposure-cycle criterion: at 100/3 fps, 180° exposes for 15 ms (1.5 light cycles), while 120°/240°/360° expose for 10/20/30 ms. Keep that criterion and its reference candidates unchanged. Stable timing and light periodicity are assumptions, not guarantees for PWM, LEDs, rolling shutters or real camera rate accuracy.
- Verification: 31 macOS shutter/store tests passed (35 executions including parameters); the iPhone 17 Pro input workflow passed, including exact 1/100 s at 120°, draft replacement and exclusion from Project FPS. Inspected the retained open-menu screenshot. Strict UI audit and diff checks passed; DESIGN lint reported zero errors and 13 existing token warnings. Results: `/tmp/FFFilm-100over3-mac-verified.xcresult`, `/tmp/FFFilm-100over3-phone.xcresult`. No physical-camera/lighting verification was performed.

## Distribution copy review and inline FPS import (2026-10-02)

- Review the 410-entry string catalog, visible calculator/settings/camera-library/film workflows and permission copy. Remove duplicate settings labels/persistence instructions, recording-task helper paragraphs, repeated duration descriptions and the shutter form's duplicate limit hint. Show a shorter video-estimate footer only on Recording.
- Shorten bilingual guidance while retaining units, errors, permissions, camera support, FFF compatibility and flicker-model limitations. Replace developer-facing FFF sample requests with TIFF recovery guidance; remove the stale camera exposure-setting reference, correct the single-light Chinese message and translate shutter playback/cycle readouts.
- Supersede the earlier separate-row import placement: put the existing import action inside Camera FPS beside the presets menu, using a named icon button with the platform's existing control height, tooltip and press feedback. Keep both-rate confirmation below the field and preserve one-shot semantics/draft clearing.
- Reuse existing UI tests with an inline-position/accessible-name/touch-target assertion and retained screenshot. Align existing localization and comparison assertions with the edited copy. No publishing or distribution settings are changed.
- Verification: 42 macOS language/film/shutter tests passed. Six relevant iPhone UI workflows passed across the initial run and focused recheck, plus the inline-import workflow on iPad Pro 13-inch (iOS 26.3). The initial 44pt assertion hit floating-point subtraction noise and passed after adding a 1e-6pt comparison tolerance. Reviewed retained Chinese settings, decimal FPS and inline-import screenshots. Strict UI audit, catalog/format-argument validation and diff checks passed; DESIGN lint has zero errors and 13 existing token warnings. Bundles: `/tmp/FFFilm-release-copy-mac.xcresult`, `/tmp/FFFilm-release-copy-phone.xcresult`, `/tmp/FFFilm-release-copy-phone-recheck.xcresult`, `/tmp/FFFilm-release-copy-ipad.xcresult`. Physical-device and largest Dynamic Type checks were not run.

## Shutter frame-rate import placement (2026-10-02)

- Initial placement, superseded by the inline FPS import above: group camera fps and (in matching mode) project fps before the remaining shutter parameters, with a trailing import row below them.
- Preserve the existing one-shot import action, draft clearing, accessibility identifiers, native button style and platform control heights. Reuse the current compact stack/adaptive grid without adding layout tokens or changing calculation behavior.
- Verification: existing iPhone 17 Pro import and mode-switching UI tests passed; the import UI test also passed on iPad Pro 13-inch (iOS 26.3). Reviewed the retained iPhone matching-mode screenshot. macOS build, strict UI audit (zero findings), catalog validation and diff checks passed. Result bundles: `/tmp/FFFilm-shutter-import-phone.xcresult` and `/tmp/FFFilm-shutter-import-ipad.xcresult`. Largest Dynamic Type and physical-device layout were not exercised.

## Recording control order and result simplification (2026-10-02)

- Show recording format before the task-specific storage plan in the shared recording controls. Preserve the selected task, format choices and duration drafts.
- Remove the recording result’s Technical details disclosure, expansion state and supporting view; retain the answer, hourly rate and comparison actions. Shutter details remain part of the separate shutter workflow.
- Verification: both existing English/Chinese recording-task UI regressions passed on iPhone 17 Pro, covering task switching and duration draft retention. macOS build, strict static UI audit and diff checks passed; DESIGN lint has no errors (13 existing token warnings).

## In-app language preference (2026-10-02)

- Add a native Settings picker for 简体中文 / English. Use the supported system language initially and persist explicit selection under `fffilm.app-language`.
- AppLanguagePreference shares observable state across windows; FFFilmApp injects the selected locale without rebuilding view identity. Keep calculator inputs, selected tabs and image sessions intact.
- AppText resolves dynamic copy, validation and workflow feedback using the selected language bundle; desktop film labels and UIKit image accessibility follow the same preference. Numeric input/formatting retains the system region.
- Resolve native navigation titles explicitly to avoid stale UIKit title caching after a second language switch. Simulator regression covers both directions, translated validation, retained duration/FPS inputs and persistence under the opposite system language.
- Verification: focused macOS language/storage/calculator tests and the iPhone 17 Pro language UI regression passed; final macOS build, catalog validation, strict static UI audit and diff checks passed. DESIGN lint has no errors (13 existing token warnings). No physical-device or iPad runtime verification.

## Shutter calculation optimization (2026-10-02)

- Preserve exact integer milli-Hz GCD candidates and their priority. For each fixed-cycle compromise interval, replace 48-step bisection with the analytical minimax error from pairwise interval-intersection and exposure-endpoint bounds. Clamp the recovered optimum to its interval to handle floating-point roundoff; retain preferred-angle/lower-angle tie ordering and bounded approximate search labels.
- Cache one shutter result per CalculatorStore using the complete ShutterSettings value. Always read the observed settings on cache hits, and keep the cache itself observation-ignored so edits, import, reset and undo refresh results without render-triggered recalculation.
- Keep the existing cycle-deviation model; do not reinterpret it as measured brightness or flicker. Regression coverage compares analytical results against an independent vertex oracle (including 16 frequencies and clipped exposures), and verifies cached-result observation and invalidation.
- Verification: macOS ShutterTests and CalculatorStoreTests passed (31 tests, 35 executions including parameters), result `/tmp/FFFilm-shutter-optimization-tests.xcresult`; `git diff --check` passed. An isolated `swiftc -O` microbenchmark using the old/new production compromise functions measured about 3.5× faster solving for 16 rates (both exhaustive and sampled searches); this excludes parsing, cache benefits and end-to-end UI latency. Harness: `/tmp/FFFilm-shutter-benchmark.swift`. No iOS runtime or physical-camera verification was performed.

## Separate recording calculations (2026-10-02)

- Add window-local Storage needed / Recording time tasks sharing camera format. Expose only actual recording duration or media capacity for the selected question, preserving both inputs across switches.
- Promote the selected answer above the shared rate; keep compact summary and human-readable copy task-specific. Comparison snapshots and legacy configuration links retain complete settings.
- Reuse native controls and existing monochrome tokens. Keep valid draft commit/invalid draft retention, bilingual labels and accessibility identifiers; update focused store and UI regressions.
- Verification: macOS build and all 9 CalculatorStoreTests passed. iPhone 17 Pro / iOS 26.3 passed launch, English/Chinese task switching, input isolation/retention and duration validation tests. Reviewed both Chinese task screenshots; catalog validation, localization placeholders, strict UI static audit and diff checks passed. No physical-device or iPad runtime verification.

## Review follow-up fixes (2026-10-01)

- AVCaptureDevice.minimumFocusDistance is reported in millimeters. Convert to centimeters with /10 in the camera settings; retain the existing unknown/fixed-focus visibility behavior and correct the unit comment.
- Localize the macOS Calculator menu through nav.calculate and translate all workbench/pin/copy tooltips in English and Simplified Chinese. Resolve conditional copy tooltips as Text so SwiftUI keeps localization context.
- Keep unsupported-overdrive normalization before cadence validation as defensive ordering. The existing rate policy already ignores overdrive on unsupported cameras; this is not a demonstrated frame-rate fix.
- Share FilmProject.maximumFrames across validation and automatic/manual additions. Reject additions before mutating project, selection or undo state, with explicit bilingual failure feedback. Number both manual and detected frames from surviving numeric names, preserve custom labels, and handle Int.max without overflow.
- Use one native 44pt Open Settings action for denied camera access in document and immersive workspaces. First denial stays in the document workbench; denial after reopening an already-used camera also exposes recovery in the immersive view.
- Regression coverage adds real three-frame detection at the 1000-frame boundary, placeholder replacement, deletion/manual-name numbering, oversized numeric labels and selection preservation. Simulator UI coverage verifies 20 mm displays as 2 cm and exercises initial/restart denial in English/Chinese with DEBUG-only fixtures.
- Verification: 33 focused macOS unit tests and 18 iOS NegativeStoreTests passed. Both camera UI regressions passed on iPhone 17 Pro / iOS 26.3. Built macOS English/Chinese menu, tooltip and frame-limit resources match the catalog. Catalog validation, strict UI static audit and diff checks passed. No physical-device verification was performed. Results: `/tmp/FFFilm-review.yi2Bok/fix-mac.xcresult` and `/tmp/FFFilm-review.yi2Bok/fix-ios.xcresult`.

## External image opening (2026-09-29)

- Declare TIFF/JPEG/PNG/HEIC/HEIF as alternate Viewer document types in an iOS-only plist. Use system document-open delivery rather than a share extension or custom URL-scheme workaround.
- ContentView owns the persistent NegativeStore and handles onOpenURL before the Film Preview tab exists, selects that tab, and dismisses the calculator camera picker. NegativePreviewView observes an external-open identity to reveal the document workspace and dismiss import/settings sheets. Existing camera fixtures remain confined to DEBUG simulator setup.
- Retain security-scoped URL access across asynchronous import; coordinate provider reads and copy into private temporary storage. Decoding validates actual content, preserving the current asset/base on failure. A pending Photos transaction completes before the latest queued external file is imported.
- Regression coverage includes source replacement, corrupt/non-file URLs, private-copy lifetime, queued imports during Photos writes, and system document-open UI delivery.
- Verification: iPhone 17 Pro / iOS 26.3 passed 18 NegativeStoreTests and the NegativeTests renderer suite after coordinated reading (opt-in large-TIFF stress skipped). All five NegativeUITests passed in the initial routing run; the extended TIFF workflow subsequently verified Photos → Share → FFFilm → automatic Film Preview import (`/tmp/FFFilm-photos-share-verified.xcresult`). Cold and repeated document-open UI delivery passed. iOS-device/macOS builds, macOS NegativeTests, packaged plist inspection, localized catalog validation, strict UI static audit and diff checks passed. Physical-device and real iCloud-provider behavior remain unverified.

## Save positive to Photos (2026-09-29)

- Add Save positive to Photos (JPG) to the shared export menu for file review and immersive camera. Export the committed positive at source dimensions through the existing renderer, regardless of comparison/zoom, then import the encoded file with PhotoKit. Existing TIFF/PNG/JPG sharing remains available.
- NegativePhotoLibrary requests add-only access, with English/Chinese usage descriptions scoped to iOS device and simulator builds. NegativeStore owns progress and success/permission/failure alerts, prevents duplicate saves, and retains/deletes the temporary file around the asynchronous Photos transaction. Rendering/authorization can be cancelled; submitted Photos transactions finish across backgrounding and cannot be presented as cancellable.
- Unit coverage includes saved dimensions, duplicate taps, denied access, write failure/retry, cancellation before submission and file lifetime across a submitted transaction. The existing TIFF UI workflow now also saves through real PhotoKit in the simulator.
- Verification: iPhone 17 Pro / iOS 26.3 passed all 16 NegativeStoreTests and 4 NegativeUITests, including first-run system permission and actual PhotoKit success (`/tmp/FFFilm-photos-tests.xcresult`). Unsigned iOS-device and macOS builds passed. Built iOS bundles contain localized add-only usage text and no read-library usage key. String-catalog validation, strict UI static audit and diff checks passed. Physical-device Photos saving was not exercised.

## Preview review fixes (2026-09-28)

- Publish zoom renders through NegativeImageState only when their actual long-side resolution exceeds the cached variant. Memory-capped or equal-size results retain the current original/positive bitmap; source import and film-base changes still replace their images normally.
- Pass the owned source URL into NegativeZoomView. Preserve the viewport across tiers/comparison for one source, but reset to centered fit for every new source, including identical preview dimensions. Camera frames keep their stable nil file identity.
- Added deterministic bitmap-publication and UIKit viewport regressions, covering both comparison variants, unchanged-resolution results, retained zoom/pan, changed aspect ratio and same-size replacement files.
- Verification: iPhone 17 Pro / iOS 26.3 passed all 13 NegativeStoreTests and all 4 NegativeUITests (`/tmp/FFFilm-review-fixes.xcresult`). Strict UI static audit and `git diff --check` passed. Memory-capped publication was simulated with smaller bitmaps; no physical-device memory-pressure run was performed.

## File preview follow-up (2026-09-28)

- Keep progress/errors above the tab bar with a bottom safe-area inset. File previews start at 1800px and sharpen after a 250ms settled zoom demand, capped by source dimensions and the device memory budget; preserve the viewport when swapping bitmaps. Camera resolution, source sampling and full-size exports remain unchanged.
- Review fixed unsigned memory-budget subtraction and added post-render cancellation/source/calibration checks. Both comparison directions now request the retained display resolution. Added regression coverage for switching back to the original after zooming the positive.
- Removed the temporary large-TIFF diagnostic UI test and updated DESIGN.md and the workflow documentation. Verification: iPhone 17 Pro (iOS 26.3) NegativeTests and NegativeStoreTests plus all four NegativeUITests passed (`/tmp/FFFilm-negative-followup.xcresult`); after adding the comparison regression, all 11 NegativeStoreTests passed (`/tmp/FFFilm-negative-store-final.xcresult`). The opt-in large-TIFF stress case was skipped. Unsigned iOS-device build, string-catalog JSON validation and `git diff --check` passed. Physical-device memory/camera acceptance remains unverified.

## Fill-screen framing removal (2026-09-28)

- Removed the Full frame / Fill screen display toggle from the immersive camera at the user's request: the complete frame is always fitted outside the header/action panel, so film edges are never cropped and no display-mode entry exists.
- Dropped `cameraFillsScreen` state, the framing button, the `fillsScreen` parameter chain through NegativeImagePanel/NegativeCanvas/NegativeZoomView and the `max()` scale branch in `layoutSubviews`; the `showsWholeFrame` overlay-inset condition collapses to the always-fit layout. Deleted the `negative.camera.fit`/`negative.camera.fill` string-catalog keys.
- The UI test now asserts the full frame stays within screen bounds instead of toggling framing. Design/workflow docs state the fixed fit behavior.

## Review cleanup after EV removal (2026-09-28)

- Full-diff review (every changed file read end to end, all four UI tests executed on simulator) found no correctness bugs but two leftovers from the immersive-camera rework: `NegativeStore.cameraTapSamplesBase` had no remaining writer of `true` after the tap-mode switch removal, and five localization keys were orphaned (`negative.cameraSampleHint`, `negative.camera.tapAction/tapFocus/tapBase`, `negative.camera.autoFocus`). The workflow doc's tap-interaction sentence still described the removed segmented control.
- Removed the dead property with its unreachable hint branch, tap-sampling conditions and no-op `onAppear` reset; camera taps are now always focus during live preview and the explicit Sample action is the only sampling entry. Deleted the five orphaned string-catalog keys and aligned the doc sentence with the explicit-sample-only flow.
- Verification: iOS build, unit tests and the camera UI suite passed after cleanup; string catalog JSON validated and an automated scan confirmed no orphaned `negative.*` keys remain.

## Exposure compensation removal (2026-09-28)

- Removed manual EV exposure compensation from the negative camera: the light table is normally bright enough, and continuous auto-exposure plus film-base sampling already normalizes global brightness. This also removes the heaviest control path, where each slider commit restarted the whole capture session.
- Dropped `NegativeCameraSettings.exposureBias`, `NegativeCameraConfiguration.exposureRange`, `NegativeStore.setExposureBias`, `setExposureTargetBias` at capture start, the settings-sheet slider/reset row, both localization keys and the UI-test slider step. Unit-test calibration invalidation now asserts through a resolution change instead of an EV change.
- Continuous auto-exposure/white balance and the lock-on-sampling workflow are unchanged. Design and workflow docs updated to state that brightness is handled by AE plus base sampling.

## White balance lock compatibility (2026-09-28)

- Sampling locks the current AWB result with `AVCaptureDevice.currentWhiteBalanceGains`, rather than passing the numeric `deviceWhiteBalanceGains` back as custom gains. Devices without custom-gain locking support accept this sentinel; explicit gains can raise an Objective-C exception even when `.locked` white balance mode is supported.
- Preserve the existing mode checks, configuration lock, completion callback, generation guard and subsequent-frame settling. This workflow freezes automatic white balance and does not need custom RGB gains.
- Verification: unsigned iOS device build and `git diff --check` passed. Actual virtual-camera sampling still requires physical-device verification.

## iPad live-camera memory investigation (2026-09-27)

- Report: iPad14,3 running the negative live camera was terminated for memory pressure during an approximately 20-minute Xcode debug session. The user confirmed the camera remained in original mode without film-base sampling or positive conversion.
- Read-only profiling of the running iPad app: a 45-second Activity Monitor trace measured 60.61–60.66 MiB physical footprint. A subsequent 180-second trace, after attaching Allocations, measured 92.99–93.06 MiB with no sustained growth. Different profiler attachment states are not a before/after code comparison.
- The 30-second Allocations trace recorded 578 Core Image VM allocations, of which 576 were transient and two remained (14.06 MiB). Its roughly 3.97 GiB cumulative allocation total is churn, not resident memory or evidence of a leak.
- Xcode showed its debug session had ended during this investigation. The device's available Jetsam report did not include FFFilm or match the reported termination time. These captures do not reproduce or resolve the original kill; do not claim a fix or long-duration acceptance. Next reproduce original-mode live preview under the original Xcode diagnostics and capture memory growth before changing the rendering path. View debugging was enabled in the supplied failure metadata, but no evidence yet establishes it as the cause.
- Local trace artifacts: `/tmp/FFFilm-live-footprint.trace`, `/tmp/FFFilm-live-allocations.trace`, `/tmp/FFFilm-live-long.trace`. No production code was changed for this investigation.

## Current app icon (2026-09-21)

- **Shipping integration:** user approved the grayscale time-slices PNG for Icon Composer and all project icons. `design/icon/format.icon` is the native single-raster source; `FFFilm/AppIcon.icon` is its synchronized build input. Xcode 26.3 compiles it under the existing AppIcon name. `script/update_icons.sh` refreshes the native copy, appearance previews and all 13 raster slots.
- Verification: final macOS and iOS Simulator builds pass; all 13 dimensions, opaque iOS channels, neutral tinted fallback, native macOS margins and source synchronization pass. Native Composer opening, saved material settings and small-size appearance were checked. Current app was not restarted: automatic review rejected the existing script's unconditional force-quit, so build-only verification was used.

- Visual direction: express data calculation indirectly through cinematic rhythm. Preserve the three angled slices, gaps and stagger, with dark-to-light neutral grays from left to right. Approved artwork: `design/icon/explorations/2026-09-21-time-slices-grayscale/time-slices-grayscale.png`.
- At the user's request, removed the old icon archive and four superseded exploration rounds. Retain only the approved grayscale artwork, its prompt, current native documents, normalized source and active exports. Cleanup verified that current icon asset contents were unchanged and all resource references remain valid.

## Project plan

- Settings display the selectable support address `zhuyutian041119@foxmail.com`, matching the support site, with Simplified Chinese and English instructions for copying it into a mail app. Issue feedback remains paused: its form, submission service, endpoint configuration and dedicated outgoing-network entitlement are removed; no GitHub issue is created from settings.
- Support-site copyright attribution names 朱煜天 as the rights holder; FFFilm remains the product name in all three page footers.
- App Info.plists use `NSHumanReadableCopyright = © 2026 朱煜天`: the macOS source plist declares it, and both Xcode build configurations inject the field into built apps on each platform.
- Publish the static `support/` directory as the GitHub Pages artifact through `.github/workflows/pages.yml`; its `index.html`, `support.html`, and `privacy.html` become the site root and the two App Store Connect URLs. Trigger deployment on support-site or workflow changes, with a manual dispatch option.
- Support-site display type is a self-hosted Noto Serif SC subset in `support/fonts/` (SIL OFL, `OFL.txt` alongside), generated with `pyftsubset` from the characters in headings, frame titles and the privacy statement; iOS preinstalls no Chinese serif. Regenerate it when those strings gain new characters. Site icons in `support/icons/` are refreshed by `script/update_icons.sh`: browser tabs use the macOS slots, the Apple touch icon uses the opaque iOS fallback. Ledger lanes on `privacy.html` restate retention facts, so update them with the matching row. The report form stays off the page: it lives in a `<dialog>` sheet opened from the contact section, an unanswered search or `#report`, with a plain checklist as the no-script fallback. The only client-side storage is the `fffilm-theme` preference in `localStorage`; report-form text is never stored and reaches the developer only through the visitor's own mail app.
- Export compliance: declare `ITSAppUsesNonExemptEncryption = NO` for the iOS generated Info.plist and macOS source plist while the app and linked dependencies use no non-exempt encryption. Reassess if encryption-related capabilities or dependencies are added.
- Repository hygiene: exclude local `.codex/` configuration, macOS metadata, Xcode user state and build products through `.gitignore`. Keep shared Xcode schemes, tests, project documentation and icon design sources/explorations versionable.

- Build a native SwiftUI format, data-rate and shutter calculator for iOS and macOS only.
- Keep camera metadata and published rate anchors in `FFFilm/Catalog.json`; decode them into immutable Swift catalog models.
- Keep selection normalization and all calculations in `CalculatorEngine` so UI and unit tests use the same implementation.
- Keep mutable workflow state in the `@Observable` `CalculatorStore`; views receive only the store or values they render.
- Preserve the compact monochrome workbench, video-only calculation boundary, Quick Start shortcuts and four-item comparison limit from the original Tauri application.
- In Recording time, expose estimated recording time from selected media capacity and actual capture cadence; distinguish it from project playback duration.
- In RATE, expose `PROJECT FPS` only for standalone ProRes. Camera profiles expose only `SENSOR FPS`, which already drives data-rate, recording-time and daily-storage calculations. Keep the desktop timing row at three columns.
- Allow free-form positive decimal shutter inputs while keeping validation in `CalculatorEngine` so invalid values cannot produce non-finite results.
- Treat `DESIGN.md` as the durable UI contract; keep the live result above detailed controls on compact iPhone layouts and retain native 44-point interactions.
- Keep `design/icon/format.icon` as the canonical app-icon source, synchronized to `FFFilm/AppIcon.icon` by `script/update_icons.sh`. Use the compiled native macOS rendition for padded raster slots; use opaque square artwork for iOS fallbacks and neutral luminance for the tinted fallback.
- Use native Liquid Glass only on supported Apple OS versions and retain a material fallback for earlier macOS versions.

## Architecture

- `Models.swift`: catalog, settings and result value types.
- `CalculatorEngine.swift`: option compatibility, rate lookup, media planning, active-area geometry and shutter calculations.
- `CalculatorStore.swift`: user selections, dependent-state synchronization, camera favorites persistence and pinned setups.
- `ContentView.swift`: adaptive SwiftUI workbench and native controls.
- `Catalog.json`: ARRI, Sony, RED, DJI, Kinefinity and Apple ProRes source data.

## Verification

- Build the `FFFilm` scheme for macOS and an available iOS Simulator.
- Run `FFFilmTests` to verify catalog completeness and representative ARRIRAW, ProRes, DJI and shutter results.
- Run `FFFilmUITests` on an available simulator to verify launch and core controls.
- Manually test camera/mode/resolution/codec synchronization, ALEXA 35 Xtreme overdrive, Quick Start persistence, copy, reset and compare pins.

## Product boundary

All displayed rates are video-only planning estimates. Validate camera firmware, codec settings and recording media before production use.

## Kinefinity support (2026-09-21)

- Add MAVO Edge 8K, MAVO Edge 6K, MAVO mark2 LF/S35 and VISTA using official recording tables. Preserve all published ProRes rows, including oversampling and crop modes.
- Camera and resolution codec allowlists intersect with existing codec restrictions. MAVO native-gamut ProRes supports LT through 4444 XQ; VISTA supports LT/422/HQ only. Proxy and generic HEVC are excluded.
- Store published optical width/height in millimeters when available; this avoids treating an oversampled output as a sensor crop. Rows without published optical dimensions retain the existing pixel-proportional estimate.
- Include the published minimum and maximum sensor frame rates alongside standard rates without changing older camera profiles.
- Separate KineOS 8.0 RAW modes contain only explicitly documented DNG rows. Estimate packed 12-bit video payload; file headers, padding, audio and filesystem overhead are excluded. Native-gamut ProRes modes do not represent the separately limited BT.2020 modes.
- VISTA H.265 is deferred: the official page gives 400/200/80 Mbps at 4K 25fps but no complete resolution/frame-rate scaling rule. Do not substitute the generic HEVC estimate.
- Use the detailed VISTA recording table where overview/FAQ rounded frame rates disagree. Older TERRA/MAVO/KineRAW models are outside this catalog addition.
- Sources: [Edge 8K](https://kinefinity.com/zh/products/mavo-edge-8k/specs), [Edge 6K](https://kinefinity.com/zh/products/mavo-edge-6k/specs), [MAVO mark2](https://kinefinity.com/zh/products/mavo-mark2/specs), [VISTA](https://kinefinity.com/products/vista/specs), [KineOS 8.0](https://kinefinity.com/zh/support/guides/kineos-8-0-notes).
- Focused regression tests cover every added mode/codec, frame-rate limits, invalid-codec normalization, oversampled optical coverage, DNG payload rate and recording duration.
- `script/build_and_run.sh --verify` builds and launches the macOS app and checks its process.
- Verified: macOS and iOS Simulator builds; macOS app launch and manual Kinefinity selection/RAW switching; complete macOS unit-test target (including all three new Kinefinity regression tests).

## Shutter workbench (2026-09-21)

- MODE 选项使用中文描述：快门换算、频闪参考快门、升格 / 降格；沿用原有模式标识与计算逻辑。
- Three modes share camera fps and a user-set theoretical maximum angle: conversion, periodic-light candidates, and over/undercrank matching. Actual camera limits and angle increments are not cataloged.
- Use exposure seconds internally: `t = angle / (360 * cameraFps)`. Keep the reciprocal denominator explicitly named; never round inputs or computed values to displayed precision.
- Equal-exposure matching uses `t = baselineAngle / (360 * projectFps)`; constant-angle matching uses camera fps. Retimed playback speed is `projectFps / cameraFps`, duration is its reciprocal, assuming frame-by-frame interpretation without interpolation or blending.
- Periodic-light candidates use `t = n / opticalHz`, positive integer `n`. Mains 50/60 Hz assume optical 100/120 Hz; custom input is already optical Hz. Search only bounded neighbors of the target cycle count and return at most three candidates, with lower angle winning distance ties.
- Preserve theoretical angles above the user's maximum. Missing candidates do not prove flicker; model matches are not guarantees for LEDs, PWM, rolling shutters or fluctuating power. Optional matching checks never replace the exposure target.
- Validate active inputs in the engine and share field limits with the editor. Reject non-finite values, unsupported cadence, underflow/overflow and unrepresentable cycle counts rather than silently choosing defaults. Fractional presets explicitly opt into rational fps; typed decimals remain literal.
- Store draft strings in the editor, with pending and inline error states. RATE import is one-shot, preserves angles and light settings, and never changes RATE. RESET restores all shutter defaults and clears drafts. No shutter persistence or configuration-link migration is introduced.
- Verify formula round-trips, precise display, candidate ranking against a small exhaustive oracle, boundaries, impossible angles, optional checks, invalid inputs, import/reset, actual text editing and accessible mode switching.
- iPhone 17 Pro Max simulator: both existing launch/core-control and primary-action UI smoke tests passed with parallel testing disabled after a transient clone-launch Mach -308 failure.

## macOS component design (2026-09-21)

- Use the native unified window toolbar for calculator selection and Pin/Copy/Reset. Keep each window's CalculatorStore independent and route Calculator menu commands through focused scene values. ⌘1/⌘2 select workbenches; ⇧⌘P/C/R perform toolbar actions without taking standard text Copy.
- Keep desktop UI in `MacWorkbenchToolbar.swift` and shared platform-aware primitives in `WorkbenchComponents.swift`. The macOS recording form groups wide format controls separately from cadence/media controls; native bezels must not be nested inside custom capsule button backgrounds.
- Desktop fields are label/control pairs inside a single quiet panel, with 28pt compact controls and a 1120pt content maximum. Retain 44pt touch controls and the existing mobile result-first flow. Use native bordered numeric inputs on macOS and preserve the established monochrome visual identity.
- Verify native toolbar actions, keyboard routing, macOS build, iOS build/regression, full unit suite and actual desktop screenshots.

## Result selection and copying

- Enable native text selection at the RATE, SHUTTER and pinned-results container level, including numeric readouts, playback ratios, candidates and warnings. Do not limit selection to the exposure-time line. Keep standard ⌘C available for selected text; ⇧⌘C remains the separate configuration-copy action.

## Camera catalog and favorites

- `CameraLibraryView.swift` adds a searchable manufacturer-grouped catalog, a Favorites list and camera details in a native navigation sheet. The homepage's fixed CAMERAS action opens it; `QuickStartView.swift` is now selection-only.
- Preserve `fffilm.quick-start-camera-ids` and its order to migrate saved shortcuts without resetting user preferences. Keep existing default favorites and preserve intentionally empty lists. Favorites are no longer capped at five.
- Favorites support native List move/delete, context-menu and accessibility alternatives; details offer visible Move earlier/later controls and a shared favorite toggle. No membership or ordering operation changes the active calculator selection. PRORES remains fixed outside favorites.
- Native move destinations are based on original indices; validate offsets, retain moved-item order and persist only committed changes. Remove the old homepage edit state and custom drag payload implementation.
- Details only expose existing sensor and recording-mode metadata; do not invent additional camera capabilities.
- Verify catalog search and empty results, favorite toggle without navigation, detail membership/order, list drag/delete, homepage synchronization, empty favorites, migrated preferences and persistence beyond five cameras.
- Verification: macOS/iOS builds and the full 27-test unit target pass (31 executions including parameterized cases). The iPhone 17 Pro catalog/detail UI test and final iPhone 17e catalog/detail plus homepage smoke tests pass; manual simulator checks cover native list drag, removal, empty favorites, no-result search and clearing. macOS catalog/search/detail were manually verified; XCTest sheet hit-testing fails under UI automation on the available macOS 15.7.3 host, so do not claim that desktop UI test passed.

## Icon Composer assets (2026-09-21)

- `design/icon/format.icon` is the editable source. `design/icon/exports` retains native 1024px renders: iOS Default, Dark and TintedDark (tint strength 0), plus macOS Default.
- The current time-slices macOS master is loaded through AppKit from Xcode's compiled asset catalog, preserving native transparent margins and shadow. Do not add a second mask or padding. The UI export sheet was unavailable; the CLI's edge-to-edge macOS preview is not the legacy master.
- The iOS asset-catalog fallbacks use opaque, unmasked square artwork; native appearance previews are kept separately in `design/icon/exports`. `Contents.json` preserves filenames and mappings. The synchronized `FFFilm/AppIcon.icon` is now a native build resource and takes precedence in Xcode 26.3.

## Shutter exposure details

- Show exact fractional frame-rate labels only in the presets menu; do not repeat them as persistent helper text below fps fields. Preserve exact preset values and literal decimal input.
- Keep angle and reciprocal shutter speed in the main result and candidate rows. Keep all supporting information (decimal seconds/milliseconds, limit notes, playback ratios, light checks and candidates) in one native, initially collapsed DETAILS disclosure. Invalid/no-result messages remain visible. Preserve calculation precision and text selection.

## Storage planning rates

- Derive PLAYBACK from capture runtime multiplied by capture/project fps; never infer recorded-frame duration from a separate codec-rate lookup. Regression coverage includes nonlinear DJI H.264 rates in both retiming directions and standalone ProRes.
- Publish only for iOS and macOS. Application and test targets use `iphoneos iphonesimulator macosx`, device families `1,2` (iPhone/iPad), in both Debug and Release.

- RATE primary GB/h and Mb/s values and pinned comparisons use actual capture rates: SENSOR FPS for cameras, PROJECT FPS for standalone ProRes. Recording time and daily data totals use the same rate; PLAYBACK remains based on project cadence.

## Storage unit settings

- Native Settings scene and toolbar link on macOS; gear action and navigation sheet with Done on iOS. Settings copy is Chinese as requested; existing technical labels remain unchanged.
- `StorageUnit` owns decimal GB to binary GiB conversion; `SettingsView` owns the native preference picker. AppStorage persists and synchronizes the default (decimal) across windows. Reset does not erase this preference.
- RATE and pinned storage rates and daily totals follow the preference using GB/TB or GiB/TiB. Engine values and manufacturer media labels remain decimal; bitrate, recording time and utilization stay invariant.
- Explain common Apple/Windows conventions without claiming OS exclusivity; distinguish MB bytes from Mb bits.

- Storage settings keep differences, calculation impact and source links inside one initially collapsed native “详情” disclosure within the “容量换算” section, below the picker and persistence hint; the unit picker stays visible.

## Multiple display shutter calculation (2026-09-22)

- LIGHT SOURCE → 多显示设备 accepts 2–16 comma-separated fixed refresh rates, 0.001–1000000 Hz with up to three decimal places; decimal points are explicit, Chinese commas are accepted. Show commas in localized input examples so the sample matches the field separator. Preserve raw text across mode changes/import and reset with shutter defaults.
- Parse exact integer milli-Hz, then compute the GCD: the shortest common exposure is `1000 / gcd(milliHz)`. Reuse bounded candidate ranking and maximum-angle enforcement; never round nearby rates together or silently substitute a partial match.
- Support both flicker candidates and the optional matching check. DETAILS reports per-device refresh cycles; invalid lists clear results. When no exact common exposure fits, provide the qualified compromise described below.
- Fixed refresh is a theoretical model, not a guarantee for PWM, VRR, scanout or rolling shutters; environmental lighting is excluded from the display-only selection. Periodic-exposure background: https://www.red.com/learn/red-101/flicker-free-video-tutorial .

### Multi-display compromise optimization (2026-09-23)

- Exact common-cycle candidates retain priority and existing preferred-angle ordering. Only if no exact candidate fits, minimize `max_i |Hz_i * t - max(1, round(Hz_i * t))|` over positive exposures within the user angle limit. Positive integer targets prevent the zero-exposure degeneracy. All devices have equal priority; duplicate Hz values are equivalent. Ties (1e-12 cycles numerical tolerance) favor the preferred angle, then the lower angle.
- Split the exposure domain at half-cycle boundaries (starting at 1.5 cycles). In each interval the nearest positive integers are fixed; solve the convex minimax analytically using pairwise feasible-exposure bounds, including endpoints. Up to 4096 boundaries are exhausted; beyond that, optimize cells from a bounded 4096-point sampling plus the preferred exposure and label the search approximate, never globally optimal.
- `ShutterCompromise` stays separate from exact candidates. Flicker mode displays its angle/time with a visible qualification; matching keeps the target, status and playback ratios, showing the compromise only as a reference in details. Details and clipboard expose per-Hz cycles, nearest positive integers and deviations. These are cycle errors, not measured brightness or flicker percentages.
- English and Simplified Chinese strings live in `Localizable.xcstrings`; `AppText` owns dynamic detail and clipboard formatting. Reuse the native result/details layout without introducing new UI tokens.
- Regression coverage includes analytical 50/60 Hz minimax, independent dense-search oracles, exact-solution priority, duplicates/order, decimal rates, short exposures, numerical underflow, bounded extreme-rate search, matching-target preservation and clipboard reference values.
- Verified: macOS complete unit target (49 passing test entries), subsequent focused ShutterTests including preferred-angle ties, and iPhone 17 Pro multiple-display UI regression (exact → compromise → invalid → exact, per-device details, reset). macOS and iOS Simulator builds and string-catalog JSON validation pass. The first Pro Max UI attempt failed before feature interaction because an old simulator app could not terminate; the final Pro run passed, with screenshots inspected.

## UI and interaction optimization (2026-09-22)

### iPad layout (2026-09-24)

- iPad RATE and SHUTTER use available content width: up to 1180pt, with a 55:45 parameter/result split from 900pt so native form controls do not overflow. Both columns scroll with the page. Narrow windows show results first, and the shared layout retains field drafts through rotation and window resizing. iPhone keeps its 900pt split threshold and 920pt cap; macOS remains unchanged.
- The iPad camera sheet uses a collapsible native list/detail split; selection, search and favorite actions remain in the same library state. Settings limits reading width to 680pt in wide iPad sheets. Keep the monochrome tokens, native controls and 44pt touch regions.

- Keep `CalculatorEngine` as the only compatibility/number-validation authority, `CalculatorStore` as the per-window workflow owner, and `WorkbenchComponents`/shared SwiftUI views as the presentation layer. `Localization.swift` owns non-view clipboard and feedback strings; `Localizable.xcstrings` contains English and Simplified Chinese, with other locales falling back to English.
- Recording uses the compact order workbench switch → favorites → result → parameters. At 900pt usable width the result and parameter groups use a 55:45 split; otherwise the page remains one vertical scroller. Results lead with GB/h or GiB/h and keep plan capacity, actual planned recording time and selected-card runtime visible; technical details stay collapsed.
- Duration editing keeps the last valid calculation while a 0.25–24 hour draft is empty, incomplete or invalid. Valid direct edits, the native stepper and 1/4/8/12-hour presets share one Store path. Camera format memory is versioned by camera ID in UserDefaults; media and planned duration remain window-local.
- Comparisons are immutable snapshots with four-item deduplication and a native sheet. The readable recording/shutter summary is separate from the legacy configuration-link string. Reset is scoped to the active calculator and supports one-step undo; the feedback banner is cleared by the next configuration edit or page switch.
- Code comments explain state ownership, compatibility persistence, draft preservation and UI behavior at the non-obvious boundaries. Do not add third-party dependencies or alter the existing catalog formula/link semantics.

### Verification status

- macOS destination: full `FFFilmTests` target passes — 41/41 tests, including the pre-existing ARRIRAW/ProRes/DJI/Kinefinity/shutter/QuickStart regression suites and the new `CalculatorStoreTests` (versioned camera-format memory, window-local media/hours, reset-undo scope, language-invariant readable summaries).
- iPhone 17 Pro simulator (iOS 26.2): every `FFFilmUITests` method passes — launch/core controls, primary actions, duration direct-input commit-on-submit with inline error, comparison sheet add/remove, MORE-menu reset with one-step undo, shutter decimal conversion, invalid-input recovery and reset, flicker/overcrank matching, multiple displays (no-common-period, invalid list, reset-to-defaults, DETAILS cycles), one-shot RATE import, camera catalog, and launch performance. One full-suite run hit a runner-level automation-session hang on the import test before any step executed (the known simulator infrastructure flake, Mach-308 precedent); that test passes standalone and all other cases passed in the same run.
- Fixes made during verification: `Localization.resolve` now uses the `String(localized:defaultValue:)` initializer so catalog format strings substitute `%@` arguments in zh-Hans; `Detail` dropped its unlabeled `String` initializer, because an unlabeled overload won resolution for string literals and rendered raw catalog keys on screen (the label on the initializer was the fix, never a verbatim code path); the recording-duration draft validates while typing and commits only through DONE/submit/focus loss; shutter conversion angle→time asserts the `shutter-time-primary` readout.
- iOS UI automation on this host: the simulator attaches the host hardware keyboard, so the software keyboard and long-press edit menu never appear and delete-key events are dropped for default-keyboard fields (verified against screen recordings). Field replacement therefore leads with a two-finger whole-paragraph selection plus typed replacement, with verified per-key deletes and the edit menu as fallbacks; `enterText` dismisses keyboard focus before revealing the next field, and reveal uses short center drags to avoid swipe momentum oscillation. The shutter DONE toolbar button now carries the stable `shutter-done` identifier; `twoFingerTap` is guarded with `#if os(iOS)` so the UI-test target still compiles for macOS.
- `python3 -m json.tool FFFilm/Localizable.xcstrings`: passed. macOS and iOS Simulator app/test targets compile from the same source. No release or deployment action is part of this change.

## Code review follow-up (2026-09-23)

- Restore the storage-unit symbol on the primary recording rate: the headline readout must read `GB/h` or `GiB/h`, never a unitless "per hour", so binary and decimal plans stay distinguishable. The compact summary, snapshot and pinned rows already used `\(unit.symbol)/h`; the headline now matches them.
- Keep the plan-versus-card comparison in the card-duration row, including utilization percentage. Per the later UI request, do not show a separate over-capacity warning.
- The header's MORE menu no longer registers ⇧⌘R; the macOS toolbar owns that shortcut, and one window must not hold two identical key equivalents. Its reset also carries `reset-action-header` on macOS so window-wide element queries stay unambiguous (`reset-action` remains the toolbar's and iOS's). The menu's duplicated reset branch collapsed to a single button.
- `Detail` keeps exactly one `LocalizedStringKey` initializer. The unlabeled `String` overload it once carried was removed rather than labelled: an unlabeled overload wins resolution for string literals and renders raw catalog keys, and nothing needed a verbatim path.
- `RateResults` binds `store.calculation` once per body and passes it to the technical-details disclosure, matching `CompactSummaryView`. Every `result.` read in the body previously re-ran the engine, which the added planning rows and accessibility label had roughly doubled.
- Each shutter frame-rate preset menu names its field in the accessibility label, because matching mode can show the camera and project menus at once, and a stable `shutter-presets-<field>` identifier replaces label-based test selection.
- Catalog: removed 8 stale entries whose English duplicated a live key (`feedback.*`, `copy.invalidShutterSummary`, `shutter.overLimit`), giving 196 keys; added a zh-Hans value for `%@ hours`, which had none. The later UI request removed the unused `result.overCapacity` key. Keys still used at runtime with no localization (`%@ fps`, `%@°`, `%lld/4`, `%@ Mb/s`, `180°`) are intentional: their text is language-neutral.
- Verification: macOS `FFFilmTests` 41/41 pass; the full iPhone 17 Pro UI suite passes every method in a single run. macOS UI automation remains unverified on this host (sheet hit-testing limitation above), so the macOS-only header/toolbar action duplication — pre-existing, not introduced here — still needs a manual look before deciding whether the header should render those actions at all.

## Code review fixes (2026-09-23)

- Route shutter field and picker edits through `CalculatorStore` so editing after reset clears the stale undo snapshot and feedback before new values can be overwritten.
- Reload camera-format memory on camera switches and merge each camera edit with the latest UserDefaults payload. Reset undo restores only the default camera record it changed, preserving later edits to other cameras in other windows.
- Label standalone ProRes comparison cadence as `PROJECT FPS`; include each camera name in the separate favorite button's VoiceOver label.
- Verification: the complete macOS `FFFilmTests` target passed with the new cross-window and shutter-undo regressions. Focused iPhone 17 Pro simulator UI tests passed for camera favorites and standalone ProRes comparison. `audit_project.py --mode strict` reported zero findings; `git diff --check` passed. Xcode used a temporary DerivedData path and disabled signing for local checks.

## Film workbench as a main-window tab (2026-09-23)

- The film editor no longer opens as an independent window. `CalculatorView` gains a macOS-only `film` case (`#if os(macOS)`), so the segmented workbench picker in the header and the macOS titlebar show FILM directly beside SHUTTER; iOS keeps exactly two segments and no film UI. `nav.film`/`mac.filmWorkbench` were added to `Localizable.xcstrings`.
- `ContentView` owns the `FilmStore` on macOS, so the film document, renderer and undo stacks survive workbench-tab switches; the editor fills the entire window content below the unified titlebar with no in-content header — the titlebar segmented control is the single navigation (an initial in-content header duplicated the titlebar picker and was removed), and the editor's own toolbar items (import/project/undo/redo) appear in the titlebar while the FILM tab is showing. `FilmWindowGuard` is attached at the ContentView root, keeping unsaved-film close/quit protection active even on other tabs. `resetActiveView` is a no-op on the FILM tab.
- The standalone `WindowGroup(id: "film-workbench")` was removed. ⌘3 now switches the focused main window to the FILM tab (Calculator menu); the Film menu keeps import/save/undo/redo acting through the focused scene's film store.
- Verification: macOS and iOS Simulator builds pass; the complete macOS `FFFilmTests` target passes (63 cases); catalog and string-catalog JSON validation pass. The previously running app instance was not restarted; live tab switching and the film editor inside the main window still need a manual look after rebuild, and window widths below the split view's ~810pt pane minimum clip the inspector edge on the FILM tab.

## macOS film workbench (2026-09-23)

- Film processing is isolated behind `#if os(macOS)` in FilmModels, FilmRenderer, FilmStore and FilmWorkbenchView. The existing calculator retains its state/navigation; toolbar Film and ⌘3 open an independent editor window. iOS has no film UI or image-processing implementation. File read/write and app-scoped bookmark entitlements are macOS-only.
- Input is TIFF and experimental Flextight 3F/FFF via ImageIO. Choose the largest exposed image and reject FFF decode below 16-bit RGB. This does not prove complete proprietary 3F support: actual FFF samples and reference pixel/profile checks are still required. Never claim a decoded preview establishes compatibility. Camera FFF RAW and FlexColor edit history are excluded.
- FilmRenderer owns a reusable background Core Image context, original source, reduced preview, base sampling, gap candidates, high-precision edits and original-resolution export. Crops are normalized top-left coordinates of the EXIF-oriented source. Preview results are revision-gated and superseded tasks cancelled.
- Base sampling and manual linear RGB values edit the same parameters; strip defaults permit frame overrides. Positive mode bypasses inversion and defaults to no base correction. Negative conversion is base normalization followed by inversion; B&W conversion removes saturation. This first implementation is not a calibrated scanner/film-stock color model.
- Per-frame tone and four-channel curves are independent of crop geometry. Curve presets store curves only, copy values into projects, support named local persistence and JSON exchange, and use a shared atomic library across windows. User preset changes cannot retroactively change project images.
- Versioned `.fffilm` JSON stores source security bookmark/path, frames, corrections, curves and export options; raw scans are not rewritten. Missing sources can be relinked. Project state has bounded snapshot undo/redo and grouped drag edits. File operations and save/discard prompts use non-blocking sheets. A forwarding window delegate and macOS-only application delegate protect close and quit.
- Export current/checked/all frames as 16-bit Adobe RGB TIFF or 8-bit sRGB JPEG. Whole-strip preview/export composites graded frames in their source crop slots, clipping rotated edges to those slots; individual frame export preserves the full rotated bounds. Export serially to temporary files and rename completed results, avoid name collisions, allow cancellation, report failures.
- Verification: synthetic 16-bit TIFF decoder/sample/crop/export integration, curve interpolation/validation, project/preset JSON, gap detection and undo tests; full macOS unit suite passed 53 tests (57 executions including parameterized cases), macOS and iOS Simulator builds passed, and strict UI audit/diff checks passed. Live checks passed for TIFF import, three-frame detection, manual RGB editing, curve-point editing and named preset save, `.fffilm` save/reopen with a source bookmark, and TIFF export. The exported file was confirmed as 1800×600, 16-bit Adobe RGB. Real FFF and large scanner-file performance remain unverified pending samples.

## Film review fixes (2026-09-23)

- Both build configurations bind the film entitlements and project-type Info.plist only for macOS, with user-selected file read/write access. iOS retains its existing build settings.
- Saving without a decoded source must return failure when the document is dirty, so a failed import cannot authorize close/quit without saving. A regression exercises failed loading and verifies that the existing project file and unsaved state remain intact.
- Failed-import cleanup keeps the editor busy until renderer cleanup and error reporting finish. Verification: complete macOS unit-test target passed including the new failed-import regression; macOS ad-hoc signed and iOS Simulator builds passed. The built macOS bundle contains the `.fffilm` type declaration and sandbox, user-selected read/write and app-scoped bookmark entitlements. Plist validation and `git diff --check` passed. Interactive save/export panels were not retested.

## Real FFF sample validation (2026-09-23)

- User-provided `007.fff` successfully decodes at 5167 × 16443, 16-bit RGB through the production renderer; the small thumbnail is not used. Preview, gap detection, base sampling, full-size TIFF/JPEG export and rotated crop export passed. The detailed private-sample report remains local and is excluded from version control.
- No standard embedded ICC profile was found; testing assumed Linear sRGB. Base-sampled output still needs tone adjustment and reference color validation. Do not generalize this one sample to all FFF variants or claim parity with FlexColor. No production code changed in this validation task.

## Local artifact hygiene (2026-09-23)

- Exclude generated `premium-audit.json`, the one-off private FFF validation report, Python caches and Xcode archives. Keep local reports on disk; untrack the previously committed audit output. Preserve versioned source, tests, configuration, shared project settings and intentional icon design assets.

## Film rotation button directions (2026-09-23)

- Counterclockwise adds 90 degrees and clockwise subtracts 90 degrees, matching Core Image's bottom-left coordinate system. Preserve renderer and saved-project angle semantics; only correct the button actions.

## Manual film-base correction (2026-09-23)

- Film-base correction is manual only: retain RGB sliders/numeric fields, enable/disable, strip defaults, per-frame overrides, neutral reset and undo/redo. Remove both canvas sampling entries and the store/renderer sampling APIs; automatic frame-gap detection remains independent.
- Preserve version-1 project values and rendering semantics so previously saved base corrections remain editable. Update the renderer integration test to supply explicit manual RGB and verify the known base normalizes to black. Remove obsolete sampling localization entries and update README/DESIGN.
- Verification: full macOS unit-test target (including manual-RGB renderer integration) and iOS Simulator build passed; strict UI audit, string-catalog JSON validation and `git diff --check` passed. Interactive desktop controls were not retested in this change.

## Film classification without image changes (2026-09-23)

- Film type is metadata only. Remove implicit inversion/desaturation and the picker's base-correction toggle; preview and export use only explicit manual adjustments. Neutral processing returns the decoded scan directly. Previously saved type values remain readable but no longer trigger automatic conversion.
- Renderer regression verifies all three types preserve original preview pixels and expected export RGB. Manual base normalization now correctly expects white rather than an automatically inverted black result.
- Skip neutral frame compositing in strip view to avoid fractional-preview resampling. Full macOS tests pass, including a large-strip pixel equality regression. Real `007.fff` revalidation confirms 5167 × 16443, 16-bit source and identical original/preview pixels for all three types. iOS Simulator build, strict UI audit and diff checks passed; no app restart or live file-panel test was performed.

## Curve-based cast correction (2026-09-23)

- Replace RGB division-based mask correction with the existing manual four-channel curve editor and presets. No separate mask controls or sampling remain. Corrections belong to the current frame; sync and preset application support checked frames.
- Keep legacy version-1 mask fields decodable/round-trippable but inert, including per-frame overrides. Classification stays metadata-only and neutral curves preserve original scan appearance. Renderer tests verify independent curves map a synthetic cast to neutral RGB despite non-neutral legacy mask values.
- Verification: full macOS unit tests passed, including curve-neutralization, neutral-import, project round-trip and preset/undo tests. iOS Simulator build, strict UI audit, localization JSON validation and diff checks passed. Desktop interactive curve dragging was not rerun; the app was not restarted.

## Encoded RGB curve inversion (2026-09-23)

- Curves operate on encoded sRGB channel levels: convert linear working RGB to sRGB before the curve LUT, then convert back to linear for compositing/export. Identity curves bypass the LUT. Film classification remains metadata only.
- Regression checks RGB/master inversion, three individual inverted channels, and blue-only inversion on gray and colored inputs, in both preview and Adobe RGB TIFF exported back to sRGB. This aligns the inversion math with an sRGB Photoshop document, not every Photoshop profile or spline implementation.
- Verification: full macOS unit-test target and iOS Simulator build pass; real 5167 × 16443 16-bit `007.fff` produces an inspected inverted crop preview without the previous washed-out linear inversion. Strict UI audit and diff checks pass. No Photoshop reference export was supplied, so full Photoshop parity is not claimed; original scan profiling and remaining color-cast grading are separate from this inversion fix.

## ICC-managed film workflow (2026-09-23)

- Follow `docs/film-color-management.md`: distinguish assigned/embedded input profiles, explicit document curve space and output encoding. Preserve embedded RGB ICCs; untagged imports require selecting the actual scan output space or loading RGB ICC bytes retained in the project. Never infer sRGB primaries from linear encoding or film type.
- Keep extended-linear sRGB as an internal 32-bit-float connection/processing space, not a fixed curve gamut. Match to/from the selected sRGB/Adobe RGB/Display P3 curve space using Core Image color matching. Skip identity curves. Preview as tagged extended-linear RGBAh; export converts once to the chosen output ICC.
- The native Color management disclosure reports source profile provenance and editing-space selection. User presets carry their curve domain; mismatches fail explicitly without changing the project, while generic built-in shapes use the active space. Old optional-field-free projects/presets retain sRGB curve semantics.
- Preserve manual curve grading and film-type-as-metadata behavior. ICC colorimetry is not a calibrated negative inversion or scanner/film-stock reconstruction; real 007.fff has no verified input profile, so no automatic accuracy claim or guessed film-stock model is introduced.
- Verification: full macOS unit tests and iOS Simulator build passed; regressions cover per-space inversion, embedded ICC precedence, persisted custom assignment, invalid ICC rejection, old project migration, preset domain mismatch and P3-green preview preservation. Strict UI audit, localization JSON validation and diff checks passed. The native profile-selection panel/display UI was not interactively retested; the application was not restarted. The shared rationale lives in `docs/` because `research/` is intentionally ignored for local reports.

## Curve histogram and movable endpoints (2026-09-23)

- Display a 256-bin pre-curve histogram behind the active frame's curve in its selected editing space, after crop/rotation/tone. RGB combines the channel counts. Use bounded preview sampling, ignore transparent corners, cache independent of curve points, and revision-gate store publication. Include a visibility toggle and identify the sampling/domain in the UI.
- Every control point, including both endpoints, moves in X and Y; retain strictly increasing X and clamp Y to 0–1. Outside the first/last X, hold endpoint output rather than extrapolate. The graph includes these flat extensions. Expand handle hit targets with edge padding; numeric entry remains available; at least two points must remain.
- Verification: full macOS unit tests and iOS Simulator build passed; regressions cover endpoint movement/order/constant extension/JSON and histogram bin counts, pre-curve stability, crop/tone/space changes. Strict UI audit, JSON and diff checks passed. The actual editor was rendered offscreen at 350pt using real FFF histogram data; histogram, inset endpoints and flat extensions were visually inspected. Live pointer dragging and the running application were not exercised/restarted.

## Curve alignment guides and histogram contrast (2026-09-23)

- The selected point projects yellow dashed horizontal and vertical guides across the entire plot, updated from its actual coordinates during drag and numeric editing. Guides ignore hit testing and accessibility traversal.
- Increase histogram fill from 22% to 46% white and add a 32% contour to separate the distribution from the grid while retaining the white curve and yellow selection hierarchy. Document these visual choices in DESIGN.md.
- Verification: macOS build, strict UI audit and diff checks passed. An offscreen snapshot using the actual editor code with a seeded selected-point state and real FFF histogram data was visually inspected. No renderer/model logic changed; no new tests were added. The running app was not restarted.

## Slicing/export-only scope (2026-09-23, supersedes grading plans above)

- Film workbench now exposes only import/project workflow, automatic/manual slicing, crop/rotation/reorder, preview/zoom, batch selection and export. Remove film type, original comparison, tone, cast correction, curves/histograms/guides, editing-space controls, presets and adjustment sync.
- Delete grading/filter/statistics/preset execution paths and their models. Version-1 project decoding ignores retired fields; saving emits only geometry, source/input ICC and export data. No old curve library is read or deleted. Preserve source ICC assignment and display/output conversion for faithful color handling.
- Replace obsolete grading tests with legacy-project geometry-only pixel/export regression, crop/rotation and grouped undo/batch-removal tests. Retain ICC, wide-gamut, gap detection, save/error and failed-import protections.
- Verification: full macOS unit-test target, iOS Simulator build, strict UI audit, localization JSON validation and diff checks passed. Real 007.fff decoded at 5167 × 16443 / 16-bit, produced three gap candidates and exported a 5167 × 6614 / 16-bit Adobe RGB TIFF. An offscreen snapshot of the actual simplified workbench was visually inspected. The existing app was not restarted; live file panels were not retested.

## Film first-preview performance (2026-09-23)

- Probe the largest image IFD's metadata before asking for an untagged scan's input ICC, then load the scan only once. The preview uses ImageIO subsampling of that same full-size IFD when it preserves RGB bit depth and expected dimensions; it never uses a separate embedded FFF thumbnail. Keep the original full-resolution image for export.
- Materialize one extended-linear, half-float preview and reuse it for the canvas, frame thumbnails, gap detection and later geometry edits. Initial project state is published only after preview rendering succeeds. `close()` releases the source and preview and clears CI caches.
- Read-only renderer benchmark comparisons with local graphics access: real 5167 × 16443 / 16-bit `007.fff` improved from 18.14 s / 2.26 GB maximum resident memory to 0.30 s / 0.56 GB; a 5167 × 16443 / 16-bit TIFF improved from 20.45 s / 2.24 GB to 0.30 s / 0.56 GB. These times cover renderer load and first preview, not file-panel interaction or user ICC selection. Real FFF preview was visually compared with the prior output and a 518 × 1645 / 16-bit full-source TIFF crop exported successfully. The full macOS unit target passed (59 test cases), including profile probing, cache reuse, restored rotation, color, export and close behavior. Other TIFF compression and FFF variants may fall back to full decode.

## Direct crop-border dragging (2026-09-23)

- In the strip canvas Select tool, start a drag within eight display points of any frame's left, right, top or bottom border to resize that side. Prefer the selected frame's border when frames overlap; dragging inside a frame still moves it, and Draw frame still creates a new crop.
- Keep the opposite border fixed, clamp to the source bounds and a valid minimum size, and group each drag into one undo entry. Preserve valid narrow crops from older projects.
- Cover four-side geometry, bounds, narrow crops and border hit testing in `FilmTests`.
- Verification: the focused `FilmTests` and the complete macOS `FFFilmTests` target passed (59 reported cases); the strict UI audit found zero issues, and whitespace/diff checks passed. Pointer dragging in a running window was not exercised.

## Full-width crop border and interaction feedback (2026-09-23)

- For a border touching the canvas boundary, extend its pointer hit band 24 display points inward; keep the eight-point band for other borders. This lets a full-width or full-height crop's edge be grabbed without relying on the clipped exterior half of the band.
- Show inset grips on the selected crop in Select mode. Highlight the hovered or actively dragged edge in yellow and use the matching macOS resize cursor. Hide grips in Draw frame mode; retain numeric crop fields for keyboard use.
- Full-extent hit and resize regressions passed in focused `FilmTests`; the complete macOS `FFFilmTests` target passed. Strict UI audit reported zero findings, and diff/Swift whitespace checks passed. Live pointer dragging was not exercised.

## Source scan identity (2026-09-23)

- In the macOS film workbench, show the loaded scan's filename and a path relative to the current user's Home directory above the preview. Derive both from the loaded project's `sourcePath`, including when reopening a project or relocating its source; keep long paths selectable with full accessibility text.

## Film review corrections (2026-09-23)

- Flatten rotated single-frame JPEG output onto white before encoding, while leaving TIFF alpha intact. Generate rotated frame-strip thumbnails from the cached preview at thumbnail size and refresh them after source or frame changes.
- Serialize file panels and unsaved-work sheets per film window. Disable document commands during presentation/export, and let an accepted Don't Save decision close once without repeating the prompt. Localize the missing-source export error.
- A fresh import is intentionally dirty because the source link, bookmark and default frame have not been saved as a project. Preserve the current aspect-ratio fallback: when the width-derived height exceeds available space, the height-derived width is smaller than the original width and valid. Preserve `CGColorSpace.name`'s nil fallback for unnamed custom ICC profiles.
- Verification: focused `FilmTests` and full macOS `FFFilmTests` passed, including new JPEG corner/rotation and sheet-gating regressions; `git diff --check` passed. Live sheet reentry and pointer interactions were not exercised.

## Merge repair (2026-09-24)

- Restore the film workbench source, tests, documentation, localization and macOS file configuration from the merged film-processing PR. The previous `main` merge commit recorded the local parent's tree and omitted those PR changes.
- Keep the later version, signing and Info.plist settings from `main`; resolve the Xcode project conflict with one macOS-specific file-access, entitlement and project-type setting per build configuration.
- Verification: project and configuration plists are valid; the complete macOS `FFFilmTests` target and iOS Simulator build pass, as do string-catalog JSON and staged diff checks. The macOS UI test runner exited before bootstrapping in both the full-scheme run and a focused retry with parallel testing disabled, so UI-test success is not claimed.

## Single macOS workbench navigation (2026-09-24)

- Keep the macOS recording and shutter workbenches below the native titlebar without the duplicate in-content header. The titlebar owns workbench selection, settings, pin, copy and reset; its copy action also handles shutter summaries and keeps the shutter invalid-result disabled state. iOS retains its content header.
- Verification: macOS and iOS Simulator builds passed, and the rebuilt macOS recording window showed exactly one workbench selector in the titlebar with no in-content header. The focused macOS UI test compiled but did not execute because the XCTest runner exited before bootstrapping on this host.

## iPad workbench review fixes (2026-09-24)

- Keep iPad RATE and SHUTTER side by side at 900pt of usable width, while preserving SHUTTER's earlier controls-first stack on regular-width iPhones and result-first stack on compact iPhones. Centralize the 900pt threshold, 920pt iPhone width cap and 16pt column gap in `Layout`; stacked panels use the 12pt section spacing token.
- In the iPad camera split view, clear an invalid camera selection and show the existing empty detail state. Filter and sort the catalog once per list update before grouping it by manufacturer; keep one accessibility identifier on either navigation-link variant.
- Verification: iOS Simulator app and test targets and the macOS app build passed. Focused UI tests passed on iPhone 17 Pro Max (landscape SHUTTER), iPad Pro 13-inch (workbench and split catalog), and iPhone 17 Pro (catalog search, favorites and details). `git diff --check` passed.

## iOS bottom navigation (2026-09-26)

- Replace the iOS header workbench picker and settings sheet with native `TabView` destinations: 计算 / 快门 / 设置 (Calculate / Shutter / Settings). Settings owns an independent `NavigationStack`; macOS retains its toolbar and Settings scene. This supersedes the earlier iOS two-segment/gear-sheet plan.
- Keep one `CalculatorStore` at the app content root. Each calculator tab renders a fixed workbench page and owns its scroll/keyboard state, so input drafts and calculation parameters survive tab switches. Dismiss field focus and clear temporary copy feedback when leaving a page.
- Use system tab-bar rendering, including Liquid Glass on supported systems. iPad receives compact size class only at the tab shell to keep it at the bottom; each tab restores the actual size class for its content. No new visual tokens or dependencies.
- Apple WWDC26 confirms iPhone retains bottom tab navigation in iOS 27 (https://developer.apple.com/videos/play/wwdc2026/278/). Local tooling is Xcode 26.3 with iOS 26.2 SDK / iOS 26.3 simulator runtime, so iOS 27 runtime appearance remains unverified.
- Present the camera-library sheet at the content root, outside the compact tab environment; `QuickStartView` receives its presentation binding. This preserves the native wide iPad list/detail sheet without custom widths. Compact header comparison actions use the symbol plus count, retaining a full accessible label.
- Verification: iOS Simulator and macOS builds pass; all 59 unit tests pass. Focused iPhone 17 Pro / 17e navigation, settings-unit synchronization, valid/invalid draft preservation, core actions and camera tests pass. iPhone 17 Pro Max landscape and iPad Pro 13-inch bottom navigation plus portrait/landscape workbench and camera split checks pass. Three page screenshots from iPhone 17e were visually inspected. Strict UI audit, localization JSON validation and `git diff --check` pass. DESIGN.md lint reports zero errors and 13 pre-existing token warnings. iOS 27 runtime appearance, VoiceOver and largest Dynamic Type were not exercised.

## iOS negative preview implementation (2026-09-27; not released)

- Design contract: `docs/ios-negative-film-preview.md`; suggested branch `codex/ios-negative-film-preview`. Release scope is iPhone and iPad/iPadOS in the existing iOS app, with both device families required for acceptance; no macOS feature addition or deployment-target increase.
- Add an independent iOS negative-preview workflow: camera or selected photo/file including large 8/16-bit TIFF, explicit film-base region sampling, locked capture configuration, managed-color inversion, comparison and TIFF/PNG/JPG export. No manual grading, presets, batch processing or additional editing tools.
- Preserve current macOS import/slicing/export behavior; historical grading/sampling entries above describe removed implementations, not available reusable features.
- Bind samples to source/capture configuration, reject invalid samples, require resampling after capture changes, and share the exact frozen frame through the same processing pipeline. First release is a viewing aid, not calibrated film reconstruction or full-resolution camera scanning.
- File export retains oriented source dimensions; camera export uses the frozen frame dimensions. Specify 16-bit sRGB TIFF/PNG and 8-bit sRGB JPG. Large-TIFF acceptance includes approximately 85MP 16-bit RGB input through all three exports on the lowest supported real device; no silent downsampling or unverified unlimited-size claim.
- Implemented `NegativePreviewView`, `NegativeStore`, `NegativeCamera`, and platform-neutral `NegativeRenderer`/`NegativeRaster`. Import via PhotosPicker file transfer or Files; preserve managed color and EXIF; sample the source region; invert encoded sRGB after linear base normalization. No additional editing tools.
- Large-file rendering crops before GPU upload, renders bounded stripes into preallocated disk backing, and serializes file jobs. One shared full-resolution CPU pixel buffer prevents repeated LZW/PackBits decoding; real devices check their remaining process memory budget before decoding/export; do not claim fixed memory or unlimited scan size. Sharing retains temporary output until the system finishes reading it.
- Camera work belongs to a serial queue with one pending main-actor frame delivery, lock completion gating, cancellation generations, background interruption handling and thermal fallback. The iOS-only permission string catalog is excluded on macOS. No microphone access or full photo-library permission.
- Verification is recorded in `docs/ios-negative-film-preview.md`. The user requested simulator verification first; real camera timing, real-film appearance and lowest-device memory/thermal limits remain release gates. No app-store submission or production publication was performed.

- Verified: iPhone Simulator full unit target plus negative UI and tab-state regression; iPad Simulator negative unit/state/UI checks; both simulators completed uncompressed and LZW 85MP 16-bit TIFF through all three full-size exports. Full macOS unit target and unsigned iOS device build pass. Strict UI audit/diff checks pass; DESIGN.md lint retains 13 pre-existing warnings. Real-device camera, thermal and memory acceptance remains outstanding at the user's request to prioritize simulator validation.

## Negative preview review follow-up

- Use typed workflow phases for camera-frame gating; localized busy keys are display values only. Ignore user cancellation when reporting import errors.
- PhotosPicker transfers ownership of its temporary copy directly to the renderer; failed/cancelled loads delete it and successful assets retain cleanup responsibility.
- Mirror image-centering insets on both axes and keep the Chinese README fully localized.
- White-balance locking uses the completion-handler API returning Void; no Boolean-return check applies.

## Negative camera failure recovery (2026-09-27)

- Track requested capture independently of `AVCaptureSession.isRunning`, so startup failures and system-stopped interruptions reach the workflow; explicit stop/configuration failure clears that state.
- Camera errors use the suspension path to freeze the last displayed source, cancel pending work, invalidate late callbacks and discard the old film base. Static resampling and export operate on that same frozen source.
- Inject the camera capture interface for hardware-independent workflow regression tests. Targeted iPhone Simulator negative tests passed, including startup failure and interrupted-frame sampling/PNG export. Real-device notification timing remains unverified; the optional large-TIFF test was not enabled for this fix.
- Verification: iOS Simulator build and 24 focused negative unit-test executions passed; the opt-in large TIFF stress test remained skipped. Cancel-import UI regression passed on an isolated iPhone 17 Pro simulator after shared-simulator interference. Zoom/rotation visual behavior and physical-camera behavior were not interactively verified in this follow-up.

## Film preview navigation naming (2026-09-28)

- Rename the shared iPhone/iPad tab, page title and empty-state heading to 胶片预览 / Film Preview through `negative.title`. Keep the existing localization key, workspace identity and behavior; update navigation test labels and user-facing documentation.
- Verified both locale values and shared title consumers; string-catalog JSON and `git diff --check` pass.

## Film-base target and session calibration (2026-09-28)

- Add a visible center dot/crosshair and an accessible Return to center button to film-base selection. Before calibration, tapping live camera pixels starts the existing exposure/white-balance lock workflow at the tapped source position; the sample button defaults to center.
- Preserve the selected point through locked-frame delivery, block sampling edits while rendering, and reuse the existing confirmed RGB base for subsequent positive frames. Calibration remains session-local; no frame history or persisted camera calibration is added.
- Keep bilingual hints and existing cancel/re-sample behavior. The original-mode memory termination investigation remains unresolved; this interaction change is not a memory fix.
- Verified: iPad Simulator focused negative unit/state suite passed (25 executions; opt-in large TIFF stress test skipped), iPad and iPhone sampling/comparison/three-format-export UI tests passed, center-target screenshots inspected, unsigned iOS device build passed, strict UI audit and diff checks passed. Physical-camera interaction and the earlier long-duration memory failure remain unverified for this change.
- Follow-up: reduced the sampling marker's center-dot diameter from 3pt to 1.5pt, crosshair arms from 8pt to 3pt and stroke from 2pt to 1pt. Source sampling bounds and touch controls are unchanged.

## Camera controls and focus (2026-09-28)

- Discover physical rear wide/ultra-wide/telephoto devices, default to wide, and expose only selected-input supported 720p/1080p/4K video presets. Keep default 720p and full preset-sized buffers; do not silently use preview proxies. Limit 4K processing to 15fps and ordinary delivery to 30fps (10fps when seriously hot).
- Default taps to focus, with an explicit Focus / Sample film base selector. Restore continuous autofocus at capture start and via an accessible action, support rotated source-coordinate taps, show a transient request marker and the device-reported minimum focus distance. Do not claim the marker proves focus convergence. Wait for focus as well as exposure/white balance before freezing a sample.
- Add capability-bounded exposure compensation (up to ±3EV), commit on slider release, and provide reset. Lens, format and exposure changes restart capture, clear the session calibration and require re-sampling. Pause/export/sampling disable controls. Reject previous-generation frame acknowledgements and buffers preceding the new capture start.
- NegativeCameraSettings owns immutable configuration/capability values and focus-coordinate mapping; NegativeCameraControls owns native controls. A simulator-only DEBUG capture fixture supports UI verification; it is excluded from device/release builds. This is not a verified fix for the earlier memory termination.
- Verified: focused negative rendering/state suite passed (27 executions, opt-in large TIFF stress test skipped); final camera-state suite rerun passed after guarding startup against stale configuration callbacks. Camera fixture UI flow passed on iPad and iPhone, including tap intent, calibration invalidation, lens/resolution switching, EV adjustment and autofocus recovery. iPhone file sampling/comparison/all-format export regression passed. Screenshots inspected; expanded settings reserve preview space so exposure/autofocus sit above the tab bar. Final unsigned iOS device build, bilingual string checks, strict UI audit and diff checks passed. Physical lens/AF/EV behavior and prior long-duration memory termination were not validated on hardware in this change.

## Sony α mirrorless support (2026-09-28)

- Add α1 II, α9 III, α7S III, α7 IV, α7R V and α7 V with internal XAVC capture only: XAVC S-I 4K, XAVC S 4K (8-bit 4:2:0 and 10-bit 4:2:2), XAVC HS 4K (4:2:0/4:2:2 10-bit), XAVC HS 8K (α1 II 4:2:2, α7R V 4:2:0), XAVC S-I HD and XAVC S HD. Camera-level codec allowlists exclude generic HEVC and Apple ProRes from α bodies; `supportedManufacturers: [SONY]` plus the published-table row requirement keep the new codecs off cinema cameras.
- Rate rows store MB/s (Mbps ÷ 8) at the published cadences only. Where Sony lists multiple quality settings inside one format, rows use the highest published setting per frame rate; lower options are not separately cataloged. HD long-GOP rows use the published XAVC S HD rates. 8K is XAVC HS only; α1 II publishes 520 Mb/s at 23.98/25/29.97p and α7R V 400 Mb/s at 24/25p.
- Resolution and camera maxima use exact published cadences (119.88/59.94/29.97/25), not marketing labels (120/60/30p); α7 IV and α7R V cap UHD at 59.94p. Stable full-frame mode IDs per body: mandatory format/cadence crops affect optical area but not published data rates. XAVC HS 4K rows exist only at Sony's published cadences (23.98/50/59.94/100/119.88p) where those models omit 25/29.97p HS.
- Media picker gains 128 GB and 256 GB SD-card options ahead of the existing capacities; existing media IDs and defaults are unchanged.
- Sources: official Sony product specification pages (sony.co.id regional official site, matching sony.com) for [α1 II](https://www.sony.co.id/en/electronics/support/e-mount-body-ilce-1-series/ilce-1m2/specifications), [α9 III](https://www.sony.co.id/en/electronics/support/e-mount-body-ilce-9-series/ilce-9m3/specifications), [α7S III](https://www.sony.co.id/en/electronics/support/e-mount-body-ilce-7-series/ilce-7sm3/specifications), [α7 IV](https://www.sony.co.id/en/electronics/support/e-mount-body-ilce-7-series/ilce-7m4/specifications), [α7R V](https://www.sony.co.id/en/electronics/support/e-mount-body-ilce-7-series/ilce-7rm5/specifications), [α7 V](https://www.sony.co.id/en/electronics/support/e-mount-body-ilce-7-series/ilce-7m5/specifications).
- `SonyMirrorlessTests` covers per-resolution codec counts and XAVC-only allowlists, exact published rate anchors (600/520/400/280/222/100 Mb/s and 270 GB/h on a 256 GB card), published frame-rate availability per body, and stale-codec normalization across resolution switches. `catalogMigration` pinned counts updated to 39 cameras / 23 codecs / 87 rate rows.
- Verified: complete macOS `FFFilmTests` target passes and the iOS Simulator build succeeds (separate DerivedData, signing disabled). macOS UI-test failures in the full-scheme run remain the pre-existing host automation limitation; not attributable to this change.


## Sony optical-area correction (2026-09-28)

- Keep existing camera/mode/resolution IDs and published rate rows. All six α bodies declare a base optical width equal to sensor width and a 16:9 height; encoded UHD/HD downsampling no longer implies sensor cropping.
- Optional `Resolution.sensorCrop` metadata applies at normalized SENSOR FPS, never PROJECT FPS. Mandatory crops: α7 IV UHD ≥50fps ≈1.5x; α7 V UHD ≥100fps ≈1.5x; α1 II UHD ≥100fps ≈1.1x; α7S III UHD ≥100fps uses the published 10% image crop; α7R V UHD ≥50fps and all 8K ≈1.2x. α9 III retains full width at the cataloged cadences. Existing profiles without metadata preserve their geometry.
- Dimensions derived from sensor width and manufacturer approximate crop factors are planning estimates, not measured optical dimensions. Profiles assume full-frame-compatible lenses and exclude optional APS-C selection, digital stabilization, breathing compensation, RAW output and S&Q. Mode labels/notes state the automatic-crop scope.
- Sources: Sony angle-of-view guides for [α1 II](https://helpguide.sony.net/ilc/2440/v1/en/contents/0404M_angle_of_view.html), [α9 III](https://helpguide.sony.net/ilc/2380/v1/en/contents/0404M_angle_of_view.html), [α7 IV](https://helpguide.sony.net/ilc/2110/v1/en/contents/TP1000655359.html), [α7R V](https://helpguide.sony.net/ilc/2230/v1/en/contents/TP0002925752.html), [α7 V](https://helpguide.sony.net/ilc/2540/v1/en/contents/0414_apsc_shooting.html), and [α7S III](https://helpguide.sony.net/ilc/2410/v1/en/contents/0404M_angle_of_view.html) with Sony's [10% crop specification](https://www.sony.co.uk/electronics/exwarranty).
- Regression coverage checks full-width UHD/HD, mandatory crop boundaries in PAL/NTSC, 8K differences, image-circle/S35 factors, playback independence and normalization of unsupported capture rates. Existing bitrate/media tests remain unchanged.
- Verification: complete macOS `FFFilmTests` target passed, including `SonyMirrorlessTests.opticalAreas`; opt-in large-TIFF stress test skipped. Final iOS Simulator build, catalog geometry validation and `git diff --check` passed. No physical-camera or UI interaction tests were needed for this calculation/data correction.


## Continuous autofocus and automatic macro (2026-09-28)

- User testing requests continuous focus and automatic close-focus macro. This supersedes the earlier physical-only default and autofocus-recovery action. Start and tap-to-focus both prefer continuous AF; tap changes the region only. Remove the separate action from protocol, store, UI and fixtures.
- Discover a dual-wide virtual camera (triple fallback) only with an autofocus-capable ultra-wide constituent. Default to that automatic option, set its wide-lens switch-over zoom, and enable automatic constituent switching. Preserve explicit physical lens choices and fallback to physical wide on unsupported devices. No invented distance estimator or claimed macro support on fixed-focus ultra-wide devices.
- Pin constituent switching only while locking/sampling. Resume automatic switching with live frames; continue autofocus throughout. Detect actual primary-constituent changes on the serial capture queue, discard transition buffers, reset AE/AWB and invalidate the sampled base. Generation guards restart a pending lock if its lens changes. A calibration generation repeated on every frame survives rejected deliveries and clears the store calibration and shows persistent re-sampling guidance; successful confirmation clears that guidance.
- Native caption reports automatic macro readiness/active ultra-wide, and existing menus select automatic/manual lenses. Reuse the current monochrome tokens and bilingual string catalog; update DESIGN.md and the negative-preview workflow.
- API basis: AVFoundation AVCaptureDevice.h documents automatic fallback selection based on focus/exposure limits and virtual-device switch-over zoom factors. [Apple switching behavior documentation](https://developer.apple.com/documentation/avfoundation/avcapturedevice/primaryconstituentdeviceswitchingbehavior-swift.enum). Physical near/far transitions and focus convergence require hardware acceptance; simulator fixtures only verify workflow and UI.
- Verification: final unsigned iOS device build and all 9 NegativeStoreTests passed, including a lens-change delivery rejected during locking. NegativeTests rendering suite passed (opt-in large TIFF skipped). Camera fixture UI flow passed on iPhone 17 Pro and iPad Pro 11-inch; iPhone settings screenshot inspected. Bilingual camera-string validation, strict UI audit and diff checks passed. No physical-device macro/AF run or long-duration memory acceptance is claimed.


## Live camera cadence and capture efficiency (2026-09-28)

- User reports continuously choppy live preview. Apple references: [TN2445 frame drops](https://developer.apple.com/library/archive/technotes/tn2445/_index.html), [TN3121 pixel formats](https://developer.apple.com/documentation/technotes/tn3121-selecting-a-pixel-format-for-an-avcapturevideodataoutput), [WWDC20 Core Image video pipeline](https://developer.apple.com/videos/play/wwdc2020/10008/), and the installed Xcode 26.3 AVCaptureSession/AVCaptureVideoDataOutput headers. `startRunning`/`stopRunning` already run off the main thread; retain that ownership.
- Replace callback-wall-clock throttling with a presentation-timestamp deadline. Sub-millisecond source timestamp rounding is tolerated, long gaps/rate changes reset the phase without catch-up bursts, and a locked sample bypasses throttling. The deterministic 30fps test includes alternating 1ms callback jitter that caused the old gate to discard normal frames; this is algorithm evidence, not a measured device fps result.
- Prefer supported uncompressed full-range YUV 420f, then video-range 420v, with BGRA fallback. Query capabilities after committing the selected input/preset. Core Image performs color-managed conversion; retain full-resolution RGBAh snapshots, source-precision sampling, export behavior and one in-flight UI delivery. No lossy compression, preview downsampling or new frame history is introduced.
- Match hardware acquisition to the existing 30fps/4K 15fps/serious-thermal-or-pressure 10fps delivery budgets when the active format supports it. Do not alter frame durations while exposure/calibration locks are active; delivery throttling still applies. This avoids silently changing a calibrated exposure during a thermal recovery.
- Create/reuse the camera CIContext on its capture queue and the renderer CIContext on its actor at first use. Do not initialize the GPU context when SwiftUI constructs the store or clear reusable kernels at every camera reconfiguration.
- DEBUG category `com.rasteaks.FFFilm / NegativeCameraPerformance` reports five-second aggregates: delivered preview fps, mean rendering ms, received/throttled/UI-busy frames and capture drops. No image data, device IDs or per-frame logs. These metrics distinguish capture/GPU/UI pressure on a future hardware run; the new runtime log has not yet been exercised on a physical camera.
- The connected iPhone had no running FFFilm process during inspection, so no same-scene device before/after trace was captured. The earlier iPad long-duration memory termination remains unresolved; do not call this a verified memory fix.
- Verification: 24 focused performance/state/rendering tests passed (large-TIFF stress opt-in skipped), including 300/300 PTS-delivered frames versus 150/300 in the synthetic old-gate comparison and full/video-range YUV sampling. Camera fixture UI regression also passed. Final unsigned iOS-device and macOS builds passed. Physical camera throughput and long-duration memory behavior remain unmeasured.

## Checked bitmap stripe rendering (2026-09-28)

- File previews and raster exports share `NegativePixels.renderBitmap`, using a bitmap-backed `CIRenderDestination` and waiting for each `CIRenderTask` to complete. Submission/completion errors map to `negative.error.render` before pixels are consumed or mapped storage is flushed/released. The previous `render(toBitmap:)` API returns Void and cannot report these errors.
- Preserve stripe sizes, top-first row order, premultiplied alpha, color spaces and pixel formats. Keep full-resolution camera preview behavior; its performance observation is outside this fix. Camera teardown retains the session alone and stops it asynchronously on the capture queue.
- Validation: macOS NegativeTests passed, including a new byte-for-byte comparison against legacy rendering for a non-origin stripe in RGBA8/RGBA16/RGBAh and existing orientation/export regressions. Opt-in large TIFF stress test skipped. Unsigned iOS device build passed. No real GPU exhaustion or physical-camera teardown test was performed.

## Immersive camera UI (2026-09-28)

- User requests full-screen camera preview. NegativePreviewView now separates immersive capture from the file/review workbench, hiding navigation/tab bars during capture. Close suspends capture; the explicit full-screen action resumes it.
- Reuse Palette/native controls and NegativeStore state. Settings move to a scrollable sheet; frame dimensions move there too. Focus remains the ordinary tap action; the dedicated sample button starts locking.
- Camera display defaults to fill with a full-frame toggle. NegativeZoomView computes the display scale and centered offset while preserving image-view-to-source coordinate conversion. Sampling uses fit outside the overlays; exports retain the full source. Wide layouts move controls to the right.
- Preserve the preceding white-balance sentinel fix. Physical camera behavior remains a separate hardware acceptance task.

- Verification: iPhone 17 Pro camera/file-import/sampling/TIFF-PNG-JPG export UI tests and all 9 NegativeStoreTests passed. Camera workflow passed on iPad Pro 11-inch and small iPhone 17e, including landscape sampling, freeze/resume, settings invalidation and close/reopen. Largest accessibility text sampling/cancel passed on iPhone 17e; full-screen portrait/landscape/accessibility screenshots inspected. Final iOS-device and macOS builds, bilingual camera-string validation, strict static UI audit and diff checks passed. No physical-camera run is claimed.
