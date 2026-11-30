# 固定机位HEIF深度遮挡

2026-11-25在Apple M5、macOS 26.5.2、Swift 6.3.3上运行的独立命令行试验。ImageIO写入含辅助图的HEIC并回读主照片与辅助字典。原RGB和`AVDepthData`使用同一个EXIF方向。辅助图转成Float32深度，在固定照片坐标里和虚拟物体逐像素比较。[Apple辅助图生成说明](https://developer.apple.com/documentation/avfoundation/creating-auxiliary-depth-data-manually) · [Apple深度定向接口](https://developer.apple.com/documentation/avfoundation/avdepthdata/applyingexiforientation(_:))

## 复跑

从仓库根目录运行。生成的HEIC、PNG和可执行文件都在系统临时目录。使用可访问系统HEIF编解码服务的本机终端，运行过程不创建窗口。

```sh
depth_run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-depth.XXXXXXXX")"
swiftc -swift-version 6 -warnings-as-errors -module-cache-path "$depth_run/modules" \
  Sources/BalloonBox/{FixedCameraPhoto,PhotoCaptureMetadata,PhotoCameraExif,PhotoCompositionMetadata,LinearPhotoImage,PhotoProjection,PhotoMaterial,PhotoLighting}.swift \
  Experiments/FixedCameraDepth/main.swift -o "$depth_run/fixed-camera-depth"
"$depth_run/fixed-camera-depth" "$depth_run/outputs"
```

## 结果

- 深度HEIC使用EXIF 6，视差HEIC使用包含镜像的EXIF 7。两组回读并定向后，主照片是128×192，辅助图是64×96。非对称色标、近远区域和对应深度通过验证。深度样例回读1.000000和4.000000，视差样例转深度后回读0.999996和3.999985。
- 深度为2的橙色物体在红色近区被遮挡，在蓝色远区可见。深度为0.5的绿色物体在两个区域都可见，在重叠处居前。无辅助图的HEIC走普通背景路径，仍能按虚拟物体自身深度处理重叠。
- 输出`depth-occlusion.png`的SHA-256为`70580d835c2ced3bd96c5b19bf6c92b49ce3745eb6f06e6565b6f82e063391e0`，`disparity-occlusion.png`为`a99a3325160e84fcd0df46548e8b562cfb1af3807c3d787cb6e8bb4a1c21129d`。受管沙盒内编解码调用失败，本机终端权限的离屏执行通过。三种合成图重跑后逐字节一致。

## 应用接入

应用的「摄影」菜单可导入普通照片和含辅助深度的HEIF。应用和实验共用照片读取及深度合成代码。CPU投影使用当前场景的Heart P3网格、球体、方块和静态USDZ网格，按导入时的机位及原图画幅求每像素线性深度。相对图先作为平面背景，选一个具有有效深度的参考点并输入相机深度后，才用该比例进行照片遮挡。无效深度像素按普通背景处理。

构建签名应用后，用上面生成的夹具复跑应用的实际导入、投影和合成。

```sh
app="/path/to/BalloonBox.app"
"$app/Contents/MacOS/BalloonBox" --offscreen-photo-check "$depth_run/outputs" "$depth_run/app-output"
```

Apple M5本机的锁屏复跑输出`flat-photo.png`、`depth-photo.png`和`disparity-photo.png`。普通PNG和普通HEIF各有6,193个像素显示实际气球投影。EXIF 6深度图挡住4,635个近区投影像素，保留1,558个远区像素。EXIF 7视差图对应1,558和4,635个像素。检查同时覆盖机位锁定、无效比例、导入失败保留原背景及移除操作。这些计数只适用于本组夹具。

这组夹具回读的`AVDepthData`均为相对精度。应用采用单比例对齐。首轮预览使用RGBA8和不透明几何表面。现行宽色域浮点流程见[iPhone HDR摄影](#iphone-hdr摄影)。

## 同画幅编辑预览

「编辑预览质量」提供标准、均衡和流畅。轻量摄影三档使用同一画幅、实际投影和深度遮挡。标准保留完整景深，均衡分别柔化前景和背景，流畅省略景深以便看清构图。写实编辑三档采用每像素四、二、一次采样，保留实际光路。档位可撤回并随项目保存。保存照片使用点击时锁定的构图、姿态和深度，再以该摄影模式的完整光学和采样出图。

D84实拍V5项目的三档均为720×960，691,200个可见深度值和六个摆姿控点一致。签名Release同场四次中位时间为476、356和309毫秒，状态撤回与重做分别为0.172和0.145毫秒，单独计时。从流畅档锁定后继续改场景，导出的PNG与10位PQ HDR HEIC及辅助视差均与锁定构图的标准档一致。写实摄影棚的流畅档仍有实际投影阴影，并可生成标准完整画面。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-preview-quality-check "$d84_project" "$run/preview-quality"
```

复跑需要含D84实拍、修正深度、Twist人物和VRMA动作的V5项目及可访问的原资产。`preview-quality.json`分别记录工作区恢复、各档出图和诊断读回的测值。

### 均衡预览的光圈形状和焦外旋转

轻量摄影的均衡档在使用多边形光圈或焦外旋转时，从标准档的二维光圈取样。小光斑逐行取样，大光斑按行带取样，保留原画幅、近远景分别累积和前景遮挡。圆形光圈在旋转归零时沿用原均衡档的两遍模糊。

固定机位导入D84的`IMG_1277.HEIC`，用`ContactRod_4mm.usdz`的端面在0.50米处做亮点，分别放在画面中央和画面右侧，保持78毫米、f/1.2和1.60米焦点。216×288离屏帧中，中心由圆形切到三叶后出现三角轮廓，旋转60°后尖端转向另一侧。圆形光圈在中央的+45°和-45°光斑一致，同一亮点移至右侧后，两个角度形成向相反方向倾斜的光斑。各设置的可见深度逐样点一致。切到1.10米焦点，仅让背景虚化，组合三叶旋转、柔边、口径蚀和二线性仍完整保留17,222个清晰前景像素。标准档HEIC回读保留HDR亮度和62,208个可见深度样点。

## iPhone 15实拍照片

使用作者公开的D84中`D84_iPhone_15/IMG_1277.HEIC`，文件为399,772字节，SHA-256为`fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef`。作者发布前已移除GPS字段。媒体项53是主图49的视差，媒体项54提供视差标定，媒体项51是单独的HDR增益图。[作者数据说明](https://github.com/dvazquezpadin/apple-sdnp#image-dataset) · [D84下载](https://drive.google.com/file/d/1Cl88pPRD9AFHJroI4n-NiQhILKXuk844/view) · [媒体项复核](https://drive.google.com/file/d/1J6yuNWbl44aCmS5EzXQl6MBQYdglzR2g/view)

在能访问系统HEIF解码服务的本机进程中，ImageIO和AVDepthData直接读出3024×4032原画幅、EXIF 1与576×768的相对视差。原相机内参参考尺寸4032×3024，照片和辅助图已经采用竖幅坐标。遇到这种宽高互换的内参，应用交换焦距轴再做归一化。照片当前方向未提供从标定坐标转到竖幅的旋转方向，投影主点取画幅中心。两种摄影共用同一套内参和相对深度比例。[Apple相机内参参考尺寸](https://developer.apple.com/documentation/avfoundation/avcameracalibrationdata/intrinsicmatrixreferencedimensions)

构建签名应用后，在能访问系统解码服务的本机终端复跑。只需传入与上述SHA-256一致的HEIC和临时输出目录。命令不创建窗口。

```sh
app="/path/to/BalloonBox.app"
photo="/path/to/D84_iPhone_15/IMG_1277.HEIC"
real_photo_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-iPhone-depth.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-real-photo-depth-check "$photo" "$real_photo_run"
```

2026-11-26锁屏时，用签名应用在432×576的完整画幅复跑。将照片里蓝色魔方面的`(0.40, 0.72)`指定为1个场景米，虚拟方块前后面位于1.20至1.36个场景米。轻量预览与写实静帧各核对1,435处被魔方遮挡的像素和1,225处仍覆盖灰墙的方块像素。工作区相机转动和缩放后，两种摄影分别逐字节保留原固定机位画面。参考距离用于试验摆位，样本精度为相对深度。

核对前后原HEIC的SHA-256一致。两种对齐帧的PNG SHA-256均为`c01e9a4785e0cb8d132b65b3fe36eefaf1a5a72e5fdb39399afbb4bf60b0a552`。普通HEIC、EXIF 6深度和EXIF 7镜像视差的原有合成对照逐字节一致，签名应用的照片导入与PNG导出回归通过。

### 前景与背景选点

从「摄影」的「导入照片背景…」打开有读取权限的D84 HEIC原文件。已有整项目时，直接打开项目并保持原文件可读。选点的位置从照片左上角起算。

- 前景选魔方的蓝色面内部，约为画面宽度的40%、高度的72%。如果虚拟物体盖住这一点，可先在3D视口移开它，完成对齐后再移回。
- 背景看魔方上方的灰墙，约为画面宽度的40%、高度的50%。把蓝面指定为1个场景米时，这处灰墙约为1.54个场景米。将虚拟方块布置在两者之间，投影跨过魔方上缘，就能同时观察近处魔方遮挡和远处灰墙前保留的方块。1米是摆位用的参考值。

[同一实拍整项目的重开验收](../../Docs/Scene-Document.md#实拍heic整项目)

## 保存摄影PNG

摄影界面显示当前完成帧的像素尺寸，并按模式提供保存按钮。点击时锁定完整合成图，随后用macOS保存面板选文件路径。轻量预览保存实际预览尺寸，写实静帧保存定向后的原画幅。选择「SDR PNG」时，从所选帧生成SDR副本，由ImageIO编码并嵌入sRGB色彩描述。

用本页生成的`depth.heic`执行同一签名应用，输出只写入临时目录。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-photo-export-check "$depth_run/outputs/depth.heic" "$depth_run/export-output"
```

2026-11-26无窗口实测生成四张可回读PNG。默认摄影棚的轻量预览与写实静帧均为960×640。深度夹具的输入方向为EXIF 6，写实PNG保留定向后的128×192，轻量检查指定96像素长边并得到64×96。四张重读图的RGBA像素和ICC色彩描述数据与点击保存时所用的帧逐项一致。对齐后的轻量帧保留1,157个近区遮挡与408个可见像素。验收在保存前移动气球并切回轻量模式，导出仍匹配先前捕获的帧。尺寸、证据和SHA-256记录在`photo-export.json`。

### D84 多物体 PSD 独立回读

原始导出是 `/tmp/bb-d84-object-exports.bOOhuRgy/export/merged-tight.psd`，1332×1405、每通道 32 位 RGB+A，SHA-256 为 `47e73b02f52f6dbbaec64a87f3215d75e0f6c815dcf768dcbbac7816a4c559f8`。本机已有的 pytoshop 1.2.1 用自身图层解码器读取原文件的 `Lr32`，确认 Sphere 和 Box 各有独立的固有透明度和启用的用户蒙版。分别关闭蒙版后，252,614 和 655,729 个原先蒙版为零的像素在重组中改变。仅由两物体从透明画布重组，去除合并预览的白底后，最大预乘线性 RGB 差为 0.00012204，最大 alpha 差为 0.00024414。满幅灰度深度层默认隐藏，777,689 个被遮且合成为空的像素深度为零。

重建用隔离源 `a9db56127aee2f44a0bc58ee4b0caa1f237c0ece` 的生产 `WorkspaceObjectExport.write(to:)`。原离屏夹具入口为 `/tmp/bb-d84-object-exports.bOOhuRgy/Probe <空输出目录> <D84原HEIC>`，同目录的 `Probe.swift` 和 `replay.sh` 记录场景及编译输入。D84 原 HEIC SHA-256 为 `fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef`。实窗操作对应深度对齐后的 Box 与 Sphere 多选、合并一图、紧裁、PSD。

Photoshop 实开仍待验收。用同一文件检查 32 位文档的正常透明合成，Shift 点按一个对象的蒙版缩略图观察被挡部分，再单独显示深度层。

## iPhone HDR摄影

轻量预览和写实静帧从同一份摄影主画面计算。导入时，Core Image按主图索引请求展开HDR增益并应用EXIF方向，再转为扩展线性Display P3。像素缓存使用每通道16位浮点，光照和透明合成在线性空间计算。照片的辅助深度或视差由ImageIO定位，再经AVDepthData解码和定向。[Apple的HDR读写示例](https://developer.apple.com/documentation/uikit/supporting-hdr-images-in-your-app) · [原片来源与指纹](#iphone-15实拍照片)

「HDR渲染」默认开启。在摄影画面关闭HDR时，以Display P3显示SDR映射，切换时沿用当前合成帧。照片估光与手调主光使用同一份宽色域数据。关闭后也可编辑，保存和重开恢复原片、深度对齐、开关以及已应用的灯光设置。未记录HDR字段的旧场景使用开启状态。

导出时固定点击时的帧。「HDR HEIC」从合成后的浮点主画面生成10位BT.2100 PQ文件；「SDR PNG」从同一帧生成8位sRGB副本；「HDR PNG（16 位 PQ）」保存采用 BT.2100 PQ 的颜色。两种 PNG 共享快速、均衡和最小文件三档无损压缩。HDR PNG 需在支持该格式的查看器中打开。本机 ImageIO 已读回其高光；iPhone 照片的导入和呈现待验。原HEIC的增益图随源文件保留。选择源文件或其别名作为输出位置时，应用会提示另选文件名。[Apple关于编辑后HDR与增益图的说明](https://developer.apple.com/videos/play/wwdc2024/10177/)

用上节D84的原始iPhone 15 HEIC，在可访问系统影像服务的签名应用中复跑。第一个进程校验两种摄影、编辑、存档和重开。第二个进程以原画幅写出重开后的写实静帧，第三个进程独立解码该文件。

```sh
exe="/path/to/BalloonBox.app/Contents/MacOS/BalloonBox"
photo="/path/to/IMG_1277.HEIC"
run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-iphone-hdr.XXXXXXXX")"
"$exe" --offscreen-photo-hdr-check "$photo" "$run"
"$exe" --offscreen-photo-hdr-full "$run/hdr-off.balloonbox.json" "$run/full.heic"
"$exe" --offscreen-photo-hdr-read "$run/full.heic"
```

2026-11-26的Apple Silicon Mac签名离屏实测使用同一张399,772字节原片。旧路径在请求主图时取到增益图照片的默认SDR表示；预览合成、写实背景和估光缩图随后分别使用8位sRGB画布。现行两个摄影入口都直接读取展开后的照片。

| 实测项目 | 结果 |
| --- | --- |
| 原片和深度 | 原片指纹在导入、编辑、存档和导出后均为`fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef`。保留3024×4032颜色画幅及576×768相对视差。在216×288的无虚拟物体摄影帧中，独立测得3,863个像素的线性sRGB通道低于-0.003。 |
| 底照和虚拟高光 | 在HDR关闭时把同场方块的主光色调调为Display P3红，主光相对强度设为16。216×288写实帧中，与空帧完全相同的原照片区域最高亮度为SDR白的1.140倍；中心光线和相邻光线均命中方块的内部像素达到1.364倍。关闭HDR导出后，系统解码仍在同一照片位置(108,182)测到1.137倍，在方块位置(62,109)的轻量预览和写实静帧分别测到1.353和1.334倍。 |
| 切换与存档 | 两种摄影的HDR主画面在开和关时逐像素一致。关着保存后重开，宽色域灯色、主光强度、透明膜投影设置、相对深度对齐和SDR显示选择恢复。再次开启，两种模式均逐像素复现。删去测试存档中的HDR字段重开时默认开启。 |
| 文件交付 | 在关闭状态重开的同一场景生成3024×4032写实静帧。把全画幅缩至432×576计量，HDR主画面峰值为1.771，SDR呈现为0.953。另一进程用ImageIO解码10位HDR HEIC，峰值为1.765，248,832个采样中有15,588个像素的线性sRGB通道低于-0.003。 |
| 遮挡与SDR导出 | 原有432×576实拍遮挡检查中，两种模式各保留1,435处魔方的前景遮挡、1,225处灰墙前的虚拟方块。摄影棚和带深度背景的四张显式SDR PNG，经系统解码后均与相应的sRGB派生图逐像素一致。 |

这里的亮度是相对于SDR白的线性亮度Y。文件独立回读、桌面实际EDR显示和iPhone「照片」实机显示分别验收。3D布置视口沿用RealityKit的系统呈现，照片的HDR/SDR预览由SwiftUI的图像动态范围设置控制。

## 单文件HDR与深度

已经按参考点对齐的照片导出为 HEIC 或 JPEG 后，成片同时保存可见深度的场景尺度和原有相对精度。回导时，画幅与辅助图仍匹配即可沿用对齐，继续布置虚拟物体或换尺寸再导出。还可以另选参考点重新对齐。尚未对齐的相对深度照片仍需要参考点。

在保存菜单选择「HDR HEIC（含深度）」，即可将该帧的10位BT.2100 PQ画面和最终可见表面的视差保存到同一张HEIC。预览和写实静帧沿用当前画幅及方向。写实模式使用颜色渲染的四个采样，取最靠近相机的实际可见表面；透明膜的前界面和有覆盖的半透明层参与，镂空处保留后方深度。纯3D摄影棚也可手调主光及补光。[Apple原生辅助深度格式](https://developer.apple.com/documentation/avfoundation/creating-auxiliary-depth-data-manually)

实拍相对视差与场景物体同框时，先在已知距离的照片位置对齐，再导出合成深度。相机视差按该比例换算为场景米，文件仍标记相对精度。未对齐的纯照片可保留相对视差；未对齐且存在可见虚拟前景时，菜单显示「仅颜色」并提示对齐。纯3D构图按场景距离导出，有效前景外没有深度的区域以零视差表示。HEIC的视差压缩可影响孤立缺口和边缘上的个别像素。

### 背景照片的EXIF

原生保存面板中的「携带背景照片的拍摄信息（EXIF）」首次默认开启，切换后记入应用偏好。原片已有的相机、镜头、拍摄时间及其时区、曝光参数和GPS等拍摄信息可随HEIC和PNG导出。图像尺寸、方向及色彩描述由新成品生成，原图的缩略图和对焦区域不复制。关闭EXIF时，合成HEIC继续携带HDR和已生成的视差。纯3D构图没有相机原拍摄信息。

在有本机影像服务的终端使用签名应用复跑，D84原件见本页[iPhone 15实拍照片](#iphone-15实拍照片)。以下两个深度检查在不同进程中写入和解码。EXIF的三个进程复用测试目录专用的偏好设置。

```sh
exe="/path/to/BalloonBox.app/Contents/MacOS/BalloonBox"
photo="/path/to/IMG_1277.HEIC"
run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-hdr-depth-exif.XXXXXXXX")"
"$exe" --offscreen-depth-export-write "$photo" "$run/depth"
"$exe" --offscreen-depth-export-read "$photo" "$run/depth"
for phase in first off on; do
  "$exe" --offscreen-photo-exif-check "$phase" "$photo" "$run/exif"
done
```

### 实拍与纯3D回读结果

2026-11-26，签名Release以相同机位生成六张HEIC，再由另一进程从每个文件独立读取PQ主图和AVDepthData。实拍以魔方面的已知参考点设为1个场景米。下表中亮度Y以SDR白为1。

| 构图 | 文件级实测 |
| --- | --- |
| 实拍原片加方块 | 432×576写实帧中，魔方1.0005米，新增方块1.2012米，原墙1.5081米。方块占第101至238列，左右边界相对该机位的几何预测均差0像素，照片高光Y为1.531。216×288轻量帧的边界同样差0像素。 |
| 纯3D双物体 | 两个不同角度的前后方块使用摄影棚手调灯光。420×280写实帧核对105条解析交点，最大差9.56毫米，水平采样线上的前后轮廓误差均为0像素，181条空处射线对应原生零视差。虚拟面Y为2.708。240×160轻量帧的60个交点最大差7.36毫米。 |
| 旋转和镜像 | EXIF6深度及EXIF7镜像视差经定向后分别输出128×192正向主图及同尺寸视差；两份成品共12个非中心颜色与深度采样通过。黄色近处标志分别位于(103,32)和(103,159)，白板在两处均约0.5米。 |
| EXIF跨进程 | 初次开启、重启关闭、再次重启开启。两种格式仅在开启时读回Apple、iPhone 15、拍摄日期及+01:00时区、镜头、ISO40和1/50秒。三份HEIC的216×288视差逐像素相同，高光Y均为1.139。带GPS的方向6夹具按开关保留或移除定位，纯3D未写相机拍摄字段。 |

锁屏验收样片将Heart P3气球放在D84原片上半幅：固定机位对准(0,1,0)，距离3米，气球中心(0.018,1.125,2.08)，尺寸(0.205,0.265,0.15)米，旋转(4,8,-9)度。关着HDR预览输出3024×4032单份HEIC后，独立进程读回10位PQ彩色画面与同尺寸视差。画幅归一化位置(0.52,0.29)读到气球0.869米，原片同处是1.603米；下方魔方仍为1.0005米。按432×576采样，高光Y为1.765。样片SHA-256为`faa3305d894da2917377ba97049c5dbd9637fb19e9b0220bdbcb2c811983fd22`。

在iPhone「墙纸」中选择该HEIC，可实测系统是否提供「景深效果」，以及气球是否遮住部分时间。此项保留为真机验收。[Apple锁定屏幕指南](https://support.apple.com/zh-cn/guide/iphone/iph4d0e6c351/26/ios/26)

### 仅辅助深度不同的锁屏对照

签名应用离屏渲染一次1080×1920纯3D画面。近处方块跨过画幅上半部，后方平面覆盖全幅。两张HEIC使用同一HDR主图和同一导出路径，均为正向、10位Rec. 2100 PQ，带全尺寸绝对视差。`A-native-depth.heic`保留可见表面的原生深度，`B-far-depth.heic`把近处方块的辅助深度改为后方平面的值。两张都由内置几何生成，无实拍输入或拍摄EXIF。

```sh
app="/path/to/BalloonBox.app"
out="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-depth-only.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-depth-only-write "$out"
"$app/Contents/MacOS/BalloonBox" --offscreen-depth-only-read "$out"
```

第二条命令用ImageIO和AVFoundation从文件独立回读，将主图像素和视差对比写入`depth-only-control.json`。签名应用核对2,073,600个主图像素，全部一致，共用前景亮度Y为3.631（SDR白为1）。另按HEIC文件结构核对，主图的12个HEVC图块、色彩和高光属性及其余非深度项目均逐字节一致，改动位于辅助视差及其关联元数据。

| 回读位置或范围 | A原生深度 | B后移深度 |
| --- | --- | --- |
| 前景采样(0.60, 0.32) | 1.4504场景米 | 2.5006场景米 |
| 背景采样(0.30, 0.25) | 2.5006场景米 | 2.5006场景米 |

源视差的改动覆盖方块的280,376个像素。系统压缩使轮廓外另有1,524个回读样点微变，均在轮廓3像素内，最大差1.37场景厘米。真机验收时用两份原始HEIC，在同一台iPhone保留相同的墙纸裁切、时钟样式和位置，核对「景深效果」开关及方块与时间的叠放关系。

## 导入网格

摄影首次使用导入对象时，读取RealityKit原生网格的顶点与三角索引，把节点和实例变换合成到编辑中心。后续刷新沿用缓存的局部网格以及当前物体的移动和旋转。颜色采用可读取的材质基础色，三角面使用不透明预览着色。缺少可读三角面的部件在预览中标记，场景中其他对象仍可合成。[Apple模型与网格接口](https://developer.apple.com/documentation/realitykit/scene-content-models-and-meshes)

同一个签名应用检查可附加实际USDZ。`ContactPads.usdz`的生成方法见[工作区README](../../README.md)，Round P的来源与校验见[静态USDZ回执](../../Docs/Round-P-Static-USDZ.md)。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-photo-check "$depth_run/outputs" "$depth_run/imported-output" \
  "/path/to/Round_P_Open_Static.usdz" "/path/to/ContactPads.usdz"
```

锁屏的Apple M5上实测，Round P为1个部件、279,112个三角面，深度夹具遮挡40个投影像素并保留18个。双平台为2个部件、24个三角面，遮挡488个并保留768个，平台间隙仍显示照片。两件的局部米制包围盒与原生导入一致，移动旋转后更新了照片投影。三张原有照片输出逐字节一致。像素计数为这组测试机位的实测值。

## 透明膜测试材质

「写实静帧」沿用导入照片时的相机、内参、定向后的原图画幅和当前场景网格。每个像素采样四条光线，用双精度对实际三角面求交。相机光线首先受已对齐的照片深度遮挡。在显式选中的USDZ上，几何面朝向决定材料进出，插值后的源法线用于界面光路。非偏振Fresnel方程把能量分给反射和透射，两个方向继续对同场三角面求最近交点，并在线性sRGB合成贡献。全内反射沿反射方向传递全部能量。落空和低贡献截断的分支沿用相机原像素；照片的离轴环境仍待重建。[介电界面的Fresnel方程](https://www.pbr-book.org/4ed/Reflection_Models/Specular_Reflection_and_Transmission)

Round P的USDZ带实际内外壁，嘴缘连接两层网格并保留开口。透明膜参考对这一几何使用试验折射率1.5，覆盖镜面反射、折射、近物和前景遮挡。带表层着色和膜内吸收的选项见下方「Round P柔亮粉色」。

构建签名应用后，在有本机Metal访问的终端执行。无窗口入口使用产品的模型导入、摄影开关和静帧渲染。输出五个近物位置的有膜／无膜PNG、仅膜对照和光路JSON。原件来源与哈希见[Round P静态USDZ回执](../../Docs/Round-P-Static-USDZ.md)。

```sh
app="/path/to/BalloonBox.app"
model="/path/to/Round_P_Open_Static.usdz"
optical_run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-optical.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-transmission-check "$model" "$optical_run"
```

锁屏的Apple M5上，签名应用在固定201×201画幅内读取了279,112个三角面。近物在膜后时，748条像素中心光线经过四个界面到达方块，命中点与直射对照的最大差为0.388毫米。近物移到腔内时，1,175条光线经过两个界面命中。其中41个输出像素在直射对照中没有命中。近物完全移到膜前时，2,016条中心光线直接命中，前景颜色与无膜对照逐像素相同。两次穿过壁面的位置也输出在JSON中。

同一签名应用复跑普通照片、深度HEIF和视差HEIF的轻量预览，三张输出与此前逐字节相同。Round P和双平台的导入网格遮挡检查同时通过。

### 同场景Fresnel反射

沿用原光线场景追踪两条路径，使反射实际命中同场道具，并可由更近的道具挡住。单独增加环境高光能表现亮度变化，场景分支还能验证几何遮挡。现有光线场景可复用已导入的三角面、机位和照片深度。

下面的无窗口检查使用哈希匹配的Round P，输出161×161的无反射道具、含反射道具和反射被挡三张PNG，以及`round-p-reflection.json`。红色道具和遮挡方块均位于相机平面后方，蓝色板位于膜后。检查逐条比较膜后透射命中、首个界面的反射命中、反射权重和输出颜色，并记录两种入射角与全内反射。可用`bash Scripts/build_app.sh --configuration release`构建优化签名应用复跑。

```sh
reflection_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-Fresnel.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-reflection-check "$model" "$reflection_run"
```

2026-11-26在Apple M5锁屏实测，279,112个源三角面全部进入渲染。红色道具的直接命中为0。133条首次反射命中道具且原透射仍穿过四个膜界面命中蓝板，122个对应像素变暖。加入更近的遮挡方块后，12条首次反射改为命中方块。代表像素RGB由`[88,107,143]`变为`[100,105,143]`，首次反射权重约4.00%。实测入射角约0.41°与88.78°的反射率分别为4.00%和88.43%。这些数值仅对应本次机位和试验折射率。

同一优化签名应用通过原有五组折射与前景遮挡检查。膜后方块仍有748条透射命中，腔内方块有1,175条。开关估光时，10,502条中心光路证据一致，其中311条有全内反射。普通照片、深度和视差的轻量预览复跑结果与反射接入前逐字节一致。

### Round P柔亮粉色

历史Round P v13固定棚回放的拼板对比了原封、降低粗糙度、增加透射分量和两者一起改变。原封和仅降粗糙度仍保有亮粉表层，后方条纹很弱。两者同改得到更明显的条纹和深红玻璃观感。原封图用来参照该资产的粉色和高光观感。[历史外观参考与冷回放](https://drive.google.com/file/d/1m7RHYZuZ8F64pHtk7437udR_vSue4UFo/view)

当前写实静帧分开计算界面的Fresnel反射、受光的粉色表层贡献，以及穿过实际内外壁的透射。表层从未反射能量中分配权重，剩余能量穿入膜壁，按每段实际膜内距离逐通道衰减。各项在线性sRGB合成。首个反射方向优先查询同场物体，落空时可收到摄影棚的柔光。启用照片估光后，柔光使用估计或手动调整的主光方向和色调。[有限路径的Beer-Lambert衰减](https://www.pbr-book.org/4ed/Volume_Scattering/Transmittance)

带着色表层的方案保留原图的粉色倾向和真实场景光路。单独模糊透明膜只会改变透射清晰度。完整随机散射涉及额外的材质参数和采样预算，留作后续实现。当前参数用于参照摄影外观，实物光学标定、粗糙透射和多次散射另行验证。

用优化签名应用在同一机位对比透明膜和粉色材质。道具、背景和结果写入系统临时目录。

```sh
pink_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-RoundPink.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-round-p-pink-check "$model" "$pink_run"
```

2026-11-26签名应用无窗口输出213×213的同景静帧。查看`round-p-pink-beauty.png`可见亮粉球身和柔和高光，后方条纹主要在轮廓外可见。`round-p-clear-beauty.png`是同机位、同道具的透明膜参照。两个材质下有1,537条中心光线经同样四个膜界面命中同一后方道具。代表光线在两段膜内共走0.721毫米，三个通道的衰减均与按该距离独立计算一致。

画外白色反射板没有直接命中。两种材质有72条中心光线共用同一首次反射交点，移除该反射板使粉色静帧中69个对应像素变化。把条纹件移到膜前再渲染，2,485个内部像素在两个材质中逐点相同。切换材质后轻量预览逐字节一致。`round-p-pink-check.json`保留光路、计数及代表像素。最终签名构建中，原透明膜反射三张图和光路记录、普通照片／深度／视差三张轻量预览均与此前输出逐字节一致。

## 照片估光

两种摄影模式都可选择使用导入照片的光照初估，默认关闭。应用分析已定向照片的小幅副本，在线性sRGB中选一个连续主亮区，从亮区估主光色调，从全图综合色估柔和补光。主亮区位置用固定机位映射为相对方向。单张照片只提供画面线索，绝对亮度、光源深度和完整环境分布仍需独立标定。未找到明显亮区时保留原着色。

估光直接读取扩展线性照片。全图亮度百分位提供基础上界，相邻样点共同高于参考白时可抬高上界，让小面积HDR亮区参与主光位置、色调和相对强度的估计。HDR显示开关作用于呈现。离屏检查包含一块占画面0.5%的暖色HDR亮区及单个亮点对照。

用D84 iPhone原片和原版Round P验证真实照片估光。此入口对比同一机位下启用估光前后的遮挡、透射光路和SDR像素，再切到SDR并恢复HDR。输出两张SDR构图对照和`hdr-lighting.json`数据。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-photo-lighting-hdr-check "$d84" "$roundP" "$light_run"
```

2026-11-26，基于`316f6ff`的独立签名应用通过小面积暖光和孤立亮点对照。D84原片与原版Round P在固定机位下生成120×160画面。启用估光后，551个可见透膜道具像素均有至少一个8位色彩通道变化8级以上，采样的透射界面、透射量、构图和可见深度逐值一致。避开轮廓后，10,768个背景像素在线性母版中逐值一致。关闭HDR显示再开启，完整HDR母版和可见深度逐值一致，线性亮度峰值保持1.10237，原片SHA-256一致。该照片这次选出的主亮区相对强度为1。

「照片估光」可编辑主亮区的位置、主光相对强度、主光和补光色调及补光配比。需要提亮背光面时，调「补光强度倍率」再点「应用」，现有主光方向和强度保持原设置。倍率为 1 时沿用当前配比中的补光，0 时关闭补光。项目会保存已应用的倍率，「还原初估」同时恢复为 1。关闭估光会恢复默认着色，照片仍按原画面与配准深度合成。

构建签名应用后执行下列命令。`depth.heic`用本页开头的深度夹具生成，可省略以只运行四组平面照片对照。PNG与JSON仅写入系统临时目录。

```sh
app="/path/to/BalloonBox.app"
light_run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-lighting.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-photo-lighting-check "$light_run" "$depth_run/outputs/depth.heic"
```

2026-11-26，签名应用在锁屏时通过四组固定机位对照。使用同一球体，6,445条中心光线的交点、对象和投影一致。在球体两侧各取735个像素，暖亮区由左移右时，左减右的8位图像亮度均值差从+18.56变为-18.56，冷亮区对应+19.71和-19.71。暖／冷渲染的红蓝比分别为0.510和0.323。保留同一张暖左照片，仅手动移动主光也会反转受光侧，背景检查点与原图一致。关闭和还原初估均恢复各自的逐字节对照。

对齐深度后，HEIF遮挡4,576个球体像素，保留4,576个可见命中。Round P同一帧开关估光后，10,502条光路记录一致，其中309条包含全内反射。膜后物体的色值随估光变化。同一签名应用的三张轻量预览与先前逐字节一致。

### 用地面投影校正主光

在写实静帧先注册「局部接收面」，开启「使用照片估光」，再点「按地面投影校正主光」。在原照片的接收面内，依次点选物体的接触点和同一物体的地面影点，核对连线后应用。两个点使用原固定机位投到同一水平面，主光的水平方向取影子延伸方向的反向。已应用的仰角、主光与补光色调、补光比例及圆盘尺寸沿用原设置。选点需对应用户确认的同一地面和同一物体的落影。

「清除地面校正」或手动修改「主亮区左右」并应用，可回到原估光与手调方向。「还原初估」一并清空投影校正。项目通过原照片的指纹保存和恢复校正方向，旧项目继续使用原有估光逻辑。

用[原始双图与说明](https://drive.google.com/file/d/1j5z0Xp_Rge3LpAOuB78n0Zm9WceDhMKT/view)中的两张JPEG复跑。两张图的标注分别从可见柱脚与柱影选取，应用使用照片点位和已确认的水平面。生成图与`ground-key-report.json`写入临时目录。

2026-11-26主线`359dce5`的签名应用加载两张512×384同机位室内合成JPEG。夹具只镜像画外主灯，柱影随之反向。BalloonBox初估的亮区横坐标分别是0.219和0.826，已分出左右。虚拟方块的接触点固定在215.0像素，依据原图点位校正后，虚拟阴影中心分别落在281.1和145.8像素。两次均保留手调仰角和颜色，原JPEG指纹一致。清除校正后逐像素恢复手调结果。主线输出的四张对照PNG及回执和隔离版逐字节一致。隔离签名版也核对过10张既有硬影与HEIF对照。

```sh
ground_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-GroundLight.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-photo-ground-light-check "$photo_pair_dir" "$ground_run"
```

### 主光投影

开启估光后，写实静帧从实际命中的虚拟接收面向主光方向查询同场三角面。估计和手调使用同一个方向入口。被挡时只扣掉直射主光，补光保留。复用已有的摄影几何查询，可让投影与原场景的位置、旋转及深度合成对齐。默认方向光沿平行方向照射，有限面积光见下文。[方向光的可见性查询](https://www.pbr-book.org/4ed/Light_Sources/Distant_Lights)

此处验证相机直接看到的普通不透明虚拟表面，裁切材质按文件覆盖判断。照片局部接收面和透明膜透光阴影见下文。普通半透明材质的光衰减、MToon受影及经膜反射或透射后的阴影另行验证。

2026-11-26签名应用无窗口复跑同一虚拟挡块与接收面。161×161画幅中，主光从左换到右后，投影中心从横坐标约99移动到61。左右亮区的照片初估、保留左光照片后手动向右移光，三次均记录到130条被挡的接收面光线。每次有2,903个无影接收面内部像素与无遮挡对照一致。左光阴影内有68个内部像素与只开补光的对照逐点相同，保留非零颜色。

用同一场景打开并对齐HEIF深度后，照片遮住1,320个原可见虚拟像素，相应位置逐点返回原照片颜色。仍有92条可见接收面光线记录到主光遮挡。原球体估光及深度对照图与改动前签名版本逐字节一致。`photo-shadows.json`保留对照读数。

```sh
shadow_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-KeyShadow.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-photo-shadow-check "$shadow_run" "$depth_run/outputs/depth.heic"
```

### 照片局部接收面

导入照片并开启写实静帧，在「局部接收面」框选已知的水平表面，输入它在工作区Y轴的高度（米），再点「应用」。选区和高度都由用户确认。可重复打开编辑或移除。重新导入照片会清空接收面。开启照片估光后，主光照到该面且被同场虚拟不透明几何挡住时，静帧按局部受光差额合成阴影。

矩形绑定照片的固定机位和画幅，高度在工作区坐标中确定水平面。对比模型在主光可达时的主光加补光和主光被遮时的补光，用它们的线性比值调制原照片像素，保留照片纹理。接收面单独设置，场景对象和原片独立保留。现有虚拟前景和已配准的照片深度沿用原有遮挡。接收面外和无挡光的区域保持原像素。当前实现处理相机直接看到的水平表面。[差分合成参考](https://www.pauldebevec.com/Research/IBL/debevec-siggraph98.pdf)

2026-11-26使用签名应用无窗口复跑。同一底图、机位、方块和接收面，仅把主光移到右侧，241×241画幅上的阴影中心从横坐标141.7移至98.3。两次各有89个投影中心采样，40,136个选区外像素和2,159个虚拟前景像素与无接收面对照逐点一致。移除接收面恢复默认输出，场景没有挡光物时逐点保留原片。原输入文件的SHA-256一致。

原有的128×192合成HEIF夹具使用固定机位和明确框选的水平面。对齐深度后，前景挡住104个未对齐时有阴影的像素，逐点保留原片颜色，较远区域仍有25个可见投影中心采样。原有投影验收的10张PNG与`dca707c`签名输出逐字节一致。`photo-receiver.json`记录读数，生成的PNG包含同底图移光及HEIF深度对齐前后对照。

```sh
receiver_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-PhotoReceiver.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-photo-receiver-check "$receiver_run" "$depth_run/outputs/depth.heic"
```

### 透明膜的直射阴影

为有实际内外壁的USDZ选择「透明膜测试材质」或「Round P柔亮粉色」。在写实静帧的「照片估光」开启「使用照片估光」，再开启「透明膜投下阴影」。该项初始关闭。开启后，相机直接看到的普通虚拟接收面和已注册的照片局部接收面会沿主光方向查询实际网格。普通不透明遮挡仍会截断主光，透明膜按各段的透射量衰减主光，补光保留。

直射查询沿固定方向对真实膜面求交，配对同一薄膜的进入与离开点。每段使用两个界面的Fresnel透射，粉色膜再按段长累计线性RGB吸收。膜内段长取自网格交点，空气间隙与未成对的交点保留原有透射。吸收参数和折射率沿用当前外观试验值。此处为平行主光的直线近似，折射聚光与面积光柔边留待进一步验证。相机侧沿用原有反射、折射和前景遮挡。[Fresnel](https://pbr-book.org/4ed/Reflection_Models/Specular_Reflection_and_Transmission) · [路径透射](https://pbr-book.org/4ed/Volume_Scattering/Transmittance)

2026-11-26签名应用以Round P的279,112个原三角面，在同一机位、照片和注册平面上比较无Round P、不透明、清膜与粉膜。两种膜各有3,821个有效阴影中心采样，清膜的主光透射均值约0.72，粉膜的线性RGB透射均值约为0.67、0.40、0.49。阴影内部同一像素`(164, 148)`的清膜、粉膜和不透明RGB分别为`115/109/103`、`114/101/98`和`87/83/79`。独立前景挡住52条原本穿过膜的相机光线，1,301个前景内部像素逐点一致。开关前后31,336条相机膜光路记录一致，关闭时43张原有回归PNG逐字节一致。`round-p-membrane-shadows.json`保存各组读数。

使用本页已校验的Round P原件复跑。签名应用将合成图和光路数据写到临时目录。

```sh
membrane_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-MembraneShadow.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-photo-membrane-shadow-check "$model" "$membrane_run"
```

### 主光面积与柔影

开启写实静帧和「使用照片估光」后，设置「主光直径」和「主光距离」，单位为米。圆形发光面位于相机对准点沿主光方向指定距离处，面向对准点。直径为0时沿用原方向光。「还原初估」或另行导入照片会恢复直径为0。项目将尺寸和距离随原照片的灯光配置保存，重开核对原片内容后恢复。[照片灯光存档](../../Docs/Scene-Document.md#恢复主光与局部接收面)

渲染分别向圆形发光面内的实际采样点查询有限光段。每条光段沿用原有不透明遮挡与选用的Fresnel透射和膜内吸收。线性RGB结果按距离和入射角加权，并以无遮挡的权重归一，保留原来的补光和无遮挡曝光。相机光路继续沿用同一份材质，照片只在已注册的接收面内合成受光差额。[面光源](https://pbr-book.org/4ed/Light_Sources/Area_Lights) · [圆面均匀采样](https://pbr-book.org/4ed/Sampling_Algorithms/Sampling_Multidimensional_Functions)

2026-11-26签名应用用原Round P的279,112个三角面，在固定机位与已注册的照片水平面上复验。发光面距对准点280毫米，直径从35增到85毫米，同一画幅的半影中心采样从1,556增至3,953。85毫米圆面在接触点旁和沿影向远40毫米的两条窄带上，10%至90%可见度过渡分别约0.6和18.8毫米。完整远侧半影距离接收区边缘至少约7像素。以同源正式GLB和另一组机位完成的云端实景对照支持相同的遮挡行为。[云端拼板与测量回执](https://drive.google.com/file/d/1udm7H-jo6TsE2NAUDDRGtWjRlFO8iER3/view)

241×241离屏图的半影区域未见固定采样条纹。85毫米圆面的一次不透明静帧约0.26秒，粉膜约0.98秒，含中心光路取证。粉膜保留直射的RGB衰减，开关面积光前后6,048条相机膜光路记录一致。无挡光物时保留照片色值，四边960个像素保留原样，恢复零直径后51张既有回归PNG逐字节一致。`round-p-area-light.json`和CSV记录尺寸、时间和接收面采样。

```sh
area_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-AreaLight.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-photo-area-light-check "$model" "$area_run"
```

## 3D摄影布景

「用作摄影布景」改变USDZ的放置交互。布景表面拖动用于环绕，从层级选中后可用手柄和检查器编辑。切换角色保留同一对象、位置、角度、网格和组件碰撞代理。新道具和VRM的默认放置不受大型布景包围盒的右边界影响。

无照片时，场景摄影使用当前工作区相机和统一的场景对象，画面未命中场景几何的区域使用摄影棚底色。回到3D视口改变机位后可重新打开场景摄影。导入照片时，轻量预览和写实静帧都绑定该照片的固定机位，深度对齐继续沿用同一机位。

从仓库根目录执行。样例由左柱、右柱和横梁三个网格组成，中间保留0.40米开口。生成USDZ后，用应用的无窗口入口读取真实组件，输出两个工作区机位的轻量预览、静帧、独立对象对照和JSON。所有生成物写入临时目录。

```sh
app="/path/to/BalloonBox.app"
set_run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-photo-set.XXXXXXXX")"
cp Tests/Fixtures/PhotoSet.usda "$set_run/PhotoSet.usda"
(cd "$set_run" && /usr/bin/usdzip --arkitAsset PhotoSet.usda PhotoSet.usdz)
"$app/Contents/MacOS/BalloonBox" --offscreen-photo-set-check "$set_run/PhotoSet.usdz" "$set_run/output"
```

2026-11-26锁屏实测，样例通过系统USD严格ARKit校验。签名应用读到3个组件和36个三角面。正面机位有621条气球像素中心光线穿过开口，119条被布景挡住。工作区机位侧移后分别为179条和560条，画面中心从命中Heart P3变为命中前柱。轻量预览的中心遮挡结果一致。角色切换及还原保留对象和选中状态。

同一签名包运行本页的`--offscreen-photo-check`。载入深度照片后旋转工作区相机并重新打开摄影，正向深度和镜像视差的轻量预览与原回执逐字节一致。对齐深度后的写实静帧在传入新工作区机位后也逐字节一致，仍使用照片绑定机位。

## 工作区近摄

选中物体后从3D视口点「聚焦选中物体」。相机保持当前视角，按物体的实际尺寸、旋转和视口比例取景。滚轮和捏合以当前距离逐步靠近或拉远，靠近时给目标前侧留出裁切余量。无照片的场景摄影使用这个机位，已导入深度照片继续使用它的固定机位。

用正式Donut P r866的静态USDZ派生件复跑。验收用与视口按钮、滚轮相同的相机操作定位并推进机位，从应用的USDZ气球导入和场景摄影入口取得合成图。将4毫米参照物分别放在孔后与相邻环身后，再与单独渲染对照。可附带已配准深度HEIF夹具验证另一套固定机位。所有输出写到临时目录。

```sh
app="/path/to/BalloonBox.app"
run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-DonutCamera.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-donut-camera-check \
  "/path/to/Donut_P_r866_Open_Static.usdz" "$run" "/path/to/depth.heic"
```

2026-11-26主树签名应用读取了Donut P原USDZ的911,240个三角面。聚焦得到173.3毫米机位，五次普通滚轮等效步进后到125.2毫米。241×161的画面中，4毫米参照物的30个孔后像素与单独渲染逐点一致。环身位置的对照有36个参照物像素，加入Donut后全部遮住。相同操作使内置Heart从1.89米靠近到1.36米、2.4米宽的布景从4.58米靠近到3.31米。已对齐深度HEIF的128×192画面在工作区改为近摄机位前后逐像素一致。`donut-camera.json`记录各步机位、资产指纹及像素对照。

### 表面观察中心

右键点按3D视口里的物体表面，从菜单选择「以此处为观察中心」。选点时机位、构图、场景选择和物体摆位保持原样。之后右键拖动或沿用原来的环绕手势，所选表面点留在画面中的原处。观察中心取点按时的场景位置。点「聚焦选中物体」可回到整件中心。已导入照片继续使用各自的固定机位。

用已校验的Round P静态USDZ复跑一次低角度气嘴取点。签名应用调用视口共用的表面查询和环绕控制，在临时目录写出设置前、设置后及绕行后的三张摄影画面与`surface-observation.json`。

```sh
app="/path/to/BalloonBox.app"
run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-SurfaceObservation.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-surface-observation-check \
  "/path/to/Round_P_Open_Static.usdz" "$run"
```

2026-11-26签名离屏验收从低角度命中Round P气嘴边缘。取点距整件中心41.1毫米，与原USD三角面独立求交结果相差0.015微米。设置前后的241×161摄影PNG逐字节一致。随后改变方位和俯仰，镜头到取点的距离同为174.25毫米，取点的投影变化约0.00002像素。场景的物体和选中状态一致，空处查询无取点结果。
