# BalloonBox 测试指引

测试分三类：

1. **无窗口检查**：`--offscreen-*` 命令，不显示窗口、不抢前台，Mac 正在使用时也能跑。
2. **前台检查**：两个 `--onscreen-*` 命令，会打开可见窗口、模拟真实点击和按键，运行时不要动 Mac。
3. **人工与设备验收**：只有人眼、真实外设或其他程序能确认的项，见第 5 节。

用法见 [使用教程](Tutorial.md)，各项的实测记录见 [开发进展](Progress.md)。检查程序只编进诊断版，发布版不含。

## 1. 构建

```sh
# 发布版（日常使用）
bash Scripts/build_app.sh

# 诊断版：同一构建目录里生成 BalloonBox-Offscreen.app，含全部检查命令
BBOX_OFFSCREEN=1 BBOX_CONFIGURATION=release bash Scripts/build_app.sh
```

- `BBOX_BUILD_DIR` 指定构建目录，默认在系统临时目录的 `BalloonBox-build`。
- 计时和性能对比用 release；调试用 `BBOX_CONFIGURATION=debug`。
- 诊断版用独立的偏好域 `local.balloonbox.offscreen`，不读写你的 BalloonBox 设置，也不注册文件类型。

下文用 `$app` 代表诊断版的可执行文件，`$out` 代表一个空的输出目录：

```sh
app="${TMPDIR:-/tmp}/BalloonBox-build/BalloonBox-Offscreen.app/Contents/MacOS/BalloonBox"
out="$(mktemp -d)"
```

## 2. 测试素材

所有素材和输出都放在项目外的临时目录，不入 Git。

| 素材 | 来源 |
| --- | --- |
| ContactPads／NotchedRamp／PhotoSet `.usdz` | 打包仓库里的 `Tests/Fixtures/*.usda`：`/usr/bin/usdzip --arkitAsset X.usda X.usdz` |
| torus／round_knot／dense_sphere `.usdz`（压具、腔内网格道具、自由气球样本） | 生成方式没有记录，仓库里没有对应脚本。本机副本在项目外 `/private/tmp/claude-501/bbwork/fixtures/`（2026-12-03 生成的临时目录，可能已被清掉）。torus 是闭合环面：主半径 0.13 m、管半径 0.055 m，绕 Y 轴 64×28 段，3584 三角形；round_knot 2304 三角形，dense_sphere 262144 三角形。`--offscreen-round-open-check`、`--offscreen-shell-open-check` 会把第三个参数缩放到腔内方块的大小，所以没有这份时，任一闭合、可读三角面的 USDZ 都能代替（2026-12-07 清理补记） |
| 深度 HEIC 夹具（`depth.heic`、`rgb.heic`、`disparity.heic`、`hdr-depth.heic`） | `swiftc -O Experiments/FixedCameraDepth/make_fixtures.swift -o make-fixtures && ./make-fixtures <目录> [带增益图的实拍HDR.heic]` |
| 合成 VRM（spring-world、pose-0/1、spring-colliders 等） | `python3 Experiments/VRMProbe/make_*.py <目录>`（不能加 `-I`，脚本之间互相导入；`make_fixture.py` 是其他脚本共用的库，单独跑时参数是输出的 `.vrm` 文件，不是目录）。法线贴图面板：`make_normal_map_fixtures.py <目录>` 写 `bump.vrm` 与带 `TANGENT` 的 `bump-tangent.vrm`，用于 `--offscreen-photo-gpu-check … --vrm bump.vrm [--lightweight] --only [preview-]vrm-bump` |
| 气球收据 JSON | `python3 Scripts/make_balloon_receipt.py <目录> <气球.usdz>…` |
| 真实 iPhone 照片 | 公开样张（来源与许可见 [开发进展](Progress.md) 中「公开 iPhone 实拍照片的摄影管线验证」）。也可以用你自己的 iPhone 人像 HEIC。 |
| 气球资产过渡包（Round P、Heart Normal #2、Donut 等） | 用户提供的 `Docs/BalloonBox-Balloon-Asset-Transition-2026-12-02.zip`，解压到项目外 |
| VRM 测试人物 | 用户提供的 `Docs/BalloonBox-Test-VRM-Handoff/`（Alicia 0.51、VRM 1.0 Twist） |
| WidePad | `Docs/WidePad_r866.usdz`（本机排除在 Git 外） |
| Round v11 解开态交接包 | 用户提供的 `Docs/BalloonBox-Round-v11-OPEN-Physics-Handoff-20261204.zip`（本机排除在 Git 外），直接传 zip 即可 |

## 3. 无窗口检查

每条命令通过时退出码为 0，并打印结果摘要；参数不对时打印用法。常用的几组：

| 范围 | 命令 | 输入 |
| --- | --- | --- |
| 基础与打包 | `--self-check`、`--check-packaged-resources` | 无 |
| 视口点选、拖动、旋转、操控轴悬停高亮、调整尺寸后重建方块 | `--offscreen-check $out/shot.png` | 无 |
| 布局、键盘与鼠标导航（含 Shift／Option+左键拖动） | `--offscreen-layout-check [$out/window.png]`、`--offscreen-workspace-navigation-check [depth.heic] [--open-balloon <Round交接包.zip>]` | 给出 PNG 时另在隐藏窗口画出完整工作区（悬浮面板与按钮条；玻璃和 3D 画面不入此图），并在该窗口复查：尺寸框键入的值在 Tab、在视口点选另一物体或开始拖动镜头时提交给原物体，Esc 与非数字不改；气球局部锚点的世界坐标在视口点选另一物体或回车时提交给原锚点，回车后紧接 ⌘Z 撤回该值，Esc 不改；指针在检查器上时不点亮其下的操控轴；深度照片可选；加 `--open-balloon`（必须带 Round v11 交接包的 zip 或文件夹，否则打印用法）时，另在真实的充放气气球上查 Option+左键按住充放气（BX-51） |
| 撤回与历史、单个物体调整尺寸 | `--offscreen-action-history-check [ContactPads.usdz [depth.heic]]` | 两个参数都可省，但深度照片必须排在 USDZ 之后，只传一个时它被当作 USDZ；给出深度照片时另跑编辑器历史一节。 尺寸段（BB-D41）：方块一行历史与夹限、撤回重做、保存重开、暂停改大穿入高亮并拦继续、解除固定后按新半高落地；给出 USDZ 时另验 200% 缩放的碰撞索引、摄影网格与重开 |
| USDZ 导入与接触 | `--offscreen-import-check ContactPads.usdz $out/contact.png`、`--offscreen-notched-ramp-check NotchedRamp.usdz $out`、`--offscreen-prop-rigid-interaction-check [Round交接包.zip|文件夹]` | 不带参数只跑道具刚体各项；带 Round 交接包时另验腔内方块与球（BX-50） |
| 静态气球导入 | `--offscreen-static-balloon-import-check <气球.usdz> <收据.json> $out` | 过渡包＋收据 |
| 气球膜、施力、锚点 | `--offscreen-balloon-surface-check $out <压具.usdz> <气球.usdz>…`、`--offscreen-free-balloon-check $out <气球.usdz>…` | torus 夹具、Round P、Heart Normal #2 |
| 按资产身份的载体 | `--offscreen-carrier-regression-check $out donut.usdz ContactRod_4mm.usdz [round_normal_open.usdz [Docs/WidePad_r866.usdz]]` | 过渡包、WidePad；后两个依次可省（WidePad 只能在给出 Round Normal 之后给） |
| 充放气气球（BX-42） | `--offscreen-round-open-check <Round交接包.zip|文件夹> $out [腔内网格道具.usdz]` | 第三个参数可省：给出闭合 USDZ（如环面）时另跑「腔内网格道具」一节（BX-50）； 四端点尺寸、一轮充放气、闭合网格、场景里充气后保存重开；接触（BB-D33）：接触面离画出的面多远、暂停穿入高亮并拦住继续、固定方块压凹（BB-D36、BB-D38，各项同下面 Donut、Treble 一行）、固定方块仍在顶上时放气越过 P 到 D、自由方块落在顶上压出凹陷与在旁边被鼓起的气球推开（逐帧不穿入）、运行帧主线程耗时；写出报告和侧视图（`round-open-neck.png` 为下部放大四倍的侧视，BX-44）；视口截图另有 Normal 到 MAX 按尺寸三分之一、三分之二处两张（`round-open-viewport-4/5.png`） |
| 三维膜（BX-43） | `--offscreen-shell-check <Round交接包.zip> $out` | 三维膜求解器对照 Round 轴对称模型，用的就是 Round 凹陷时求解的那份三维膜（BB-D38）：导数、同气量同起始形的平衡、各自从 P 充过 MAX 的颈部伸长；约 1 分钟，写出 `shell-check.md` |
| Donut、Treble 充放气（BX-43） | `--offscreen-shell-open-check <Donut或Treble交接包.zip|文件夹> $out [腔内网格道具.usdz]` | 第三个参数同上； 四个端点的气量、体积、表压与批准外壁范围对照；Normal 接缝（Normal 气量下方与正好在 Normal 时画出的表面相差 ≤2 mm）；一轮「2 L/s 充到 MAX → 放开 → 挤到 D」；Normal 网格闭合；缓存往返；场景放置、存档重开与视口截图；与 Round 相同的接触一节（凹陷，BB-D36）：逐 2 mm 压入 Normal 顶部的凹深、气压、体积，压到墙不再凹时停住并被暂停高亮，移开后复原，充向 MAX 时压凹到极限再停住，自由方块落进承住重量的凹陷，写出 `dent-section.png`、`dent-rising-section.png` 和 `dent/` 视口截图。另写出 `shell-open-neck.png`（P 到 MAX 按尺寸取 17 个气量，最低 160 mm 过气嘴轴的切面，放大约四倍；Donut 的环、Treble 的卷曲在切面里会叠出横线，只看颈部），视口截图同 Round 一行多两张 Normal 到 MAX 之间的。缓存为空时首次拟合约 1.5–3 分钟，之后约 1 分钟以内；写出 `shell-open-check.md` |
| 项目存档与重开 | `--offscreen-project-checkpoint-save <ContactPads.usdz> <spring.vrm> <project.json> $out`，然后 `--offscreen-project-checkpoint-reopen <project.json> <同一输出目录> [--expect-wrong-usdz | --relink-physical-usdz <内容相同的USDZ副本>]` | 重开必须用保存时的输出目录，见 [Scene-Document](Scene-Document.md)；两个可选开关互斥，分别查「USDZ 被换成别的文件时拒绝」与「重新关联同内容副本」 |
| 照片合成与导出 | `--offscreen-photo-check`、`--offscreen-photo-export-check depth.heic $out`、`--offscreen-object-png-check $out` | |
| EXIF 与 HDR | `--offscreen-photo-exif-check first|off|on hdr-depth.heic $out`，然后 `--offscreen-photo-hdr-read $out/first.heic` | HDR 回读要求画面有高光；没有高光的人像照片会不通过，属正常 |
| 镜头 | `--offscreen-camera-lens-check depth.heic $out` | 生成的深度夹具 |
| 估光、阴影、接收面、材质 | `--offscreen-photo-lighting-check`、`-shadow-check`、`-receiver-check`（`$out [depth.heic]`），`--offscreen-photo-material-light-check $out [气球.usdz]` | |
| 遮挡蒙版 | `--offscreen-photo-occlusion-mask-check <深度照片> $out` | iPhone 人像 |
| 面板呈现（HDR／SDR） | `--offscreen-photo-present-check <深度照片> $out` | |
| VRM | `--offscreen-vrm-photo-check <夹具目录> $out [depth.heic]`、`--offscreen-vrm-limb-history-check <人物.vrm>`、`--offscreen-vrm-spring-check <spring.vrm> $out`、`--offscreen-vrm-spring-photo <spring.vrm> $out [--geometry-only]`、`--offscreen-vrm-spring-collider-check <人物.vrm> <对照.vrm> $out` | 合成 VRM 或 Alicia；四肢历史检查之后接着查动作播放与撤回（BX-40），动作片段由检查自行生成；然后是人物缩放段（BB-D41 ⑥）：一行历史、夹限、撤回重做、保存重开，200% 人物的视线、四肢、发束、锚点与摄影网格等于 100% 放大一倍；最后是工作区拖动段（BX-30）：隐藏窗口里拖方块（移动轴与旋转环）、发束锚点标记、暂停的发束尾端和局部施力箭头，各为一行历史、撤回重做可恢复、Esc 不留行，并打印每事件中位耗时（随负载变） |

上表只列常用的几组。每条命令的全部参数（含可选项）见下面「命令参数一览」，源头是 [`OffscreenCommands.swift`](../Sources/BalloonBox/OffscreenCommands.swift) 里各命令的用法字符串，参数个数不符时程序打印同一条用法并以非 0 退出。最近一次全量回归是 2026-12-06 16:31–17:31，基于 `49e97be`，在负载 59–245 下跑：43 个通过，3 个未过（Round、Treble 充放气的时限项与 BX-50 腔内方块，`--offscreen-shell-check` 的突跳配对），其后的处理见 [开发进展](Progress.md) 的「离屏全量回归（2026-12-06 16:31–17:31，基于 `49e97be`）」。上一轮 2026-12-05 基于 `5b1c797`，43 条命令、67 次进程全部通过（Progress「诊断命令全量回归（2026-12-05……）」）。

### 命令参数一览

与 `OffscreenCommands.swift` 的用法字符串逐条对应；`[ ]` 为可选，`…` 可重复，`|` 为二选一。除另注外，参数顺序固定。

```text
基础
--self-check                          --check-packaged-resources
工作区
--offscreen-check <snapshot.png>
--offscreen-layout-check [window-snapshot.png]
--offscreen-workspace-navigation-check [depth-photo] [--open-balloon <round-v11-handoff.zip>]
--offscreen-action-history-check [model.usdz [depth-photo]]
--offscreen-named-camera-view-selection            （无参数）
--offscreen-object-png-check <output-directory>
--offscreen-fixed-photo-object-edit-check <output-directory> [depth-photo]
--offscreen-import-check <ContactPads.usdz> <snapshot.png>
前台（会占用屏幕）
--onscreen-frame-rate <output-directory> [round.usdz] [heart.usdz]
--onscreen-frame-rate <output-directory> --photo <depth-photo>
--onscreen-frame-rate <output-directory> --round-open <round-v11-handoff.zip|folder>
--onscreen-ui-check <output-directory> <depth-photo> [hdr-photo]
物理、导入模型与膜
--offscreen-prop-rigid-interaction-check [round-v11-handoff.zip|folder]
--offscreen-round-open-check <round-v11-handoff.zip|folder> <output-directory> [inside-mesh-prop.usdz]
--offscreen-shell-open-check <donut-handoff.zip|folder> <output-directory> [inside-mesh-prop.usdz]
--offscreen-shell-check <round-v11-handoff.zip|folder> <output-directory>
--offscreen-membrane-check <ContactPads.usdz> <output-directory>
--offscreen-membrane-photo-check <ContactPads.usdz> <output-directory>
--offscreen-notched-ramp-check <NotchedRamp.usdz> <output-directory>
--offscreen-imported-balloon-check <asset.usdz> <reference.json> <output-directory>
--offscreen-static-balloon-import-check <asset.usdz> <reference.json> <output-directory>
--offscreen-balloon-surface-check <output-directory> <press-prop.usdz> <balloon.usdz> [balloon.usdz ...]
--offscreen-balloon-surface-frame-check <output-directory> <press-prop.usdz> <balloon.usdz> [balloon.usdz ...]
--offscreen-free-balloon-check <output-directory> <balloon.usdz> [balloon.usdz ...]
--offscreen-carrier-regression-check <output-directory> <donut.usdz> <rod.usdz> [round_normal.usdz [WidePad.usdz]]
项目存档与重开（两个进程）
--offscreen-project-checkpoint-save <ContactPads.usdz> <spring.vrm> <project.json> <output-directory>
--offscreen-project-checkpoint-reopen <project.json> <output-directory> [--expect-wrong-usdz | --relink-physical-usdz <exact-usdz-copy>]
摄影
--offscreen-photo-check <fixtures-directory> <output-directory> [model.usdz ...]
--offscreen-photo-set-check <PhotoSet.usdz> <output-directory>
--offscreen-camera-lens-check <depth.heic> <output-directory>
--offscreen-photo-export-check <depth.heic> <output-directory>
--offscreen-photo-exif-check first|off|on <HDR-depth-camera-photo.heic> <output-directory>
--offscreen-photo-hdr-read <exported.heic>
--offscreen-photo-lighting-check <output-directory> [depth.heic]
--offscreen-photo-shadow-check <output-directory> [depth.heic]
--offscreen-photo-receiver-check <output-directory> [depth.heic]
--offscreen-photo-material-light-check <output-directory> [balloon.usdz]
--offscreen-photo-occlusion-mask-check <depth-photo> <output-directory>
--offscreen-photo-present-check <depth-photo> <output-directory>
--offscreen-photo-gpu-check <output-directory> <round.usdz> [--vrm <model.vrm>] [--photo <depth.heic>] [--cpu-exports] [--gpu-only] [--only <scene-prefix>] [--previews-only] [--open-balloon <handoff.zip|folder>]…
        另可加 --lightweight、--layers、--edge-photo <depth-photo>…（用法字符串没列，代码里读取）
VRM
--offscreen-vrm-photo-check <fixtures-directory> <output-directory> [depth.heic]
--offscreen-vrm-limb-history-check <humanoid.vrm>
--offscreen-vrm-spring-check <spring.vrm> <output-directory>
--offscreen-vrm-spring-photo <spring.vrm> <output-directory> [--geometry-only]
--offscreen-vrm-spring-collider-check <model.vrm> <control.vrm> <output-directory>
```

要点：

- `--offscreen-action-history-check` 的深度照片必须跟在 USDZ 之后；把输出目录当作第二个参数传入，会被当成深度照片去读，报「无法读取此图片」，这是传参错误，不是程序问题。
- `--offscreen-workspace-navigation-check` 的 `--open-balloon` 后面必须跟路径，否则打印用法。
- `--offscreen-prop-rigid-interaction-check` 不带交接包时，不跑要 Round 的各项；`--offscreen-round-open-check`、`--offscreen-shell-open-check` 不带第三个参数时，不跑「腔内网格道具」一节。
- `--offscreen-carrier-regression-check` 的 WidePad 只有在已给出 Round Normal 时才能给。
- `--offscreen-photo-gpu-check` 的用法字符串没有 `--lightweight`、`--layers`、`--edge-photo`，它们由代码直接读取。

### GPU 与 CPU 对照

摄影在 GPU 上渲染，CPU 路径作为对照。

```sh
"$app" --offscreen-photo-gpu-check "$out" round.usdz \
  [--vrm AliciaSolid_vrm-0.51.vrm] [--photo iphone_portrait_photo.heic] [--lightweight] [--layers] \
  [--cpu-exports] [--gpu-only] [--only <场景名前缀>] [--previews-only] \
  [--edge-photo <深度照片>]… [--open-balloon <交接包 zip 或文件夹>]…
```

- 同一请求在 CPU 和 GPU 上各渲染一次，逐像素比较，结果写入 `gpu-compare.json`。
- 加 `--lightweight` 比较轻量预览，否则比较写实静帧。
- 加 `--layers` 比较 PSD 和物体导出的图层。
- 加 `--edge-photo <深度照片>`（可重复）在该照片对焦清晰的遮挡边缘后放一个气球，并写出两种设备的整幅裁切对照。`--cpu-exports` 让原尺寸导出也在 CPU 上算并比较（不加时，只有场景本身就是原尺寸才比较，其余只给 GPU 计时）；`--gpu-only` 跳过 CPU 比较，与 `--layers` 同用时只出 GPU 文件摘要，用于跨进程比较。
- 加 `--open-balloon <交接包 zip 或文件夹>`（可重复，只用于写实）检查充放气气球的材质菜单、撤回、项目保存与重开、正常与 MAX 的透光色调，再在 CPU 和 GPU 上比较两态的粉色预设（场景名以 `open-` 开头）。与 `--layers` 同用时改为比较这两个场景的 PSD 和物体导出，并核对气球自己的图层（完整 PSD、画布物体 PSD、紧裁 PSD 与 PNG）盖住按导出尺寸追踪出的轮廓、最低 1 cm（气嘴）和穿过两层壁的像素；只跑一态可加 `--only open-round-pink-normal` 之类。
- 判读：p99 为 0，超过 8/255 的像素在万分之一以下，即属正常。少数大差异出在光栅三角形边缘，[开发进展](Progress.md) 里有每个场景的记录。

诊断开关只在诊断版有效：

| 开关 | 作用 |
| --- | --- |
| `BBOX_PHOTO_RENDERER=cpu|gpu` | 强制使用某一种设备 |
| `BBOX_PHOTO_GPU_LOG=1` | 打印每帧各阶段的耗时，以及改走 CPU 的原因 |
| `BBOX_PHOTO_GPU_HEATMAP=1` | 显示写实画面每个像素的路径开销 |
| `BBOX_OCCLUSION_EDGE=off`、`BBOX_OCCLUSION_DECONTAMINATE=off` | 恢复旧的遮挡边缘、关闭边缘去色，用于前后对照 |

### 环境变量

| 变量 | 作用于 | 取值与作用 |
| --- | --- | --- |
| `BBOX_OFFSCREEN` | `Scripts/build_app.sh` | `1` 时构建诊断版 `BalloonBox-Offscreen.app`（带 `BALLOONBOX_OFFSCREEN` 编译开关），否则构建发布版；默认 `0` |
| `BBOX_CONFIGURATION` | `Scripts/build_app.sh` | `release`（默认）或 `debug` |
| `BBOX_BUILD_DIR` | `Scripts/build_app.sh` | 构建目录；默认 `${TMPDIR:-/tmp}/BalloonBox-build`。两个变体各用自己的 scratch 目录，重建保持增量 |
| `BBOX_DIAGNOSTIC_WORKERS` | 新编译诊断版 | `1`或`2`限制应用内20处同步循环的并发工作数；不绑定CPU核心，也不保证Accelerate等外部库遵守该限制 |
| `BBOX_SHELL_CACHE` | 运行时（`ShellOpenCache`），Donut、Treble 的拟合缓存 | `off` 关闭缓存，每次重新拟合（首次约 1.5–3 分钟）；以 `/` 开头的绝对路径把缓存文件写到并读自该文件夹，让另一版推导的诊断运行不动共享缓存；其他值或不设：用应用的缓存目录 |
| `BBOX_PHOTO_RENDERER` | 诊断版 | `cpu`｜`gpu`，强制摄影所用设备 |
| `BBOX_PHOTO_GPU_LOG` | 诊断版 | `1`：打印每帧各阶段耗时与改走 CPU 的原因 |
| `BBOX_PHOTO_GPU_HEATMAP` | 诊断版 | `1`：写实画面改显示每个像素的路径开销 |
| `BBOX_PHOTO_FRAGMENT_CAPACITY` | 诊断版（`PhotoGPUPreview`） | 整数：把每帧的片段列表起始容量设得这么小，以触发溢出后整帧重画的路径 |
| `BBOX_OCCLUSION_EDGE`、`BBOX_OCCLUSION_DECONTAMINATE` | 诊断版 | `off`：分别恢复旧遮挡边缘、关闭边缘去色，用于前后对照 |

`BBOX_SHELL_CACHE` 的读取不在诊断开关之内（`ShellOpenCache.swift` 没有 `BALLOONBOX_OFFSCREEN` 条件），发布版同样生效；表中标「诊断版」的摄影开关只在诊断版读取。做跨进程的前后对照时，两个进程用同一个 `BBOX_SHELL_CACHE` 文件夹，或都设为 `off`，避免第一个进程的拟合时间混进第二个的计时。

### 优化前后对照

改了一个求解或加速路径，且声称「结果不变」时，用同一进程里新旧并算、按位比较的办法，不靠两次运行的数字目测。做法见 [开发进展](Progress.md) 的「腔内自由网格道具贴墙时刚性步提速」与「自接触检查提速（BB-D64）」中的「影子核对」：

1. 在**项目外**复制一份源码（诊断副本，不提交，也不并进诊断版），旧路径原样保留，新路径接在旁边。
2. 每次调用时两条路都算，对输出逐位比较并记失配数：个数、顺序、距离、梯度等一个不差；−0 与 +0 视为不同。命中型的缓存同样把命中的结果与现算的结果比较。
3. 在需要的检查里完整跑一遍（所改代码经过的各族，例如 Round、Donut、Treble 各一次），记录「比较次数 / 失配 0」。例：腔内自由网格道具那次，每遍所得接触 Round 6000 次、Donut 3500 次、Treble 3500 次都是 0 失配。
4. 影子版每次多算一遍，检查里的限时项会因此变慢甚至不过，不能拿它的检查结果下结论；检查结论另用**正式构建**（与改前同一配置的构建）逐族交替跑。
5. 同进程里也可以给新旧各自计时（同一批输入，两条路都跑），得到的比例不受系统其他负载整体涨落的影响，比两次运行的绝对值可靠（例：同进程计时里边与墙顶点一段 Round 16.1 s 对 34.5 s）。

在不同提交之间对比时，用同一配置（release）的两个构建、同一输入，交替运行，报告每次的绝对值和同时段的负载。

### 在负载下计时

- 绝对的耗时和帧率只在低负载下取；运行前后各记一次 `uptime`（1 分钟负载），写进记录里并和数字放在一起。负载高且波动大时，只报同进程比例和不随负载变的计数，不下速度结论，等低负载时再补。
- 同机另有别的构建或检查在跑时，优先用同进程比例，其次是新旧版同时并跑、按 before、after、after、before 的顺序交替；不要拿一次对一次。
- 带时限的检查（下一节）在高负载下可能因时序而不过：先原样重跑一次，仍不过再查代码。记录里写明两次的负载；重跑通过不等于没问题，仍要写「第一次未过」。
- 求解耗时、凹陷更新频率、每帧主线程毫秒都随负载变；凹深、体积、表压、穿墙帧数、失配数这类不依赖时序的数字不随负载变，更适合作对照依据。

### 带时限、高负载下可能不过的检查

下列项目的判据含时限或帧数上限，凹陷求解随负载变慢时可能不过，[开发进展](Progress.md) 有高负载下不过的记录。先重跑一次，再看是否仍是同一项：

| 检查 | 项 | 说明 |
| --- | --- | --- |
| `--offscreen-round-open-check` | `a free prop neither rests in its dent nor falls clear`（落在 Normal 顶上的自由方块） | 2 秒内既没停稳也没翻落。连同自由道具的求解每次约 1.1 s，低负载下也是；Progress 把它记为凹陷求解速度的边界（BX-34）：只跑这一项时，负载 26–65 三次通过，55–121 与 64–84 未过 |
| `--offscreen-round-open-check` | `a fixed prop dragged into the wall does not dent it`（Normal 下拖动固定方块的凹陷刷新率） | 判据含显示至少 2 次凹陷；低负载下约每秒 5–6 次，未达工程自设的 30 次/秒（BX-34）；负载高时更慢 |
| `--offscreen-round-open-check`、`--offscreen-shell-open-check` | 以 `BX-50:` 开头的腔内自由方块各项（穿墙、方块离开腔、撤回重做后充回 Normal 等） | Progress 把这几项记为时序敏感：同一构建在不同负载下，有时只在 Round 或只在 Treble 不过；也有只在高负载下出现的方块离开腔。所改代码不经方块一段时，按时序敏感处理，先重跑 |

另外，`--onscreen-ui-check`、`--onscreen-frame-rate` 受本机自动移动鼠标和失去前台影响，个别项偶发失败，同样先重跑一次（见第 4 节）。

## 4. 前台检查（会占用屏幕）

运行前确认 Mac 空闲、屏幕没锁，运行期间不要碰键盘和鼠标。中途碰了会让个别项失败，重跑即可。

```sh
# 真实窗口交互，约 30 秒
"$app" --onscreen-ui-check "$out" iphone_portrait_photo.heic [HDR样张.heic]

# 120 Hz 屏上实际呈现的帧率
"$app" --onscreen-frame-rate "$out" [round.usdz] [heart.usdz]
"$app" --onscreen-frame-rate "$out" --photo iphone_portrait_photo.heic
"$app" --onscreen-frame-rate "$out" --round-open Round-v11交接包.zip
```

`--onscreen-ui-check` 把事件放进应用自己的事件队列，逐项验证。下面 7 类共 10 项，报告按项计（Progress 记的「9/10」「10/10」就是这 10 项）：

1. 场景层级（3 项）：双击改名后按 Return 确认；双击改名后按 Esc 取消；右键「重命名」。
2. 照片画布（1 项）：用键盘取深度参考点，与在同一位置单击的结果相同。只在照片的相对深度还没选参考点时跑。
3. 灯光列表（2 项）：点选添加的灯后按 ⌫ 删除它；主光、补光按 ⌫ 不变；场景物体都不受影响。开着全键盘控制时改用 Tab 聚焦的行。
4. 深度画布（1 项）：用键盘取样，与在同一位置单击的结果相同。
5. 遮挡蒙版（1 项）：画一笔后 ⌘Z 撤回。
6. 物体导出（1 项）：「无法导出物体」提示和结果表都能用 Esc 关闭。
7. 摄影面板 EDR（1 项，只在给出第三个参数 HDR 样张时跑）：HDR 开时 drawable 有超过 1.0 的值；HDR 关时压到 1.0 以内。

结果写在输出目录的 `onscreen-ui-check.md`（表格，每项一行 `pass` 或 `FAIL`）和 `onscreen-ui-check.json`；终端每项一行，以 `pass` 或 `FAIL` 开头。项目列表以 `OnscreenUICheck.swift` 为准。

`--onscreen-frame-rate` 报告：
- 编辑、环绕、接触和气球按压时，分别记录RealityKit渲染回调、GPU完成和窗口刷新回调的频率及长帧数。
- 拖动照片时每秒显示的新帧数，以及从拖动到显示的延迟；
- 使用`--round-open`时，依次检查每秒5升充气、放气、旁放自由方块充气和顶着固定方块充气，各测5秒。报告包含气量变化、视口跟随和检查器读数。`viewportMeshUpdates`按窗口刷新时观察到的视口已应用网格版本变化计数。`viewportMeshUpdatesPerSecond`按首次到末次更新之间的次数和时间计算。

需求目标是编辑 60 FPS（BX-30），接触 30 FPS（BX-34）。

## 5. 人工与设备验收清单

这些项程序测不到，需要你亲手或用设备确认。每项写明怎么做、看什么。做完把结果记在 [待决事项](Pending-Decisions.md) 第 6 项，或直接告诉 Claude。

### 5.1 iPhone 景深锁屏（BX-16）

1. 导入一张 iPhone 人像照片（带深度）并对齐深度，放一个气球在人物后方。
2. 「保存写实静帧…」→「HDR HEIC（含深度）」。
3. 用隔空投送发到 iPhone，存入「照片」，设为锁屏墙纸并打开景深效果。
- **预期**：前景人物能盖住时钟，气球在人物后方。照片里能看到 HDR 高光。

### 5.2 屏幕 HDR 显示（BX-15）

1. 用有真实高光的 HDR 照片（例如 iOS 18 拍的高光场景），在 XDR 或 HDR 显示器上打开摄影面板。
2. 切换「HDR渲染」。
- **预期**：开时高光明显比界面白色更亮；关时高光被压平，但没有硬裁切。导出的 HDR HEIC 在「预览」「照片」里同样显示高光。
- 背景：程序已确认面板的 drawable 里有超过 1.0 的值（最大 2.67），但测试时屏幕报告的当前余量是 1.0，所以需要人眼确认。

### 5.3 Photoshop 打开 PSD（BX-37）

1. 保存「32位分图层 PSD（含深度）」。再在层级右键「导出物体 → 分图层 PSD」，整画幅和紧裁各导出一份。
2. 在 Photoshop 打开。
- **预期**：
  - 每个物体和人物各占一层，带图层蒙版，蒙版可以编辑；停用蒙版后能看到被遮住的部分。
  - 背景单独一层；深度层默认隐藏，近白远黑。
  - 图层叠起来的结果与合并预览一致；文档是 32 位、Display P3 线性。
- 另外请记下打开和保存的耗时。之后考虑改用「带预测的 ZIP」以加快速度、减小文件，需要先在 Photoshop 上确认它能正常打开。

### 5.4 Finder 与保存面板（BX-14、BX-25）

- 在 Finder 里选中 `.bbproj`／`.bbprojgz` 按空格，Quick Look 应显示预览。
- 「打开方式」选 BalloonBox 能打开；双击已关联的文件能打开。
- 把项目、USDZ、VRM、照片、`.bbpose`、`.vrma` 拖进窗口：按「项目 → 模型与照片 → 姿势与动作」的顺序处理；有未保存改动时询问「保存／不保存／取消」。
- 保存面板的 gzip、内嵌原图、EXIF 选项与实际写出的文件一致。

### 5.5 外接盘和网络共享

- 把项目和导出保存到外接 exFAT 盘和 SMB 共享，再重新打开。
- **预期**：保存成功，重开内容一致，同名覆盖有保护。程序已用磁盘映像测过 exFAT、FAT、HFS+、APFS，真实设备和网络共享还没测。

### 5.6 键盘、辅助功能与外设（BX-24、BX-28、BX-29）

- **VoiceOver**：视口读作「场景视口」并报出选中对象；滑块报带单位的数值；取点光标报位置，深度画布还报深度。检查朗读顺序和措辞是否自然。
- **全键盘控制**（系统设置 → 键盘 → 键盘导航）：
  - 用 Tab 能聚焦到视口，聚焦时有系统焦点环。
  - Tab 到灯光列表里添加的灯，按 ⌫ 删除这盏灯；Tab 到主光或补光按 ⌫ 不变。
- **触控板与 Mouse 4**：双指环绕、Shift 平移、捏合缩放；Mouse 4 与中键组合的行为一致。
- **未开全键盘控制时的灯光 ⌫**（待决 11，已决定照 Finder 做）：点选添加的灯后按 ⌫，删除这盏灯；点选主光或补光后按 ⌫，没有变化；场景物体始终不受影响；在灯光编辑的文字框里按 ⌫ 只删文字。

### 5.7 流畅度主观感受（BX-30、BX-34）

- 编辑、环绕、真实气球按压、拖动照片里的物体，看是否顺滑。
- 实测数据：编辑、环绕与接触 119–120 FPS，真实气球按压约 119 FPS；拖动照片里的物体时，三档预览每秒显示 110–117 帧新画面。只差你的观感确认。

### 5.8 气球水晶乳胶材质（BX-61）

此项为发版前的工程验收范围，包含程序检查和可见窗口中的观感检查；完成后记录具体项目文件、气球类型、所选材质和观看位置。

1. 分别打开既有项目和新建场景，选择内置气球与可用的充放气气球。在「摄影」菜单切换当前选中气球的透粉、透黄、透蓝，并轮流选中其他气球确认各对象显示并保存自己的选择。
2. 在3D场景和轻量摄影预览中查看各色水晶乳胶，再开启「写实静帧」检查同一气球在场景摄影及照片背景合成中的外观；确认颜色清晰鲜亮、透亮，不模糊。
3. 对充放气气球在排空、松弛、正常和最大状态查看壁厚变化：D/P未拉伸时微透至近不透，正常与最大状态清透。与[原始气球参考图](https://drive.google.com/file/d/1ziPTpMY_Awd2phptWINiC1nlflCdP0jM/view)及[BalloonSpace原始需求](https://docs.google.com/document/d/124jpIEr8HVwsGJEhPnXe8Gp--n5KoLfI/edit)核对整体观感。
4. 保存项目并重新打开，确认各气球材质选择仍对应原对象；再选透明膜测试材质或其他已有摄影预设，确认选择菜单和预览切换正常。

`--offscreen-photo-gpu-check <输出目录> <模型.usdz> --open-balloon <交接包>`现有检查覆盖充放气气球的材质菜单、撤回重做、项目保存重开及正常／最大状态的写实摄影比较。它不代替上述跨对象切选、3D场景与轻量预览、照片背景合成和人眼观感检查。

## 6. 报告问题

请附上：

- 版本：`git log --oneline -1` 的提交号，以及用的是发布版还是诊断版。
- 操作步骤、预期结果、实际结果。
- 相关的截图、导出文件或项目文件（大文件放项目外即可，注明路径）。
- 如果是检查命令失败，附上完整的命令行和终端输出，以及输出目录里的报告。
