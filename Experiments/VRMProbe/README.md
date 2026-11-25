# BX-07｜VRM离屏验证

本试验从本地VRM文件读取人形骨骼和表情绑定，使用CPU计算单个网格顶点在静止、表情、手动姿势及组合状态下的位置。输入与计算依据为[glTF 2.0二进制格式和蒙皮](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html)、[VRM 1.0表情](https://github.com/vrm-c/vrm-specification/blob/master/specification/VRMC_vrm-1.0/expressions.md)和[VRM 0.x规范](https://github.com/vrm-c/vrm-specification/blob/master/specification/0.0/README.md)。

## 原生视口接入

- 首选VRMRealityKit `0.11.0`，Git提交`67f2398bacfb1b7111c5ed2a8f82837baaa00282`。加载器返回RealityKit实体，后续先验证实体接入现有ARView，沿用气球的相机、光照和场景布置。打包需核对VRMRealityKit的MToon资源随应用携带。2026-11-25本机Git无法解析`github.com`，缓存中没有该依赖，版本已查到发布记录，SwiftPM尚未完成解析、签出及构建。[发布记录](https://github.com/tattn/VRMKit/releases/tag/0.11.0) · [固定版本清单](https://raw.githubusercontent.com/tattn/VRMKit/67f2398bacfb1b7111c5ed2a8f82837baaa00282/Package.swift) · [加载器源码](https://raw.githubusercontent.com/tattn/VRMKit/67f2398bacfb1b7111c5ed2a8f82837baaa00282/Sources/VRMRealityKit/VRMEntityLoader.swift)
- 后续将暂停接到VRM更新时钟。分别读取头发弹簧骨更新和姿态刷新，验收暂停后弹簧骨连续帧不变、手动关节与表情依然刷新、恢复后继续推进。当前离屏环境没有Metal设备，产品`--offscreen-check`在设备检查处退出。[固定版本运行接口](https://raw.githubusercontent.com/tattn/VRMKit/67f2398bacfb1b7111c5ed2a8f82837baaa00282/README.md)
- 独立VRMMetalKit渲染需要Metal并有独立的场景绘制。嵌入WebView可用pixiv的three-vrm，需增加Web渲染及与应用场景的同步。本轮保留现有产品视口，先用CPU核对渲染前的顶点变形。[VRMMetalKit](https://github.com/arkavo-org/VRMMetalKit) · [three-vrm](https://github.com/pixiv/three-vrm)
- VRoid Studio摄影参考覆盖眨眼与视线、表情、姿势与动画、背景、灯光、风、后期与画幅。本次试验覆盖一个表情和一个关节的几何测量。[摄影参数原文](https://vroid.pixiv.help/hc/en-us/articles/900006969003-I-want-to-know-more-about-the-parameters-in-Photo-Booth)

## 样本及复跑

- Twist由pixiv制作，官方清单列出网格表情、骨骼视线、MToon、弹簧骨和约束。项目资料列明VRM Public License 1.0。[Twist原件](https://github.com/vrm-c/vrm-specification/blob/c24d76d99a18738dd2c266be1c83f089064a7b5e/samples/VRM1_Constraint_Twist_Sample/vrm/VRM1_Constraint_Twist_Sample.vrm) · [Twist官方许可](https://raw.githubusercontent.com/vrm-c/vrm-specification/c24d76d99a18738dd2c266be1c83f089064a7b5e/samples/VRM1_Constraint_Twist_Sample/README.md)
- Seed-san由VirtualCast制作，另覆盖表情式视线，同样采用VRM Public License 1.0。[Seed-san原件](https://github.com/vrm-c/vrm-specification/blob/c24d76d99a18738dd2c266be1c83f089064a7b5e/samples/Seed-san/vrm/Seed-san.vrm) · [Seed-san官方许可](https://raw.githubusercontent.com/vrm-c/vrm-specification/c24d76d99a18738dd2c266be1c83f089064a7b5e/samples/Seed-san/README.md)

两件样本的来源固定在`c24d76d99a18738dd2c266be1c83f089064a7b5e`。当前本地没有这两份文件，取得后应记录实际SHA-256，并从文件回读作者与许可标记。[官方样本清单](https://github.com/vrm-c/vrm-specification/blob/c24d76d99a18738dd2c266be1c83f089064a7b5e/samples/README.md) · [模型许可字段](https://vrm.dev/en/vrm/meta/license/)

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

临时派生文件复验稀疏表情，以及0.x按网格索引和0-100权重绑定时，同一顶点得到相同坐标。试验只读取嵌入GLB的顶点数据，计算位置变形和蒙皮。完整角色渲染、视线、弹簧骨及现有视口交互需通过原生接入验收。
