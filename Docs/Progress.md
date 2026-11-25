# 开发进展

## 2026-11-25 · 原生0.1

SwiftUI窗口包含场景层级、RealityKit视口和检查器。用户可选中气球、球体或方块，直接拖动，使用X/Y/Z轴和旋转环，或在检查器中编辑数值。新增气球默认固定在模型包围盒中心。全局物理默认运行，可独立暂停，暂停期间仍可添加、移动、旋转和固定对象。

AppKit视口在按下手柄时立即接管目标，拖动期间连续更新，松开或窗口失焦时释放。其他物体遮住手柄时，前景物体接收点击。气球检查器标明预览材质和几何代理。物理代理覆盖自由气球在重力下与地面、球体和旋转方块接触。

### Heart P3 几何预览

应用随包提供216,750字节的几何预览，共6,031个顶点和11,999个三角形。源自BalloonSpace的`data/investigations/heart-D-P-fullsource-lift-v1/inputs/approved/heart-D-based-P-v1/inputs/P-visual-only-reduced.npz`，SHA-256为`54fb59c51916cf45d23837907bd08b1491120e3ae06aecfe02cb02565ddd1f35`。原P3获审阅的范围为形体。预览保留开口，使用包围盒中心及Y轴向上的坐标。

按[派生脚本](../Scripts/derive_preview_mesh.py)从核对过的源文件重建，输出SHA-256为`fccb263a53cb523da4ffd62b7d0578c7594d196f9a35b3b49515c201e05f1696`，与仓库资源逐字节一致。

### 本机验收回执

- 构建环境为Apple M5、macOS 26.5.2、Xcode 26.6和Swift 6.3.3。默认打包命令通过，产物为arm64可执行文件，`Info.plist`及严格签名验证通过。将应用复制到独立临时目录后，其自检和视口验收再次通过。复跑命令见[README](../README.md)。
- `--self-check`覆盖默认运行和固定、暂停期间布置、继续后下落、重新固定、地面／球体／旋转方块接触，以及随包资源读取。
- `--offscreen-check`使用产品的RealityKit视口和AppKit指针处理方法，在隐藏窗口验证Heart P3的UUID点选、按住期间连续拖动、三个轴的移动、三个旋转环依次转过210°、遮挡时的点击归属、窗口失焦释放和背景环绕。生成1748×1280视口截图，SHA-256为`b9ceb388fe65e40e18a10c895b4fec0508a35f3b7ace67206ae992268709c5e1`。
- 冻结交接清单共13个文件，清单SHA-256为`6cfe2b58f2d6f09f0e945b6e9b701fb0b126aa1b490cbe2e9b2fece5e4c34ecd`。导入逐项校验，随后在本仓库修正了指针交互并加入可复跑的隐藏窗口入口。构建物和截图保留在系统临时目录。

## 后续工作

- 完整SwiftUI窗口、工具栏和检查器的现场操作与视觉验收，随后补齐工作区配置和布局记忆。
- 3D对象导入、正式气球资产逐版接入、膜接触和局部挤压求解。
- 摄影继续推进写实材质开关、2D背景和3D场景、固定机位iPhone深度照片及图像光照推断。VRM先用VRMKit进行原生离屏导入实验，对0.x和1.0样本验证骨骼、姿势、表情与视线。摄影控制参照[VRoid Studio摄影文档](https://vroid.pixiv.help/hc/en-us/articles/900006969003-I-want-to-know-more-about-the-parameters-in-Photo-Booth)，候选接口见[VRMKit](https://github.com/tattn/VRMKit)。
