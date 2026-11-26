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
