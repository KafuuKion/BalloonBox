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
| 深度 HEIC 夹具（`depth.heic`、`rgb.heic`、`disparity.heic`、`hdr-depth.heic`） | `swiftc -O Experiments/FixedCameraDepth/make_fixtures.swift -o make-fixtures && ./make-fixtures <目录> [带增益图的实拍HDR.heic]` |
| 合成 VRM（spring-world、pose-0/1、spring-colliders 等） | `python3 Experiments/VRMProbe/make_*.py <目录>`（不能加 `-I`，脚本之间互相导入） |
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
| 布局、键盘与鼠标导航（含 Shift／Option+左键拖动） | `--offscreen-layout-check [$out/window.png]`、`--offscreen-workspace-navigation-check [depth.heic]` | 给出 PNG 时另在隐藏窗口画出完整工作区（悬浮面板与按钮条；玻璃和 3D 画面不入此图），并在该窗口复查：尺寸框键入的值在 Tab、在视口点选另一物体或开始拖动镜头时提交给原物体，Esc 与非数字不改；气球局部锚点的世界坐标在视口点选另一物体或回车时提交给原锚点，回车后紧接 ⌘Z 撤回该值，Esc 不改；指针在检查器上时不点亮其下的操控轴；深度照片可选 |
| 撤回与历史、单个物体调整尺寸 | `--offscreen-action-history-check [ContactPads.usdz] [depth.heic]` | 尺寸段（BB-D41）：方块一行历史与夹限、撤回重做、保存重开、暂停改大穿入高亮并拦继续、解除固定后按新半高落地；给出 USDZ 时另验 200% 缩放的碰撞索引、摄影网格与重开 |
| USDZ 导入与接触 | `--offscreen-import-check ContactPads.usdz $out/contact.png`、`--offscreen-notched-ramp-check NotchedRamp.usdz $out`、`--offscreen-prop-rigid-interaction-check` | |
| 静态气球导入 | `--offscreen-static-balloon-import-check <气球.usdz> <收据.json> $out` | 过渡包＋收据 |
| 气球膜、施力、锚点 | `--offscreen-balloon-surface-check $out <压具.usdz> <气球.usdz>…`、`--offscreen-free-balloon-check $out <气球.usdz>…` | torus 夹具、Round P、Heart Normal #2 |
| 按资产身份的载体 | `--offscreen-carrier-regression-check $out donut.usdz ContactRod_4mm.usdz round_normal_open.usdz Docs/WidePad_r866.usdz` | 过渡包、WidePad |
| 充放气气球（BX-42） | `--offscreen-round-open-check <交接包.zip> $out` | 四端点尺寸、一轮充放气、闭合网格、场景里充气后保存重开；接触（BB-D33）：接触面离画出的面多远、暂停穿入高亮并拦住继续、固定方块压凹（BB-D36、BB-D38，各项同下面 Donut、Treble 一行）、固定方块仍在顶上时放气越过 P 到 D、自由方块落在顶上压出凹陷与在旁边被鼓起的气球推开（逐帧不穿入）、运行帧主线程耗时；写出报告和侧视图（`round-open-neck.png` 为下部放大四倍的侧视，BX-44）；视口截图另有 Normal 到 MAX 按尺寸三分之一、三分之二处两张（`round-open-viewport-4/5.png`） |
| 三维膜（BX-43） | `--offscreen-shell-check <Round交接包.zip> $out` | 三维膜求解器对照 Round 轴对称模型，用的就是 Round 凹陷时求解的那份三维膜（BB-D38）：导数、同气量同起始形的平衡、各自从 P 充过 MAX 的颈部伸长；约 1 分钟，写出 `shell-check.md` |
| Donut、Treble 充放气（BX-43） | `--offscreen-shell-open-check <Donut或Treble交接包.zip> $out` | 四个端点的气量、体积、表压与批准外壁范围对照；Normal 接缝（Normal 气量下方与正好在 Normal 时画出的表面相差 ≤2 mm）；一轮「2 L/s 充到 MAX → 放开 → 挤到 D」；Normal 网格闭合；缓存往返；场景放置、存档重开与视口截图；与 Round 相同的接触一节（凹陷，BB-D36）：逐 2 mm 压入 Normal 顶部的凹深、气压、体积，压到墙不再凹时停住并被暂停高亮，移开后复原，充向 MAX 时压凹到极限再停住，自由方块落进承住重量的凹陷，写出 `dent-section.png`、`dent-rising-section.png` 和 `dent/` 视口截图。另写出 `shell-open-neck.png`（P 到 MAX 按尺寸取 17 个气量，最低 160 mm 过气嘴轴的切面，放大约四倍；Donut 的环、Treble 的卷曲在切面里会叠出横线，只看颈部），视口截图同 Round 一行多两张 Normal 到 MAX 之间的。缓存为空时首次拟合约 1.5–3 分钟，之后约 1 分钟以内；写出 `shell-open-check.md` |
| 项目存档与重开 | `--offscreen-project-checkpoint-save …`，然后 `--offscreen-project-checkpoint-reopen <project.json> <同一输出目录>` | 重开必须用保存时的输出目录，见 [Scene-Document](Scene-Document.md) |
| 照片合成与导出 | `--offscreen-photo-check`、`--offscreen-photo-export-check depth.heic $out`、`--offscreen-object-png-check $out` | |
| EXIF 与 HDR | `--offscreen-photo-exif-check first|off|on hdr-depth.heic $out`，然后 `--offscreen-photo-hdr-read $out/first.heic` | HDR 回读要求画面有高光；没有高光的人像照片会不通过，属正常 |
| 镜头 | `--offscreen-camera-lens-check depth.heic $out` | 生成的深度夹具 |
| 估光、阴影、接收面、材质 | `--offscreen-photo-lighting-check`、`-shadow-check`、`-receiver-check`（`$out [depth.heic]`），`--offscreen-photo-material-light-check $out [气球.usdz]` | |
| 遮挡蒙版 | `--offscreen-photo-occlusion-mask-check <深度照片> $out` | iPhone 人像 |
| 面板呈现（HDR／SDR） | `--offscreen-photo-present-check <深度照片> $out` | |
| VRM | `--offscreen-vrm-photo-check`、`--offscreen-vrm-limb-history-check <人物.vrm>`、`--offscreen-vrm-spring-check`、`--offscreen-vrm-spring-photo`、`--offscreen-vrm-spring-collider-check` | 合成 VRM 或 Alicia；四肢历史检查之后接着查动作播放与撤回（BX-40），动作片段由检查自行生成；最后是人物缩放段（BB-D41 ⑥）：一行历史、夹限、撤回重做、保存重开，200% 人物的视线、四肢、发束、锚点与摄影网格等于 100% 放大一倍 |

完整列表和参数见 [`OffscreenCommands.swift`](../Sources/BalloonBox/OffscreenCommands.swift)。最近一次全量回归（2026-12-05，`5b1c797`）是 43 条命令、67 次进程全部通过，记录在 [开发进展](Progress.md) 的「全量离屏回归」。

### GPU 与 CPU 对照

摄影在 GPU 上渲染，CPU 路径作为对照。

```sh
"$app" --offscreen-photo-gpu-check "$out" round.usdz \
  --vrm AliciaSolid_vrm-0.51.vrm --photo iphone_portrait_photo.heic [--lightweight] [--layers] \
  [--only <场景名前缀>] [--previews-only] [--gpu-only]
```

- 同一请求在 CPU 和 GPU 上各渲染一次，逐像素比较，结果写入 `gpu-compare.json`。
- 加 `--lightweight` 比较轻量预览，否则比较写实静帧。
- 加 `--layers` 比较 PSD 和物体导出的图层。
- 加 `--open-balloon <交接包 zip 或文件夹>`（可重复，只用于写实）检查充放气气球的材质菜单、撤回、项目保存与重开、正常与 MAX 的透光色调，再在 CPU 和 GPU 上比较两态的粉色预设（场景名以 `open-` 开头）。与 `--layers` 同用时改为比较这两个场景的 PSD 和物体导出，并核对气球自己的图层（完整 PSD、画布物体 PSD、紧裁 PSD 与 PNG）盖住按导出尺寸追踪出的轮廓、最低 1 cm（气嘴）和穿过两层壁的像素；只跑一态可加 `--only open-round-pink-normal` 之类。
- 判读：p99 为 0，超过 8/255 的像素在万分之一以下，即属正常。少数大差异出在光栅三角形边缘，[开发进展](Progress.md) 里有每个场景的记录。

诊断开关只在诊断版有效：

| 开关 | 作用 |
| --- | --- |
| `BBOX_PHOTO_RENDERER=cpu|gpu` | 强制使用某一种设备 |
| `BBOX_PHOTO_GPU_LOG=1` | 打印每帧各阶段的耗时，以及改走 CPU 的原因 |
| `BBOX_PHOTO_GPU_HEATMAP=1` | 显示写实画面每个像素的路径开销 |
| `BBOX_OCCLUSION_EDGE=off`、`BBOX_OCCLUSION_DECONTAMINATE=off` | 恢复旧的遮挡边缘、关闭边缘去色，用于前后对照 |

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

`--onscreen-ui-check` 把事件放进应用自己的事件队列，逐项验证：

1. 场景层级：双击改名后按 Return 确认、按 Esc 取消，右键「重命名」。
2. 照片画布：用键盘取深度参考点，与在同一位置单击的结果相同。
3. 灯光列表：点选添加的灯后按 ⌫ 删除它；主光、补光按 ⌫ 不变；场景物体都不受影响。
4. 深度画布：用键盘取样，与在同一位置单击的结果相同。
5. 遮挡蒙版：画一笔后 ⌘Z 撤回。
6. 物体导出：「无法导出物体」提示和结果表都能用 Esc 关闭。
7. 摄影面板 EDR：HDR 开时 drawable 有超过 1.0 的值；HDR 关时压到 1.0 以内。

结果在输出目录的报告里，每项以 `pass` 或 `FAIL` 开头。

`--onscreen-frame-rate` 报告：
- 编辑、环绕、接触、气球按压时实际上屏的 FPS 和超过 33 ms 的帧数；
- 拖动照片时每秒显示的新帧数，以及从拖动到显示的延迟；
- `--round-open`：充放气气球（Round v11、Donut、Treble 交接包）选中时，以 5 L/s 充气、放开放气、旁放自由方块再充气（接触锁步）、顶上放固定方块再充气（凹陷）各 5 秒的 FPS，视口是否跟上当前气量，以及检查器读数是否显示（另存窗口截图）。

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

## 6. 报告问题

请附上：

- 版本：`git log --oneline -1` 的提交号，以及用的是发布版还是诊断版。
- 操作步骤、预期结果、实际结果。
- 相关的截图、导出文件或项目文件（大文件放项目外即可，注明路径）。
- 如果是检查命令失败，附上完整的命令行和终端输出，以及输出目录里的报告。
