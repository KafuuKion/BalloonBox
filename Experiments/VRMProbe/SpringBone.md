# VRM发束与全局暂停

原生Swift求解器读取`VRMC_springBone`的关节链、刚度、阻尼、重力、可选的`center`以及球形和胶囊碰撞器。尾点使用两个历史位置计算惯性，按源骨长约束。中心模式在中心节点坐标系中保存尾点，重力仍在世界坐标中作用。按每条发束的分组引用处理碰撞，由碰撞器节点的当前姿态将偏移和轴端点变换到世界空间，再用碰撞器半径加上关节的`hitRadius`约束尾点。[VRM 1.0弹簧骨规范](https://github.com/vrm-c/vrm-specification/blob/master/specification/VRMC_springBone-1.0/README.md#springbone-algorithm) · [关节默认值](https://github.com/vrm-c/vrm-specification/blob/master/specification/VRMC_springBone-1.0/schema/VRMC_springBone.joint.schema.json)

## 离屏实测

两份自制VRM包含同一条双段发束、逆绑定矩阵和六个实际蒙皮顶点。世界与头部中心两种模式的发梢在14步后均下降约29.5厘米，两段保留0.30米和0.28米的骨长。运行中的世界空间链跟随位移发生拖尾，随后接近同一重力平衡，末端偏差收回约28.1厘米。头部中心模式的历史随整体平移。

独立求解器检查向暂停的模拟提交累计40秒时长，模拟保持14步。调整头部位置和旋转后，脸部和已有弯曲的发束随编辑即时更新。恢复时零时间仍保留暂停画面，下一个固定步的蒙皮顶点与零等待对照逐点相同，且与重置后的发束不同。

## 与摄影入口的接点

摄影人物随`SceneState`创建和清除唯一发束状态，使用现有场景时钟。场景暂停时只应用人物布置和姿势编辑，以当前碰撞器重算显示位置，保留两份尾点历史和剩余的分步时间。手动姿势与视线先生成当前节点矩阵，再转换到世界空间求解，结果转回人物模型空间交给现有蒙皮。`center`按文件有效声明逐链使用，未声明的链继续在世界空间保存历史。

轻量预览完成一帧后读取最新姿态。每次写实静帧请求只取一份节点与表情快照。渲染和取帧不消耗模拟时长。

2026-11-26锁屏时，同一签名应用用两份原夹具各实际等待至少40秒。两份模型在第14步时发梢均下降约29.5厘米。暂停后移转人物并转动头部，发梢相对暂停前移动约54.1厘米，脸部、预览和静帧同步更新。等待期间和零时间恢复时保持第14步，顶点与像素逐项一致。首个有效恢复步到第15步，六个发束顶点与单步参考计算的最大误差分别为0.57和1.06微米。移除并在暂停中重新导入后，计数为0，顶点与初始帧一致。

## 球形和胶囊碰撞实测

两份自制VRM共用几何、蒙皮和头姿。金色发束引用球形分组，紫红色发束引用胶囊分组，绿色发束不引用碰撞器。对照文件只移除前两束的分组引用。碰撞半径为8厘米，尾点半径为1.8厘米，来自夹具。

2026-11-26签名应用无窗口运行24步。对照的前两束尾点进入各自碰撞边界约9.32厘米。启用分组后，两束最小间隙均在0.2微米的浮点误差内，胶囊接触点在轴段中点。未分组发束的6个顶点全程与对照逐点一致。轻量预览和写实静帧均显示前两束偏转。

暂停后转头11°，同时转动和移动人物。发束随头部刚体变换，碰撞间隙变化小于1微米。零时间恢复保持第24步，顶点逐点一致。暂停期间两次向场景传入30秒，首个有效恢复步仍只推进至第25步，与立即恢复对照逐点一致。该步发束顶点最多移动3.12毫米，已绑定尾点的最小间隙在1微米的浮点误差内。

1.0签名应用验收覆盖文件指定的球形和胶囊尾点接触、分组选择及摄影蒙皮。扩展碰撞形状、复杂多重接触、MToon和完整角色待验收。

## VRM 0.x发束和配饰

`extensions.VRM.secondaryAnimation`的`boneGroups[].bones`列出根节点。导入后按节点树顺序处理各根节点及其后代。每个骨段用第一个子节点定尾点，叶节点沿父节点到自身的方向在局部坐标系中延长7厘米，单叶配饰也可参与。每组使用文件的`stiffiness`、`gravityPower`、`gravityDir`、`dragForce`和`hitRadius`，缺省分别取1、0、向下、0.4和0。没有`center`或值为`-1`时用世界空间。球形碰撞器按原始分组索引绑定，节点局部偏移的Z分量按0.x规范翻转，重力使用声明的世界方向。0.x与1.0在导入后共用蒙皮、时钟、暂停状态、撤回和存档入口。[VRM 0.x骨链格式](https://github.com/vrm-c/vrm-specification/blob/master/specification/0.0/schema/vrm.secondaryanimation.spring.schema.json) · [0.x碰撞格式](https://github.com/vrm-c/vrm-specification/blob/master/specification/0.0/schema/vrm.secondaryanimation.collidergroup.schema.json) · [UniVRM末端处理](https://github.com/vrm-c/UniVRM/blob/master/Packages/VRM/Runtime/SpringBone/Logic/SpringBoneSystem.cs) · [Pixiv 0.x导入](https://github.com/pixiv/three-vrm/blob/dev/packages/three-vrm-springbone/src/VRMSpringBoneLoaderPlugin.ts#L307-L397)

0.x支持范围为可解析、非重叠的根节点子树及标准球形碰撞器。中心取该节点求解前的姿态，弹簧产生的二次旋转不作为中心运动。零长骨段、非标准扩展碰撞器和自定义作者参数超出当前范围。无效节点或分组引用会显示发束声明提示，并保留人物原姿态。非均匀缩放、互相驱动碰撞器及与原工具的逐帧一致性需要角色对照验收。

### Alicia Solid作者原件

2026-11-26在`a376584`上用UniVRM弹簧骨测试引用的Alicia Solid原件实跑。GLB元数据标明VRM 0.0、导出器UniVRM 0.51.0、作者DWANGO。原文件为7,878,712字节，SHA-256为`237bb02efadf8c13a114af91dd8e860173081457dee87017e51011c448d05dc2`。原件按附带条款仅保存在本机临时目录。[UniVRM官方原件](https://github.com/vrm-c/UniVRM/blob/master/Tests/Models/Alicia_vrm-0.51/AliciaSolid_vrm-0.51.vrm) · [UniVRM引用原件的测试](https://github.com/vrm-c/UniVRM/blob/master/Packages/VRM/Tests/VRMSpringBoneTests.cs) · [作者条款](https://3d.nicovideo.jp/alicia/rule.html)

- 生产读取器导入143个节点和12个网格。作者声明的3组骨链共18个根节点，展开为48个骨段，包含发束、左右丝带和裙摆。6组碰撞器共14个球，挂在头、双手、髋和双腿上。
- 角色原地运行12步时，最小尾点间隙约1.68毫米。随后在12个固定步内沿X轴移动15厘米，保留作者绑定时，末步所有尾点与所绑定球面在1微米容差内无穿入。内存对照只取消分组引用，末步有13对尾点与球面发生穿入，最深64.09毫米。两种求解中16个尾点的位置相差超过1微米。
- 原件经生产人物入口导入并运行12步，52,849个蒙皮顶点中有4,593个移动超过1微米，最大位移4.18毫米。暂停后保持相同顶点和步数，移位后恢复撤回快照以及序列化后重开人物检查点均逐点一致。此次验收覆盖命令行求解、蒙皮与人物状态。

### Alicia Solid签名应用

- 已有签名版`31a5ebd`与主线`2764bb4`的应用源码一致。其`--offscreen-vrm-limb-history-check`直接导入Alicia原件，腕、踝、膝摆姿及撤回和重做均通过。
- 独立签名验证版沿用该产物，只重新编译离屏命令入口和发束验证文件。隔离入口通过工作区导入同一原件，保持人物摆位，从暂停第0步运行至第12步。摄影输入包含31,798个三角面及52,849个蒙皮顶点，顶点最大位移为4.18毫米。回执为`spring-import-photo.json`。
- 在已解锁的Mac会话中，同一签名版用默认受限命令环境执行时，空棚的Core Image延迟16位Display P3转换返回空结果，日志记录`kIOSurfaceMethodSetCoreVideoBridgedKeys failed: 10000003`。在同一会话以获准的本机离屏方式执行，空棚和角色均可输出SDR。两次使用的可执行文件SHA-256为`2577cb61cc1cae339120364912d2e1e4247552771bceda50f40de0177165ef12`。
- 签名版输出两张576×384的同机位PNG。暂停帧相对空棚有10,893个可见角色像素，第12步相对暂停帧有1,471个变化像素，位于发束和裙摆所在区域。独立回读两张PNG复核了计数。暂停帧SHA-256为`5e9b47d80c8bb8d4cad8eda7a09b3ac06db3d93e8835cc25ad9a65171a8f277d`，第12步为`095fbc8b8c4e8a287b05b5a61c6e5e46e6dafd9bdc983eece83200c9e04d7400`。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-vrm-spring-photo "$alicia" "$output"
```

命令先写网格回执，再输出同机位的暂停与步进图像及像素计数。只需网格回执时可追加`--geometry-only`。Alicia原件一直由本机临时路径引用。

### 0.x轻量复跑

2026-11-26自制文件生成4个发束骨段和1个配饰骨段。未绑定对照的发束尾点进入球形碰撞边界84.42毫米，绑定后间隙约0.015微米，未绑定的配饰尾点逐值一致。中心索引`0`和后代中心均使用声明的坐标系。人物暂停后仍保持第1步，恢复撤回快照和重开人物检查点时，蒙皮顶点逐点一致。非法分组与缺省声明分别进入提示和普通原姿态路径，1.0对照仍生成2个骨段。

命令使用生产VRM读取、求解、蒙皮和人物历史代码，生成的夹具和可执行文件放在临时目录。检查包含单叶配饰、分支发束、分组球形碰撞、中心节点、暂停、撤回与重做所用的快照、人物存档和1.0末端对照。执行过程只检查矩阵和网格顶点。

```sh
legacy_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-LegacySpring.XXXXXXXX")"
python3 Experiments/VRMProbe/make_legacy_spring_fixture.py "$legacy_run/fixtures"
python3 Experiments/VRMProbe/make_spring_bone_fixture.py "$legacy_run/fixtures"
swiftc -j 1 -swift-version 6 -warnings-as-errors -disable-sandbox -module-cache-path "$legacy_run/modules" \
  Sources/BalloonBox/{FixedCameraPhoto,PhotoProjection,PhotoMaterial,PhotoLighting,LinearPhotoImage,PhotoCaptureMetadata,PhotoCameraExif,PhotoCompositionMetadata,CameraLens,PhotoAreaLight,PhotoDepthEditing,PhotoDepthLasso,PhotoDepthTransition,PhotoCameraAdjustment}.swift \
  Sources/BalloonBox/{SceneDocument,VRMAvatar,VRMDocument,VRMLookAt,VRMSpringBone,VRMAnimation,VRMHandPose,VRMLimbPose,VRMPosePreset}.swift \
  Sources/BalloonBox/{ExperimentalMembrane,MembraneContact,MembraneDisplay,DonutAirChamber,ImportedLocalMembrane,ImportedDoublePressMembrane,ImportedRigidContact,ImportedRotationContact,ImportedModel,HeartPreviewMesh}.swift \
  Experiments/VRMProbe/check_legacy_spring.swift -o "$legacy_run/check_legacy_spring"
"$legacy_run/check_legacy_spring" "$legacy_run/fixtures"
```

## 复跑

在仓库根目录运行。样件、可执行文件和PNG都在项目外的临时目录。

```sh
spring_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-SpringBone.XXXXXXXX")"
python3 Experiments/VRMProbe/make_spring_bone_fixture.py "$spring_run/fixtures"
swiftc -swift-version 6 -warnings-as-errors -disable-sandbox -module-cache-path "$spring_run/modules" \
  Sources/BalloonBox/{FixedCameraPhoto,PhotoProjection,PhotoMaterial,PhotoLighting,ImportedModel,SceneState,SceneDocument,VRMAvatar,VRMDocument,VRMLookAt,VRMSpringBone}.swift \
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

下面用同一签名应用复跑球形和胶囊夹具，输出逐束最小间隙、暂停恢复对照、轻量预览和写实静帧。

```sh
collider_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-SpringCollider.XXXXXXXX")"
python3 Experiments/VRMProbe/make_spring_collider_fixtures.py "$collider_run/fixtures"
"$app/Contents/MacOS/BalloonBox" --offscreen-vrm-spring-collider-check \
  "$collider_run/fixtures/spring-colliders.vrm" "$collider_run/fixtures/spring-collider-control.vrm" "$collider_run/output"
```
