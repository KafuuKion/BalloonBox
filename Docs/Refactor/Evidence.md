# 证据与复现

[交接入口](README.md)　[本机经验](Native.md)　[云端经验](Cloud.md)

## 版本和可用资料

[现行验收清单](../Manual-Acceptance.md)同时使用 12 月 27 日统一交接中的七族四态 GLB 包和 12 月 4 日的三族 OPEN 原包。旧项目重联还依赖[原名、书签和内容指纹](../Scene-Document.md)。下表对应重构前的交接，后续版本见[开发进展](../Progress.md)。

|对象|可复核入口|边界|
|---|---|---|
|重构前的交接产品|[8f4580f](https://github.com/KafuuKion/BalloonBox/commit/8f4580f1a94b975444aba365d4377e97f32ca95c)，源码树`fc0bb2909f7cf3ba3fd2278314a3442497b251a3`|0.1.0，Apple Silicon，macOS 26以上。本机临时签名，App和Quick Look扩展严格验签、ZIP解包回读通过。|
|构建与恢复|[源码增量、签件回执、局部施力记录](https://drive.google.com/file/d/1T6fVb42sxUZA9ym8-rmEye6KqEmL2GZ7/view)，[人工验收入口](../Manual-Acceptance.md)|发行ZIP为7874469字节，SHA-256为`5e720e0181f46130cbde4962a9b09893f3dbee887f7202f501258f14c1dfa50f`。恢复包是源码和证据，发行App留在本机。|
|解开态原包|[Round v11](https://drive.google.com/file/d/1SghVKyBfgP9KMDch819uvJaW0OBiwWqV/view)、[Donut D20 v5](https://drive.google.com/file/d/1pyuEQ7o5wd5s7WU2shpGm__9Z_n0qDMp/view)、[Treble](https://drive.google.com/file/d/1XPnlr6Blp_MDOx9xugaz1xFCEocc_VKw/view)|12月4日原件。应用指纹按D、P、N、MAX四份端点内容依次计算，区别于压缩文件摘要。|
|环形道具|[torus.usdz](Evidence/torus.usdz)、[生成源](Evidence/MakeTorus.py)|本机12月26日试验的288点、576面闭合环面，主半径28毫米、管半径11毫米，进入夹具后按气腔调整缩放。SHA-256为`1b0fd1fe106d0b4467aa9b6f67904548a19d37eb903be0f95bdf05818ff10d56`。生成源以独占方式创建同目录文件，复现时复制到空目录执行。|
|12月26日静态和物理资料|[云端文件列表](Evidence/CloudFiles.csv)、[静态索引](Evidence/BS3D-Current-Static-Art-20261226.json)、[物理目标](Evidence/BS3D-Current-Physical-Target-Index-20261226-r2.json)|目录含原始Drive地址和内容摘要。按原件、候选几何、已审艺术、已审材质和物理试验分开使用。|

[原包回执](../Continuation-2026-12-12.md#原件与夹具)记录 ZIP 字节数和整包摘要。[应用](../../Sources/BalloonBox/OpenBalloonPackage.swift)按 D、P、N、MAX 顺序对四份端点的原始字节连续计算 SHA-256。若重新压缩，核对外包和端点两层摘要，并另查清单和附件是否齐全。

|原包|ZIP 字节|ZIP SHA-256|端点内容 SHA-256|
|---|---:|---|---|
|Round v11|32,453,278|`d4964d3c507c7f9a9ed36f3e9b36def2d088348cff69bc34f5fbab9fc04642a1`|`52d631383ff4b1583975fcdfd244c29c249e71c2cffbfe8cd5497b9ffc8bcc86`|
|Donut D20 v5|90,987,619|`21b1adc9cf6199be81af5ac1cace729574971c051111b9fdec0f4158b5fc9aaf`|`e46be08a96d7db1b00f7f6d0e932b126c4eee63d5ea133eec55eee4b9f8d77e9`|
|Treble|56,558,052|`3c60a969ac1eca77fc9233c86acae955d604d8dbee6742e0ecba95f569f9de84`|`86223e3ca3861fa7beeafacd3200214d1e17075e702a85069db701b9acea3e94`|

## v24三球场景

跨版本重开请取[58d947d的原始验收包](https://drive.google.com/file/d/1vTtM6hMI46qE0pLWzYuwwvvcPCen7_8o/view)内的`sample/三球同场充放气.bbproj`，同目录有预览图。保留一份原件，使用副本验收。外层ZIP的字节数与SHA-256见[交接清单](Evidence/CloudFiles.csv)中`BalloonBox-World-58d947d-Source-and-Receipts-20261227-0119.zip`一行。项目本身为3,269,262字节，包内`SHA256SUMS.txt`记录的SHA-256为`5a4119d79e9c1ba11b1294a576c62eaad0c6a68b81442dec54b6712b8327e746`。

场景书签对应上表的三份12月4日OPEN原包。换机时保留原文件名，按四端点指纹核对。分别检查各对象的位置、速度与壁厚数组长度。Round的三个数组均为1,401项，Donut均为4,159项，Treble均为4,183项，三份物理状态均未写入`schemaVersion`。用这份文件复核[版本校验与Round网格迁移](../Scene-Document.md#充放气气球的连续物理存档)，再做[重开与续算验收](../Manual-Acceptance.md#3-充放气接触和形状)。

## 七族GLB交接包

从[3D艺术与资产详情](https://drive.google.com/file/d/12YXuIJfXzr_YPMyt5qAtY4Uaciv11K_Y/view)的「BalloonBox交接资料与历史恢复」进入2026-12-27七族28态统一交接目录。导入时选择每族的`01-<family>-D-P-N-MAX-GLB.zip`。保留Heart原四态。Donut的静态D为TIED，复现历史OPEN D时使用上表的Donut D20 v5原包。

先按目录中的`00-SHA256SUMS.txt`核对整包，再按包内`MANIFEST.json`和`SHA256SUMS.txt`核对四个GLB。应用按[端点顺序](../../Sources/BalloonBox/RoundOpenSource.swift)依次读取D、P、N、MAX原始字节，连续计算一次SHA-256。表中两列摘要取自2026-12-29回读的七个原包。

|族|ZIP字节|ZIP SHA-256|四端点内容SHA-256|
|---|---:|---|---|
|Round|29,774,641|`08341fdcdf0e8bedeebee4306a15aef8918557a661a588d275df4a2a1deec075`|`ddcfae10cdb2b2679b650bb59c91425547557574f183d9970cc3413f27507e36`|
|Donut|76,857,842|`91b7409a6dac33e7bbc6702e5ac71b79696619fb1527ec572a1e71ff9e0f6623`|`fe22868e4ac7ec6ca2b96a60caaefed7569ce91c6e70a322b344ec0f55ae67aa`|
|Treble|67,723,920|`492b18d6cc3580c7c26db21817ea1d67217964779dcfa459697847705052109f`|`ac40a4cf3ed8e5d7cfdb42c4eb7fcc33808e575912aa8770e01c0fb917518b73`|
|Notes|66,059,287|`df7468a6092b991cbf75561401ff582762fd42b30dc63a45bd980c303f7df122`|`c48ce6da4da73b8405de5ac765e098fed9e49cc76ccd016cf0e131a4c49fd453`|
|Bunny|82,082,090|`3eb90170a5026bf505cdda7e5f958acfa8ea8250a4d6f6f9701e10134ce15691`|`2dbf9abb5ca69cdc0c4162328d08e1d368256c4c84e61d4a9e459a73735c23df`|
|Rabbit-cookie|64,984,139|`8ff71d0cbbfb3adaa0f960c48e3e77ae8766f0ba031917e3ff44c02b980fcd5a`|`de21994a740cf311db790057b26fc09806dd0850668fbd8119c30e821c982f99`|
|Heart|56,520,862|`94b6c7a3c4c33c5de588ba8e091e0e39689ef5636a458c0e2a4cf2c8abf926d7`|`b157b5fca27eaf8aa5caceb572c36897017e24624656cab07030ac46b1709224`|

重开旧项目时保留原包名和书签。若需重新定位，先核对项目所记的内容指纹，再按[场景文档](../Scene-Document.md)核对v24到v25的状态恢复。模型来源、材质审批与物理目标分别见[云端资料说明](Cloud.md)。

## 最小复现选择

现成命令及其覆盖范围见[测试指引](../Testing-Guide.md)。下面从仓库根目录构建独立诊断App，按实际问题选一条。环境变量`ROUND_ZIP`、`DONUT_ZIP`、`TREBLE_ZIP`指向上述原件的本机绝对路径。首次拟合需要时间，确认缓存指纹及推导代数后可以复用。

```sh
export BBOX_BUILD_DIR="$(mktemp -d)"
export BBOX_SHELL_CACHE="$BBOX_BUILD_DIR/fit-cache"
BBOX_OFFSCREEN=1 BBOX_CONFIGURATION=release bash Scripts/build_app.sh
app="$BBOX_BUILD_DIR/BalloonBox-Offscreen.app/Contents/MacOS/BalloonBox"
prop="$PWD/Docs/Refactor/Evidence/torus.usdz"
"$app" --offscreen-round-open-check "$ROUND_ZIP" "$BBOX_BUILD_DIR/round" "$prop"
"$app" --offscreen-shell-open-check "$DONUT_ZIP" "$BBOX_BUILD_DIR/donut" "$prop"
"$app" --offscreen-shell-open-check "$TREBLE_ZIP" "$BBOX_BUILD_DIR/treble" "$prop"
```

- **折叠、横拖和贴地**。以固定卷口与自由环起步。从正常放空，回充至D和N之间35%，保存重开，沿水平方向每帧2毫米平移10帧再退回10帧，放气至30%，充回正常后保持2秒。此前按5升每秒、每秒60帧测量。[位移对照](Evidence/Motion.html)可下载后本地打开。图中两条显示曲线与物理曲线分别取每帧所有顶点中最大的值。固定环直接循环另作对照。
- **交叉操作**。同一物理步提交后、显示更新前，依次试改速、松手、反向、停止、重新按下、隐藏恢复。看选中球和其余气球经过的时间。局部施力测试另分整球位姿和去除刚体运动后的变形。
- **气量与占用**。同一帧记录气量、气体体积、道具占用和表压。Donut的几何通孔外道具可用小环，包围盒半对角线13毫米，局部中心约为(0,-85,0)毫米。腔内案例另建场景。保持当前气量后再比较表压和实际体积。原始记录见[占用表](Evidence/Occupancy.csv)。
- 仓库命令覆盖通用检查。逐帧横拖、候选对照和分段计时使用当时独立离屏构建，取数点和输入见[本机经验](Native.md)及对应专题。旧临时路径只用于原机定位。

## 眼孔候选如何恢复

[候选补丁目录](https://github.com/KafuuKion/BalloonBox/tree/fbd04395f2520172947bea9aeb7f1289f44969e1/Docs/Refactor/Candidates)中的三个补丁均来自独立构建的源码快照，相对同一个`8f4580f`，各自包含`AssetShell.swift`、`AssetSurface.swift`、`SurfaceCreases.swift`的差异。它们是备选方案，在独立副本中任选其一。fair75和peak76保留原试验的诊断输出。当时最后一次构建成功的候选是smooth77。

|候选|已有结果|未解决的问题|
|---|---|---|
|[fair75](Candidates/fair75.patch)|按局部弯曲程度约束参考细节位移。原包MAX开口参考76.63平方毫米、运行基线100.67、候选81.02。相同坐标的投影交并比75.32%升至89.97%，右端多出3.60毫米降至1.68毫米。|最大外壁相邻角约86.02°，尖角仍可见。|
|[peak76](Candidates/peak76.patch)|加强较大偏移的权重。MAX面积79.45平方毫米，交并比90.13%，右端多出1.15毫米。|最大相邻角89.11°，更接近反折。中间档的变化并非处处优于fair75。|
|[smooth77](Candidates/smooth77.patch)|限制极端权重、隔离卷边和开放边界，独立构建退出0。正常、17.23升、21.29升、24.8升、最大共五档，每档138368个显示顶点。重开后位置、法线和厚度三项一致。|停工时尚未完成同口径开口、反折、接触和观感评估。没有把前两版测量值移作smooth77结论。|

前两版五档的物理中面、参考面、厚度数据与既有捕获一致，变动区未检出严格穿面，内外壁相邻面未检出超过90°。以上开口数值只比较原包MAX同一坐标系下沿深度方向投影的外壁，栅格0.025毫米。新几何r0开口的量级不同，详见[几何装载报告](../Geometry-2026-12-26.md)。

```bash
# 在包含完整历史的仓库根目录，将独立副本还原到空目录。无需切换当前分支。
set -eo pipefail
dest="$(mktemp -d)"
git archive 8f4580f1a94b975444aba365d4377e97f32ca95c Sources/BalloonBox/Dynamics | tar -xf - -C "$dest"
git show fbd04395f2520172947bea9aeb7f1289f44969e1:Docs/Refactor/Candidates/smooth77.patch > "$dest/smooth77.patch"
(cd "$dest" && git apply --check smooth77.patch && git apply smooth77.patch)
echo "$dest"
```

[三组源码摘要](Evidence/CandidateSources.csv)可核对补丁应用前后文件。[smooth77云端恢复包](https://drive.google.com/file/d/1F5mVcE-cMVBwFsj1nk4r4Cd0JjhgbbFO/view)保留两套源码、选帧、五档预览及回读记录。[33份捕获文件指纹](Evidence/smooth77-sha256.txt)中每行依次为SHA-256、文件名和字节数。完整捕获留在本机。

另有[折层试验交接](https://github.com/KafuuKion/BalloonBox/blob/66a461f56db2d12f8672434148a412b246048102/Docs/Refactor/Compare-2026-12-27.md)中的 `firstField`、`localGate` 和 `stillCover`。复核时从 `66a461f` 提取对应补丁，以 `50479ee` 为源码基线，每次只试一个。Git 中的补丁只能还原源码差异，恢复选帧、签件和原始输入仍需各自的回执与原件。

## 核对原则

定位时优先选择能改变工程判断的旧证据。几何比较先核对单位、坐标系、比例、视角、固定点和网格版本。回充比较保留气量及步长历史。压力试验写明绝对力、相对力的分母、接触和能量状态。交叠报告注明是瞬时还是累计、是否排除共享顶点、检查了哪一层网格。确认性能收益时区分首帧、持续成本、整步和屏幕刷新。历史阈值和离屏探针不自动成为后续开发的强制条件。
