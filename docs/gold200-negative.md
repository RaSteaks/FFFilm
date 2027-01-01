# GOLD 200 从感光层到输出

iOS 与 iPadOS 的相机、选片、文件工作台和成片共用 [FilmPhotoRenderer](../FFFilm/FilmCamera/FilmPhotoRenderer.swift)。本文记录 GOLD 200 的第 2、3 版专用资源及光谱研究工具。第 4 版已将层间作用扩展到所有彩色卷，改用 [192² 光谱感光表和独立显示变换](film-simulation-performance.md#查表颗粒与输出精度)。旧照片沿用拍摄时的版本。

**比较的对象是 C-41 显影后负片的透射率和密度。** 相纸、扫描和显示单列。前端来自手机 RGB 的光谱估计，当前没有同批 GOLD 200 实物光谱。所有绝对密度和层间系数均来自模型，不能据此宣称与某卷负片一致。

## 第 2、3 版运行时顺序

| 次序 | 表达与单位 | 实现和约束 |
| --- | --- | --- |
| 1 | 线性 Apple Gamut，漫反射白为 1 | [CameraColor](../FFFilm/FilmCamera/CameraColor.swift) 先解释摄像头信号或工作台正像。专业拍摄在三层曝光之前恢复光源偏色和模拟色温镜。滤镜内部将 0…12 的场景光缩放到 0…1 |
| 2 | 三个感光记录的线性曝光 | [曝光表](../script/generate_gold200_response.py) 以 49³ 个 Apple Gamut 节点投影至三层。每层除以自己的曝光上限，存储平方根，插值后平方还原 |
| 3 | 各层的光学返射 | [FilmHalation](../FFFilm/FilmCamera/FilmHalation.swift) 在曝光域处理光线。已解码的 Log 和 HLG 不做截白补偿 |
| 4 | 层间抑制和 CMY 染料系数 | [FilmNegativeResponse](../FFFilm/FilmCamera/FilmNegativeResponse.swift) 在 log₁₀ 曝光轴上读取显影曲线，按供体与受体计算局部抑制，正常档与成片还包括邻域扩散 |
| 5 | 归一化染料系数上的扰动 | [GrainField](../FFFilm/FilmCamera/GrainField.swift) 按快门种子和采样面积重建三通道颗粒，每层按当前显影密度调制 |
| 6 | 负片透射谱，或单独印相 | 可在选定点取 400–700 nm 谱。正常出片直接将 CMY 送到第二张 49³ 表，模拟 Supra Endura 和后续观察条件，再返回线性 BT.2020，专业模式可选的冲扫校色在印相后、加片边前执行，最后交给工作台或 P3 输出 |

曝光表坐标为 `u = log1p(4000 x) / log1p(4000)`，其中 `x` 是除以 12 后的场景光。先取平方根，再查 4096 点的 `u(√x) = log1p(4000 (√x)²) / log1p(4000)`，让暗部有足够的一维采样点。这个坐标只用于查表，不改变文件中的摄像机传递函数。

[表读取器](../FFFilm/FilmCamera/FilmStockResponse.swift) 以 RGBA16 排列各层切片。Metal 在相邻切片中各做一次双线性采样，再沿第三轴插值。曝光表保留物理量的采样编码，印相表在插值前转成显示曲线。第 2 版待保存照片保留高低字节分面插值。

## 显影与空间尺度

- **返射**　光学模型使用上游弱防光晕预设，三个记录的系数分别为 0.08、0.02、0。每层用 `(E + a × Blur(E)) / (1 + a)` 保持均匀曝光。短边按 24 mm 换算，首跳标准差 65 µm。第 k 跳宽度乘 √k，三跳权重为 4∶2∶1。截白补偿是 PHOTO 的近似，仅把灯源的正向扩散残差加回周边。参考[上游光学模型](https://github.com/andreavolpato/spektrafilm/blob/3bb2c2d2801ff68b92019cf1dbcbb133d60832bc/src/spektrafilm/model/diffusion.py)。
- **显影抑制**　用 `u = (log₁₀ H + 3) / 7` 对应 256 个等距节点。供体曲线先输出归一化染料系数，按各自的密度范围还原，右乘 3×3 抑制矩阵。矩阵的行对应释放抑制物的层，列对应受影响的层。将扩散后的抑制量除以 7，从 u 扣除，再查受体曲线。公式来自[上游 DIR 实现](https://github.com/andreavolpato/spektrafilm/blob/3bb2c2d2801ff68b92019cf1dbcbb133d60832bc/src/spektrafilm/model/couplers.py)。预设参数没有针对某批 GOLD 实测拟合。
- **邻域**　窄核采用 20 µm 高斯标准差，宽核占 6%。上游宽核是衰减长度 200 µm 的二维径向指数分布。移动端用相同单轴方差的高斯近似，标准差取 200√3 µm，尾形仍有差异。正常与成片均使用两种核，降载档省去宽核，最低档保留同像素的层间抑制。分条导出把光学与化学两段所需的边缘余量相加，避免只覆盖其中较宽的一段。
- **颗粒**　按各层当前密度查 4096 点标准差表。参考网格短边 2688 像素，每个像素约覆盖 8.93 µm × 8.93 µm。其他尺寸沿用同一物理底纹，按像素覆盖面积积分，避免重复衰减。靠近密度端点时对称限制正负扰动，两个端点的颗粒仍为零。计算方法及局限见[密度颗粒说明](film-simulation-performance.md#查表颗粒与输出精度)。
- **光谱**　取样时按 `D(λ) = B(λ) + Σ dᵢ Xᵢ(λ)` 重建光谱密度，透射率为 `10⁻ᴰ⁽λ⁾`。B 包括最低密度、色罩和灰雾，d 是恢复比例后的三个染料系数。保留差分谱的小负值，只用三条谱和片基都有效的 61 点。正常出片无需分配 61 个全尺寸通道。参考[上游光谱密度函数](https://github.com/andreavolpato/spektrafilm/blob/3bb2c2d2801ff68b92019cf1dbcbb133d60832bc/src/spektrafilm/model/develop.py)。

## 标定与资料的边界

[Kodak E-7022 第 4 页](https://www.kodakprofessional.com/sites/default/files/wysiwyg/pro/resources/E7022%20Gold%20tech%20sheet.pdf#page=4)分别给出日光下的 Status M 特性曲线、感光响应以及最低和中间密度的两条典型光谱。两条合成光谱无法唯一分离三种染料。横轴的 log H 参考点 −1.14 对应约 0.07244 lx·s，不能直接指定成手机 18% 灰。显影后的三层系数、漫射光谱密度和扫描器 RGB 要分别记录。[ISO 5-2](https://www.iso.org/standard/52914.html)涉及透射几何，[ISO 5-3](https://www.iso.org/standard/52915.html)涉及光谱条件。

[离线负片工具](../script/gold200_negative.py)与 [App 制表器](../script/generate_gold200_response.py) 使用[同一版 spektrafilm 环境](film-camera.md)。参考工具固定 D55 下 18% 漫反射灰与上游的曝光对应关系，将 D55、D65 的完全漫反射白归一到相同 Y，按 −6 至 +5 档、间隔 1/4 档排布。保留三条路径。

| 方法 | 光谱或颜色输入 | 可检查的差异 |
| --- | --- | --- |
| `spectrum` | 按 380–780 nm 的反射率、光源和三层感光响应积分 | 在所选感光模型下，换光源怎样改变层曝光 |
| `rgb_fixed_d55` | CIE 1931 2° XYZ，用固定 D55 白点做 Bradford 适应后转线性 BT.2020，再由上游估计曝光 | RGB 投影及光谱估计带来的偏差 |
| `rgb_white_balanced` | 同样的 XYZ，改用各场景自己的白点 | 单独考察色适应对换光源结果的影响 |

肤色样本来自 [Colour 的 ColorChecker N Ohta](https://colour.readthedocs.io/en/latest/generated/colour.SDS_COLOURCHECKERS.html) 两枚色块，只能检验色卡代理。另有一对构造的平滑反射率，限制在 0.02 至 0.34，D55 下 XYZ 相同，在模型绿敏层保留差异。两者在 D65 下不保证同色。该例说明给定观察者下的歧义，不能推断某款手机传感器的误差。

研究用 [Status M 权重](../script/data/status-m-400-700.csv) 取自 [Jan Lohse 的固定版本](https://github.com/JanLohse/spectral_film_lut/blob/dd6b3ff2131c3c52ffabcc72196d71d73e717a2c/src/spectral_film_lut/core/densiometry.py#L63-L119)，附 [MIT 许可](../script/data/status-m-LICENSE.txt)。校验 400–700 nm 的 31 个 10 nm 节点。仅在积分时省去所有通道权重均为零的行，当前为 400 nm。任一通道有正权重的节点缺测时仍拒绝产生密度结果。对其余节点，对对数光谱乘积取 10 的幂后逐列归一化。未列出的项按零权重舍弃，不对缺测光谱做外推。省略的 710–770 nm 约占所列红通道总权重的 0.2844%，该比例不能直接换算成样品的密度误差。该文件用于离线研究和[原厂曲线校准](film-camera.md#原厂曲线校准)的相对密度估算，未验证等同现行 ISO 专用积分权重。上游未独立标明原始表值的再分发许可来源，文件未加入 App 资源。

按 `−log₁₀(Σ wᵢ T)` 估计各通道密度，测量光源已包含在权重中。净密度由样本读数减片基读数取得。直接平均光谱密度，或在积分前除以片基光谱，通常得不到同一个结果。

离线工具使用独立命令保存显影结果和印相 CSV。`negative.npz` 包含曝光、CMY、D、T、光源、反射率和各轴名称。`negative.csv` 与 `spectral-density.csv` 便于检查单个色块。重放根据已保存的 CMY 和对应的档案执行，不重新执行曝光与显影。印相 CSV 为线性 Display P3。显影档案衍生数据按 [CC BY-SA 4.0](../FFFilm/FilmCamera/SPEKTRAFILM_LICENSE.txt) 标注，使用时保留作者和修改记录。

```sh
python3 script/gold200_negative.py expose build/gold-reference
python3 script/gold200_negative.py print build/gold-reference/negative.npz kodak_supra_endura build/gold-reference/supra.csv
python3 script/gold200_negative.py print build/gold-reference/negative.npz kodak_portra_endura build/gold-reference/portra.csv
```

## 有曝光记录的扫描文件

[扫描件工具](../script/measure_film_scans.py) 只读清单指定的本地文件。每份清单只包括同一场景、同一冲扫流程。保留原件，逐帧指定同一物体的选区，排除头发、镜面高光、边缘和移动遮挡。坐标以按方向标签显示后的左上角为原点，按宽高归一化，顺序为 `[左, 上, 宽, 高]`。各帧可重新定位同名选区。以下为示意清单，坐标和文件名需要按样片确定。

```json
{
  "kind": "rendered",
  "processing": "unknown",
  "regions": {
    "gray": [0.31, 0.46, 0.03, 0.04],
    "skin": [0.62, 0.34, 0.02, 0.02]
  },
  "frames": [
    {"path": "frame-12.tif", "ev": -1},
    {"path": "frame-13.tif", "ev": 0},
    {"path": "frame-14.tif", "ev": 1, "regions": {"skin": [0.61, 0.35, 0.02, 0.02]}}
  ]
}
```

- **曝光记录**　正值表示片面受光增加。也可全组改用 `seconds` 和 `aperture`，按 `log₂(t/N²)` 相对第一帧换算，假设场景照度、透光率与滤镜不变。不能用扫描器写入的 EXIF 代替拍摄记录。
- **已反相的照片或扫描件**　`rendered` 输出像素均值、标准差和两端的像素占比。已知最终编码时可显式指定 `output_space` 为 `sRGB` 或 `Display P3`，解码后在线性光中平均并报告 D65 Lab。工具记录文件色彩标签，不自动应用任意 ICC。未知配置不要指定色彩空间。
- **负像**　仅能确认负像时使用 `negative`，记录码值。确认固定处理、线性信号及黑电平后才使用 `linear-negative`。同帧增加同卷未曝光的已冲洗 `base` 区域，并提供遮光黑场 `dark` 区域或清单顶层的 `dark_rgb` 三通道归一化读数。先对各区求均值，再按 `−log₁₀[(样本 − 暗)/(片基 − 暗)]` 计算扫描器相对密度。样本或片基触及量程边界、扣黑后无有效信号的通道保留为 `null`。它仅对应相应扫描器通道，不具备 Status M 或绝对光谱密度的含义。
- **比较范围**　`processing` 缺省为 `unknown`。`auto` 和 `unknown` 只列逐帧读数。确认同组没有逐帧自动调色、反相、独立曝光或白平衡变化后，使用 `fixed` 才会计算相邻档的变化率。保留每张的原始档位和读数。排序后与组内第一个档位相差不超过 10⁻⁹ EV 的记录视为同档，再按通道平均有效读数。这样可避免将对数运算的舍入误差用作斜率的分母。不同处理、光源或场景分组报告，不能混合拟合。已知反相曲线、扫描器响应或配对数码原片可进一步约束输出变换。

```sh
python3 script/measure_film_scans.py /path/to/bracket.json build/scan-readings.json
python3 script/test_film_reference.py
```

报告保留帧序号和选区，不包含原始照片或路径。命令使用独立的新目录或新报告路径，防止覆盖先前的结果。小型测试只使用临时合成图。不会读相册，也不会在 App 构建或启动时执行。
