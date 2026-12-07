# BalloonBox 应用部分交接指引（不含物理）

写于 2026-12-06 晚。依据：`claude/audit-and-dev` 的 `25b23a4`；主工作树 `Docs/Progress.md` 里当时还没提交的三条记录（VRM 法线贴图、VoiceOver 补缺、物理代码审查）；`git log --all`。

- 物理部分见 [物理交接指引](Handoff-Guide-Physics.md)，包括充放气气球、凹陷、接触和 BX-34／49／50／57／60。本文不重复。
- 本文的状态说法都注明出处：Progress 的条目名、需求 B 区的 BB-D 行，或源码里的函数和类型名。按名字搜索即可。（2026-12-07 清理：原引 Progress 行号和源码行号，行号随编辑移动，已改为条目名和符号名；第 6 节保留原样。）
- 本文与 Progress 或 B 区冲突时，以那两处为准。把出入记进 Progress，不要改本文了事。

**未合入的分支（已推送到 origin，开工前先看）**：2026-12-06 晚收口时留下四个分支，都未经验证、未合入。完整说明见 Progress「接续方式」。
- 本文相关的两个：
  - ~~`claude/present-bands-wip`（BX-41，3.7 节）~~：2026-12-07 核对后合入（`1e4defc`）。
  - ~~`claude/depth-calibration-wip`（BX-16，3.8 节）~~：2026-12-07 修改、核对后合入（`1e4defc`）。
- 物理相关的两个：`claude/side-carry-wip`，见物理指引；`claude/floor-keep-wip` 已于 2026-12-07 核对并合入（`81d9973`）。
- 合入方式：合到当前工作分支，构建，跑该项的最小核对。观感或手感要实测才知好坏的，用 `BBOX_*` 环境变量（现有例子 `BBOX_OCCLUSION_EDGE`）或设置项做开关合入，默认取证据支持的一边，并在待决事项里请用户验收；不要因为不确定就删掉。

## 0. 开工前五分钟

1. 跑 `git status` 和 `git log --oneline -5`，确认在 `claude/audit-and-dev` 或从它分出的分支上，且工作树干净。worktree 可能停在旧基点。今晚 VoiceOver 子任务的基点就是 12-02 的 `c023d25`，落后 458 个提交，见第 6 节。先把它对齐到工作分支的最新提交。
2. 读 Progress 顶部「2026-12-06 里程碑版本」一节，含「接续方式」。
3. 读本文第 3 节里你要做的那一项，再读它引用的 BB-D 行和 Progress 条目全文。
4. 运行 `uptime`，记下 1 分钟负载。负载高于约 20 时，不做计时和帧率结论（见 1.4）。
5. 先定下这次的最小核对命令再动代码。第 3 节每项都给了命令。

## 1. 在这里怎么工作

### 1.1 文档规矩

- 文档用中文，只写证据支持的话。没跑过的写「未验」；跑过的写命令、输入、负载和数字。
- 三份文档分工：
  - **需求 A 区**（`Docs/BalloonBox-Requirements.md`）只放用户明确说过的话：原话或准确转述、消息出处、适用范围。新要求同时记进《需求变更历史》。你的推测、阈值和实现方式不进 A 区（BX-11；A 区开头说明）。
  - **需求 B 区 BB-D 行**记每个有取舍的实现。左栏写原做法或原因、现做法、依据（规范、成熟软件的做法），右栏写「边界和重审条件」。新编号接最大号，现在到 BB-D66。旧编号不改，也不复用。
  - **Progress 条目**依次写：
    - 标题：需求号、日期、提交号、构建类型、BB-D 号。
    - 方法或改动。
    - 结果：命令、输入、负载、数字。
    - 「未做与边界」。
    - 格式照 Progress「VRM 法线贴图（BX-07……）」那条。
- 证据分三级（Progress「2026-12-06 里程碑版本」一节的「验证层」）：「离屏」是诊断版的隐藏窗口，「前台」是 `--onscreen-*` 的可见窗口，「实机」是用户本人看过或用过。三者不混用。「通过」只指某条命令以退出码 0 结束。
- 没上屏，就不写「流畅」；没经人眼，就不写「观感正确」。

### 1.2 Git

- 只在 `claude/audit-and-dev` 或从它分出的分支上工作。每个提交都要能构建、不破坏现有功能（Progress「接续方式」）。
- 每个里程碑推送一次工作分支，用户已授权（Progress「2026-12-03 08:00 起：用户授权每个里程碑后直接推送……」一条）。不要 force-push，不要 rebase 已推送的提交，不要自己合入 `main`。
- 子任务在独立 worktree 里做，完成后由主会话用 `git merge --no-ff` 合入，现有历史都这样做，如 `5333160`、`96b39be`。
- 提交信息用英文祈使句，括号里写需求号和 BB-D 号，照 `git log` 的样子。
- 不提交构建物、截图、夹具输出、资产原件和大文件（AGENTS.md）。`Docs/BalloonBox-Test-VRM-Handoff/`、各交接包 zip 和 `Docs/WidePad_r866.usdz` 在本机已排除在 Git 外，不要 `git add -f`。

### 1.3 安全边界

- `~/Documents/Dev/BalloonSpace` 只读。可以读它的源码和文档作借鉴，如 BX-54 引用的 `LatexLaw.swift`、BX-56 引用的 `BalloonRenderer.swift`。不写，不建分支，不跑会写盘的命令（BX-58 归纳的「不动它的文件与进程」；用户原话是「避免互相干扰」，是否写成严格只读待决 23 b）。
- 引用 BalloonSpace 时写明提交号，如待决 17 引用的 `ae66b163`。不要依赖它工作树里未提交的状态（AGENTS.md）。
- 不杀不是自己启动的进程。同机还有 BalloonSpace 和其他 agent 的构建与检查在跑。
- 中间产物放项目外（`${TMPDIR}`、`mktemp -d`）。要移走的项目文件放进 `__deprecated/`（不入 Git），不直接删除。
- 用户数据保持原样：内嵌原图、EXIF、HDR 数据都不改写（BX-15、BX-17、BX-18）。

### 1.4 按负载测试

- 构建命令见 Testing-Guide 第 1 节：
  - 诊断版：`BBOX_OFFSCREEN=1 BBOX_CONFIGURATION=release bash Scripts/build_app.sh`
  - 发布版：`bash Scripts/build_app.sh`
- 本机只有 Command Line Tools。`build_app.sh` 自带 SDK 回退（Progress「当前接续」开头「构建：本机只有 Command Line Tools……」一条），不要改它的 SDK 逻辑。
- 每个计时数字旁都写负载：运行前后各跑一次 `uptime`。负载高时，只报同进程比例和不随负载变的计数，如像素差、凹深、失配数（Testing-Guide「在负载下计时」）。
- 带时限的检查失败时，先原样重跑一次。仍失败再查代码。重跑通过也要在记录里写「第一次未过」（Testing-Guide「带时限、高负载下可能不过的检查」）。
- 只跑改动需要的检查。全量回归只在里程碑前、低负载时做。12-06 那次在负载 59–245 下跑了一小时，3 项未过：Round、Treble 充放气是时限项和 BX-50 腔内方块，`--offscreen-shell-check` 是突跳配对的检查口径，其后各自处理（Progress「离屏全量回归（2026-12-06 16:31–17:31，基于 `49e97be`）」）。
- 先用离屏 `--offscreen-*`。只有离屏测不到的才上前台 `--onscreen-*`，如真实指针、焦点环、上屏帧率。本机每分钟自动移动一次鼠标，前台偶发失败先重跑（Testing-Guide 第 4 节）。
- 声称「结果不变」时，用同进程新旧并算、逐位比较（Testing-Guide「优化前后对照」），不拿两次运行的数字目测。
- 负载约 300 时（写本文时就是）：可以构建，可以跑不计时的检查（逐像素比较、退出码），用 `nice -n 10` 减少干扰，法线贴图那次就是这样跑的。所有计时和帧率结论推迟。

### 1.5 待决事项怎么记（`Docs/Pending-Decisions.md`）

- 只记两类：需要用户选择的取舍；只有用户能做的事，如设备、第三方程序、人眼验收。
- 新编号取现有最大号加 1，现在到 22。编号永不改、不复用。
- 每项写：**标题（需求号，日期）**、现状（带数字）、问题、可选项（每项的实际差别和代价）、**现行默认**。照第 17、20 项的写法。
- 记下后按现行默认继续做，不等回复（BX-10、BX-12）。用户答复后：
  - 在该项开头写「（已决：……）」，保留原文。
  - 用户原话按 A 区规矩记进需求文件。
- 有显著取舍时按 BX-12 办：按用户以往反馈先选方案，简述有实际差别的候选和理由，然后直接推进。不按「是否可逆」筛选方案。

### 1.6 借鉴成熟做法（AGENTS.md 末节、BX-28）

- 做具体交互时，主动找成熟软件里对应的做法并直接采用。只有别的路线对 BalloonBox 的这件事显著更好时才偏离，并用实际使用差异说明理由。
- 不为这条另起大调研、测试矩阵或全项目回溯。给子任务派活时也沿用这条。
- 项目里已有的先例，可照它们的格式写 BB-D 行和 Progress：
  - 保存前提交正在键入的值：照 NSEditor `commitEditing`（Progress「保存、关窗、退出、打开项目和操作历史先提交……」）。
  - 撤回、重做、跳转后断开视角合并：照 macOS 文本编辑（Progress「诊断版改用独立标识 `local.balloonbox.offscreen`……」一条）。
  - 灯光列表 ⌫：照 Finder（待决 11）。
  - 尺寸框：照 Blender N 面板的 Dimensions 和 Unity Inspector（BB-D41）。
  - 替换项目前问「保存／不保存／取消」：照 macOS 文稿惯例（待决 1）。
  - 遮挡边缘：引导滤波（He 2010）加 Photoshop「净化颜色」（BB-D26、BB-D30）。
- 图形规范：以规范原文和参考实现定算式。VRM 规范仓库的 `c24d76d` 已在 BB-D59、BB-D60 用过；参考实现是 UniVRM、three-vrm。依据写进 BB-D 行。

### 1.7 子 agent

- 上限有三种说法：BX-13 写每会话最多 16 个；Progress「2026-12-03 约 11:40 额度中断……」一条写「同时最多 2 个（用户指示，永久）」；本机会话记忆写「同时 4–5 个」。用户尚未定哪个现行，见 [待决事项](Pending-Decisions.md) 第 23 项 c。按最紧的那个办，开新 agent 前先问主会话。
- 每个子任务用独立 worktree，写入范围互不重叠。简单任务用较小的模型。

## 2. 应用地图

`Sources/BalloonBox/` 是一个 Swift 目标，共 191 个文件。`*Check.swift`、`OffscreenCommands.swift`、`Onscreen*.swift` 只编进诊断版（`BALLOONBOX_OFFSCREEN`），发布版不含。下面只列应用部分。物理文件（`ShellDent`、`OpenBalloon`、`Round*`、`Shell*`、`Inflation*`、`Membrane*` 等）见物理指引。

### 2.1 工作区界面

| 内容 | 文件 | 说明 |
| --- | --- | --- |
| 应用、菜单与撤回命令 | `BalloonBoxApp.swift`、`WorkspaceUndoCommands.swift` | |
| 主视图、检查器、场景列表 | `WorkspaceView.swift`（约 2400 行） | 数值框、改名、尺寸框（BB-D41） |
| 悬浮面板与按钮条 | `WorkspacePanels.swift` | 整窗渲染区（BB-D42） |
| 3D 视口 | `SceneViewport.swift`（约 4200 行） | RealityKit `WorkspaceARView`；点选、操控轴、悬停高亮（BB-D40）；拖动时直接改实体、不经 SwiftUI（Progress「编辑掉帧第一轮已合入」一条） |
| 场景状态 | `SceneState.swift`（约 5200 行） | 物体、固定、暂停、穿模判定，也是物理入口；改动前先看物理指引 |
| 导航 | `WorkspaceNavigationInput.swift`、`WorkspaceMouseNavigation.swift`、`WorkspaceNavigationSettings.swift` | Blender／Maya／自定义预设（BB-D40），⌥＋左键按住充放气（BX-51） |
| 相机与命名视角 | `WorkspaceCameraControls.swift`、`WorkspaceCameraHistory.swift`、`WorkspaceCameraViewsMenu.swift` | |
| 命名布局 | `WorkspaceLayoutPresets.swift`、`WorkspaceLayoutMenu.swift` | BX-04 |

核对：`--offscreen-check $out/shot.png`、`--offscreen-layout-check [$out/window.png]`、`--offscreen-workspace-navigation-check [depth.heic]`；前台用 `--onscreen-ui-check`。

### 2.2 项目文件、保存与撤回

| 内容 | 文件 | 说明 |
| --- | --- | --- |
| 场景数据模型 | `SceneDocument.swift` | Codable；格式见 `Docs/Scene-Document.md` |
| 文件读写 | `SceneProjectFile.swift`、`ProjectAttachmentArchive.swift` | `.bbproj` 是单文件分帧：预览、场景 JSON、原图，与 Quick Look 共用 |
| 预览图 | `ProjectPreviewSnapshot.swift`、`WorkspaceProjectPreview.swift` | |
| 保存动作 | `SceneDocumentPanels.swift` | 覆盖、权限、umask、`RENAME_EXCL` 回退规则见 BB-D18 和 Progress「项目保存与打开 7 项已合入」一条 |
| 操作历史 | `ProjectActionHistory.swift`、`HistorySnapshot.swift`、`WorkspaceHistoryEditing.swift`、`WorkspaceHistorySlider.swift`、`ProjectHistoryPanel.swift` | 规则见 `Docs/Action-History.md`；只改视角的行只恢复相机，物理照常运行 |

保存、关窗、退出、打开项目和打开操作历史之前，都先提交正在键入的值（Progress 中这一条和随后两条）。新增会读数值框的动作也要走这一步。

核对：
- `--offscreen-action-history-check ContactPads.usdz depth.heic`：深度照片必须排在 USDZ 之后。
- 存档与重开分两个进程跑：先 `--offscreen-project-checkpoint-save <ContactPads.usdz> <spring.vrm> <project.json> $out`，再 `--offscreen-project-checkpoint-reopen <project.json> $out`。

### 2.3 导入

| 内容 | 文件 | 说明 |
| --- | --- | --- |
| 拖放与 Finder 打开 | `WorkspaceDroppedFile.swift`、`WorkspaceDocumentOpenEvents.swift` | 批次顺序：项目，然后模型与照片，最后姿势与动作；见 Progress「窗口拖放导入」一节 |
| USDZ | `ImportedModel.swift` | 网格、尺寸、碰撞索引 |
| 静态气球过渡包 | `StaticAssetCatalog.swift`、`StaticAssetCatalogSheet.swift` | |
| VRM | `VRMDocument.swift` | glTF、VRM 0.x 与 1.0 的解析、材质、切线 |
| 充放气交接包 | `RoundOpenSource.swift`、`ShellOpenSource.swift`、`ZipArchiveReader.swift` | 属物理一侧 |

核对：`--offscreen-import-check ContactPads.usdz $out/contact.png`、`--offscreen-static-balloon-import-check <气球.usdz> <收据.json> $out`。

### 2.4 摄影管线

数据流：照片背景 → 按 EXIF 匹配相机 → 每帧渲染（轻量或写实；GPU 优先，CPU 作对照和回退）→ 遮挡与镜头 → 面板呈现 → 导出。

| 环节 | CPU | GPU | B 区 |
| --- | --- | --- | --- |
| 背景、EXIF、深度测试 | `PhotoBackground`、`PhotoCameraExif`、`PhotoCaptureMetadata`、`FixedCameraPhoto`、`PhotoFrameDepth` | | BB-D03、BB-D07 |
| 深度手修（BX-18） | `PhotoDepthEditing`、`PhotoDepthEditorView`、`PhotoDepthLasso`、`PhotoDepthToolSession`、`PhotoDepthTransition` | | BB-D09 |
| 面板与调度 | `PhotoPreviewView`、`PhotoPreviewDelivery`（修订号决定何时重画）、`PhotoPreviewSize` | | BB-D14、BB-D17 |
| 轻量预览 | `PhotoProjection`（`rasterizeMaterial`） | `PhotoGPUPreview` 与 `PhotoGPUPreviewShader`（路由 `PhotoGPUPreview.route`） | BB-D26、BB-D27 |
| 写实静帧 | `PhotoTransmission`（`PhotoRayScene`、`renderPhotoTransmission`） | `PhotoGPU` 与 `PhotoGPUShader`（Metal 硬件光追） | BB-D25 |
| 材质 | `PhotoMaterial`（含 MToon 的 `Toon`、`MatCap`、`Rim`、`mappedNormal`）、`PhotoSurfaceMaterial` | 同左，记录在 `GPUMaterialRecord` 中 | BB-D34、BB-D58、BB-D60 |
| 灯光与阴影 | `PhotoLighting`、`PhotoLight`、`PhotoAreaLight`、`PhotoShadowReceiver` | 同一着色器 | |
| 镜头与散景 | `CameraLens*`、`CameraBokeh` | `PhotoGPULens` 与 `PhotoGPULensShader` | BB-D10、BB-D35 |
| 遮挡边缘（BX-39） | `PhotoOcclusionEdge`、`PhotoOcclusionMatte` | 计算核 | BB-D26、BB-D30 |
| 呈现 | | `PhotoFramePresenter`（`CAMetalLayer`）、`PhotoFrameImage` | BB-D28 |
| 导出 | `PhotoOutput`（HEIC、PNG、`AVDepthData`）、`PhotoDepthHEIC`（视差与 depthData XMP）、`PhotoPSD`、`PhotoLayerExport`、`PhotoLayerCapture`、`WorkspaceObjectExport`（右键物体导出）、`PhotoPNGCompression`、`PhotoExportPreferences` | `PhotoGPULayers` 与 `PhotoGPULayerShader` | BB-D29 |

两条硬规矩：

- **着色器在运行时编译。** 本机没有离线 `metal` 编译器（BB-D25），着色器源码是 Swift 文件里的字符串。语法错只在运行时暴露，所以改完着色器后，至少用诊断版跑一次 `--offscreen-photo-gpu-check`。
- **CPU 与 GPU 逐项对应。** 只改一条路径的着色，CPU 与 GPU 的对照检查就会失败，或者两种设备出不同的图。判据：p99 为 0，且超过 8/255 的像素在万分之一以下（Testing-Guide「GPU 与 CPU 对照」）。

诊断开关只在诊断版有效：`BBOX_PHOTO_RENDERER=cpu|gpu`、`BBOX_PHOTO_GPU_LOG=1`。

### 2.5 VRM

| 内容 | 文件 | B 区与说明 |
| --- | --- | --- |
| 解析 | `VRMDocument.swift` | 网格、蒙皮、表情、材质、`normalTexture`／`_BumpMap`、`TANGENT` |
| 人物、表情、蒙皮 | `VRMAvatar.swift` | |
| 视线、手、四肢 | `VRMLookAt.swift`、`VRMHandPose.swift`、`VRMLimbPose.swift`、`VRMLimbDragOverlay.swift` | |
| 动作 | `VRMAnimation.swift`（VRMA）、`VRMPosePlaybackSnapshot.swift` | 动作播放按走带处理（BB-D32、BX-40） |
| 发束 | `VRMSpringBone.swift` | 1.0 扩展碰撞器（BB-D59） |
| 姿势库 | `VRMPoseLibrary.swift`、`VRMPoseLibraryControls.swift`、`VRMPosePreset.swift` | |
| 摄影面板控件 | `VRMPhotoControls.swift` | |
| 3D 工作区显示 | `VRMWorkspaceEntity.swift` | RealityKit `LowLevelMesh` 加 `PhysicallyBasedMaterial`（`makeMaterial`） |
| MToon 着色 | `PhotoMaterial.swift`，以及 `PhotoGPUShader.swift`、`PhotoGPUPreviewShader.swift` | BB-D60 |

- 核对命令：`--offscreen-vrm-photo-check`、`--offscreen-vrm-limb-history-check`、`--offscreen-vrm-spring-check`、`--offscreen-vrm-spring-photo`、`--offscreen-vrm-spring-collider-check`。
- 测试人物在 `Docs/BalloonBox-Test-VRM-Handoff/`（Alicia 0.51、Twist 1.0）。
- 合成夹具用 `python3 Experiments/VRMProbe/make_*.py <目录>` 生成。这条命令不能加 `-I`。

## 3. 未完成项与实施建议

每项依次写：现状与证据、推荐做法、最小核对、已试或已否、停止信号。按建议顺序排列：3.1、3.3、3.8、3.9 价值最高，也最容易做成。

### 3.1 VRM 法线贴图：轻量预览（CPU 光栅与 GPU 预览）

**2026-12-07 已做**（`cf35955`，合入为 `acc9e1c`，见 Progress「轻量预览的 VRM 法线贴图」）：两条路径一起改，按下面的推荐做法，切线在视空间、w 乘相机基行列式符号。夹具脚本 `Experiments/VRMProbe/make_normal_map_fixtures.py` 已入库。下面是 12-06 晚写的原文，留作做法的出处。

**现状**：写实的 CPU 与 GPU 路径已用上法线贴图（`bceddc3`，合入为 `5333160`），轻量预览两条路径都还没有。出处：Progress「VRM 法线贴图」的「未做与边界」；里程碑「版本内有边界」的 BX-07 一行。

**可复用的部件**：
- 材质：`PhotoMaterial.normalMap`（纹理与 `scale`）和 `PhotoMaterial.mappedNormal(_:tangent:attributes:)`（`PhotoMaterial.swift`）。描边外壳没有法线贴图时，它返回 nil。
- 切线：
  - `PhotoMesh.shadingTangents(texCoord:)`（`PhotoProjection.swift`）。有 `TANGENT` 就用；没有时由 UV 推导，手性记在 w。
  - 物体的世界切线 `PhotoObject.worldTangents()`（同文件），随物体的朝向和尺寸转。
- GPU：
  - 记录字段：`ObjectRecord.tangents`、`MaterialRecord.normalTextures` 与 `normalMap`。
  - 共享函数 `mappedNormal()`（`PhotoGPUShader.swift`）。
  - 数据纹理经 `rgba8Unorm` 视图按数据取样，与 CPU 的 `sampleData` 一致。

**推荐做法**：两条路径在同一个提交里改完。只改一条，CPU 与 GPU 的对照检查就会失败。

1. **CPU 光栅**（`PhotoProjection.swift` 里 `rasterizePhotoObjects` 的嵌套函数 `rasterizeMaterial`）：
   - 顶点和插值出的 `localNormal` 都在相机空间。相机基是左手系（`rasterizePhotoObjects` 里调用 `rasterizeMaterial` 之前「The camera basis is left-handed」一段注释）。
   - 给 `rasterizeMaterial` 加三个顶点切线的参数，形式同 `sourceNormals`。调用方（同在 `rasterizePhotoObjects`，那段注释之后）从物体的世界切线取值。
   - **手性**：左手相机基里的 `cross(n, t)` 与右手世界里方向相反。推荐把插值法线和切线放在世界空间，调用现成的 `PhotoMaterial.mappedNormal` 算出扰动法线，再转到相机空间。这样不必自己处理符号。另一种做法是在相机空间计算，并把 w 乘以 −1（相机基行列式为 −1）。不论用哪种，都在注释里写明。
   - 扰动放在 `localNormal` 按 `faceNormal`、`facingNormal` 定向之后，描边外壳取反之前。背面按 glTF 把整组切线框取反；写实路径已这样做，照抄（`PhotoTransmission.swift` 的 `materialSample` 里「glTF negates the whole tangent frame on a back face」一段）。
2. **GPU 预览**（`PhotoGPUPreview.swift`、`PhotoGPUPreviewShader.swift`）：
   - `RasterGeometry`（类的字段，以及建它的 `geometry(for:key:previous:)`）目前没有切线缓冲。照 `PhotoGPU.swift` 写实路径的 `tangents`（`PhotoGPUGeometry.tangents` 与 `WorldGeometry.tangents`）上传一份，并在 `prepareDraws` 填 `GPUObjectRecord` 的地方（`normals:` 旁边）填上 `tangents`。
   - 预览的材质记录（`PhotoGPUPreview.prepareDraws` 里的 `GPUMaterialRecord`）照写实路径（`PhotoGPU.prepareScene` 里的同一记录）填 `normalTextures` 和 `normalMap`。
   - 在 `previewMaterialSample`（`PhotoGPUPreviewShader.swift`）里，`localNormal` 定好之后调用共享的 `mappedNormal`。这个函数已经构造了 `Scene s`，正是为了调用共享函数。
   - 预览法线经 `previewViewNormal` 转到视空间，切线也要做同样的转换，手性规则同第 1 步。
3. 没有法线贴图的材质必须走原来的算式。GPU 侧的 `m.normalTextures.x < 0` 已经提前返回，CPU 侧同样要提前返回。

**最小核对**：
- 无贴图时输出不变：`"$app" --offscreen-vrm-photo-check <合成夹具目录> "$out"`，6 张人物帧与改前构建逐字节相同。这组 MToon 夹具没有法线贴图。
- 有贴图时 CPU 与 GPU 一致：上次的夹具在项目外，已不在。建议在 `Experiments/VRMProbe/` 加一个生成脚本，与现有的 `make_*.py` 同类，只生成测试输入，不编进应用。内容：0.8 m 的 MToon 面板，256 px 法线贴图上有四个球面凸起；用一个开关选择带不带 `TANGENT`。然后跑：
  `"$app" --offscreen-photo-gpu-check "$out" round.usdz --vrm bump.vrm --lightweight --only preview-vrm-bump --previews-only`
  轻量场景名是 `preview-vrm-<文件名>`，写实是 `vrm-<文件名>`（`PhotoGPUCheck.vrmScenario`）。
- 看图：凸起左上亮、右下暗，与光向一致。写实那次的判读也是这样。

**已试或已否**：写实路径已做。轻量预览没有被否决，只是因为「MToon 分段明暗下影响较小」排在后面（Progress「MToon 边缘光与 1.0 MatCap」的「仍未做」）。

**停止信号**：
- CPU 与 GPU 的差只出现在凸起的一侧，或亮暗方向只在一个轴上反了：这是手性或 V 方向错了。不要放宽判据，回到第 1 步核对两边的切线空间。
- 在 `BBOX_PHOTO_GPU_LOG=1` 下，预览命令缓冲的耗时涨了一倍以上：查切线缓冲是不是每帧都重新上传。它应该只在几何变化时上传，与法线缓冲相同。
- 改动开始涉及物理文件或 `SceneState`：范围错了，停下来。

### 3.2 VRM 法线贴图：3D 工作区（RealityKit）

**现状**：工作区里的人物用 RealityKit `PhysicallyBasedMaterial`，不用法线贴图，也不画描边（里程碑「版本内有边界」的 BX-07 一行；`VRMWorkspaceEntity.makeMaterial`）。

**推荐做法**：
1. 给 `VRMWorkspaceEntity.Vertex` 加切线和副切线，并在 `LowLevelMesh` 的顶点布局里加 `.tangent`、`.bitangent` 语义。RealityKit 的法线贴图要靠这两个属性。
   - 切线来源复用 `PhotoMesh.shadingTangents`，与摄影保持同一份推导。
   - 副切线取 `cross(n, t) × w`。按 RealityKit 的坐标系核对一次方向。
2. 在 `makeMaterial` 里设 `material.normal = .init(texture:)`，纹理经 `nativeTexture` 按数据语义（非 sRGB）载入。
3. RealityKit 的 PBR 材质没有法线强度参数。`normalTexture.scale ≠ 1` 时，载入时把 XY 预乘 scale，并在 BB-D 行里写明。

**最小核对**：`--offscreen-check $out/shot.png` 仍然通过。工作区里的观感只能上屏看，不必为此新写检查。记录写「未上屏」。

**停止信号**：副切线方向试了两轮还不对时，记下现象，等有前台时间再做。这一项的价值低于 3.1，因为工作区本来就用简化渲染（BX-30）。

### 3.3 MToon 明暗偏移贴图（1.0 `shadingShiftTexture`、0.x `_ShadingGradeTexture`）

**2026-12-07 已做 1.0**（`fdd52af`，合入为 `7840348`，B 区 BB-D67，Progress「MToon 明暗偏移贴图」）：四条路径按下面的推荐做法改，材质记录加了布局核对（`GPUMaterialRecord.checkLayout()`）。夹具脚本 `Experiments/VRMProbe/make_shading_shift_fixtures.py` 已入库。0.x `_ShadingGradeTexture` 按第 1 步的要求查了 UniVRM：迁移代码不转换它，0.x 里它是乘数，换算无从确认，按停止信号不做（BB-D67 ②）。下面是 12-06 晚写的原文，留作做法的出处。

**现状**（12-06）：未做（Progress「MToon 边缘光与 1.0 MatCap」的「仍未做」，以及「VRM 法线贴图」）。现在只读 `shadingShiftFactor`（`VRMDocument.swift`：解码在 `VRMSource.Material.Extensions.Toon`，取用在 `VRMGeometryReader.material(_:)`），`PhotoMaterial.Toon.shift` 是常数。原记录写着「需按线性数据取样，GPU 目前按颜色贴图取」。法线贴图的提交已经加了按数据取样的视图，现在可以直接复用。

**推荐做法**（依据：`VRMC_materials_mtoon` 1.0 规范，仓库提交 `c24d76d`，BB-D60 已在用）：
1. 解析：
   - 1.0 读 `shadingShiftTexture` 的 `index`、`texCoord`、`scale`。
   - 0.x 读 `_ShadingGradeTexture`，与现有的 0.x MToon 读取放在一起（`VRMDocument.swift` 里 `VRMGeometryReader` 的 `material(_:)`、`legacyMToon(at:)`、`legacyRim(_:)` 一带）。
   - 0.x 的「grade」与 1.0 的「shift」语义不同。先读 UniVRM 从 0.x 迁移到 1.0 的转换代码，确认换算方法，写进 BB-D 行。不要凭印象写。
2. 在 `PhotoMaterial.Toon` 里加 `shiftTexture: PhotoTexture?` 和 `shiftScale`。`PhotoMaterial.sample(attributes:illumination:brightness:)` 里的 `shifted` 改为 `illumination + toon.shift + shiftTexture.sampleData(uv).x * shiftScale`。必须用 `sampleData`（数据），不能用 `sample`（颜色）。
3. GPU：
   - 给 `MaterialRecord` 加一个纹理槽和一个系数：Metal 侧是 `PhotoGPUShader.swift` 的 `struct MaterialRecord`，Swift 侧是 `PhotoGPU.swift` 的 `GPUMaterialRecord`。
   - 写实和预览各填一次（`PhotoGPU.prepareScene`、`PhotoGPUPreview.prepareDraws`）。
   - 取样走法线贴图用的同一个数据视图。
   - 同步改四处：写实 CPU、写实 GPU、轻量 CPU、轻量 GPU。
4. **结构体布局**：Swift 与 Metal 两侧的记录必须同尺寸、同顺序。12-04 曾因步长不符（Swift 48 字节，着色器 32 字节）读错位置、越界退出，见 Progress「BX-41 第五阶段」的「修过的问题」。加字段后，在渲染开始前核对 `MemoryLayout<GPUMaterialRecord>.stride`。项目里已有核对布局的先例，照做。

**最小核对**：
- 无此贴图的夹具：`--offscreen-vrm-photo-check` 的输出逐字节不变。
- 带贴图的人物：先用 Python 读 glTF JSON，确认 Twist、Seed-san 是否带这张贴图；都没有就做合成夹具。然后写实和轻量各跑一次：`"$app" --offscreen-photo-gpu-check "$out" round.usdz --vrm <人物> --only vrm- --previews-only`，另加 `--lightweight` 再跑一次，要求 CPU 与 GPU 一致。

**停止信号**：0.x 与 1.0 的结果对不上同一个参考，比如 UniVRM 的截图。不要加经验系数去凑。按规范算式实现，记下差异，观感交给人眼验收。

### 3.4 `KHR_texture_transform`

**现状**（2026-12-07）：两种摄影的 CPU 与 GPU 已做（`d8094db`，B 区 BB-D69，Progress「VRM 贴图变换」），下面 1–3、5 已照此完成，旋转方向已对照 Khronos 参考渲染器。3D 工作区也已做（`3ee1cc9`：基础色与自发光的变换烘进空闲 UV 槽，只核对了写入的 UV，画面待用户看，待决 6）。余下：第 4 步 0.x `_MainTex_ST`。原文留作参考。

**推荐做法**：
1. 解析：`TextureReference` 和 `NormalTextureReference` 读 `extensions.KHR_texture_transform` 的 `offset`、`rotation`、`scale`、`texCoord`。扩展里的 `texCoord` 优先于外层。
2. CPU：在 `PhotoTexture` 里加一个 2×3 变换，默认为单位变换。在 `PhotoTexture.sample` 与 `sampleData`（`PhotoMaterial.swift`）里先做变换再 wrap，矩阵顺序照 glTF 扩展规范。这样所有按 UV 取的贴图都在这一处改完。MatCap 按视空间法线取样，不受影响。
3. GPU：`TextureEntry`（`PhotoGPUShader.swift`）现在只有纹理和采样器。把变换放进 `TextureEntry`，每张纹理一份，所有着色器共用的取样入口只改一处。
4. MToon 0.x 的 `_MainTex_ST` 在 `vectorProperties`（`VRMSource.Extensions.Legacy.MaterialProperties`）。它作用于哪些贴图，1.0 MToon 是否让其他贴图沿用基础色的变换，都先读规范原文和 UniVRM 的实现，依据写进 BB-D 行。
5. UV 旋转后，法线贴图的切线也要跟着转。切线由 UV 推导时，先变换 UV 再推导即可。带 `TANGENT` 的情况 glTF 没有明文规定，照 three-vrm 的做法并记录下来。

**最小核对**：
- 做一个 VRM 1.0 合成夹具：棋盘贴图，scale 2，rotation 90°。写实和 `--lightweight` 各跑一次 `--offscreen-photo-gpu-check`，要求 CPU 与 GPU 一致。看图：棋盘应重复两次并转 90°。
- 不带扩展的夹具：`--offscreen-vrm-photo-check` 的输出逐字节不变。

**停止信号**：`VRMDocument.swift` 里 `StaticGLTF.readSource` 对非 VRM glTF 的 `extensionsRequired` 检查会拒收文件。那是另一条路径，先确认它是否影响 VRM，不要顺手放宽。

### 3.5 MToon UV 动画（`uvAnimation*`、0.x `_UvAnim*`）

**现状**：未做。Progress 原文：「静帧没有动画时间，0 时刻无变化」。

**建议**：先不做。静帧和轻量预览都按 t = 0 渲染，做了也看不出差别。只有用户要求在动作播放时让 UV 滚动，才值得做。做的时候：
- 时间取 VRMA 的播放时刻（`VRMPosePlaybackSnapshot`），不取墙钟。取墙钟会让撤回和导出无法复现。
- 在 Progress 里写「按 t = 0 渲染，等价于未启用」。

**停止信号**：为了它加计时器或每帧重画。那会让预览一直重画，违背 BX-30。

### 3.6 法线贴图还没核对的部分

**现状**（Progress「VRM 法线贴图」）：没有渲染过带 `TANGENT` 的变体、0.x `_BumpMap` 变体和 Seed-san；姿势下的蒙皮切线也没核对。

**建议**：一次补齐。这一项只做核对，发现错误才改代码。
- 给 3.1 的夹具脚本加两个变体：带 `TANGENT`、0.x `_BumpMap`。三种夹具都跑 `--offscreen-photo-gpu-check … --only vrm-bump`，要求各自 CPU 与 GPU 一致，三者画面也一致：几何和贴图相同，只是切线来源不同。
- 蒙皮：用 `--offscreen-vrm-photo-check` 的 pose-0／pose-1 夹具加上法线贴图，看抬手后凸起的受光方向是否跟着手臂转。
- 有 Seed-san 文件时，先记下来源与许可，文件放在项目外，渲一张写实图，请人眼看。

**停止信号**：带 `TANGENT` 和推导切线的结果不同。先查夹具里写的 `TANGENT` 本身，尤其是 w 的符号，再怀疑渲染代码。

### 3.7 BX-41：呈现转换与剩下的 CPU 路径

**2026-12-07 更新**：`claude/present-bands-wip` 的行带并发已核对并合入（`1e4defc`，见 Progress「BX-41 呈现交接按行带并发」），像素逐位不变；低负载下交接一段 40 帧中位数 0.62–0.68 ms，每拖动帧省约 0.15 ms。推荐做法第 3 步的缓冲复用（三缓冲环）未做。下面是 12-06 晚写的原文。

**现状与证据**：
- 写本文时，里程碑「版本内有边界」的 BX-41 一行写着「呈现转换和未对齐相对深度上开镜头的预览仍在 CPU」。但 Progress 里另有两条记录：
  - 「BX-41 第四阶段」（BB-D28）：面板已改为 `CAMetalLayer` 直接呈现。HDR 由系统映射，SDR 曲线在着色器里算，主线程每帧 0.47–0.89 ms。
  - 「未对齐深度上的镜头」：这条路径已上 GPU；「BX-41 第五阶段」的表格也已把它划掉。
  - 所以那一行是旧说法。2026-12-07 清理已把它改为「两者都已在 GPU，成片拷进呈现缓冲并量余量仍在 CPU」。
- 写本文时，今晚没有任何分支提交 BX-41 的改动（`git log --all --grep=BX-41` 最新的一条是 12-04 的 `2798a9a`）。22:40 主会话停下了做 BX-41 的子任务，它未完成的改动存为分支 `claude/present-bands-wip`（`0f50284`）：成片像素按行带并发拷进 Metal 缓冲，同时量内容余量。没编译过，见 Progress「停在构建之前的三项」。
- 按 Progress 原文，确实还在 CPU 上的：
  - 选区时的照片本身，以及没有 Metal 设备时的帧，仍走 CGImage（「BX-41 第四阶段」）。
  - 保存、导出、PSD 或项目预览图第一次读取时，生成带余量标记的母版和 Core Image SDR 图（同一条）。
  - 面板缓冲复用约可省 0.3 ms，要等 GPU 用完才能回收，未做（「预览帧交给面板前的转换」）。
  - PSD 的 ZIP 编码、物体选取与紧裁统计（「BX-41 第五阶段」的表格）。

**推荐做法**：
1. 先看做 BX-41 的 agent 留下的分支或记录：`claude/present-bands-wip`（见上），`git log --all --oneline | head -30`，以及 Progress 的末尾。有就接着做，不要另起。
2. 先测再改。低负载下跑 `BBOX_PHOTO_GPU_LOG=1 "$app" --offscreen-photo-present-check <iPhone人像> "$out"`，拿到每帧各段的耗时。如果呈现一段已经不到 1 ms，BX-41 在呈现上就没什么可做了：在 Progress 新写一条记录，说明证据；里程碑一节的 BX-41 一行若仍与证据不符就更正，不改历史条目。这一项到此结束。
3. 要做那 0.3 ms 的缓冲复用时，用 Metal 的标准做法：三缓冲环，数量与 drawable 一致，在命令缓冲的完成回调里归还缓冲。收益很小，排在 3.1 和 3.3 之后。

**最小核对**：`--offscreen-photo-present-check`，像素与改前逐值相同（判读方法见 BB-D28）；`--offscreen-photo-exif-check first|off|on hdr-depth.heic $out`，保存的文件逐字节不变。

**停止信号**：发现自己要改 `PhotoFramePresenter` 里「不可见时不呈现、不排队」的逻辑。Progress「照片面板 `nextDrawable()` 是否会卡主线程」一条记录了为什么不改：改动的风险大于它要防的情况。

### 3.8 BX-16：导出视差带相机标定

**2026-12-07 更新**：已修改并合入（`1e4defc`，见 Progress「BX-16 导出视差带相机标定」）：写不进时不带标定导出；重开 BalloonBox 成片仍按投影记录定相机。iPhone 景深锁屏仍待用户（待决 6）。下面是 12-06 晚写的原文。

**现状**：
- 里程碑「版本内有边界」的 BX-16 一行：导出的视差不带相机标定。
- 今晚的 `5389e57`「Carry the frame's camera calibration in exported depth (BX-16)」在分支 `claude/depth-calibration-wip` 上，**还没合入** `claude/audit-and-dev`，也没编译过。Progress「停在构建之前的三项」有记录。
- 主会话读代码时有个疑点：标定写入失败会抛错，整次导出随之失败，而原来不带标定也能导出。合入前考虑改为写不进就不带标定，回读核对相应放宽。
- 改动范围：`PhotoDepthHEIC.swift` 新增 81 行，`PhotoOutput.swift` 也有改动。
- 提交说明中的做法：在 Apple depthData XMP 里写入内参矩阵及其参考尺寸（按存储的彩色像素）、单位外参、全画幅等效像素尺寸和零畸变，`AVDepthData.cameraCalibrationData` 能读回；导出后的回读也核对标定。

**推荐做法**：
1. 主会话已合入：读 Progress 里的对应条目，只补还没做的核对。
2. 还没合入：不要重写。在自己的 worktree 里合入后构建诊断版，跑下面的核对，通过后提交合入，并补一条 Progress 记录：方法、结果、负载、未做。
3. iPhone 景深锁屏能否遮住时钟，仍只能用户在设备上看（待决 6、Testing-Guide 5.1）。相机标定是不是识别景深的必要条件，没有证据。不要写「补上标定后锁屏可用」。

**最小核对**：
- `"$app" --offscreen-photo-export-check depth.heic "$out"`
- `"$app" --offscreen-photo-exif-check first hdr-depth.heic "$out"`，接着 `"$app" --offscreen-photo-hdr-read "$out/first.heic"`。HDR 回读要求画面里有高光。

**停止信号**：为了让 `AVDepthData` 接受标定，需要改动视差数值或深度格式。标定只应是元数据。遇到这种情况，记成问题交给主会话。

### 3.9 VoiceOver：布局检查与实机复核

**2026-12-07 更新**：推荐做法第 1、2 步已做（`551a473`，见 Progress「VoiceOver 补缺」末条）：在现行源码上重做审计，补了两处单位，两项离屏检查通过。余下第 3 步与实机核对，记在待决 6。下面「现状」是 12-06 晚写的。

**现状**：
- 12-03 已改代码层（Progress「可访问性代码层」）：滑块、坐标框、视口标签「场景视口」、灯光和姿势行的「已选」等。`--offscreen-workspace-navigation-check` 里有视口标签的断言。
- 12-06 晚的 `25b23a4` 把景深编辑画布上三处装饰图标对 VoiceOver 隐藏（Progress「VoiceOver 补缺」）。没跑 `--offscreen-layout-check`，也没有实机复核。
- **注意**：这次补缺的子任务从 `c023d25`（12-02）开工，那是它的提交 `c2e4cfa` 的父提交。它的审计结论（「仅图标的控件都已有 `accessibilityLabel`……」）针对的是旧源码，没看 12-03 之后加的界面，如悬浮面板（BB-D42）、尺寸框（BB-D41）和充放气控件。它报告的「已选姿势行补上 `.isSelected`」在 `1e28ec1`（12-03）里就已经有了。
- 待实机核对：朗读顺序与措辞、视口选中变化的播报、焦点环外观（Progress「可访问性代码层」的「待实机」；Testing-Guide 5.6）。照片与深度画布的键盘取点已在前台验过（待决 6）。

**推荐做法**：
1. 补跑 `"$app" --offscreen-layout-check "$out/window.png"`。这个检查没有时限项，高负载下也能跑。
2. 在当前源码上重做一次只读审计：`grep -n "accessibility" Sources/BalloonBox/*.swift`，再查 12-03 之后新加的仅图标按钮。按 Apple HIG 的 VoiceOver 写法核对：标签简短、不含控件类型、值带单位。只改明显的问题，每处一行，与 `25b23a4` 一样小。
3. 读朗读顺序可以用 `AXUIElement` 读窗口的辅助功能树，不必开 VoiceOver，但需要辅助功能权限。**不要自己改系统权限**（BX-10）。没有权限就在待决 6 下补一行「程序侧已做什么，仍待用户看什么」。

**停止信号**：为了让检查读到标签而改控件结构，比如把 `Slider` 换成自制视图。停下来：原生控件本身就是对 VoiceOver 最好的支持。

### 3.10 BX-21：数值框键入提交，余下只差上屏核对

**现状**：会丢键入值的数值框都已换成 AppKit 坐标框，编辑结束即提交。依据是 Progress 里三条：
- 「锚点坐标与人物局部施力的键入值不再丢失」：气球局部锚点的世界坐标、人物施力的方向与力度。
- 「人物视线目标与人物锚点目标的键入值不再丢失或落错人物」：视线目标与人物锚点目标；提交时还核对活动人物仍是键入时的那位。
- 同一条里的「同类自查」：其余 `TextField(value:format:)` 都在带「应用」的草稿编辑器里，实测每次键入都会写进绑定，不丢值，所以没改。
- 注意：「锚点坐标……」那条末尾和 12-05 的复查条都还写着「仍是 SwiftUI 文本框，未改」，那是改之前的话，已被后面的条目取代。

**还没做的**都是上屏核对，Progress 原文列出：
- 两个人物同台时，视线目标和锚点目标键入后不按回车直接点另一人物，值落回原人物，各写一行历史；
- 回车后 ⌘Z、Esc；
- 拖动标记时数值框跟随；
- 人物施力的方向、力度键入后直接点「应用施力」；
- 人物「姿势」的骨骼局部旋转：回车、直接点视口、换骨骼，⌘Z 一次回到原角度。

**推荐做法**：
- 有前台时间时，按上面的清单手动或用 `--onscreen-ui-check` 的方式核对。`--onscreen-ui-check` 现有各项都不涉及人物（Testing-Guide 第 4 节）；要新增项时，照 `OnscreenUICheck.swift` 现有各项的写法加，不要另写一个前台程序。
- 新加任何「提交到当前选中物体」的数值框时，直接用已有的 AppKit 坐标框组件，在 `WorkspaceView.swift` 里搜现在的位置、尺寸框怎么建。不要再用 SwiftUI `TextField` 直接写选中物体。

**最小核对**：`--offscreen-layout-check "$out/window.png"`，已覆盖尺寸框和锚点框的键入提交（Testing-Guide 第 3 节表格）。必须给出 PNG：这两段在画出完整工作区的隐藏窗口里跑，不给 PNG 时跳过。人物相关的框没有离屏覆盖。

**停止信号**：新框要同时改 `SceneState` 的提交逻辑才能工作，说明没有复用已有组件，回去找那个组件。

### 3.11 BX-30：拖人物时照片窗格每个事件都重算

**现状**（Progress「人物拖动不再经 SwiftUI」与「发束尾端与局部施力方向拖动也不再每事件经 SwiftUI」两条的「未验与未动」）：摄影窗格与 3D 编辑并排时，拖人物或发束尾端会让照片窗格的 body 每个事件都重算一次，因为 `PhotoPreviewDelivery.Revision` 读了 `vrm.revision`。原文：「这条路径按前台测量调过（BB-D28），没有前台测量不改」。

**建议**：没有低负载的前台测量之前，不要动。有前台时间时跑 `"$app" --onscreen-frame-rate "$out" --photo <iPhone人像>`。拖人物达到 BX-30 的 60 FPS 就只记录，不改。

**停止信号**：在高负载下测到「掉帧」就开始改。那是噪声。

### 3.12 BX-37：PSD

**现状**：PSD 只用 psd-tools 和 ImageIO 回读过，Photoshop 没打开过（里程碑「版本内有边界」的 BX-37 一行、待决 6、Testing-Guide 5.3）。Testing-Guide 5.3 提到以后考虑改用「带预测的 ZIP」。

**建议**：
- Photoshop 验收只能用户做。用其他程序打开成功，不能写成「Photoshop 可打开」。
- 用户在 Photoshop 里确认现有文件能正常打开之前，不要换压缩方式（Testing-Guide 5.3 的原意）。一定要先做，就做成可选项，默认仍用现在的 ZIP。
- PSD 写入在 `PhotoPSD.swift`，各通道已经分核压缩（Progress「PSD 写入并行压缩」）。

**停止信号**：为了让 psd-tools 能读而改 PSD 结构。验收标准是 Photoshop，不是 psd-tools。

### 3.13 BX-05 写实与 MToon 间接光

**现状**：
- 写实还没有实拍照片估光和复杂 3D 场景的人眼验收（里程碑「版本内有边界」的 BX-05 一行）。
- MToon 没有全局光均衡，也没有 0.x 的 `_IndirectLightIntensity`、`_LightColorAttenuation`（Progress「MToon 边缘光与 1.0 MatCap」的「仍未做」）。
- 充放气气球的写实材质，真实窗口里的材质菜单操作还没做过（Progress「充放气气球的写实材质」）。

**建议**：
- 人眼验收归用户（待决 22）。
- 间接光均衡涉及摄影里「间接光」怎么定义：两种摄影都没有单独的间接光项。这是显著取舍，按 BX-12 先选方案：
  - 候选：取环境估光的低阶球谐作 MToon 的 GI 项，照 UniVRM 的 GI 均衡做法。实现前先读源码，确认它的确切做法。
  - 写 BB-D 行，四条着色路径一起改，按 3.3 的布局规则核对。
  - 优先级低于 3.1 和 3.3。

### 3.14 VRM 规范的零星项

- `VRMC_springBone_limit`：规范还是草案，没有样本，所以没做（Progress「MToon 边缘光与 1.0 MatCap」）。规范定稿或用户给出样本之前不做。
- `VRMC_springBone` 与 `VRMC_vrm` 只接受 "1.0"，不接受 "1.0-beta"。等用户真遇到 beta 文件打不开时再做。先查 UniVRM 怎么处理 beta 的差异。
- 扩展碰撞器只用自制夹具核对过（BB-D59；待决 6 的「VRM 作者原件」）。拿到作者原件后跑 `--offscreen-vrm-spring-collider-check <人物.vrm> <对照.vrm> $out`。

### 3.15 暂缓或不属本文的

- BX-01 Linux 工作台：用户 12-03 已暂缓（待决 7），不碰 `Linux/`。
- 凹陷求解速度、BX-50、充放气外形：见物理指引。

## 4. 待决事项：未决期间怎么做

`Pending-Decisions.md` 每项都写了「现行默认」，照默认做。下面是每项的执行要点。

| 编号 | 状态 | 期间怎么做 |
| --- | --- | --- |
| 1 替换项目前的「保存」 | 已决：保留 | 照 macOS 文稿惯例；改打开或替换流程时保持「保存／不保存／取消」 |
| 2 A05 精确截停 | 已决：不采用（BB-D20） | 不要还原 `6d93b45`、`cacbfad`、`ac1ada6` 这三个回滚提交 |
| 3 按压区内的施力 | 已决：保持隐藏 | 改施力层或按压区时，保持「重叠即隐藏」，不要顺手改成叠加 |
| 4 「通用近似」标注 | 已决：不改名 | |
| 5 前台帧率的实机观感 | 等用户 | 前台数字已达标（119–120 FPS）。不要为它另加帧率工作；改动可能影响帧率时，才跑 `--onscreen-frame-rate` |
| 6 设备与第三方程序验收 | 等用户 | 包括 iPhone 锁屏、HDR 屏幕、Photoshop、Finder／Quick Look、exFAT／SMB、VoiceOver、触控板、Mouse 4、全键盘控制。程序这边能做的（3.8、3.9）做完后，在该项下补一行：程序侧已做什么，仍待用户看什么 |
| 7 Linux | 暂缓 | 不碰 |
| 8 VRM 素材 | 已有 | 新素材可按「需要素材或授权」一节的授权自行下载到项目外，记下来源和许可 |
| 9、10、11 | 已决并实现 | 动作按走带处理（BB-D32）、遮挡只用照片自身的虚化（BX-39）、灯光 ⌫ 照 Finder。改相关代码时保持这些行为 |
| 12–14、16 | 由 22 取代 | 复看在里程碑版本上做 |
| 15 | 已决，成为 BX-56（BB-D58） | |
| 17 BS 快捷键冲突 | 已决（BX-51） | 三处照建议做。⌘I、⌘N 不在建议之内，不做；⌘N 按 macOS 惯例留给「新建」 |
| 18、19、20 | 已决 | 都属物理，见物理指引 |
| 21 乳胶实测内压 | 可选 | 剪切模量保持 0.35 MPa，没有实测值不改 |
| 22 试用里程碑版本 | 等用户 | 新功能做完后，在 22 下面追加「之后新加、可一起看」的条目，照 22 的写法：哪一项、怎么操作、已知边界。不另开重复的项 |

## 5. 通用反模式（停止信号）

每条依次是：迹象，然后怎么办。

1. **同一个阈值调到第三次。** 说明在拟合噪声或症状，不是在修原因。停下来，写出你对原因的假设，用一个不依赖时序的量去验证它，比如像素差、计数、逐位比较。验证不了，就记成 Progress 的「未做与边界」，或写成给用户的待决项。B 区规则 2：「实验测值不等于门槛」。
2. **往发布版里加探针、trace、`TEMP`、`print` 或新的环境开关。** 12-02 的审计删掉过 113 个命令行入口和 83 个检查文件（Progress「审计结论（2026-12-02，只读，10 路）」的「移除」）。诊断代码只能放在 `#if BALLOONBOX_OFFSCREEN` 里，或者放在项目外的诊断副本里（Testing-Guide「优化前后对照」第 1 步）。历史探针和一次性回放不编进可执行文件（AGENTS.md）。
3. **在高负载下跑全量回归或计时，再据此下结论。** 时序项会随负载随机失败（Testing-Guide 的表）。负载高时只报计数和同进程比例，速度结论等低负载时补。
4. **修复扩散到无关文件。** 比如一个 VRM 材质问题改到了 `SceneState` 或物理文件。停下来，重新定位：回到最小复现，只看渲染路径。扩散通常说明找错了层。
5. **改检查而不是改应用，让检查通过。** 先证明是检查过时，并且产品行为正是用户要的，才能改检查。先例见 Progress「诊断版改用独立标识……」和随后「`--offscreen-action-history-check` 原先在……处失败」两条：一次是产品缺陷，改的是产品；一次是检查过时，依据 `Docs/Action-History.md` 的规则改了检查。两次都在 Progress 写明了理由。没有这样的证据，就改应用。
6. **把 3D 资产的状态写过了头。** 历史原件、预览派生件、视觉验收、材质验收、物理验证是五种不同的状态（AGENTS.md）。比如过渡包里的艺术候选只用于摄影，没有尺寸收据（Progress「过渡包导入验证」一条）。证据到哪里，就写到哪里。
7. **依赖 BalloonSpace 未固定的工作树。** 只引用它某个提交里的文件，并写明提交号。不要读它的构建产物，也不要假设它的路径不变。
8. **CPU 与 GPU 只改一边**，或者只改写实、不改轻量。四条着色路径（写实 CPU、写实 GPU、轻量 CPU、轻量 GPU）列成清单，逐一打勾。
9. **凭感觉设计交互。** 先找成熟软件怎么做（1.6）；偏离时写清理由。
10. **在 SwiftUI 的 body 里做每帧或每事件的工作。** BX-30 的几轮优化都是把拖动移出 SwiftUI（Progress「编辑掉帧第一轮已合入」，以及「人物拖动不再经 SwiftUI」「发束尾端与局部施力方向拖动……」）。新功能如果要跟随拖动，就走实体或 AppKit 视图，不要加 `@Published` 修订号。
11. **为某个资产写特例**，比如按 SHA 列白名单、按文件名分支。12-02 的审计放宽了只认三个资产 SHA 的限制（Progress「审计结论（2026-12-02，只读，10 路）」的「放宽」）。新功能应该对所有合规输入都工作。
12. **在 A 区写自己的推断**，或者把工程阈值写成「用户要求」（BX-11）。
13. **等用户回复而停工。** 用户要求做到没有可做的为止（BX-10）。把要问的写进待决事项，按默认继续做下一项。

## 6. 文档里已知的出入（写本文时发现；2026-12-07 文档清理后的状态）

1. ~~Progress 里程碑「版本内有边界」写 BX-41 呈现转换和未对齐深度上的镜头仍在 CPU~~：已改。现写两者都在 GPU，仍在 CPU 的是成片拷进呈现缓冲与量余量，改法在 `claude/present-bands-wip`。见 3.7。
2. ~~Testing-Guide 引的最近一次全量回归是 12-05 那轮~~：已改为 12-06 基于 `49e97be` 的一轮（43 通过、3 未过），12-05 那轮留作「上一轮」。
3. 子 agent 上限有三种说法：BX-13 为 16；Progress「2026-12-03 约 11:40 额度中断」一条为「同时最多 2 个（用户指示，永久）」，已加注不是现行规则；会话里用户其后多次另定。未决，见 [待决事项](Pending-Decisions.md) 第 23 项 c。见 1.7。
4. ~~Progress「VoiceOver 补缺」一条把旧改动算作 `25b23a4`、审计在 `c023d25` 上做~~：该条已写明审计范围有误；2026-12-07 已在现行代码上重做（`551a473`），见 3.9。
5. ~~BX-16 相机标定 `5389e57` 仍在分支上、未合入~~：2026-12-07 修改后合入（`1e4defc`），见 Progress「BX-16 导出视差带相机标定」。
6. ~~Progress「BX-45–48 交叉操作复查」「锚点坐标与人物局部施力……」两条的「未验」仍写 SwiftUI 文本框未改~~：两处都已加注指向随后改掉它们的条目（见 3.10）。
7. ~~Testing-Guide 列 7 类、Progress 按 10 项计~~：两者都对，是 7 类共 10 项；Testing-Guide 已逐类写明项数。
