# VRM 1.0发束与全局暂停

原生Swift求解器读取`VRMC_springBone`的关节链、刚度、阻尼、重力和可选的`center`。尾点使用两个历史位置计算惯性，按源骨长重新约束。中心模式在中心节点坐标系中保存尾点，重力仍在世界坐标中作用。当前范围为无碰撞的发束链和CPU几何。碰撞器、VRM 0.x及完整角色的动态和材质待实现。[VRM 1.0弹簧骨规范](https://github.com/vrm-c/vrm-specification/blob/master/specification/VRMC_springBone-1.0/README.md#springbone-algorithm) · [关节默认值](https://github.com/vrm-c/vrm-specification/blob/master/specification/VRMC_springBone-1.0/schema/VRMC_springBone.joint.schema.json)

## 离屏实测

两份自制VRM包含同一条双段发束、逆绑定矩阵和六个实际蒙皮顶点。世界与头部中心两种模式的发梢在14步后均下降约29.5厘米，两段保留0.30米和0.28米的骨长。运行中的世界空间链跟随位移发生拖尾，随后接近同一重力平衡，末端偏差收回约28.1厘米。头部中心模式的历史随整体平移。

通过产品的`SceneState.isPaused`驱动离屏检查。暂停累计40秒，模拟步数保持14步。调整头部位置和旋转后，脸部和已有弯曲的发束随编辑即时更新。恢复时零时间仍保留暂停画面，下一个固定步的蒙皮顶点与零等待对照逐点相同，且与重置后的发束不同。

## 与摄影入口的接点

`VRMSpringBone.Rig(file:document:)`从同一份已加载的VRM初始化。每个人物保留一个`VRMSpringBone.Simulation`。先应用手动姿势和视线，生成世界空间的未施加弹簧的节点矩阵，再用`update(pose:elapsed:isPaused:)`输出节点矩阵给现有蒙皮。若沿用人物预览的局部顶点和摆放矩阵，须先把求解输出转回人物模型坐标。场景更新和暂停时的编辑均可调用此方法。`elapsed`接收场景更新的帧间时间，静帧合成读取已有结果。`hasColliderReferences`标出依赖碰撞器的模型。本切片使用独立命令行驱动，摄影和应用的共享入口由主工作树接入。

## 复跑

在仓库根目录运行。样件、可执行文件和PNG都在项目外的临时目录。

```sh
spring_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-SpringBone.XXXXXXXX")"
python3 Experiments/VRMProbe/make_spring_bone_fixture.py "$spring_run/fixtures"
swiftc -swift-version 6 -warnings-as-errors -disable-sandbox -module-cache-path "$spring_run/modules" \
  Sources/BalloonBox/{FixedCameraPhoto,PhotoProjection,ImportedModel,SceneState,VRMDocument,VRMLookAt,VRMSpringBone}.swift \
  Experiments/VRMProbe/check_spring_bone.swift -o "$spring_run/check_spring_bone"
"$spring_run/check_spring_bone" "$spring_run/fixtures" "$spring_run/output"
```
