# VRM 1.0发束与全局暂停

原生Swift求解器读取`VRMC_springBone`的关节链、刚度、阻尼、重力和可选的`center`。尾点使用两个历史位置计算惯性，按源骨长重新约束。中心模式在中心节点坐标系中保存尾点，重力仍在世界坐标中作用。当前范围为无碰撞的发束链和CPU几何。碰撞器、VRM 0.x及完整角色的动态和材质待实现。[VRM 1.0弹簧骨规范](https://github.com/vrm-c/vrm-specification/blob/master/specification/VRMC_springBone-1.0/README.md#springbone-algorithm) · [关节默认值](https://github.com/vrm-c/vrm-specification/blob/master/specification/VRMC_springBone-1.0/schema/VRMC_springBone.joint.schema.json)

## 离屏实测

两份自制VRM包含同一条双段发束、逆绑定矩阵和六个实际蒙皮顶点。世界与头部中心两种模式的发梢在14步后均下降约29.5厘米，两段保留0.30米和0.28米的骨长。运行中的世界空间链跟随位移发生拖尾，随后接近同一重力平衡，末端偏差收回约28.1厘米。头部中心模式的历史随整体平移。

独立求解器检查向暂停的模拟提交累计40秒时长，模拟保持14步。调整头部位置和旋转后，脸部和已有弯曲的发束随编辑即时更新。恢复时零时间仍保留暂停画面，下一个固定步的蒙皮顶点与零等待对照逐点相同，且与重置后的发束不同。

## 与摄影入口的接点

摄影人物随`SceneState`创建和清除唯一发束状态，使用现有场景时钟。场景暂停时只应用人物布置和姿势编辑。手动姿势与视线先生成当前节点矩阵，再转换到世界空间求解，结果转回人物模型空间交给现有蒙皮。`center`按文件有效声明逐链使用，未声明的链继续在世界空间保存历史。含碰撞器引用的模型保留发束原姿态并提示范围。VRM 0.x仍可布置和摄影，其弹簧骨未接入。

轻量预览完成一帧后读取最新姿态。每次写实静帧请求只取一份节点与表情快照。渲染和取帧不消耗模拟时长。

2026-11-26锁屏时，同一签名应用用两份原夹具各实际等待至少40秒。两份模型在第14步时发梢均下降约29.5厘米。暂停后移转人物并转动头部，发梢相对暂停前移动约54.1厘米，脸部、预览和静帧同步更新。等待期间和零时间恢复时保持第14步，顶点与像素逐项一致。首个有效恢复步到第15步，六个发束顶点与单步参考计算的最大误差分别为0.57和1.06微米。移除并在暂停中重新导入后，计数为0，顶点与初始帧一致。

## 复跑

在仓库根目录运行。样件、可执行文件和PNG都在项目外的临时目录。

```sh
spring_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-SpringBone.XXXXXXXX")"
python3 Experiments/VRMProbe/make_spring_bone_fixture.py "$spring_run/fixtures"
swiftc -swift-version 6 -warnings-as-errors -disable-sandbox -module-cache-path "$spring_run/modules" \
  Sources/BalloonBox/{FixedCameraPhoto,PhotoProjection,ImportedModel,SceneState,VRMAvatar,VRMDocument,VRMLookAt,VRMSpringBone}.swift \
  Sources/BalloonBox/{ExperimentalMembrane,MembraneContact,MembraneDisplay,HeartPreviewMesh}.swift \
  Experiments/VRMProbe/check_spring_bone.swift -o "$spring_run/check_spring_bone"
"$spring_run/check_spring_bone" "$spring_run/fixtures" "$spring_run/output"
```

用同一对夹具在签名应用中各运行一次。每个进程实际等待40秒，使用与工作区相同的场景暂停、人物布置、轻量预览和写实静帧入口。

```sh
app="/path/to/BalloonBox.app"
for fixture in spring-world spring-centered; do
  "$app/Contents/MacOS/BalloonBox" --offscreen-vrm-spring-check \
    "$spring_run/fixtures/$fixture.vrm" "$spring_run/$fixture"
done
```
