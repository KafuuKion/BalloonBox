# 证据与复现

[交接入口](README.md)　[本机经验](Native.md)　[云端经验](Cloud.md)

## 版本和可用资料

交接后当前分支的独立求解记录见[顶板恢复与并行对照](Parallel-2026-12-27.md)。以下为交接基线。

|对象|可复核入口|边界|
|---|---|---|
|交接时本机产品|[8f4580f](https://github.com/KafuuKion/BalloonBox/commit/8f4580f1a94b975444aba365d4377e97f32ca95c)，源码树`fc0bb2909f7cf3ba3fd2278314a3442497b251a3`|0.1.0，Apple Silicon，macOS 26以上。本机临时签名，App和Quick Look扩展严格验签、ZIP解包回读通过。|
|构建与恢复|[源码增量、签件回执、局部施力记录](https://drive.google.com/file/d/1T6fVb42sxUZA9ym8-rmEye6KqEmL2GZ7/view)，[本机发行入口](../Manual-Acceptance.md)|发行ZIP为7874469字节，SHA-256为`5e720e0181f46130cbde4962a9b09893f3dbee887f7202f501258f14c1dfa50f`。恢复包是源码和证据，发行App留在本机。|
|解开态原包|[Round v11](https://drive.google.com/file/d/1SghVKyBfgP9KMDch819uvJaW0OBiwWqV/view)、[Donut D20 v5](https://drive.google.com/file/d/1pyuEQ7o5wd5s7WU2shpGm__9Z_n0qDMp/view)、[Treble](https://drive.google.com/file/d/1XPnlr6Blp_MDOx9xugaz1xFCEocc_VKw/view)|12月4日原件。应用指纹按D、P、N、MAX四份端点内容依次计算，区别于压缩文件摘要。|
|环形道具|[torus.usdz](Evidence/torus.usdz)、[生成源](Evidence/MakeTorus.py)|本机12月26日试验的288点、576面闭合环面，主半径28毫米、管半径11毫米，进入夹具后按气腔调整缩放。SHA-256为`1b0fd1fe106d0b4467aa9b6f67904548a19d37eb903be0f95bdf05818ff10d56`。生成源以独占方式创建同目录文件，复现时复制到空目录执行。|
|新版静态和物理资料|[云端文件列表](Evidence/CloudFiles.csv)、[静态索引](Evidence/BS3D-Current-Static-Art-20261226.json)、[物理目标](Evidence/BS3D-Current-Physical-Target-Index-20261226-r2.json)|目录含原始Drive地址和内容摘要。按原件、候选几何、已审艺术、已审材质和物理试验分开使用。|

应用三份原始OPEN资产的内容指纹如下。

|文件|端点内容SHA-256|
|---|---|
|Round v11|`52d631383ff4b1583975fcdfd244c29c249e71c2cffbfe8cd5497b9ffc8bcc86`|
|Donut D20 v5|`e46be08a96d7db1b00f7f6d0e932b126c4eee63d5ea133eec55eee4b9f8d77e9`|
|Treble|`86223e3ca3861fa7beeafacd3200214d1e17075e702a85069db701b9acea3e94`|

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

三个补丁均来自独立构建的源码快照，相对同一个`8f4580f`，各自包含`AssetShell.swift`、`AssetSurface.swift`、`SurfaceCreases.swift`的差异。它们是备选方案，在独立工作树中任选其一。fair75和peak76保留原试验的诊断输出。最后一次构建成功的候选是smooth77，正式产品仍为原基线。

|候选|已有结果|未解决的问题|
|---|---|---|
|[fair75](Candidates/fair75.patch)|按局部弯曲程度约束参考细节位移。原包MAX开口参考76.63平方毫米、运行基线100.67、候选81.02。相同坐标的投影交并比75.32%升至89.97%，右端多出3.60毫米降至1.68毫米。|最大外壁相邻角约86.02°，尖角仍可见。|
|[peak76](Candidates/peak76.patch)|加强较大偏移的权重。MAX面积79.45平方毫米，交并比90.13%，右端多出1.15毫米。|最大相邻角89.11°，更接近反折。中间档的变化并非处处优于fair75。|
|[smooth77](Candidates/smooth77.patch)|限制极端权重、隔离卷边和开放边界，独立构建退出0。正常、17.23升、21.29升、24.8升、最大共五档，每档138368个显示顶点。重开后位置、法线和厚度三项一致。|停工时尚未完成同口径开口、反折、接触和观感评估。没有把前两版测量值移作smooth77结论。|

前两版五档的物理中面、参考面、厚度数据与既有捕获一致，变动区未检出严格穿面，内外壁相邻面未检出超过90°。以上开口数值只比较原包MAX同一坐标系下沿深度方向投影的外壁，栅格0.025毫米。新几何r0开口的量级不同，详见[几何装载报告](../Geometry-2026-12-26.md)。

```sh
git apply --check Docs/Refactor/Candidates/smooth77.patch
git apply Docs/Refactor/Candidates/smooth77.patch
```

[三组源码摘要](Evidence/CandidateSources.csv)可核对补丁应用前后文件。[smooth77云端恢复包](https://drive.google.com/file/d/1F5mVcE-cMVBwFsj1nk4r4Cd0JjhgbbFO/view)保留两套源码、选帧、五档预览及回读记录。[33份捕获文件指纹](Evidence/smooth77-sha256.txt)中每行依次为SHA-256、文件名和字节数。完整捕获留在本机。

## 核对原则

定位时优先选择能改变工程判断的旧证据。几何比较先核对单位、坐标系、比例、视角、固定点和网格版本。回充比较保留气量及步长历史。压力试验写明绝对力、相对力的分母、接触和能量状态。交叠报告注明是瞬时还是累计、是否排除共享顶点、检查了哪一层网格。确认性能收益时区分首帧、持续成本、整步和屏幕刷新。历史阈值和离屏探针不自动成为后续开发的强制条件。
