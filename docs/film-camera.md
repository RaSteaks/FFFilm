# FFFilm 胶片相机

全屏「拍摄」与「胶片模拟」工作台各自保留取景状态。直接启动相机时，点「工具」进入计算页。从工具进入相机时，返回原标签。首次选择和相机偏好跨启动保留，外部打开图片优先进入审片。

## 快速打开取景器

主屏幕和锁屏小组件通过 `fffilm://camera` 打开当前胶卷，不把可能延迟的显示值带回 App。控制中心、锁屏底部控制、操作按钮和「打开胶片相机」快捷指令还可指定胶卷。入口设置见 [iPhone 快速打开步骤](../README.md#在-iphone-上直接打开取景器)。锁定设备须先解锁。暂不提供机身「相机控制」按钮启动与免解锁拍摄。

从外部进入时跳过首次首页选择，本次退出回到工具，下次普通启动仍按原偏好处理。已有工具页会保留原标签，正在编辑的内容或待保存照片需要先由用户处理。已在取景时，重复打开收起菜单、设置、相册和变焦拨盘，保留镜头与曝光模式。指定胶卷与手动换卷一样会记住选择。快门正在采集或暂存原片时，最后一次请求在交接后生效，选择「当前胶卷」可取消尚未应用的指定胶卷。后续显影和保存继续使用快门按下时的配方与项目。

小组件只读取当前项目当前胶卷的最近一次有效快照。`001 · 12/36` 表示第 1 卷下一张是第 12 张，已拍 11 张。原片及日志落盘成功后才推进计数，重试成功同样生效。系统可能合并刷新。没有快照时保留静态相机入口。

## 按镜头自动选择采集模式

首次打开和每次切换镜头时，相机从已连接的静态照片输出读取可用格式，从「六点菜单 → 设置 → 拍摄格式」选中的格式开始，按 **Apple ProRAW → Bayer RAW → PHOTO** 的顺序往后尝试，默认从 ProRAW 开始。选择保存在本机，切换镜头、返回前台和下次打开都沿用；当前镜头不支持时改用顺序中的下一个，不改写选择。ProRAW 只能排在请求首位，因此选 Bayer RAW 时不会退回 ProRAW。若 ProRAW 配置或启动失败，会在同一镜头上新建关闭 ProRAW 的照片输出，重新查询 Bayer RAW 和 JPEG。设置里当前镜头不支持的格式会说明哪些已连接过的镜头可用。取景器顶部用 ProRAW 或 RAW 标记标出实际格式，普通照片不显示标记。

| 采集方式 | 显影输入 | 另存原片 |
| --- | --- | --- |
| Apple ProRAW | 苹果完成去马赛克及计算摄影处理的线性 RGB，可使用高像素档 | 原始 DNG |
| Bayer RAW | 传感器马赛克数据。四合一传感器可能只提供合并像素后的尺寸 | 原始 DNG |
| PHOTO | 相机处理的静态照片，优先 P3 D65 | 原始 JPEG |

快门只使用 [AVCapturePhotoOutput](https://developer.apple.com/documentation/avfoundation/capturing-photos-in-raw-and-apple-proraw-formats)。会话采用 `.photo` 预设，从当前镜头的 `supportedMaxPhotoDimensions` 按总像素数选最大值，同时设置输出和每次曝光的 `maxPhotoDimensions`。不按视频宽度或帧率筛选。拍摄设置里当前格式下的「最高」表示请求上限，实际像素数由格式、曝光、光线及硬件决定。参见 [Apple 高分辨率拍照说明](https://developer.apple.com/videos/play/wwdc2026/304/)和 [Quad Bayer 原片限制](https://developer.apple.com/videos/play/wwdc2026/8018/?time=1795)。

物理镜头拍摄 RAW 时保持硬件 1×，保留完整 DNG。取景、点按对焦、胶卷比较和成片共用居中裁切，倍率随快门配方保存。裁切后按剩余像素显影，不插值放大。自动微距优先使用含长焦的三摄组合。点选档位或转动拨盘停稳时，系统可在组合内切换到当前变焦范围支持的档位。其余档位由对应实体镜头接管。变焦停稳后，胶卷对比会按当前倍率重新生成同一帧的缩略图。对焦标记按传感器上的位置随变焦、画幅和方向变化，锁定点离开取景范围时隐藏，设备锁定保持有效。视频流提供取景、测光、曝光参考和参数确认。每张成片的像素来自独立拍摄的静态照片。

原生 [Apple Log 2](https://developer.apple.com/documentation/avfoundation/avcapturecolorspace/applelog2) 和 [Apple Log](https://developer.apple.com/documentation/avfoundation/avcapturecolorspace/applelog) 会停用同设备静态输出。新拍摄不再提供视频取帧。旧的 Log 2、Log 和 HLG 待处理任务仍按原配方解码 16 位 RGB TIFF。

显影公式、各级缓冲的生命周期、缩略图复用与验证方法见[胶片模拟的渲染设计与性能验证](film-simulation-performance.md)。

## 取景与成片的曝光对齐

相机取景使用经手机处理的 SDR 视频。即使感光度与快门相同，按文件基准曝光线性解码的 DNG 也可能比取景暗。直接把这两种输入交给同一胶卷，会把曝光差带入显影与印相。

快门取已确认设置下的取景帧，按共同视野、画幅和数码变焦裁切。先在线性 BT.2020 中缩成 16 × 16 格，配方只记录每格的亮度。此时已经包含取景的手动曝光修正，尚未加入色温镜、ND、颗粒和片边。前置镜头两路均在镜像之前测量。发出新的曝光或硬件变焦指令后清除旧帧，避免原片对齐时抵消换卷带来的细微曝光变化。设备回读曝光与最近一帧相差过大时放弃该帧。设置生效后的第一帧即使因取景限帧而跳过显示，也会优先保留为曝光参考。若快门正在等设置生效，直接使用确认设置的那一帧。

显影时从同一份 DNG 或 JPEG 取最长边约 512 像素的采样图，RAW 沿用全尺寸显影的解码选项。在同一构图内逐格比较曝光档差，排除接近黑位和截白的格点。亮度跨度不足一档时只取整体档差，跨度足够时用暗、亮两组的中位数估计中间调斜率。至少 21 个格点有效，且其中至少三分之二与估计相差不超过 0.7 档才采用。匹配失败、读回失败、旧配方或相机没有提供参考时保留静态照片的原生曝光。

校正在全尺寸线性光中对三个通道使用相同的倍率。提亮后超过白点的部分保留 RAW 自身的亮度增量，避免把灯光周围的卤光同时放大数档。之后才执行色适应、滤镜和胶片模拟。带框、无框、失败预览与重试读取同一份参考。原始 DNG 和 JPEG 保持字节不变。独立静态曝光的运动、噪声、局部影调和高光细节仍可能与视频不同。

## 从相机到 Display P3

1. DNG 用 Core Image 的 CIRAWFilter 解码，使用文件记录的方向、白平衡和基准曝光，关闭额外的全局曲线、局部影调映射和锐化。普通照片按嵌入的色彩描述转换到线性 BT.2020。以曝光查表时使用 Apple Log 分段曲线，18% 中灰对应约 0.488272，线性 1 对应约 0.694553。普通照片已有的高光裁切和手机影调处理无法由这一步逆转。
2. 旧任务从原片 TIFF 读取已解包的 RGB 码值。两代 Log 的传递曲线相同，原色基底不同。[Apple Gamut 的 D65 原色](https://github.com/AcademySoftwareFoundation/OpenColorIO/blob/main/src/OpenColorIO/transforms/builtins/AppleCameras.cpp)分别为 R (0.725, 0.301)、G (0.221, 0.814)、B (0.068, −0.076)。原生 Log 2 还原线性 Apple Gamut。RAW、PHOTO、HLG 和第一代 Log 先还原线性 BT.2020，再经 D65 原色矩阵转换到 Apple Gamut。工具工作台在片基校准与反转后将线性 sRGB 正像交给同一入口。两代 Log 逆变换得到的负分量会参与原色转换、色适应、镜前滤光或 TRI-X 亮度投影。仅在胶片模型要求非负曝光时限制查表输入。HLG 按 [BT.2100 逆 OETF](https://colour.readthedocs.io/en/develop/generated/colour.models.oetf_inverse_BT2100_HLG.html) 还原线性 BT.2020，以 [BT.2408 的 75% 信号](https://www.itu.int/dms_pub/itu-r/opb/rep/R-REP-BT.2408-6-2023-PDF-E.pdf) 为参考白，不套显示端 OOTF。普通模式沿用 800T 的 3200 K 基准，专业模式为每种彩色胶卷指定光源基准。用设备自动白平衡回读色温、[Krystek 黑体轨迹](https://colour.readthedocs.io/en/latest/generated/colour.temperature.CCT_to_uv_Krystek1985.html)和 Bradford 色适应估算光源差异。混合光源及非连续光谱仍需实拍校准。
3. GOLD 200 先估算三层线性曝光，全亮度范围的红、绿、蓝层返射强度取 0.08、0.02、0，按各层的直达光与返回光总和归一化。其他配方的红绿通道分别从高光中分配一部分能量，以 24 毫米画幅短边换算扩散半径。第一跳标准差为 65 微米，之后按反射次数的平方根增大，权重逐跳减半。CineStill 没有防光晕层，光线穿过约 0.125 毫米的片基后返回，取 150 微米。使用 Log 坐标的配方把感绿层的返射强度设为感红层的 8%，因此白灯呈红橙色光晕，红灯最明显。均匀照明时保留原来的亮度。普通照片中的光源可能被截断成白色，按八倍白估算其反射光。只把扩散后高于本地估计的部分加在光源周围，避免给均匀亮面染色。RAW 和已按信号标记解码的 Log 与 HLG 原片保留自身高光。扩散模型参考 [spektrafilm 的光学扩散实现](https://github.com/andreavolpato/spektrafilm/blob/3bb2c2d2801ff68b92019cf1dbcbb133d60832bc/src/spektrafilm/model/diffusion.py)。
4. [GOLD 200](gold200-negative.md) 用两张 49³ 表分开感光和印相，中间按实际三层曝光执行显影和层间抑制。其余 11 款彩色胶卷先用 49³ 表把 Apple Log 2 坐标转换为三层归一化染料系数，加入颗粒后用 33³ 表印相或透射扫描。生成显影表时保留 Apple Gamut 转入扩展 BT.2020 后的有符号值，再交给光谱模型。TRI-X 400 在取对数前投影到线性亮度 Y，显影和印相各查一条 4096 点曲线。
5. 所有新配方都在印相或扫描之前扰动显影密度。彩色片按各层当前的染料系数查颗粒标准差，TRI-X 只扰动一次银盐密度。色彩表最终输出 Display P3 色域内的颜色，按显示曲线插值后返回线性 BT.2020。带框版、无框版和重试共用同一随机种子及构图。
6. 实时取景综合画面运动、热状态、设备压力、GPU 耗时和保存队列负载，按需调整至 1600、1100 或 800 像素长边。摇摄优先降低空间计算量，各档都以每秒 30 帧为目标，严重发热或设备压力过高时限至每秒 10 帧。选片、设置和色彩说明大面板显示时暂停其下方的动态显影，继续低频更新比较所需的样本和方向。预览与照片比例不同时，先取共同的中心区域，再按画幅裁切。取景、胶卷比较和已拍照片预览都在线性 Apple Gamut 中缩小画面，避免先平均编码值使明暗细节偏暗。全尺寸成片跳过这一步。片边在定向和镜像处理后加到画面外。优先输出 10 位 Display P3 HEIF，编码器不可用时使用 Display P3 JPEG。

直方图贴住屏幕左侧，竖屏左右片边可见时正好盖住左侧片边，不占画面。它在显影前估计画面内的场景 EV100，排除数码变焦裁掉的区域、片边和界面。白条从下方 −6 EV 到上方 +21 EV，每半档一条。黄线标出 18% 中灰，红线标高光，青线标阴影。后两条线默认相对中灰 +3 EV、−6 EV。在「六点菜单 → 设置 → 直方图」里开关显示，或分别按 1/3 档调整到距中灰 1/3 至 6 档。调整提示不会更改测光、滤镜、拍摄曝光或照片。

白条按设备实际光圈 N、曝光时间 t（秒）和 ISO S 计算曝光基准 `log₂(100 N² / (t S))`，再加上各点线性亮度相对 18% 灰的档差和取景曝光修正。切换胶卷和模拟滤镜不会挪动同一帧的白条。

黄线估计在当前实际曝光下，哪一档场景亮度能让中性灰卡在印相或扫描后达到 18% 线性亮度。其位置为设备回读的曝光基准加上胶卷显影所需的中灰偏移。测光区域和曝光补偿通过设备实际应用的快门与 ISO 影响黄线，尚未完成的调整不提前算入。线左侧的 EV 读数保留两位小数，便于比较细微差别，显示位数不代表实测精度。

取景器用当前胶卷和相纸模型显影一组无颗粒、无空间扩散的灰卡，按环境色温插值，反查线性 BT.2020 亮度达到 0.18 所需的曝光档差。色调、色温适应、镜前滤镜、ND 和冲扫自动校色遵循当前显影配方。胶卷标称 ISO 不额外换算为曝光补偿。灰卡结果会缓存，色温变化无需重新显影整组灰卡。SDR 取景流的影调处理、截白和暗部噪声会限制估算精度。红、青线是拍摄者设置的参考，RAW 原片的实际宽容度需另行验证。

## 自动曝光与测光

打开六点菜单。自动模式点右上角「曝光与测光」，专业模式点左下角「测光模式」。首次使用为智能测光，切换拍摄模式、切换镜头或重新打开相机保留所选模式。自动拍摄时可上下滑动或拖动滑杆调整曝光补偿。长按取景器可锁定当前模式下的测光结果，解除锁定后可切换模式。

专业模式只显示读数，切换测光模式不改变 ISO、快门或滤镜。智能测光显示设备报告的系统测光偏差。其余模式显示选区平均亮度与当前胶卷、滤镜及色调对应的中灰参考之间的档差，正值表示比中灰亮，负值表示比中灰暗。读数与直方图使用同一中灰基准，关闭直方图仍可查看。手动对焦时点按画面只移动测光区域。

| 模式 | 测光范围 |
| --- | --- |
| 点测光 | 取景画面宽、高各 12%，适合测量小块细节 |
| 广域测光 | 宽、高各 80%，兼顾主体和大部分环境 |
| 局部测光 | 宽、高各 32%，适合测量局部主体 |
| 平均测光 | 整个取景画面等面积采样，点按只移动焦点 |
| 智能测光 | 系统自动曝光，保留点按选区和系统的人脸优先判断 |

前三种模式默认居中，点按取景器时跟随焦点，靠近边缘会平移测光区域以保持面积。点测光和局部测光有白框提示。测光范围考虑当前画幅、前置镜像和 RAW 数码裁切，不含片边。

### 胶卷如何参与曝光

自动曝光随胶卷改变，另存的原片也会受到影响。比较缩略图仍用同一帧、同一曝光，选定胶卷后才重新测光。关掉直方图或打开大面板不会停用测光。专业模式和已确认的 AE 锁定保留原来的曝光，换卷只改变显影与中灰参考。单独锁定对焦时继续测光。

1. 后台按当前胶卷模型反查灰卡显到 18% 线性亮度所需的输入偏移 F。自动模式沿用现有显影配方，只有 800T 做光源色温适应，按 2000 至 10000 K 每 100 K 缓存一项，其余胶卷各缓存一个值。采集线程直接使用缓存，色温变化引起的偏移达到 0.02 档才更新设备。曝光面板分别显示胶卷校正与用户补偿 B。
2. 智能测光保留[系统的人脸与场景判断](https://developer.apple.com/documentation/avfoundation/avcapturedevice/automaticallyadjustsfacedrivenautoexposureenabled)，向设备请求 F + B 档。其余四种模式优先指定 [AVFoundation 曝光区域](https://developer.apple.com/documentation/avfoundation/avcapturedevice/exposurerectofinterest)，设备不支持或区域过小时改用区域中心。无论能否指定原生矩形，均在同一选区内以 32 × 32 个等面积采样点估算线性平均亮度 L。按 [Core Video 的矩阵标记](https://developer.apple.com/documentation/corevideo/kcvimagebufferycbcrmatrixkey)还原 BT.601 或 BT.709 YUV，未知矩阵按中性亮度估算。RGB 按取景器使用的 Display P3、sRGB 或 [Core Media 709](https://developer.apple.com/documentation/coregraphics/cgcolorspace/coremedia709) 还原线性光后再计算亮度。
3. 区域测光以 `0.18 × 2^(F + B)` 为目标。只对已应用上一条指令的帧计算剩余档差 `log₂(0.18 / L) + F + B`，按差值的 80% 调整，每次最多 1.5 档。新读数调整至误差不超过 0.03 档，稳定后误差超过 0.10 档才再次调整。区域修正最多 ±3 档，与 F 和 B 相加后受[设备补偿范围](https://developer.apple.com/documentation/avfoundation/avcapturedevice/exposuretargetbias)限制。估算以等亮度中性灰卡为参照，彩色主体保留原本的颜色。混合光、强反差、手机影调映射和截白都会限制精度。
4. 常态每秒最多测四次。等待快门或锁定时，最多进行五次快速校正，仍须收到最后一次[补偿生效](https://developer.apple.com/documentation/avfoundation/avcapturedevice/setexposuretargetbias%28_%3Acompletionhandler%3A%29)后的有效采样。这样移动主体不会使校正无限循环。

例如，同一张灰卡换卷后，若新胶卷需要多 0.2 档曝光，自动模式会请求多曝光 0.2 档。设备完全跟上时，黄线可以回到原处。若锁定了曝光，黄线则移高 0.2 档。模拟滤镜在专业模式下仍由拍摄者控制。

## 专业拍摄与冲扫校色

点「自动」进入专业模式，沿用当前曝光，默认自动对焦、无滤镜。点「专业」收起或展开参数，六点菜单里的「专业」也会展开参数。收起参数和关闭菜单均保留设置。点参数面板左下角的「自动」退出专业模式并卸下两种滤镜。「曝光增益」按手机 ISO 刻度显示设定值和实际值。胶卷的标称 ISO 由型号决定，颗粒仍由胶卷和实际模拟曝光决定。拨动焦点位置进入手动对焦，点 AF 返回自动对焦。

微距按钮位于镜头档位旁。专业面板打开时，先点「镜头」即可看到。自动模式下它启用系统多摄切换，在专业模式下选择有自动对焦能力的实体后置超广角。切换时按镜头倍率换算变焦，尽量维持构图。硬件变焦上限、光圈和可用原片格式随镜头变化。保留两种滤镜及新镜头范围内的曝光值，焦点位置随镜头重置。

设备回读的快门和 ISO 生效后，取景器比较调整前后同一位置的 SDR 亮度。固定 ISO 从 1/500 秒改为 1/1000 秒，预期进入胶片模型的线性光减少一档。若取景流已有这一变化，则直接显影。若系统影调处理压缩了变化，只补足缺少的部分。移镜、截白或暗部样本不足时，仍按相对初始曝光的档差限制旧补偿。反向调节跨过初始曝光时清除方向相反的补偿。取景和同帧选片使用修正后的画面。静态照片与这份修正后的取景参考做亮度对齐，不再重复添加快门或 ISO 档差。

采集时保留设备自动白平衡。专业模式用设备增益换算的色温估计单一光源，先恢复其相对胶卷基准的色偏，再施加固定滤镜。日光卷以 5500 K 为基准，800T 以 3200 K 为基准。TRI-X 不设色温基准，色温镜在银盐亮度投影前作用。普通拍摄、旧存档和负片工作台保持原处理方式。

| 色温镜 | 标称转换 | 减光 |
| --- | --- | --- |
| 无 | 保留胶卷平衡 | 0 档 |
| 80A 蓝 | 3200 → 5500 K | 2 档 |
| 85 琥珀 | 5500 → 3400 K | ⅔ 档 |
| 85B 琥珀 | 5500 → 3200 K | ⅔ 档 |

按 [Kodak Wratten 转换规格](https://www.kodak.com/content/products-brochures/Film/kodak-essential-reference-guide-for-filmmakers.pdf#page=126)在 Bradford 锥体空间乘以目标白点与来源白点的响应比，再乘以 2 的负减光档数次方。该近似不包含实物滤镜的完整光谱。GOLD 200 在三层曝光表前接收滤光结果，其余胶卷在光晕与合并表前接收。手动曝光由拍摄者决定补偿量。镜头无法手动曝光时，请求设备按色温镜的减光档数增加曝光，受硬件范围限制。

模拟 ND2、ND4、ND8、ND16、ND32、ND64 分别减光 1 至 6 档，与色温镜的减光档数相加。取景、胶卷比较和成片都在模拟胶片感光前按同一比例衰减线性光。设备不会自动补偿 ND。模拟减光发生在手机采集之后，无法恢复传感器已截断的高光，也不改变另存的原片。

「冲扫自动校色」只影响专业模式的彩色成片，默认关闭。开启后用同一配方显影一排 18% 灰卡。第一枚保持胶卷基准白点，其余按 2000 至 10000 K 每隔 100 K 带入光源与滤镜偏色。所有灰卡保留相同的滤镜减光，不加颗粒和空间扩散。印相或反转片扫描后，按采集色温在线性 BT.2020 空间插值，用基准灰卡与模拟灰卡的通道比调整成片，各通道最多增减 2 档。取景、选片和最终成片使用同一方法。校色在加片边前完成，另存原片不受影响。每次快门单独保存专业模式的滤镜、校色开关和采集色温，重试时不再读取当前设置。

机型可用的实际镜头、手动曝光范围和调焦位置均由设备决定。自动多摄切镜和自定义手动曝光存在冲突，专业模式使用支持的物理设备。手动调焦的近远刻度表示相对位置。自动曝光优先最高质量。手动或锁定曝光时采用速度优先以保留指定的曝光时间和 ISO，实际分辨率可能降低。Bayer RAW 按接口要求始终使用速度优先。参见 [Apple 手动曝光说明](https://developer.apple.com/documentation/avfoundation/avcapturedevice/setexposuremodecustom%28duration%3Aiso%3Acompletionhandler%3A%29)。

手动对焦、曝光和曝光补偿分别记录最新请求。快门等待这些请求的完成回调，将预览帧时间戳从会话时钟换算到设备时钟，再核对参数是否已生效。会话中断结束后，只有仍然可见的相机会恢复。切换失败时恢复之前的镜头、模式、变焦及手动设置，旧对焦锁定解除。参见 [Apple 焦点锁定与时间戳说明](https://developer.apple.com/documentation/avfoundation/avcapturedevice/setfocusmodelocked%28lensposition%3Acompletionhandler%3A%29)。

## 胶卷、片边与校准

| 模拟型号 | 参考数据及印相条件 | 片边文字 | DX 编号 | 片边依据 |
| --- | --- | --- | --- | --- |
| Kodak GOLD 200 | Gold 200 与 Supra Endura | KODAK GB 200-7 | 96-12 | 实物照片，条码解码 |
| Kodak ULTRAMAX 400 | Ultramax 400 与 Portra Endura | KODAK GC 400 | 95-7 | 实物照片，条码解码 |
| Kodak PORTRA 400 | Portra 400 与 Portra Endura | KODAK PORTRA 400 | 95-13 | [135 盒码 115334](https://www.flickr.com/groups/67377471%40N00/discuss/72157634429783414/72157641023961845) 推定，版式近似 |
| Kodak EKTAR 100 | Ektar 100 与 Supra Endura | KODAK EKTAR 100 | 95-11 | [DX 登记参考](https://thebigfilmdatabase.merinorus.com/search?dx_number=95-11)，版式近似 |
| Kodak TRI-X 400 | F-4017 密度曲线与模拟中性印相 | KODAK 400TX | 暂不绘制 | 黑白片边近似 |
| Kodak EKTACHROME E100 | Ektachrome 100 直接扫描 | KODAK E100 | 无 | 整卷实物照片 |
| FUJIFILM C200 | C200 与 Crystal Archive Type II | 200、FUJI、CA24 | 39-1 | 官方数据表与实物扫描 |
| FUJIFILM 400 | 以 Ultramax 400 与 Crystal Archive Type II 近似 | FUJI 400 | 95-7 | 实物照片，条码解码 |
| SUPERIA X-TRA 400 | X-Tra 400 与 Crystal Archive Type II | S-400、FUJI、CH25 | 39-4 | 实物照片，条码解码 |
| PROVIA 100F | Provia 100F 直接扫描 | FUJI RDPⅢ | 无 | 实物扫描与官方指南 |
| CineStill 50D | 以 VISION3 50D 与 2383 为起点的日光配方 | CINESTILL 50D | 无 | 第三方单卷记录，字形按 400D 推断 |
| CineStill 400D | 以 VISION3 250D 与 2383 为起点的日光配方 | CINESTILL 400D | 无 | 实物扫描 |
| CineStill 800T | 以 VISION3 500T 与 2383 为起点的钨丝灯配方 | CINESTILL 800T | 无 | 实物扫描 |

胶片为视觉模拟。FUJIFILM 400、TRI-X 400 和三个 CineStill 型号没有同名的上游测量配置。TRI-X 的黑白近似及工作台兼容项见[配方说明](film-look-profiles.md)。色彩、冲扫、颗粒和片边会因批次变化，需在目标手机上以日光、肤色、夜景和实物胶片校准。

### 片基结构

| 型号 | 135 片基 | 来源 |
| --- | --- | --- |
| FUJIFILM C200、SUPERIA X-TRA 400 | 三醋酸纤维素，122 微米 | [C200](https://asset.fujifilm.com/master/emea/files/2020-10/98c3d5087c253f51c132a5d46059f131/films_c200_datasheet_01.pdf) 与 [X-TRA 400](https://asset.fujifilm.com/www/dk/files/2019-09/af234c58ab3d3b67b41cde22b1155309/films_superia-xtra400_datasheet_01.pdf) 数据表 |
| PROVIA 100F | 三醋酸纤维素，127 微米，135 规格无背涂层 | [2025 年数据表](https://asset.fujifilm.com/www/jp/files/2025-09/4fc51a5c0951d8692af25e0792e464de/datasheet_provia100f_01.pdf) |
| EKTACHROME E100 | 醋酸片基，4.92 mil（约 125 微米） | [柯达 2024 年问答](https://kodakprofessional.com/sites/default/files/wysiwyg/E100%20FAQs%20PDF%202024.pdf) |
| GOLD 200 | 2023 年数据表写作 ESTAR 0.10 毫米，与二手资料的醋酸 0.13 毫米不一致 | [E-7022](https://www.kodakprofessional.com/sites/default/files/wysiwyg/pro/resources/E7022%20Gold%20tech%20sheet.pdf) |
| ULTRAMAX 400、FUJIFILM 400 | 查到的数据表未写厚度 | [E-7023](https://kodakprofessional.com/sites/default/files/wysiwyg/pro/resources/E7023_max_400.pdf)、[AF3-0262E](https://www.macodirect.de/media/pdf/32/be/86/FPC4011_Datenblatt_d.pdf) |
| CineStill 50D、400D、800T | 醋酸片基，无炭黑背层。厚度未公布 | [CineStill 说明](https://cinestillfilm.com/pages/frequently-asked-questions)，[VISION3 500T 数据表](https://www.kodak.com/content/products-brochures/Film/VISION3-500T-Color-Negative-Film-7219-TECHNICAL-DATA.pdf)为醋酸片基加炭黑背层 |

富士数据表给出的彩负结构自上而下为保护层、感蓝层、黄滤层、感绿层、中间层、感红层、中间层、防光晕层和片基。冲洗后黄滤层和防光晕层变透明，感绿、感红层残留有色成色剂，形成橙色罩。反转片没有这层罩，未曝光处保留全部染料。渲染据此处理：

- **底色**：扫描彩负时会扣除橙色罩，留下偏暖的黑色。反转片接近中性黑。
- **印字**：曝光向四周减弱，外缘只剩深橙色。柯达较宽，富士 LED 较窄。CineStill 没有防光晕层，印字带一圈红晕。
- **点阵**：富士与 CineStill 的 LED 点之间保留细缝，条码能看出点行。
- **齿孔与切边**：负片齿孔两侧有细红线，反转片孔壁发灰，白光略微溢到黑片基上。胶片外缘有一道切口反光。
- **颗粒与密度**：片边与画面使用同一颗粒纹理，沿片长有约 5% 的密度变化。
- **画幅窗口**：四角约 0.17 毫米圆角，边缘略软。只改动带框版画面最外侧约 0.05 毫米，无框版和原片不受影响。

以上强度按实物扫描目测设定，属于适度美化，不是测量值。

### 片边

「片边」开关只控制取景预览。默认跟随画面方向，竖拍在左右，横拍在上下。点顶栏右侧（iPad 横屏时在侧栏顶部）的片边按钮或菜单右上角的同款按钮可固定到另一对边，也可在「六点菜单 → 设置 → 片边」选择关闭、自动、上下或左右。带框照片和待保存预览沿用按快门时的位置。无框版、原片和对焦区域都排除片边。切换时旧片边先淡出，画面等比缩放，接近停稳时新片边再淡入。切换镜头时片边保持显示。开启系统「减弱动态效果」时直接切换。

两种方向都用画面短边换算 24 毫米。实物胶片齿孔所在两边各 5.5 毫米，为少占取景空间，片边整体等比缩到约 73%，按齿孔边 4 毫米、另两边 0.7 毫米绘制，齿孔和印字比例不变。一张画面旁的齿孔因此多于实物的 8 个，编号间距随画面放宽，避免露出下一张的编号。`PhotoRecipe.edgeWidth` 随快门保存，没有这个字段的旧任务仍按 5.5 毫米和 1 毫米合成。取景时只在胶卷、编号、画幅或方向变化时生成独立的透明片边图层，拍摄时仍按原始分辨率在画面外合成。

[FilmEdgeStyle.swift](../FFFilm/FilmCamera/FilmEdgeStyle.swift) 按型号记录片基、印字、齿孔、条纹、文字和编号的颜色与位置。沿片长以齿孔节距 4.75 毫米计，横向以距片边的毫米数计。

- **齿孔**：负片翻正后，透过齿孔的光呈黑色。反转片直接观看，齿孔为白色。
- **字形**：柯达使用粗体无衬线，画幅号加宽。美国产 FUJIFILM 400 采用柯达版式，数字较细窄。富士与 CineStill 由 LED 点阵曝光，点距约 0.072 毫米，字越大点数越多。点阵字形由骨架线按此规则生成。
- **半格标记**：各款均有，形式各异。柯达为 `1A` 加下方细长箭头，富士负片为 `→1A`，PROVIA 为小号 `36`、空心箭头与 `1A`，CineStill 为阶梯楔形加 `1A`。
- **随画幅变化的文字**：GOLD 200 与 ULTRAMAX 400 奇偶张的品牌和型号顺序互换，第 3 张印 `KODAK FILM`。富士负片在半格号后以四张为周期印厂名、生产批号、张数和代次。
- **卷尾**：C200、SUPERIA X-TRA 400 与 PROVIA 100F 在第 36 张之后印一个 `E`，依据为富士官方片边图。
- **条纹**：C200 只在文字一侧，红线连续、两条绿线每八孔印四孔。SUPERIA X-TRA 400 两侧都有，绿线连续、红带每八孔印四孔。以上为正像颜色，底片上为互补色。
- **不绘制的内容**：批号和乳剂号属于具体一批胶片，不虚构。美国产胶片第 1 张的型号位置实际印批号，这里仍印型号，方便辨认。虚拟卷号也不印在成片上。
- **其他画幅**：胶片按真实节距连续延伸，不缩放片边。65∶24 会露出下一张的编号，1∶1 调整了印字与齿孔的相位以容纳型号。

彩负片边按 [DX 双轨结构](https://github.com/bwipp/postscriptbarcode/wiki/DX-Film-Edge)绘制时钟、胶种、代次、画幅号、半格位和偶校验。上表标为条码解码的四款，读出的胶种、代次、画幅号和校验位均自洽。[I3A 2009 年登记表](https://mips.di.unimi.it/photofire/archive/additional_material/IIIA_DX_Codes_for_135-size_film_2009.pdf)不含 95-7。同一片边码不能证明两种乳剂完全相同。图案用于照片视觉还原，未验证冲扫设备识读能力。

仍需实物核对：印字颜色取自不同扫描件，E100 在灯箱照片与扫描件中深浅不一。数字与齿孔的相位随相机和批次变化。CineStill 50D 只有一卷记录。

片边实物与资料来源：[三款负片对照](https://emulsive.org/reviews/film-reviews/fuji-film-reviews/film-stock-review-three-rolls-with-made-in-usa-fujifilm-400)、[GOLD 200 冲洗记录](https://photo.fleurey.com/blog)、[E100 整卷](https://emulsive.org/reviews/film-reviews/kodak-film-reviews/film-review-kodak-ektachrome-e100-shot-at-ei-100-200-400-800-first-impressions)、[C200 数据表第 4 页](https://asset.fujifilm.com/master/emea/files/2020-10/98c3d5087c253f51c132a5d46059f131/films_c200_datasheet_01.pdf)、[C200 扫描](https://www.flickr.com/photos/rwelten/32503911854/)、[PROVIA 100F 扫描](https://commons.wikimedia.org/wiki/File:Vmcamstrip.jpg)、[CineStill 800T 扫描](https://www.flickr.com/photos/thart2009/52713899704/)、[CineStill 400D 扫描](https://www.flickr.com/photos/40940504@N06/54881331048/)、[柯达正像颜色](https://commons.wikimedia.org/wiki/File:Color_print_film_strip_03_-_positive_with_tonal_correction.jpg)。部分高度和位置参考 [NegativeConverter 的实测记录](https://github.com/lexluthor0304/NegativeConverter/blob/main/docs/film-edge-rendering.md)，未使用其代码与字形。

### 颗粒

取景、胶卷比较、工作台和成片共用[双尺度颗粒模型](film-simulation-performance.md#查表颗粒与输出精度)。以画幅短边 24 mm 换算每个像素覆盖的胶片面积。低分辨率取景直接读取同一底纹的面积平均，保留较大的团块，减弱无法分辨的细纹。最低取景档也按各层密度调制颗粒。相机每次采集成功后为下一张更换种子。工作台使用固定种子，因此拖动强度时颗粒位置保持稳定。

模型中的粒子面积、聚集尺度和各卷相对强度均有假设，尚未通过实物扫描标定。相同画幅和种子让预览与成片的纹理对应，取景视频与 RAW 的输入差异、非线性印相及 HEIC 或 JPEG 压缩仍会影响实际外观。

相对尺度沿用原有参考。公开资料中，E100 与 PROVIA 100F 的 RMS 均为 8，C200 与 SUPERIA X-TRA 400 均为 4。GOLD 200 与 ULTRAMAX 400 的 135 底片在 4 × 6 英寸印相下颗粒指数分别约为 [44](https://www.kodakprofessional.com/sites/default/files/wysiwyg/pro/resources/E7022%20Gold%20tech%20sheet.pdf#page=3) 和 46。印相颗粒指数不能直接换算成密度 RMS。CineStill 的相对尺度是估计值。

参考资料包括[富士胶片指南](https://asset.fujifilm.com/www/us/files/2020-03/d52487c5c6f84e7f935c299491c5c1ff/ProfessionalFilmDataGuide.pdf#page=9)、[三款负片对照](https://emulsive.org/reviews/film-reviews/fuji-film-reviews/film-stock-review-three-rolls-with-made-in-usa-fujifilm-400)、[CineStill 胶片指南](https://cinestillfilm.com/blogs/news/cinestill-film-stock-primer)和 [CineStill 片边说明](https://cinestillfilm.com/pages/frequently-asked-questions)。离线生成方式参考 [RapidRAW](https://github.com/CyberTimon/RapidRAW)，颗粒尺度和高光扩散分别参考 [darktable](https://github.com/darktable-org/darktable) 与 [Image Toolbox](https://github.com/T8RIN/ImageToolbox)。

## 色调

打开快门右侧的六点菜单，点「色调」即可边看取景边微调白平衡。滑杆从 −100（绿）到 +100（洋红），默认 0，旁边的复位按钮可回到中性。自动与专业模式共用上次设定。每次快门会单独记录色调，重试保存时沿用拍摄时的值，旧任务按 0 处理。

微调在胶片感光前作用于线性画面。绿通道相对红、蓝最多调整半档，并按中性灰的亮度归一化。冲扫自动校色使用独立灰卡，因此开启后仍可微调色调。取景、胶卷比较和成片共用这一步，另存的原片保留采集时的白平衡。

## 项目和应用内相册

从快门旁的缩略图或工具页顶部的相册按钮进入。点相册顶部的项目名称切换项目，最近拍摄的照片排在前面。使用过多种胶卷后，可在底部按胶卷筛选。点照片看大图，左右滑动可翻阅当前筛选结果。

新建项目会将拍摄切换到新项目，所有胶卷都从第 001 卷第 01 张开始。切回旧项目会恢复那里的进度。当前项目与相机计数器由所有窗口共享。快门取得编号前不能切换项目，暂存完成后可以立即切换。已入队的照片锁定原项目，即使重启后才保存也不会计入新项目。旧版本的计数和待保存任务保留在默认项目。

在项目列表中向左滑动一行，点「删除项目」，核对名称后确认，可移除该项目、胶卷计数和本机看图副本。一滑到底不会直接删除，避免选择项目时误触。系统照片库保留已保存的原片和成片。项目里还有待保存或待核对的照片时，请先处理这些照片。删除当前项目后切换到列表中第一个剩余项目并恢复其计数，删除最后一个项目会建立空白默认项目。

每次快门只留一张本机看图用的 JPEG，长边最多 2048 像素，由实际编码的带框成片缩小生成。明确选择「仅保存原片」时改用原片预览。只有系统相册确认写入，或用户核对后确认已保存，图片才会出现在应用内。等待保存、结果未知和已移除的任务不会提前显示。

FFFilm 只申请向系统照片库添加照片的权限，不读整库。升级前已清理的照片无法自动回填。系统照片库与本机看图副本各自保留，在系统照片库中删除照片不会清除应用内副本。点大图右上角的垃圾桶，确认后仅移除本机看图副本，照片库和所有胶卷的计数保持不变。看图副本不参加系统备份，完整照片仍以系统照片库为准。

## 保存与编号

每种型号独立从第 001 卷第 01 张开始。拍摄前按镜头分辨率、源文件格式、所选版本及排队照片尚需的相册空间估算容量。已落盘原片占用的空间不重复计算。有效原片原子落盘后才确认编号，第 36 张进入队列后下一张即为新卷第 01 张。重试、切换镜头或输出多个版本均不额外计数。最多排队 12 张。首次写盘失败时只在内存里保留这一张，常驻显示未落盘警告，暂停新快门并自动重试。手动重试只接管这一张的暂存，不改变其他照片的重试计划。此时若系统终止进程，尚未写入磁盘的原片无法跨启动恢复。

快门记录处理版本。新任务使用第 3 版密度颗粒。第 2 版重试保留双角度底纹、GOLD 200 分层显影和其余胶卷的合并表。第 1 版及缺少版本的任务沿用最早的合并表和单向底纹。片边随配方一起恢复。新配方按快门保存采集信号类型，旧版布尔标记恢复为第一代 Apple Log 或 PHOTO，恢复时不会依照当前镜头重新选择。主索引 `rolls.json` 与恢复副本 `rolls-recovery.json` 同时记录编号、配方及在途提交。只有明确未完成的暂存才回退编号。主索引丢失或解码出错时尝试恢复副本。两份都找不到且存在照片目录时保留原文件并停止分配编号。

相册只申请添加权限。将带框照片和用户选定的额外版本作为同一次 PhotoKit 事务分别创建。工具页和相机共用保存状态，确认成功后回收暂存文件。临时文件位于应用私有目录，排除在备份之外。后台额度到期时，在 UIKit 回调内同步停止发起新提交并结束后台任务。未完成的任务回到前台继续。权限、存储空间等问题需要用户处理时，就地显示提示。若恰在系统写入与本机确认之间强退，仅添加权限无法核对相册，需用户核对该张照片后决定清理或重存。

已知失败在前台依次等待 2、8、30 秒后重试，重新进入前台时也会恢复。相册确认成功时，将暂存目录改名为 `delivered-<UUID>`。用户确认移除时，目录改名为 `discarded-<UUID>`，随即回收原片和成片占用的空间，再更新索引。两种收据都保留到索引更新完成，重启会按收据继续本地清理。相册结果未知时禁止定时重投。若先前的照片还在等待授权，用户仍可在核对列表中确认其他照片，并从权限异常的条目进入设置。同一次运行中可复用完整编码文件，重启后从原片重新渲染。

保存失败时点「核对」，按每张照片的原因处理。保存提示和核对列表覆盖所有项目，均标明照片拍摄时的项目。点「仅保存原片」或「从队列移除」后，确认框会再次显示来源项目和卷张编号。队列已满时仍能查看失败项，无需等到自动重试结束。

- 「导出原片到文件」按原始文件格式导出一份副本，不要求相册权限，也不会把任务标为已完成。
- 「仅保存原片」需要确认。应用先把这项选择写入原任务，再绕过显影和已缓存的成片，将原片单独提交到相册。重启后重试仍采用这个选择。若记录写入失败，不会提交。
- 「从队列移除」需要确认。应用删除该任务的本地暂存原片和成片，保留胶卷计数、其他待保存照片及已存入相册的文件。需要留底时请先导出原片。
- 相册写入结果未知时可以导出副本，须核实后选择「已存入相册，清理暂存」或「未存入相册，重新保存」。应用不会自动改为仅存原片或丢弃任务。

## 生成查找表

[FilmDensity.plist](../FFFilm/FilmCamera/FilmDensity.plist)、历史配方的 [CameraStocksLog2.plist](../FFFilm/FilmCamera/CameraStocksLog2.plist) 和 [Gold200Response.plist](../FFFilm/FilmCamera/Gold200Response.plist) 衍生自 Andrea Volpato 的 [spektrafilm 0.3.4](https://github.com/andreavolpato/spektrafilm/tree/3bb2c2d2801ff68b92019cf1dbcbb133d60832bc)。配置与衍生色彩表按 [CC BY-SA 4.0](../FFFilm/FilmCamera/SPEKTRAFILM_LICENSE.txt) 单独分发，见[修改记录](../FFFilm/FilmCamera/CHANGELOG.txt)。FFFilm 不在运行时加载 Python 或第三方图像库。

在单独的 Python 3.13 环境安装该版本 pyproject.toml 中的核心依赖，令 `PYTHONPATH` 指向该版本的 `src`，从仓库根目录运行如下命令。无需安装桌面 GUI 或在构建时重新生成。

```sh
python3 script/generate_camera_stocks.py
python3 script/generate_camera_stocks.py --check
python3 script/generate_gold200_response.py
python3 script/generate_gold200_response.py --check
python3 script/generate_film_density.py
python3 script/generate_film_density.py --check
python3 script/generate_grain_field.py
python3 script/generate_grain_field.py --check
```

生成时使用 NumPy 2.5.5、SciPy 1.18.1、colour-science 0.4.7 和 Numba 0.68.1。不同数学库或平台可能有末位差异。

`generate_grain_field.py --check` 复核共享纹理的所有采样层级。`generate_film_density.py --check` 逐字节比对 13 组颗粒曲线与 12 组显影、印相或透射扫描数据。它还用 24 个色块、三档曝光检查拆表后的 864 组无颗粒颜色，要求每组 ΔE00 小于 1。GOLD 200 的两张色表沿用专门生成器及其校验。

原合并表生成器的 `--check` 逐字节比对已打包的色彩表和颗粒曲线，再将 2014 年 11 月之后的 ColorChecker24 参考值用 Bradford 色适应转换到 D65，在 −2、0、+2 EV 下比较直接模型与显示曲线三线性插值的 CIEDE2000 色差。13 款合并表共检查 936 组，包含历史 GOLD 200 配方。分层路径另用前后表、显影和条带回归覆盖。Apple Gamut 表的最大值为 0.8625。检查以最大值小于 1 作为离线插值的回归阈值。该指标不能证明实际摄像头与实物冲扫的色差水平，也不包含颗粒和卤光。

## 验证

常规回归用 CineStill 50D、1∶1 画幅、2× 数码裁切和 3850 K 光源，模拟墙面比取景暗 3.5 档、灯光仍然很亮的静态照片。对线性 DNG、Bayer DNG 和 JPEG 分别暂存并重新打开任务，比较带框、无框和重试预览中两块墙面与取景的平均 RGB，并逐字节核对原片。另测反向移动、截白、缺少暗部细节和有意改变手动曝光的情况。

大图回归按需运行。它生成一张 8064×6048 的线性 DNG，验证不变焦、4∶3 画幅下的无框成片保持原尺寸，带框成片在画面外增加片边，并检查两个版本两侧色块的方向。相册回看和网格缩略图的长边分别为 2048 和 400 像素，同时核对回看副本的 Display P3 色彩描述。该测试无法验证设备会交付多大尺寸的照片。

```sh
TEST_RUNNER_FFFILM_LARGE_DNG_TEST=1 xcodebuild -project FFFilm.xcodeproj -scheme FFFilm \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -parallel-testing-enabled NO \
  '-only-testing:FFFilmTests/FilmCameraTests/fullResolutionLinearDNG()' test
```

使用 README 的 iOS 测试命令，聚焦 `FilmCameraTests`、`NegativeCameraPerformanceTests`、`NegativeTests`、`NegativeStoreTests` 和对应的 iOS 界面测试。相机界面测试只在 Debug 模拟器内运行。共享 Scheme 的普通 Run 默认关闭测试相机。相机 UI 测试每次启动时注入独立 UUID，以核对首页与快门的隔离标识。中断恢复用例等到模拟相册收到已登记的提交后再终止应用。标有 SIM 的模拟器使用合成的线性 DNG、Bayer DNG 和 JPEG，不模拟苹果多帧融合。真机还需检查各镜头可用格式、DNG 实际尺寸和高光、前后摄与微距、机位旋转、手动曝光、取景和成片的视野、系统授权与写入、连续拍摄、热降级和锁屏恢复。

真机复核暗场时固定机位，取景中同时保留灯、墙面和有细节的阴影。选择 CineStill 50D、1∶1 和上下片边，在镜头支持时使用 ProRAW、ISO 55 和 1/50 秒。打开「另存原片」和无框版本。待实测参数稳定后记录取景并拍摄，再将快门改快一档复拍。对照每次快门自己的取景和成片，检查墙面亮度、灯边过渡以及两次拍摄的亮度变化。测量时避开直方图、界面和片边，并为重现问题保留原始 DNG。计时另行记录相机首页冷启动到取景首次可见、首次可拍的时间，初次授权单列。

如从 Xcode 运行 Debug 构建，可在控制台筛选 `first_frame_ms`。分别记录冷启动、从工具页进入、切换镜头这三次的输出。[启动与首帧](film-simulation-performance.md#启动与首帧)说明了各数字的计时边界。该日志只记录耗时，不采集图像或相册内容，Release 构建不包含这条日志。
