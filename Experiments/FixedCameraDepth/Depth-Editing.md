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
- `PhotoBackground.Frame.photoDepth`冻结同一次轻量预览或写实静帧实际采用的照片表面深度和比例。导出读取已冻结的帧，避免编辑后刷新时把新深度配到旧图。
- 该字段提供照片这一层的遮挡深度。需要输出合成可见面的深度时，渲染端在同一帧用该深度裁掉后方虚拟几何，再提供可见面的深度。透明材质的深度定义以及文件格式和编码由导出工作接续。

取样后写入一块区域的交互参考Phocus。深度叠加和可调画笔的交互参考Adobe的镜头模糊工具。BalloonBox直接保存修正的深度数值供摄影使用。[Phocus功能说明](https://apps.apple.com/us/app/phocus-dslr-portrait-camera/id1211807807) · [Adobe操作说明](https://helpx.adobe.com/lightroom-classic/desktop/process-and-develop-photos/lens-blur.html)
