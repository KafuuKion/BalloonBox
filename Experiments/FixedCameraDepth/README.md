# 固定机位HEIF深度遮挡

2026-11-25在Apple M5、macOS 26.5.2、Swift 6.3.3上运行的独立命令行试验。ImageIO写入含辅助图的HEIC并回读主照片与辅助字典。原RGB和`AVDepthData`使用同一个EXIF方向。辅助图转成Float32深度，在固定照片坐标里和虚拟物体逐像素比较。[Apple辅助图生成说明](https://developer.apple.com/documentation/avfoundation/creating-auxiliary-depth-data-manually) · [Apple深度定向接口](https://developer.apple.com/documentation/avfoundation/avdepthdata/applyingexiforientation(_:))

## 复跑

从仓库根目录运行。生成的HEIC、PNG和可执行文件都在系统临时目录。使用可访问系统HEIF编解码服务的本机终端，运行过程不创建窗口。

```sh
depth_run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-depth.XXXXXXXX")"
swiftc -swift-version 6 -warnings-as-errors -module-cache-path "$depth_run/modules" \
  Experiments/FixedCameraDepth/FixedCameraPhoto.swift \
  Experiments/FixedCameraDepth/main.swift -o "$depth_run/fixed-camera-depth"
"$depth_run/fixed-camera-depth" "$depth_run/outputs"
```

## 结果

- 深度HEIC使用EXIF 6，视差HEIC使用包含镜像的EXIF 7。两组回读并定向后，主照片是128×192，辅助图是64×96。非对称色标、近远区域和对应深度通过验证。深度样例回读1.000000和4.000000，视差样例转深度后回读0.999996和3.999985。
- 深度为2的橙色物体在红色近区被遮挡，在蓝色远区可见。深度为0.5的绿色物体在两个区域都可见，在重叠处居前。无辅助图的HEIC走普通背景路径，仍能按虚拟物体自身深度处理重叠。
- 输出`depth-occlusion.png`的SHA-256为`70580d835c2ced3bd96c5b19bf6c92b49ce3745eb6f06e6565b6f82e063391e0`，`disparity-occlusion.png`为`a99a3325160e84fcd0df46548e8b562cfb1af3807c3d787cb6e8bb4a1c21129d`。受管沙盒内编解码调用失败，本机终端权限的离屏执行通过。三种合成图重跑后逐字节一致。

## 最小接入

先把HEIF作为固定机位背景传给`FixedCameraPhoto.load(from:)`，保持定向后的构图和画幅。渲染侧提供同一机位、同一画幅的虚拟物体颜色与每像素线性相机深度，交给`composite`。首批使用不透明投影像素和已对齐的深度图。无效深度像素按普通背景处理。

本次用已知输入验证两种辅助图的遮挡关系。回读的`AVDepthData`均标为相对精度。真实照片进入物体遮挡前，需要建立照片深度与虚拟相机深度的共同尺度，且保留无深度背景的路径。此试验使用RGBA8输出，范围是固定机位深度遮挡。
