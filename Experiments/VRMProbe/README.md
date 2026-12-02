# BX-07｜VRM摄影与离屏验证

## 产品摄影预览

「添加对象」和「摄影」均可导入`.vrm`和`.vrm.glb`。每次导入将人物按源尺寸放到现有场景物体右侧并选中。可以在层级、视口或摄影的「人物设置」切换人物。原生Swift读取GLB并以CPU计算蒙皮和表情变形，随后将模型三角面送入与气球、USDZ和照片共用的机位与深度比较。VRM 0.x前向为−Z，导入时绕Y轴旋转180°，统一至1.0的+Z前向。[VRM坐标约定](https://vrm.dev/en/vrm/gltf/vrm10_details/) · [glTF 2.0二进制格式和蒙皮](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html)

在仓库根目录生成两版同源人形夹具，并用签名应用复跑。可额外传入[固定机位深度实验](../FixedCameraDepth/README.md)生成的`depth.heic`，使用能访问系统HEIF解码服务的本机运行权限。

```sh
app="/path/to/BalloonBox.app"
vrm_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-VRMPhoto.XXXXXXXX")"
python3 Experiments/VRMProbe/make_photo_fixtures.py "$vrm_run/fixtures"
"$app/Contents/MacOS/BalloonBox" --offscreen-vrm-photo-check "$vrm_run/fixtures" "$vrm_run/output"
```

夹具由本项目生成，包含17个三角面、归一化整数蒙皮权重和稀疏嘴部表情。签名应用在同机位读取两版的`joy`和`happy`。人物在前时遮住气球的7,787个重叠像素，人物在后时气球遮住人物的7,270个重叠像素。暂停物理期间，手动旋转左上臂和改变表情各自产生新渲染，自由气球保持原位。两版叠加姿势和表情后的PNG逐字节相同，SHA-256为`7c60261f2342bdf975ca775e7da8afdf6ab20b557c1637c4b18cd7f67947a43f`。截断文件导入失败后保留已有模型。

同一入口读取深度HEIF并按参考点对齐深度后，照片近处遮住2,905个人物像素、远处保留3,956个。原有PNG背景、深度和视差的三张应用回归图与加入人物前逐字节一致。像素计数适用于本组夹具和机位。

VRM 1.0发束接入文件自带的球形和胶囊碰撞器。0.x发束和配饰使用同一求解入口，Alicia Solid原件已通过命令行碰撞及签名应用的导入、摆姿撤回、弹簧步进和SDR摄影。完整MToon和扩展碰撞器待验收。[发束碰撞与全局暂停](SpringBone.md)

### 保存和应用人物姿势

双手可以分别套用快捷手势，再继续逐骨编辑。[摄影手势与复跑](HandPoses.md)

摄影画面的「拖动摆姿」可分别移动手腕、脚踝并调整屈膝方向，摆姿随项目保存。[手腕操作](ArmPosing.md) · [腕腿联验](LegPosing.md#签名应用无窗口复跑)

选中VRM，在「人物设置」的「姿势文件」点「保存姿势…」，将当前骨骼局部旋转和手调表情强度保存为`.bbpose`。在同一或另一场景选中具备对应骨骼和表情的人物，再点「应用姿势…」。该入口也接受已有的`.balloonbox-pose.json`或以`.json`结尾的旧姿势文件。应用会替换当前的手调骨骼与表情，摆位、朝向、场景视线目标、机位、照片和灯光沿用目标场景设置。[VRoid摄影姿势保存与加载参考](https://vroid.pixiv.help/hc/en-us/articles/13040108436761-How-to-Save-and-Load-Poses)

要将锚点移到同一 VRM 原件的另一份摆姿，在「人物设置 → 人物锚点」点「仅保存人物锚点…」。应用这个版本 3 的 `.bbpose` 时，会替换目标人物的锚点组，包括已停用的锚点，并保留目标的骨骼、表情和发束暂停状态。找不到同源人物时需导入或重新关联原件。用 ⌘Z 可恢复应用前的锚点组。普通「保存姿势…」仍会记录完整手调姿势；骨骼和表情均为空时，应用它会清除目标人物的手调值。

2026-11-26签名应用用两个独立导入的官方Twist无窗口复验。193字节的文件保存了两处骨骼旋转和一项表情。目标场景在暂停时修改第二套姿势，静帧改变1,480个像素。应用原姿势后，24,951个顶点回到同一摆位下的手调对照，384×288的PNG逐字节一致。目标场景的摆位、朝向、视线、两个机位、照片和手调灯光保持一致，发束步数仍为0。含目标人物缺失通道的姿势在应用前被拒绝。

使用下文固定哈希的Twist原件和一张可估光的照片复跑。生成的姿势、照片对照和验收记录留在系统临时目录。

```sh
pose_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-VRMPosePreset.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-vrm-photo-check "$twist" "$pose_run" "$photo"
```

### 选取VRM动作的摄影时点

选中人物，在「人物设置」的「动作时点」导入`.vrma`。拖动滑块选取要拍的那一刻，人物保持该时点。手动骨骼旋转叠加在动作上，表情和视线仍可独立调整。点「清除动作」回到已编辑的手动姿势。当前读取文件首段的人形骨骼旋转，支持线性和阶梯插值。[VRM Animation骨骼转换规则](https://github.com/vrm-c/vrm-specification/blob/master/specification/VRMC_vrm_animation-1.0/how_to_transform_human_pose.md)

应用时点时一并计算人物声明的对准和滚转约束。Twist用它们让肩部、袖口等辅助骨骼跟随对应的人形骨骼。[VRM节点约束规则](https://github.com/vrm-c/vrm-specification/blob/master/specification/VRMC_node_constraint-1.0/README.md)

复验使用下文固定哈希的pixiv Twist原件，以及固定版本公开转存的`success-cheer.vrma`。转存清单标注作者为へすい（rerofumi），链接到作者以CC0发布的动作包。下载文件559,496字节，SHA-256为`88123be97c20633b926b911c1904aae3cdc790c5416b39788b753749ba087afb`，与转存清单一致。模型、动作文件和验收静帧放在系统临时目录。[作者发布及许可](https://booth.pm/ja/items/5527394) · [固定版本动作文件](https://github.com/SanHsien/voxavatar/blob/b73a9ac7eeda4059d29714473877f799ad1d5041/public/assets/animations/success-cheer.vrma) · [固定版本作者及许可清单](https://github.com/SanHsien/voxavatar/blob/b73a9ac7eeda4059d29714473877f799ad1d5041/public/assets/manifest.json)

2026-11-26签名应用在无窗口模式下读取了21.5秒、51条骨骼旋转轨道。Twist在3.87秒和13.33秒的576×384静帧相差14,425个像素，两张图中的袖口随上臂转动。暂停期间发束步数为0，保持时点的PNG逐字节一致。在13.33秒微调手腕改变341个像素，时点保持原值。清除动作后，手动姿势、表情和静帧与导入前一致，人物摆位、朝向、视线和机位保持一致。输出含静帧与`vrm-animation-check.json`。

主线使用线性摄影合成后，以同一Twist和VRMA签名复跑。两个时点的静帧相差14,543个像素，同一时点的手调改变357个像素。暂停发束仍为0步，保持和清除的画面逐像素一致，人物摆位和机位保持一致。

```sh
motion_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-VRMAnimation.XXXXXXXX")"
motion="/path/to/success-cheer.vrma"
"$app/Contents/MacOS/BalloonBox" --offscreen-vrm-photo-check "$twist" "$motion_run" "$motion"
```

#### 随项目保存与重开

「场景文件 → 保存项目…」记录动作原件的macOS文件书签和SHA-256、所选秒数、手动骨骼旋转及表情。重开先恢复所选动作姿势及手动调整，再恢复发束的暂停画面。动作暂不可读取时，「人物设置」显示原文件名，仍可编辑手动姿势。再次保存保留原动作的引用和时点，恢复原件后可重新打开项目。

沿用上面的固定版本动作及官方Twist，在两个签名进程中分别写入和重开。只有保存进程接收VRM与VRMA路径，重开进程从存档书签读取两份资源。

```sh
project_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-VRMMotionDocument.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-vrm-photo-check "$motion" "$project_run" "$twist"
"$app/Contents/MacOS/BalloonBox" --offscreen-vrm-photo-check "$project_run/vrm-motion.balloonbox.json" "$project_run"
cmp "$project_run/vrm-motion-selected.png" "$project_run/vrm-motion-reopened.png"
```

2026-11-26签名应用无窗口保存并从另一进程重开39,616字节项目。读取恢复了13.33秒、叠加在动作上的左手腕-17°、表情、视线、机位和发束第8步。重开前后的姿势网格哈希和960×640写实PNG完全一致。重开后修改手腕改变921个像素，所选时点和发束步数保持原值。临时动作副本被同名文件内容替换时，另一个进程仍恢复人物和手动姿势，另存项目逐字节保留原记录。恢复副本的真实字节后，新的进程从另存项目恢复同一张静帧。

主线另用已修正的D84版本5项目复验同档保存。在Twist的13.33秒动作帧应用左手剪刀手、右手握拳，各记录15根手指骨骼的旋转，同时保留左手腕-17°和0.67表情。人物使该构图的14,243个可见深度像素变化，魔方修正点仍为1.009702场景米。重开后，照片修正、两套机位、镜头和HDR显示开关保持一致，轻量预览及写实静帧各自的HDR主图、SDR显示图、可见深度和36,470个三角面的姿势哈希均与保存前一致。重开后恢复右手，左手剪刀手保持；再恢复左手，完整回到同一时点只带手腕和表情调整的网格。回执为`vrma-photo-v5.json`。[D84版本5项目复跑](../FixedCameraDepth/Depth-Editing.md#主线同帧验收)

```sh
v5_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-VRMAPhotoV5.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-vrm-photo-v5-check \
  "/path/to/combined-photo.balloonbox.json" "$twist" "$motion" "$v5_run"
```

### 人物视线

支持模型声明的眼骨和网格表情两种视线。「人物设置」中开启「看向场景目标」并调整世界坐标XYZ。新导入人物默认沿用原姿势与表情，关闭后恢复手动设置。眼骨分内转和外转，表情按上下左右映射。1.0采用当前头骨、静止旋转与模型内偏移计算方向，并支持`overrideLookAt`；0.x沿用UniVRM的头骨原点和范围曲线。依赖眼部纹理或材质变化的表情还需相应渲染支持。[VRM 1.0视线](https://github.com/vrm-c/vrm-specification/blob/master/specification/VRMC_vrm-1.0/lookAt.md) · [VRM 1.0表情覆盖](https://github.com/vrm-c/vrm-specification/blob/master/specification/VRMC_vrm-1.0/expressions.md#procedural-override) · [UniVRM 0.x视线原点](https://github.com/vrm-c/UniVRM/blob/master/Packages/VRM/Runtime/LookAt/VRMLookAtHead.cs#L190-L201) · [UniVRM 0.x范围曲线](https://github.com/vrm-c/UniVRM/blob/master/Packages/VRM/Runtime/LookAt/CurveMapper.cs#L37-L62)

0.x与1.0各用眼骨和表情夹具离屏验收。验收覆盖四向瞳孔坐标、人物移动和转向后对准同一相对位置、清除目标后保留手动姿势，以及1.0表情对视线强度的衰减。向左时，测试眼骨外侧转30°、内侧转10°，两个版本各改变173个投影像素。表情路径的两个版本各改变213个。每种模式的两版图像逐字节相同。像素计数只适用于这些夹具。

在「摄影 → 人物设置 → 视线」可开启「看向摄影镜头」。摄影棚看向当前工作区相机，固定照片看向该照片实际使用的机位。开关默认关闭。开启期间会保留原场景目标、手调骨骼、表情和发束状态，关闭后立即使用原视线。开关随项目保存，旧项目沿用原视线。[VRoid摄影参数](https://vroid.pixiv.help/hc/en-us/articles/900006969003-I-want-to-know-more-about-the-parameters-in-Photo-Booth)

用下文记录的官方Twist，从签名应用依次核对摄影棚的两套机位、固定照片机位、开关和项目重开。

```sh
look_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-VRMPhotoCameraLook.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-vrm-photo-camera-look-check "$twist" "$look_run"
```

2026-11-26签名应用使用官方Twist复验。摄影棚的1.68米和1.37米机位分别匹配把视线手动设到相应镜头位置的对照，跟随与原手调静帧相差99个像素。固定照片沿用导入时的机位，移动工作区相机后静帧逐字节一致。项目重开保留开关、原场景目标、骨骼和表情，固定照片与保存前逐字节一致。关闭跟随后恢复开启前的手调视线静帧。验收记录为`vrm-photo-camera-look-check.json`。

固定摄影机位下，人物开启「跟随摄影相机」时，同一姿势复用最近一次摄影眼点的蒙皮网格。更换摄影眼点、摆位、转身、改表情或改变骨骼姿势时更新网格。手动视线和3D视口使用各自的原有网格。

2026-11-26在`c1af6a2`基线上用官方Twist原件和144×96固定照片离屏对照。首次显示、应用摄影灯光、应用光圈与对焦、移动工作区相机、按冻结请求取出完整质量画面，共5次实际摄影请求，跟随视线的蒙皮从5次减到1次。随后换摄影机位、改变左上臂姿势、关闭再开启跟随。复用前后这9个画面的SDR、线性HDR和可见深度数据均逐字节一致。光圈改动显示在画面上，工作区相机移动期间照片绑定机位保持一致。对照程序仅替换人物实现的对象文件，计数写在临时副本中。调用日志、帧数据和核对脚本保存在本机临时目录`/private/tmp/bb-fixed-photo-avatar.U8I0G5YY`。

在仓库根目录运行。命令读取原生摄影几何和视线代码，生成样件、检查程序和PNG均在系统临时目录。若环境限制Swift宏的嵌套沙盒，可在`swiftc`参数中增加`-disable-sandbox`。

```sh
gaze_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-LookAt.XXXXXXXX")"
python3 Experiments/VRMProbe/make_look_at_fixtures.py "$gaze_run/fixtures"
swiftc -swift-version 6 -warnings-as-errors -module-cache-path "$gaze_run/modules" \
  Sources/BalloonBox/{FixedCameraPhoto,PhotoProjection,PhotoMaterial,PhotoLighting}.swift \
  Sources/BalloonBox/{SceneDocument,VRMAvatar,VRMDocument,VRMLookAt,VRMSpringBone}.swift \
  Experiments/VRMProbe/check_look_at.swift -o "$gaze_run/check_look_at"
"$gaze_run/check_look_at" "$gaze_run/fixtures" "$gaze_run/output"
```

### 写实静帧遮挡

静帧和轻量预览使用同一份完成蒙皮与表情变形的三角面。带材质的VRM使用[真实角色基础材质](#真实角色基础材质)的纹理和覆盖规则。

上述`--offscreen-vrm-photo-check`还会保存`vrm-static-rest-arm.png`和`vrm-static-posed-arm.png`。固定机位、表情和不透明方块，仅将0.x夹具的左上臂绕局部Z轴转90°。2026-11-26以深度HEIF夹具作背景实测，144个像素的中心光线从命中方块改为先命中人物，PNG颜色同步改变。两版原有预览结果仍一致。同一签名包也通过[Round P有限壁厚透射检查](../FixedCameraDepth/README.md#透明膜测试材质)。

## 3D工作区构图

场景层级、视口点选和摄影共用人物ID与世界坐标。移动、旋转及「人物设置」均直接更新同一姿势。摄影和视口从同一不可变快照读取CPU蒙皮网格。RealityKit沿用原工作区相机、光照和变换手柄，重复姿势更新复用原网格资源。视口点选使用分部件包围盒。[RealityKit低层网格](https://developer.apple.com/documentation/realitykit/creating-a-plane-with-low-level-mesh)

选用共享蒙皮网格，沿用现有工作区和摄影计算。引入独立加载器或保留双份状态都会增加姿势和发束历史的同步路径。VRoid Studio摄影参数继续作为控制能力参考。[摄影参数原文](https://vroid.pixiv.help/hc/en-us/articles/900006969003-I-want-to-know-more-about-the-parameters-in-Photo-Booth)

2026-11-26用签名应用在无窗口的RealityKit工作区读取pixiv官方Twist的实际顶点、索引和基础色。13个部件共24,951个顶点、36,470个三角面。改变视线、左上臂姿势、表情和世界XYZ旋转，复用同一个人物ID和RealityKit网格资源。顶点的世界坐标与摄影姿势快照最大相差0.27微米。实际RealityKit射线分别命中人物和气球，并切换层级选中。

暂停期间可移动、旋转和调整人物，未固定的气球保持原位。恢复首步推动Twist原发束顶点最多4.23毫米。自制碰撞夹具单独复跑，暂停保持第8步，零时长恢复保持原姿势，首次推进到第9步。改变当前姿势或恢复后，使用此前冻结快照的摄影合成逐像素相同。原VRM摄影检查的PNG用同一输入复跑，与改动前签名应用逐字节一致。

在可调用本机Metal的终端复跑，命令运行实际工作区的实体和点选查询，生成同景摄影预览及`vrm-workspace-check.json`。验收范围为网格、选中和摄影合成，原生屏幕操作另行验收。

```sh
app="/path/to/BalloonBox.app"
twist="/path/to/Twist.vrm"
workspace_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-VRMWorkspace.XXXXXXXX")"
python3 Experiments/VRMProbe/make_spring_collider_fixtures.py "$workspace_run/fixtures"
"$app/Contents/MacOS/BalloonBox" --offscreen-vrm-workspace-check \
  "$twist" "$workspace_run/fixtures/spring-colliders.vrm" "$workspace_run/output"
```

在复跑命令的输出目录后添加 [Alicia Solid作者原件](SpringBone.md#alicia-solid作者原件)的路径，可继续用真实VRM 0.x和1.0核对同场显示、单独点选、独立手动姿势、导入与移除的撤回／重做、同模型重复加载，以及存档前后同机位画面。复跑生成两人同场的预览和写实PNG，以及可重开的单人物和多人物项目。

## 真实角色基础材质

读取GLB内嵌PNG／JPEG、底色倍乘、纹理坐标及采样边界。摄影在线性空间应用普通glTF的`COLOR_0`，MToon材质按规范忽略顶点色。摄影的MToon基础着色用文件的`shadeColorFactor`、`shadeMultiplyTexture`、明暗转折和过渡宽度。两种摄影模式按实际交点采样。`OPAQUE`忽略纹理透明度，`MASK`丢弃低于阈值的覆盖，`BLEND`按深度混合人物、近物和照片。[glTF材质规范](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html#materials) · [MToon 1.0照明规范](https://github.com/vrm-c/vrm-specification/tree/master/specification/VRMC_materials_mtoon-1.0#lighting)

VRM 0.x的`VRM/MToon`材质也可在轻量预览和写实静帧使用作者的阴影色、阴影贴图及明暗过渡。读取器按glTF材质索引绑定旧声明，将sRGB阴影色和明暗区间换算到摄影材质。缺少阴影贴图时沿用底色贴图。[UniVRM材质迁移](https://vrm.dev/en/univrm1/migrate_vrm0/feature/#mtoon) · [明暗区间换算](https://github.com/vrm-c/UniVRM/blob/master/Packages/VRM10/MToon10/Runtime/MToon10Migrator.cs)

在`b235dbcf`基线上，用[DWANGO的Alicia Solid 0.51原件](SpringBone.md#alicia-solid作者原件)设头部旋转13°与`joy`强度0.64，暂停后在384×256画幅来回切换摄影模式。20个摄影网格部件读到作者MToon。轻量预览和写实静帧分别有4,578和4,975个SDR像素变化，前后对照的摆姿网格及每种模式的可见深度逐值一致，切回轻量预览时输出逐像素一致。同机位参数下，官方Twist 1.0两种摄影的SDR和可见深度均逐值一致。本次用生产导入器、蒙皮及摄影渲染请求的无窗口程序复跑。

VRM 0.x的`_SphereAdd`在两种摄影模式按镜头方向和摆姿法线采样，并把作者MatCap高光叠加到线性颜色。用同一Alicia原件拍摄正面和36°斜侧近景，14个部件共用原件的`Sphere`纹理。正面轻量预览、正面写实静帧和斜侧轻量预览分别有22,246、9,302和20,634个SDR像素受高光影响。三个对照逐像素保留可见深度。切回正面轻量预览后画面和暂停姿势逐值一致。官方Twist的13个MToon部件均无该贴图。验收使用生产导入器和两种摄影渲染请求的无窗口程序。[UniVRM 0.x MatCap着色](https://github.com/vrm-c/UniVRM/blob/master/Packages/VRM/MToon/Shaders/MToonCore.cginc)

VRM 0.x的MToon材质声明透明写深度时，轻量预览和写实静帧的直达相机射线按同一子网格的原三角形顺序处理自遮挡。Alicia原件的刘海材质队列为2550，近处半透明片可阻挡同一子网格中后画的远片。384×256正面近景的轻量预览和标准写实静帧分别有2和3个SDR像素变化，可见深度逐像素一致。将同一个原件后片作为独立普通透明绘制时，轻量预览和单采样写实的定位像素均保留后片颜色。MatCap、作者明暗和暂停姿势一同参与验证。[0.51.0材质导入](https://github.com/vrm-c/UniVRM/blob/1b36bee64749c20c8638a814d7b42df2c70ddf98/Assets/VRM/UniVRM/Scripts/Format/VRMMaterialImporter.cs#L54-L60) · [固定版本的深度测试](https://github.com/Santarh/MToon/blob/95d383bbdb0da00981181e5ccf3d2d8dd89848f8/MToon/Resources/Shaders/MToon.shader#L43-L52)

工作区把共享网格、底色纹理、采样设置和透明模式送到RealityKit基础PBR材质。上传的UV适配其纹理原点。`BLEND`使用独立线性透明度纹理。`MASK`按文件阈值把透明度纹理转换成二值覆盖，保留区域按不透明表面绘制。裁切覆盖采用源纹素的最近邻，线性过滤下的边缘为近似。普通glTF顶点色在两种摄影模式生效，工作区保留其顶点数据。[RealityKit透明输入](https://developer.apple.com/documentation/realitykit/physicallybasedmaterial/opacity) · [RealityKit透明裁切](https://developer.apple.com/documentation/realitykit/physicallybasedmaterial/opacitythreshold)

采用源文件里的纹理及参数继续使用现有共享场景。纯色路径适用于原几何预览。完整第三方渲染需要额外材质、姿势和场景同步。完整应用的界面验收、轮廓、法线贴图、1.0 MatCap、完整MToon光照及跨绘制透明队列另行验证。

2026-11-26签名应用无窗口复跑官方Twist。13个部件都使用原件的内嵌底色纹理，并均声明`OPAQUE`。摄影与RealityKit的网格相同。RealityKit同机位移除纹理后，14,712个像素发生变化。恢复原纹理后，发色、眼睛、鞋和服装可见，人物和气球都留在同场。更改表情后复用同一网格资源和已绑定纹理。

另一份5,536字节的自制VRM使用同一张2×2内嵌RGBA纹理。无窗口的RealityKit、轻量预览和写实静帧均实测`OPAQUE`保留alpha为0的RGB，`MASK`在低于阈值处透出后板、保留区按不透明表面绘制，`BLEND`混合前方纹素和后板。两种摄影模式还核对了普通glTF顶点色与材质倍乘。验收输出`twist-realitykit.png`、`twist-balloon-still.png`、三张夹具图和`vrm-material-check.json`。

合流后，默认签名构建和SwiftPM发布配置均通过同一无窗口入口。额外用调试配置显式传入`-O`时，遮罩验收的独立写实后板对照触发断言。该配置生成的夹具轻量预览和写实合成PNG与发布配置逐字节一致。

从仓库根目录用本机签名应用复跑。Twist使用下文固定哈希的原件。一次生成的5,536字节夹具覆盖三个透明模式和普通glTF顶点色。原件、夹具和截图只留临时目录。

```sh
app="/path/to/BalloonBox.app"
twist="/path/to/Twist.vrm"
material_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-VRMMaterial.XXXXXXXX")"
python3 Experiments/VRMProbe/make_material_fixture.py "$material_run/fixtures"
"$app/Contents/MacOS/BalloonBox" --offscreen-vrm-material-check \
  "$twist" "$material_run/fixtures/material-1.vrm" "$material_run/output"
```

## 公开样本

同一角色的版本对照采用pixiv AvatarSample_A。VRMMetalKit `1.2.1`的模型目录公开提供0.0和1.0，固定提交`2162dd04a03284802fd4bba780ef56cedad435d2`。下一轮用同机位分别测试`joy`与`happy`和不对称姿势，检查朝向、表情和蒙皮。两份模型尚未取得本地文件。[0.0样本](https://github.com/arkavo-org/VRMMetalKit/blob/2162dd04a03284802fd4bba780ef56cedad435d2/AvatarSample_A_0.0.vrm.glb) · [1.0样本](https://github.com/arkavo-org/VRMMetalKit/blob/2162dd04a03284802fd4bba780ef56cedad435d2/AvatarSample_A_1.0.vrm.glb) · [模型许可](https://github.com/arkavo-org/VRMMetalKit/blob/2162dd04a03284802fd4bba780ef56cedad435d2/LICENSE-MODELS.md)

- Twist由pixiv制作，官方清单列出网格表情、骨骼视线、MToon、弹簧骨和约束。项目资料列明VRM Public License 1.0。[Twist原件](https://github.com/vrm-c/vrm-specification/blob/c24d76d99a18738dd2c266be1c83f089064a7b5e/samples/VRM1_Constraint_Twist_Sample/vrm/VRM1_Constraint_Twist_Sample.vrm) · [Twist官方许可](https://raw.githubusercontent.com/vrm-c/vrm-specification/c24d76d99a18738dd2c266be1c83f089064a7b5e/samples/VRM1_Constraint_Twist_Sample/README.md)
- Seed-san由VirtualCast制作，另覆盖表情式视线，同样采用VRM Public License 1.0。[Seed-san原件](https://github.com/vrm-c/vrm-specification/blob/c24d76d99a18738dd2c266be1c83f089064a7b5e/samples/Seed-san/vrm/Seed-san.vrm) · [Seed-san官方许可](https://raw.githubusercontent.com/vrm-c/vrm-specification/c24d76d99a18738dd2c266be1c83f089064a7b5e/samples/Seed-san/README.md)

两件样本的来源固定在`c24d76d99a18738dd2c266be1c83f089064a7b5e`。Twist原件用于工作区检查，10,776,032字节，SHA-256为`12c2b97e95e700783a6a550dc0eee2d7880aeedccef9ae67bc4c5a2f0f2631a2`。文件标记版本为1.0，作者为pixiv Inc.，许可为VRM Public License 1.0。文件仅存于临时目录。Seed-san作为表情视线候选。[官方样本清单](https://github.com/vrm-c/vrm-specification/blob/c24d76d99a18738dd2c266be1c83f089064a7b5e/samples/README.md) · [模型许可字段](https://vrm.dev/en/vrm/meta/license/)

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
