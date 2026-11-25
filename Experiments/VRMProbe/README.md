# BX-07｜VRM摄影与离屏验证

## 产品摄影预览

「摄影」可导入`.vrm`和`.vrm.glb`。当前摄影中可替换一个人物，按源尺寸放入场景。人物设置提供位置、朝向、骨骼局部XYZ旋转和网格表情强度。原生Swift读取GLB并以CPU计算蒙皮和表情变形，随后将模型三角面送入与气球、USDZ和照片共用的机位与深度比较。摄影棚使用基础色的不透明三角面预览。VRM 0.x前向为−Z，导入时绕Y轴旋转180°，统一至1.0的+Z前向。[VRM坐标约定](https://vrm.dev/en/vrm/gltf/vrm10_details/) · [glTF 2.0二进制格式和蒙皮](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html)

在仓库根目录生成两版同源人形夹具，并用签名应用复跑。可额外传入[固定机位深度实验](../FixedCameraDepth/README.md)生成的`depth.heic`，使用能访问系统HEIF解码服务的本机运行权限。

```sh
app="/path/to/BalloonBox.app"
vrm_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-VRMPhoto.XXXXXXXX")"
python3 Experiments/VRMProbe/make_photo_fixtures.py "$vrm_run/fixtures"
"$app/Contents/MacOS/BalloonBox" --offscreen-vrm-photo-check "$vrm_run/fixtures" "$vrm_run/output"
```

夹具由本项目生成，包含17个三角面、归一化整数蒙皮权重和稀疏嘴部表情。签名应用在同机位读取两版的`joy`和`happy`。人物在前时遮住气球的7,787个重叠像素，人物在后时气球遮住人物的7,270个重叠像素。暂停物理期间，手动旋转左上臂和改变表情各自产生新渲染，自由气球保持原位。两版叠加姿势和表情后的PNG逐字节相同，SHA-256为`7c60261f2342bdf975ca775e7da8afdf6ab20b557c1637c4b18cd7f67947a43f`。截断文件导入失败后保留已有模型。

同一入口读取深度HEIF并按参考点对齐深度后，照片近处遮住2,905个人物像素、远处保留3,956个。原有PNG背景、深度和视差的三张应用回归图与加入人物前逐字节一致。像素计数适用于本组夹具和机位。

当前尚未验收公开角色和原生窗口操作。纹理、MToon与SpringBone待接入。

### 人物视线

支持模型声明的眼骨和网格表情两种视线。「人物设置」中开启「看向场景目标」并调整世界坐标XYZ。新导入人物默认沿用原姿势与表情，关闭后恢复手动设置。眼骨分内转和外转，表情按上下左右映射。1.0采用当前头骨、静止旋转与模型内偏移计算方向，并支持`overrideLookAt`；0.x沿用UniVRM的头骨原点和范围曲线。依赖眼部纹理或材质变化的表情还需相应渲染支持。[VRM 1.0视线](https://github.com/vrm-c/vrm-specification/blob/master/specification/VRMC_vrm-1.0/lookAt.md) · [VRM 1.0表情覆盖](https://github.com/vrm-c/vrm-specification/blob/master/specification/VRMC_vrm-1.0/expressions.md#procedural-override) · [UniVRM 0.x视线原点](https://github.com/vrm-c/UniVRM/blob/master/Packages/VRM/Runtime/LookAt/VRMLookAtHead.cs#L190-L201) · [UniVRM 0.x范围曲线](https://github.com/vrm-c/UniVRM/blob/master/Packages/VRM/Runtime/LookAt/CurveMapper.cs#L37-L62)

0.x与1.0各用眼骨和表情夹具离屏验收。验收覆盖四向瞳孔坐标、人物移动和转向后对准同一相对位置、清除目标后保留手动姿势，以及1.0表情对视线强度的衰减。向左时，测试眼骨外侧转30°、内侧转10°，两个版本各改变173个投影像素。表情路径的两个版本各改变213个。每种模式的两版图像逐字节相同。像素计数只适用于这些夹具。

在仓库根目录运行。命令读取原生摄影几何和视线代码，生成样件、检查程序和PNG均在系统临时目录。若环境限制Swift宏的嵌套沙盒，可在`swiftc`参数中增加`-disable-sandbox`。

```sh
gaze_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-LookAt.XXXXXXXX")"
python3 Experiments/VRMProbe/make_look_at_fixtures.py "$gaze_run/fixtures"
swiftc -swift-version 6 -warnings-as-errors -module-cache-path "$gaze_run/modules" \
  Sources/BalloonBox/FixedCameraPhoto.swift Sources/BalloonBox/PhotoProjection.swift \
  Sources/BalloonBox/VRMAvatar.swift Sources/BalloonBox/VRMDocument.swift Sources/BalloonBox/VRMLookAt.swift \
  Experiments/VRMProbe/check_look_at.swift -o "$gaze_run/check_look_at"
"$gaze_run/check_look_at" "$gaze_run/fixtures" "$gaze_run/output"
```

### 写实静帧遮挡

静帧和轻量预览使用同一份完成蒙皮与表情变形的三角面。静帧把人物按基础色不透明表面求交。纹理、MToon和透明裁剪待接入。

上述`--offscreen-vrm-photo-check`还会保存`vrm-static-rest-arm.png`和`vrm-static-posed-arm.png`。固定机位、表情和不透明方块，仅将0.x夹具的左上臂绕局部Z轴转90°。2026-11-26以深度HEIF夹具作背景实测，144个像素的中心光线从命中方块改为先命中人物，PNG颜色同步改变。两版原有预览结果仍一致。同一签名包也通过[Round P有限壁厚透射检查](../FixedCameraDepth/README.md#透明膜测试材质)。

## 原生视口接入

- RealityKit实时视口首选VRMRealityKit `0.11.0`，Git提交`67f2398bacfb1b7111c5ed2a8f82837baaa00282`。加载器返回RealityKit实体，后续先验证实体接入现有ARView，沿用气球的相机、光照和场景布置。打包需核对VRMRealityKit的MToon资源随应用携带。2026-11-25本机Git无法解析`github.com`，缓存中没有该依赖。SwiftPM解析和构建待验证。[发布记录](https://github.com/tattn/VRMKit/releases/tag/0.11.0) · [固定版本清单](https://raw.githubusercontent.com/tattn/VRMKit/67f2398bacfb1b7111c5ed2a8f82837baaa00282/Package.swift) · [加载器源码](https://raw.githubusercontent.com/tattn/VRMKit/67f2398bacfb1b7111c5ed2a8f82837baaa00282/Sources/VRMRealityKit/VRMEntityLoader.swift)
- 后续将暂停接到VRM更新时钟。分别读取头发弹簧骨更新和姿态刷新，验收暂停后弹簧骨连续帧不变、手动关节与表情依然刷新、恢复后继续推进。当前离屏环境没有Metal设备，产品`--offscreen-check`在设备检查处退出。[固定版本运行接口](https://raw.githubusercontent.com/tattn/VRMKit/67f2398bacfb1b7111c5ed2a8f82837baaa00282/README.md)
- 独立VRMMetalKit渲染需要Metal并有独立的场景绘制。嵌入WebView可用pixiv的three-vrm，需增加Web渲染及与应用场景的同步。本轮保留现有产品视口，先用CPU核对渲染前的顶点变形。[VRMMetalKit](https://github.com/arkavo-org/VRMMetalKit) · [three-vrm](https://github.com/pixiv/three-vrm)
- VRoid Studio摄影参考覆盖眨眼与视线、表情、姿势与动画、背景、灯光、风、后期与画幅。[摄影参数原文](https://vroid.pixiv.help/hc/en-us/articles/900006969003-I-want-to-know-more-about-the-parameters-in-Photo-Booth)

## 公开样本

同一角色的版本对照采用pixiv AvatarSample_A。VRMMetalKit `1.2.1`的模型目录公开提供0.0和1.0，固定提交`2162dd04a03284802fd4bba780ef56cedad435d2`。下一轮用同机位分别测试`joy`与`happy`和不对称姿势，检查朝向、表情和蒙皮。两份模型尚未取得本地文件。[0.0样本](https://github.com/arkavo-org/VRMMetalKit/blob/2162dd04a03284802fd4bba780ef56cedad435d2/AvatarSample_A_0.0.vrm.glb) · [1.0样本](https://github.com/arkavo-org/VRMMetalKit/blob/2162dd04a03284802fd4bba780ef56cedad435d2/AvatarSample_A_1.0.vrm.glb) · [模型许可](https://github.com/arkavo-org/VRMMetalKit/blob/2162dd04a03284802fd4bba780ef56cedad435d2/LICENSE-MODELS.md)

- Twist由pixiv制作，官方清单列出网格表情、骨骼视线、MToon、弹簧骨和约束。项目资料列明VRM Public License 1.0。[Twist原件](https://github.com/vrm-c/vrm-specification/blob/c24d76d99a18738dd2c266be1c83f089064a7b5e/samples/VRM1_Constraint_Twist_Sample/vrm/VRM1_Constraint_Twist_Sample.vrm) · [Twist官方许可](https://raw.githubusercontent.com/vrm-c/vrm-specification/c24d76d99a18738dd2c266be1c83f089064a7b5e/samples/VRM1_Constraint_Twist_Sample/README.md)
- Seed-san由VirtualCast制作，另覆盖表情式视线，同样采用VRM Public License 1.0。[Seed-san原件](https://github.com/vrm-c/vrm-specification/blob/c24d76d99a18738dd2c266be1c83f089064a7b5e/samples/Seed-san/vrm/Seed-san.vrm) · [Seed-san官方许可](https://raw.githubusercontent.com/vrm-c/vrm-specification/c24d76d99a18738dd2c266be1c83f089064a7b5e/samples/Seed-san/README.md)

两件样本的来源固定在`c24d76d99a18738dd2c266be1c83f089064a7b5e`。当前本地没有这两份文件，取得后应记录实际SHA-256，并从文件回读作者与许可标记。[官方样本清单](https://github.com/vrm-c/vrm-specification/blob/c24d76d99a18738dd2c266be1c83f089064a7b5e/samples/README.md) · [模型许可字段](https://vrm.dev/en/vrm/meta/license/)

## 单顶点测量工具

独立工具可读取表情绑定、骨骼映射和元数据，并单独测量表情、手动姿势和组合后的顶点坐标。[VRM 1.0表情](https://github.com/vrm-c/vrm-specification/blob/master/specification/VRMC_vrm-1.0/expressions.md) · [VRM 0.x规范](https://github.com/vrm-c/vrm-specification/blob/master/specification/0.0/README.md)

在仓库根目录使用已有的Python 3与NumPy运行。生成的VRM和回执保存在临时目录。省略`--node`可只看骨骼、网格节点、表情绑定和文件许可字段。

```sh
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-VRM.XXXXXXXX")"
python3 Experiments/VRMProbe/make_fixture.py "$probe_dir/probe.vrm"
shasum -a 256 "$probe_dir/probe.vrm"
python3 Experiments/VRMProbe/probe.py "$probe_dir/probe.vrm" \
  --node 10 --vertex 0 --expression happy --bone leftUpperArm --rotate-z 90 \
  > "$probe_dir/probe.json"
```

样本由本项目脚本生成，含三角面、绑定矩阵、人形骨骼和一个网格表情。两次独立生成的4,872字节文件逐字节一致，SHA-256为`7968d7171ec1a27c8ab34feb899ef615d274c75f58edb179b5a8bdc87912ff8b`。顶点0的实测坐标以米为单位，表中省略浮点舍入误差。

| 状态 | 顶点0位置 |
| --- | --- |
| 静止 | `(1, 1, 0)` |
| `happy`权重1 | `(1, 1, 0.5)` |
| 左上臂绕局部Z轴转90° | `(0, 2, 0)` |
| 表情与姿势叠加 | `(0, 2, 0.5)` |

临时派生文件复验稀疏表情，以及0.x按网格索引和0-100权重绑定时，同一顶点得到相同坐标。该工具读取嵌入GLB的顶点数据，计算位置变形和蒙皮。
