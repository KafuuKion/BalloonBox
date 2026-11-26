# BalloonBox

面向Apple Silicon Mac的原生3D工作区。0.1提供场景层级、3D视口和检查器，可布置气球、预设碰撞物体和导入的USDZ物体。

## 工作区布局

工具栏的「场景层级」和「检查器」分别控制两侧面板。拖动分隔线可调整宽度。BalloonBox会保存面板的显示状态和宽度，下次打开工作区时自动恢复。

选中物体后点3D视口左下方的「聚焦选中物体」，相机会按它的尺寸和视口比例取景。滚轮或捏合可以继续靠近或拉远，再从「摄影」打开场景摄影。已有照片背景继续使用导入时的固定机位。[近摄复跑](Experiments/FixedCameraDepth/README.md#工作区近摄)

点击3D视口后用方向键平移，或按住鼠标中键拖动画面。`+`和`=`拉近，`-`拉远。用`⌘Z`撤回最近的工作区编辑，用`⌘⇧Z`重做。工具栏「操作历史」可一次跳回多步，也可更改保留步数。文本框有焦点时，撤回和重做优先作用于正在编辑的文本。[视角、焦点和历史](Docs/Action-History.md)

查看气嘴等局部时，右键点按模型表面，选择「以此处为观察中心」。当前画面保持原样，下一次拖动环绕时以该表面点为中心。再次使用「聚焦选中物体」可回到整件中心。[表面取点复跑](Experiments/FixedCameraDepth/README.md#表面观察中心)

通过工具栏的「场景文件」选择「保存项目…」或「打开项目…」。`.balloonbox.json`记录场景布置、工作区与摄影配置、可继续计算的物理状态，通过本机书签引用资产原件。保存完成后沿用原运行或暂停状态。打开后保持暂停，点击「继续物理」后从存档状态接着计算。场景层级中显示「资源未找到」的USDZ对象可就地选择「重新关联…」，恢复原来的摆位。[存档格式与无窗口复跑](Docs/Scene-Document.md)

## 导入3D物体

从工具栏的「添加对象」选择「导入3D物体…」，打开本地`.usdz`文件。模型按导入尺寸放入当前场景并自动选中。可以直接拖动，也可以用移动轴、旋转环和检查器布置。全局暂停时仍可完成这些操作。

当前支持USDZ中的静态可见网格。自由气球与USDZ道具的离散刚性接触查找原网格三角面，保留贯孔和组件间隙。导入内容随当前会话保留。[真实模型的接触复跑](Experiments/FiniteTriangleContact/README.md#导入usdz的刚性接触)

从「添加对象」选择「导入USDZ气球…」，可把本机静态USDZ作为气球布置。导入时按原尺寸保留网格和节点，默认固定在模型包围盒中心。全局暂停时仍可移动、旋转和切换固定。解除固定后，与USDZ道具按两者原网格判断接触，地面和内置碰撞物体沿用中心球形代理。视口和摄影使用同一原网格。[Heart Normal #2来源与无窗口复跑](Docs/Heart-Normal-2-Static-USDZ.md)

选中内置气球后可在检查器开启「试验膜碰撞」。试验膜直接用导入USDZ中可识别的闭合凸面求接触，保留分离网格之间的空间。完整通过校验的导入物体也为自由气球的中心球形代理提供实际接触面。固定中心时，试验膜仍可被移动的平台压弯；全局暂停允许继续布置。3D视口和摄影共用同一份Heart P3形变网格。[范围与无窗口复跑](Experiments/FiniteTriangleContact/README.md#scenestate试验膜)

把已校验的Donut P r866作为USDZ气球导入，固定中心时可在检查器开启「局部试验膜」。用闭合USDZ道具压住并沿外膜移动，局部形变随接触点迁移，内外膜一起移动，撤去道具后回弹。3D视口和摄影使用同一份形变。[Donut双膜复跑](Experiments/FiniteTriangleContact/README.md#donut-局部试验膜)

Donut的「试验气室」默认为「开放」。选择「封闭」时，程序从当前真实内壁体积封存气体，检查器显示容积和相对气压。宽压具从一侧压入时，封闭试验可以让另一侧的内外膜一起外移。气嘴和环孔仍显示原网格。可暂停布置道具，并保存或继续封闭状态。[宽压具离屏对照](Experiments/FiniteTriangleContact/README.md#donut-试验气室)

## 摄影背景

在3D视口的「相机视角」中可输入35mm等效焦距或垂直视角。摄影画面点「镜头」也可调整取景，景深关闭时同样可用。导入照片时，「按照片EXIF调整相机」默认开启；取消勾选可沿用当前设置。带可用深度标定的照片保留标定机位。导入后可单独撤回或重做这次相机调整。[镜头与照片导入](Experiments/FixedCameraDepth/Lens.md#照片导入与相机视角)

先在3D视口布置对象和相机，再从「摄影」选择「导入照片背景…」。系统能解码的普通图片按平面背景显示。带可用深度或视差的HEIF走遮挡路径。预览使用完整定向后的照片画幅，并固定导入时的机位。

相对深度照片可点选一个已知相机深度的位置，输入米值并点「对齐深度」。对齐前可以照常使用平面背景。通过「显示固定机位预览」切回3D视口继续布置，或从预览点「更新预览」重新合成当前场景。几何预览覆盖气球、球体、方块和可读取三角面的静态USDZ物体。导入物体沿用原网格、尺寸和场景姿态。两侧工作区和模拟仍可使用。[无窗口复跑](Experiments/FixedCameraDepth/README.md)

带深度的照片可在固定机位预览点击「编辑深度」。在原照片与深度叠加之间切换，点选可靠的表面取样，再拖动笔刷写入选定深度。「恢复原深度」可刷回局部原值，「撤销一笔」可撤销上一次操作。相对深度可先修正再对齐，对齐后可切到「遮挡」查看实际合成。可绘制多边形选区限制笔刷范围，调节边缘柔化，并选择保留原有深度起伏。「两点渐变」可用同一表面的两处取样重建选区内的深度过渡。项目保存修正值和原照片引用。[实拍修正与复跑](Experiments/FixedCameraDepth/Depth-Editing.md)

「摄影」中的「写实静帧」按原图画幅渲染当前场景。选中有实际内外壁的USDZ后，可在「选中USDZ的摄影材质」选择「透明膜测试材质」或「Round P柔亮粉色」。两种设置都查询同场物体的反射、透射与遮挡。粉色设置让受光表层呈现柔亮粉色，同时按光在膜内实际走过的长度计算吸收。关闭「写实静帧」即可回到几何预览。[光路与无窗口复跑](Experiments/FixedCameraDepth/README.md#round-p柔亮粉色)

「摄影」中的「HDR渲染」默认开启，轻量预览和写实静帧都使用原照片的宽色域和高光。关闭后可以在SDR画面下继续布置和调光；项目保存当前开关，重新打开HDR即可查看编辑后的高光。点画面下方的「保存轻量预览…」或「保存写实静帧…」，选择「HDR HEIC（含深度）」可在一张10位HEIC中保存画面和最终可见表面的深度。没有可用深度时显示「HDR HEIC（仅颜色）」。选择「SDR PNG」可保存sRGB副本。两个选项均可在HDR关闭时使用。导出面板中的「携带背景照片的拍摄信息（EXIF）」首次默认开启，应用记住最近的选择。[深度与EXIF实测](Experiments/FixedCameraDepth/README.md#单文件hdr与深度) · [iPhone实拍HDR复跑](Experiments/FixedCameraDepth/README.md#iphone-hdr摄影)

导入照片后，可在「照片估光」启用主光和补光的相对初估。可以调整主亮区位置、主光相对强度、主光和补光色调及补光比例，再点「应用」，也可还原初估或关闭。虚拟物体挡住主光时，会在同场虚拟接收面形成阴影，阴影内仍保留补光。背景照片继续按原像素与已配准深度合成。[估光与阴影复跑](Experiments/FixedCameraDepth/README.md#照片估光)

已注册局部接收面时，可在原照片上标记同一物体的地面接触点与落影点，校正主光水平方向。校正后保留此前设置的仰角、色调、补光比例及面积光参数。[落影校正复跑](Experiments/FixedCameraDepth/README.md#用地面投影校正主光)

点「镜头」开启景深。可在同一光圈下独立扩大近侧和远侧清晰范围，也可调整光斑与像场。纯3D摄影可显式设置取景；沿用物理镜头时由焦距和传感器尺寸决定取景。已标定照片依原投影。镜头设置随项目保存，摄影导出使用已完成的带景深画面。[镜头设置与离屏复跑](Experiments/FixedCameraDepth/Lens.md)

## 3D摄影布景

通过「添加对象」导入USDZ，在检查器打开「用作摄影布景」。在视口拖动布景表面可环绕相机，从层级选中后仍可用手柄或检查器调整整体位置和角度。角色可切回普通道具，保留原网格和组件碰撞代理。

从「摄影」打开「显示场景摄影」即可使用现有工作区相机、布景、气球和其他对象。可回到3D视口调整机位后重新打开，轻量预览和写实静帧都按同一场景计算遮挡。导入照片后仍使用导入时的固定机位。[多组件布景无窗口复跑](Experiments/FixedCameraDepth/README.md#3d摄影布景)

## VRM人物

从「添加对象」选择「导入VRM人物…」，打开本地`.vrm`或`.vrm.glb`。人物与气球一起出现在3D工作区。可从层级或视口选中人物，用手柄或检查器调整位置和旋转，再到「人物设置」编辑骨骼、表情和视线。暂停物理时仍可布置。可从「摄影」导入人物或打开当前场景摄影，预览和写实静帧使用同一份姿势网格。[离屏复跑与验收范围](Experiments/VRMProbe/README.md)

使用「场景文件」保存后，可重开原VRM人物并在原机位下继续调整摆位、骨骼、表情和视线。场景文件用本机书签引用VRM原件。[场景文件与复跑](Docs/Scene-Document.md#恢复vrm人物与姿势)

带内嵌PNG或JPEG的人物可显示底色纹理。摄影读取文件声明的透明模式，并用MToon的底色和阴影参数着色。3D工作区沿用同份网格及原纹理，使用RealityKit基础材质。[VRM材质范围](Experiments/VRMProbe/README.md#真实角色基础材质)

VRM 1.0发束跟随场景物理，按文件分组使用球形和胶囊碰撞器。全局暂停时可继续布置人物和头部，发束按当前姿势更新。写实静帧使用发起渲染时的人物姿态。[发束范围与无窗口复跑](Experiments/VRMProbe/SpringBone.md)

## 构建和初步验收

使用macOS 26和Swift 6.2或更新版本。以下命令在系统临时目录打包原生`.app`，执行临时签名、场景与网格自检，最后输出应用路径。

```sh
bash Scripts/build_app.sh
```

受管工具会话若限制SwiftPM创建嵌套沙盒，使用`bash Scripts/build_app.sh --disable-sandbox -Xswiftc -disable-sandbox`。

在能访问Metal的本机桌面会话中，用构建输出的应用路径执行以下命令。它在隐藏窗口模拟指针事件并生成实际RealityKit视口截图。

```sh
app="/path/to/BalloonBox.app"
"$app/Contents/MacOS/BalloonBox" --offscreen-check "${TMPDIR:-/tmp}/BalloonBox-offscreen.png"
```

布局可单独在无窗口条件下复验。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-layout-check
```

在仓库根目录执行以下命令，用自带的双平台样例生成实际USDZ并复跑导入验收。应用和生成文件都可留在系统临时目录。

```sh
sample_dir="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-USDZ.XXXXXXXX")"
cp Tests/Fixtures/ContactPads.usda "$sample_dir/"
(cd "$sample_dir" && /usr/bin/usdzip --arkitAsset ContactPads.usda ContactPads.usdz)
"$app/Contents/MacOS/BalloonBox" --offscreen-import-check "$sample_dir/ContactPads.usdz" "$sample_dir/contact.png"
```

## 现场验收清单

1. 在获准进行可见验收时打开应用。检查初始选中的气球、检查器的「固定几何中心」以及工具栏的「暂停物理」。分别调整两侧面板的显示状态和宽度，重新打开应用确认恢复。
2. 暂停后，添加球体或方块并点选。用移动工具直接拖动物体，或拖动各轴手柄。切到旋转工具后沿各轴圆环拖动。检查器也可输入位置与角度。
3. 拖动背景环绕场景，滚动或捏合缩放。解除气球固定，确认暂停期间保留布置，继续后气球受重力和碰撞影响。重新固定后仍可移动气球。
4. 暂停时导入双平台USDZ，确认层级、视口点选和检查器一致，并可布置和旋转。将自由气球放在一块平台正上方后继续物理，观察代理接触。

场景的Y轴向上，位置单位为米，旋转输入单位为度。0.1使用模型包围盒中心作为枢轴。Heart P3使用轻量几何和预览材质，碰撞采用几何代理。当前开发状态和验收证据见[开发进展](Docs/Progress.md)。

## 需求文档

- [现行需求v0.3](Docs/BalloonBox-Requirements.md)的A区记录用户明确要求与约束，B区记录阶段判断和技术方案。同步SHA-256 `9d50db58788c50a9b327fa5536c63780f5f1882a3e3fcb6d81fec430749615aa`。[Drive原件](https://drive.google.com/file/d/12HosPaETAOC7jWlMMnc-1ogYF8vJHq84/view)
- [变更历史](Docs/BalloonBox-Requirements-History.md)按轮次追加有明确来源的需求变更。同步SHA-256 `98a057ee0c1f68ae40acc7fb599ebd12d60b4b7a2eb0a189802d94ad6e31eaff`。[Drive原件](https://drive.google.com/file/d/19y-fZbaFOwQciNeymvIhtrf5LEiwj3qQ/view)
