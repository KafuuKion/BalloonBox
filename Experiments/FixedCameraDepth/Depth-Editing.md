# 照片深度编辑

从任意已载入深度的固定机位照片进入「编辑深度」。暖色是近处，冷色是远处。可切换原照片定位轮廓，点选可信表面取样，再用笔刷将该深度写入错区。「恢复原深度」逐点取回原辅助图数据。「撤销一笔」使用本次打开项目以来近期的笔画记录。「遮挡」显示编辑中的实际轻量合成。相对深度沿用照片在摄影中对齐的比例，原参考点仍取原照片深度。

使用照片来源中的真实D84 iPhone 15公开HEIC。验收在魔方蓝面内部刷入从灰墙取得的较远值，把这块区域作为人工植入的错误。再从相邻的可信蓝面取样修复。两个阶段都使用读入的相对深度并按同一场景比例对齐。[D84来源与选点](README.md#iphone-15实拍照片)

2026-11-26离屏实测，灰墙与魔方取样值分别为0.5049289和0.33117718，比例保持3.0488286。错误笔画改动393个辅助图样点，虚拟方块从魔方蓝面中露出。修正后，两种432×576摄影各恢复231个前景遮挡像素，背景和邻区保持原显示。撤销恢复上一笔，局部还原恢复原辅助图的数值。

版本4项目保存393个修正样点和原文件引用。签名应用的另一个进程重开后，修正深度图的SHA-256一致，两种摄影PNG与修正后逐字节一致。原HEIC校验值一致。对照在临时目录生成原始、植入错误、修复和重开四组画面、两张深度叠加及两份JSON回执。

```sh
exe="/path/to/BalloonBox.app/Contents/MacOS/BalloonBox"
photo="/path/to/D84_iPhone_15/IMG_1277.HEIC"
run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-depth-edit.XXXXXXXX")"
"$exe" --offscreen-photo-depth-edit-save "$photo" "$run/scene.balloonbox.json" "$run"
"$exe" --offscreen-photo-depth-edit-reopen "$run/scene.balloonbox.json" "$run"
```

## 选区与笔刷边缘

- 点「绘制选区」，沿要修正的区域依次点选顶点，再点「完成选区」。可重绘或清除。涂写和局部恢复都遵守当前选区，选区外的深度保持原样。取样可以来自画面任一可信位置。
- 「边缘柔化」调整笔刷边缘的过渡宽度。已有选区时也从选区边沿向内过渡，保护轮廓另一侧。
- 「保留深度起伏」以涂写起点附近第一个有效样点为基准，将取样深度与该值的差应用到笔画内。充分覆盖处保留原来的局部深度差，柔化边缘渐进应用这一差值。普通涂写仍可把区域填为取样值。
- 项目保存最后的深度修正值，重开仍可按原样渲染及导出。

在`cb743f7`的合成及导出路径上，用D84实拍蓝色魔方左侧轮廓验收。先在蓝面植入局部远移错误，然后用相同一笔从蓝面拖到桌面。无选区时有940个外侧深度样点改变。限定蓝面选区并用35%柔化时，选区内改变1,407个样点，外侧0个。两处充分覆盖的蓝面样点原有深度差约0.01466场景米，修正后差值保持一致。内部深度移动约0.258场景米，柔化处移动约0.136场景米。数值来自这一笔的对照。

原始、植入错误、无选区修正、选区内修正各写出一张576×768的10位HEIC。系统回读颜色和辅助深度。蓝面目标点从错误时可见虚拟方块的1.201场景米，恢复到蓝面可见的1.047场景米。桌面侧仍显示同一个方块，该点回读为1.201场景米。原HEIC校验值一致。目检回读图时，植入错误让方块从蓝面露出，无选区时桌面又从方块中露出，选区修正后的蓝面和桌面都恢复了原有遮挡关系。

```sh
edge_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-depth-refinement.XXXXXXXX")"
"$exe" --offscreen-photo-depth-refinement "$photo" "$edge_run"
```

输出含四张HEIC及`depth-refinement.json`，记录两侧样点计数、深度起伏和颜色及相机深度的回读值。

## 两点渐变

同一表面的一块深度失去过渡时，可在「两点渐变」里取样两端的可靠深度，沿要修正的范围画选区，再点「应用渐变」。两个取样点可以在选区外，编号和箭头标出过渡方向。沿箭头方向按相机深度的倒数插值，让坡度随透视变化，超过两端的部分沿用对应端点。在选区边沿可使用向内柔化。一次应用可用一笔撤销，项目保存修正后的样点。

D84实拍验收用原深度中的两个可信桌面样点，在人为压平的局部恢复过渡。576×768辅助图里修正9,767个选区内的样点，选区外432,601个样点逐位一致。一次撤销完整还原压平的深度图。来源照片的校验值一致。

写实静帧和实际导出的10位HEIC均恢复近侧桌面挡住虚拟方块的关系。HEIC回读近侧从可见方块的1.075场景米恢复为桌面的0.978场景米，远侧仍显示同一方块，回读1.075场景米。选区外对照点始终回读1.022场景米。目检回读图确认方块底部被桌面斜向遮住。

```sh
gradient_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-depth-gradient.XXXXXXXX")"
"$exe" --offscreen-photo-depth-gradient "$photo" "$gradient_run"
```

输出三张HEIC和`depth-gradient.json`，分别记原图深度、压平错误和渐变修正的回读结果。

## 同项目使用选区与渐变

用签名应用在D84同一构图先修魔方蓝面，再修复桌面坡度。两次操作各改动1,407和9,767个样点，各自的选区外保持原值。撤销渐变时保留上一笔蓝面修正。重新应用渐变、保存并重开版本5项目后，全部修正样点、写实HDR颜色和可见深度一致。

从重开的项目导出一张576×768的10位Rec. 2100 PQ HEIC。系统回读在同一张图确认蓝面1.0465、旁侧方块1.2012、近处桌面0.9780、远侧方块1.0751和选区外桌面1.0220场景米。抽样HDR亮度达到SDR白的1.125倍。D84原片SHA-256保持一致。

```sh
combined_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-depth-selection-gradient.XXXXXXXX")"
"$exe" --offscreen-photo-depth-selection-gradient "$photo" "$combined_run"
```

输出包括`selection-gradient.balloonbox.json`、`selection-gradient.heic`和`selection-gradient.json`。

## 摄影合成与文件编码

- `PhotoBackground.compositingDepth`提供当前已定向的照片深度和场景比例。按原图尺寸坐标或其他同画幅尺寸读取时，`PhotoDepthSnapshot.cameraDepth`返回可用于遮挡的相机深度。比例为空时，仍可显示或取样相对深度，摄影先显示照片底色。
- `PhotoBackground.Frame.photoDepth`冻结同一次轻量预览或写实静帧实际采用的照片表面深度和比例。渲染时用该深度与可见虚拟几何生成`Frame.depth`。HDR HEIC快照冻结颜色、可见深度和可选的原照片拍摄EXIF。
- 镜头虚化在HDR线性主图上处理颜色，镜头开关及高光增益沿用同帧深度。相对照片和虚拟几何同框时，先对齐照片深度再生成联合辅助深度。

## 主线同帧验收

签名应用用相同D84原片、393个样点和f/1.4镜头设置复跑。修正前，写实HEIC中的目标点回读为虚拟方块的1.20117场景米。修正后回读为蓝面的1.00986场景米，墙前的另一处虚拟方块仍为1.20117场景米。两种渲染各恢复231个遮挡像素。10位HEIC回读的线性亮度峰值为1.4844。关闭拍摄EXIF后，两份成片的HDR像素和深度数组一致。原片与原始深度指纹一致。版本5项目重开时还原修正、镜头和HDR显示开关，两种成片像素和可见深度一致。旧独立分支的版本4深度文件仍可读。

```sh
joint_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-photo-integration.XXXXXXXX")"
"$exe" --offscreen-photo-integration-check "$photo" "$joint_run"
```

输出包括修正前后的PNG、深度HEIC、带及不带EXIF的对比文件，以及`photo-integration.json`。

取样后写入一块区域的交互参考Phocus。深度叠加和可调画笔的交互参考Adobe的镜头模糊工具。BalloonBox直接保存修正的深度数值供摄影使用。[Phocus功能说明](https://apps.apple.com/us/app/phocus-dslr-portrait-camera/id1211807807) · [Adobe操作说明](https://helpx.adobe.com/lightroom-classic/desktop/process-and-develop-photos/lens-blur.html)
