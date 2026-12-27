# 胶片模拟共用配方

「拍摄」与「胶片模拟」的胶片色彩均由 [FilmPhotoRenderer.develop](../FFFilm/FilmCamera/FilmPhotoRenderer.swift) 处理。两处共用 [GOLD 200 分层配方](gold200-negative.md)和[显影、印相与颗粒数据](../FFFilm/FilmCamera/FilmDensity.plist)。完整型号、输入变换和生成命令见[胶片相机说明](film-camera.md)。缓存范围、显影公式、取景档位与测量方法见[渲染设计与性能验证](film-simulation-performance.md)。

## 从工作台到胶片引擎

FFFilm 的 16 位 TIFF 原片在软件标记和输入信号描述同时匹配时按 Apple Log 2、第一代 Log 或 HLG 解码。预览先在原始像素上解码，再在线性光中缩小，保留高反差细纹的平均亮度。这些原片在解码后保留真实高光，预览和导出都跳过普通照片的截白补偿。普通扫描件继续使用嵌入的 ICC 色彩描述。元数据被其他软件移除后，无法从像素值可靠推断 Log 类型。

1. 彩色负片和黑白负片仍使用原图采样片基。确认后在线性 sRGB 中归一化透射率，再按原来的 sRGB 反转规则生成正像。反转片和普通场景使用原图作为起点。
2. 标准档、0% 强度及取样时跳过胶片模拟。临时对照只切换显示，不改变已选配方。
3. 工作台将正像经线性 BT.2020 转成 Apple Gamut。相机四种输入也转换到同一原色。GOLD 200 先估计各层曝光，在感光层中计算返射和显影抑制。其余配方在线性光中计算色适应和扩散，之后才用 Apple Log 2 坐标查显影密度。所有胶卷先加入密度颗粒，再印相或透射扫描。扫描件没有可靠的现场光源测量，800T 默认使用 3200 K 中性参考。
4. 工作台在线性 sRGB 空间混合标准和模拟结果。静态文件在同一显示尺寸和胶卷下可复用全强度结果，实时帧逐帧处理。强度仍按各选项独立记忆。负片与反转片以完整尺寸保存当前效果。大图按原图坐标分块读取，扩散滤镜使用带重叠的邻域，写出前只保留当前条带。工具不加相框，不推进相机卷号。

## 原始信号与显示变换

带有完整 FFFilm 标记的 Log / HLG TIFF 以反转片打开时，导出菜单另列“导出原始信号（TIFF）”。该入口保留 16 位码值、信号标识、方向和可用的曝光时间与 ISO，忽略当前胶卷与强度，不复制 GPS 等无关元数据。文件会重新封装，不能据此假设与输入文件逐字节相同。

标准预览、常规 TIFF / PNG / JPG 和相册使用 SDR 画面。标准端点先在扩展线性 sRGB 中取像素最大分量 p。p ≤ 0.65 时保持原值，以上采用平滑肩部 `y = 1 − 0.35 / √(1 + 2(p − 0.65)/0.35)`。RGB 共用增益 y/p，最后限制在显示范围。这是显示策略，不改变相机信号或负片标定。胶片端点始终使用保留超白的原始场景光显影。中间强度在线性光中混合这两个端点。

反转片在显影前解除 Alpha 预乘，显影后恢复覆盖率。TIFF、PNG 保留覆盖率。JPG 仅在混合完成后加白底，避免白色参与曝光与返射。负片片基取样及反转继续沿用原来的算法。

## 旧风格映射

| 旧选项 | 共用配方 |
| --- | --- |
| 柔和彩负 | PORTRA 400 |
| 鲜艳反转片 | EKTACHROME E100 |
| 经典黑白 | TRI-X 400 |
| [PORTRA 400](https://kodakprofessional.com/sites/default/files/2025-07/e4050.pdf) | 同名负片及 Portra Endura 相纸 |
| [EKTAR 100](https://kodakprofessional.com/sites/default/files/wysiwyg/pro/resources/e4046_ektar_100.pdf) | 同名负片及 Supra Endura 相纸 |
| [EKTACHROME E100](https://kodakprofessional.com/sites/default/files/wysiwyg/pro/resources/e4000_ektachrome_100.pdf) | 反转片透射扫描，与相机共用 E100 |
| [TRI-X 400](https://www.kodakprofessional.com/sites/default/files/wysiwyg/pro/resources/f4017_TriX.pdf#page=8) | 根据 400TX 曲线近似黑白显影，使用 spektrafilm 印相与扫描阶段 |

TRI-X 缺少上游同名模型。保留原工程对柯达 F-4017 第 8 页曲线的采样，参考条件为 D-76 大罐、20 °C、8 分钟。以线性亮度 Y 同时驱动显影和颗粒。将去除片基的视觉密度等量输入三层印相通道。借用 Portra Endura 印相参考后取中性亮度，颗粒共用单通道。此近似不代表真实黑白相纸的测量结果。
