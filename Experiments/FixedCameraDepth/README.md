# 固定机位HEIF深度遮挡

2026-11-25在Apple M5、macOS 26.5.2、Swift 6.3.3上运行的独立命令行试验。ImageIO写入含辅助图的HEIC并回读主照片与辅助字典。原RGB和`AVDepthData`使用同一个EXIF方向。辅助图转成Float32深度，在固定照片坐标里和虚拟物体逐像素比较。[Apple辅助图生成说明](https://developer.apple.com/documentation/avfoundation/creating-auxiliary-depth-data-manually) · [Apple深度定向接口](https://developer.apple.com/documentation/avfoundation/avdepthdata/applyingexiforientation(_:))

## 复跑

从仓库根目录运行。生成的HEIC、PNG和可执行文件都在系统临时目录。使用可访问系统HEIF编解码服务的本机终端，运行过程不创建窗口。

```sh
depth_run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-depth.XXXXXXXX")"
swiftc -swift-version 6 -warnings-as-errors -module-cache-path "$depth_run/modules" \
  Sources/BalloonBox/FixedCameraPhoto.swift Sources/BalloonBox/PhotoProjection.swift \
  Experiments/FixedCameraDepth/main.swift -o "$depth_run/fixed-camera-depth"
"$depth_run/fixed-camera-depth" "$depth_run/outputs"
```

## 结果

- 深度HEIC使用EXIF 6，视差HEIC使用包含镜像的EXIF 7。两组回读并定向后，主照片是128×192，辅助图是64×96。非对称色标、近远区域和对应深度通过验证。深度样例回读1.000000和4.000000，视差样例转深度后回读0.999996和3.999985。
- 深度为2的橙色物体在红色近区被遮挡，在蓝色远区可见。深度为0.5的绿色物体在两个区域都可见，在重叠处居前。无辅助图的HEIC走普通背景路径，仍能按虚拟物体自身深度处理重叠。
- 输出`depth-occlusion.png`的SHA-256为`70580d835c2ced3bd96c5b19bf6c92b49ce3745eb6f06e6565b6f82e063391e0`，`disparity-occlusion.png`为`a99a3325160e84fcd0df46548e8b562cfb1af3807c3d787cb6e8bb4a1c21129d`。受管沙盒内编解码调用失败，本机终端权限的离屏执行通过。三种合成图重跑后逐字节一致。

## 应用接入

应用的「摄影」菜单可导入普通照片和含辅助深度的HEIF。读取器和`composite`与实验共用一份源码。CPU投影使用当前场景的Heart P3网格、球体、方块和静态USDZ网格，按导入时的机位及原图画幅求每像素线性深度。相对图先作为平面背景，选一个具有有效深度的参考点并输入相机深度后，才用该比例进行照片遮挡。无效深度像素按普通背景处理。

构建签名应用后，用上面生成的夹具复跑应用的实际导入、投影和合成。

```sh
app="/path/to/BalloonBox.app"
"$app/Contents/MacOS/BalloonBox" --offscreen-photo-check "$depth_run/outputs" "$depth_run/app-output"
```

Apple M5本机的锁屏复跑输出`flat-photo.png`、`depth-photo.png`和`disparity-photo.png`。普通PNG和普通HEIF各有6,193个像素显示实际气球投影。EXIF 6深度图挡住4,635个近区投影像素，保留1,558个远区像素。EXIF 7视差图对应1,558和4,635个像素。检查同时覆盖机位锁定、无效比例、导入失败保留原背景及移除操作。这些计数只适用于本组夹具。

本次回读的`AVDepthData`均标为相对精度。应用采用单比例对齐；真实iPhone照片的镜头几何与相对深度仍需实测。预览使用RGBA8和不透明几何表面，材质与光学另行开发。

## 导入网格

摄影首次使用导入对象时，读取RealityKit原生网格的顶点与三角索引，把节点和实例变换合成到编辑中心。后续刷新沿用缓存的局部网格以及当前物体的移动和旋转。颜色采用可读取的材质基础色，三角面使用不透明预览着色。缺少可读三角面的部件在预览中标记，场景中其他对象仍可合成。[Apple模型与网格接口](https://developer.apple.com/documentation/realitykit/scene-content-models-and-meshes)

同一个签名应用检查可附加实际USDZ。`ContactPads.usdz`的生成方法见[工作区README](../../README.md)，Round P的来源与校验见[静态USDZ回执](../../Docs/Round-P-Static-USDZ.md)。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-photo-check "$depth_run/outputs" "$depth_run/imported-output" \
  "/path/to/Round_P_Open_Static.usdz" "/path/to/ContactPads.usdz"
```

锁屏的Apple M5上实测，Round P为1个部件、279,112个三角面，深度夹具遮挡40个投影像素并保留18个。双平台为2个部件、24个三角面，遮挡488个并保留768个，平台间隙仍显示照片。两件的局部米制包围盒与原生导入一致，移动旋转后更新了照片投影。三张原有照片输出逐字节一致。像素计数为这组测试机位的实测值。
