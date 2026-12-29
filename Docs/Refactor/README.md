# BalloonBox重构交接与经验集（历史归档）

> **状态更新（2026-12-27）**：基于本经验集开展的 AVBD V2 3D 物理重构已完成、经对照审计加固（吸收原并行主线 `7cdb1f3` 等）并正式合流至 `main`（`0047505`）。最新架构、实测指标与剩余事项请见 [AVBD-V2-Progress.md](AVBD-V2-Progress.md) 与 [开发进展](../Progress.md)。下文保留重构前（`fbd0439`）交接原文作为背景与对照档案。

2026年12月27日。本机开发暂缓，由外部agent接手。最后一份经过本机打包、验签和解包回读的产品源码为[8f4580f](https://github.com/KafuuKion/BalloonBox/commit/8f4580f1a94b975444aba365d4377e97f32ca95c)，随后记录为`6e0d79c`。本次归并不改变产品代码。推荐先读本页和[本机失败案例](Native.md)，再根据任务读[云端试验和交付状态](Cloud.md)或[证据与复现](Evidence.md)。

## 可以直接交给接手者的任务

> 接手BalloonBox的OPEN气球物理重构。以仓库main和[现行需求A区](../BalloonBox-Requirements.md)为准。先按真实使用复现最影响体验的问题。物理计算必须通用，禁止按气球族另写算法。不同材料、网格、口沿、开孔和边界条件通过数据输入。运行时保持可编辑，拖动、充放气、改力、松手、换向和多物体操作不能触发自动暂停、拒绝继续或让气量停住。保留用户主动暂停、保存姿态、授权和资产身份检查。可以改架构，优先用同一输入说明原来哪里错、改后改善了什么、什么情况下仍会失败。交付可恢复源码、影响范围、必要证据和余项。不要把历史试验逐项变成构建门槛。

## 还有什么没完成

|使用场景|最后一次看到的问题|接手时最有用的对照|
|---|---|---|
|气球放空后包住道具|Treble固定环、自由环直接放空时，膜自身相交分别272对、6对。固定环静置1秒仍有214对。|区分膜对膜和膜对道具。固定与自由、立即换向与保持后换向各自用同一起点。|
|横拖后重新充气|Treble自由环在35%重开，横拖再折返，放至30%后充回正常有91对自相交。半秒后92对，1秒和2秒快照均为0。|回充终帧和过程都要看。松开支撑时，仍有物理点在一帧内移动16.57毫米。[逐帧对照](Evidence/Motion.html)|
|密集折叠时交互变慢|独立求解中Donut内网格方块和Treble内球放空保持段单帧中位数曾达83.48和72.36毫秒。缩短搜索会改变后续受力次序。|比较同一路径的耗时、接触位置、交叠深度、重开状态。分别记渲染、网格发布和求解耗时。|
|外形和物理不能同时满足|原Treble最大态眼孔右端仍有尖角。新几何直接导入曾闭住通孔。云端新材料多处达到力平衡，形状仍偏。|分别对原包、新静态目标、数值平衡、实时显示做同侧对照。眼孔独立补丁未进入产品。|
|跨应用显示与文件恢复|glTF试导丢失体吸收。旧诊断样例的授权书签换签名后可能失效。|保留原件、内容指纹、材质角色和原始项目。用另一进程和另一构建验证。|
|人工和设备验收|本机临时签名、离屏验证和一部分旧版前台记录已留档。|以[人工验收清单](../Manual-Acceptance.md)集中复看交互、气球观感、真实设备、Finder和宿主软件。|

## 当前数据流

以下源码链接固定到 `8f4580f`，可按当时的文件布局复核。合流前另一条主线的[试验交接](https://github.com/KafuuKion/BalloonBox/blob/66a461f56db2d12f8672434148a412b246048102/Docs/Refactor/Compare-2026-12-27.md)和[外部原型对照](https://github.com/KafuuKion/BalloonBox/blob/66a461f56db2d12f8672434148a412b246048102/Docs/Refactor/Parallel-2026-12-27.md)保存在 `66a461f`。两组候选的基线不同，见[恢复说明](Evidence.md)。

1. [OpenBalloonPackage.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/OpenBalloonPackage.swift)按固定顺序读取四个端点。D是排空，P是松弛，N是正常，MAX是最大。OPEN指解开，TIED指打结。以四份载荷的内容确认身份。几何批准、材质批准、物理验证分别记录。
2. [OpenBalloon.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/OpenBalloon.swift)的`materialInput()`和[AssetShell.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/Dynamics/AssetShell.swift)把不同来源转换为材料三角网格、固定口沿、厚度、刚度、压力参考与显示采样。周期环带是否可简化由[RingGrid.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/Dynamics/RingGrid.swift)判断。输入格式差异留在这里。
3. [SceneState.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/SceneState.swift)接收编辑、计算每个气泵已经经过的时间并发布整帧。[SceneDynamics.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/SceneDynamics.swift)维护串行的三维世界，向其中提交气量、拖动、固定、释放和局部施力。读数、视口、项目保存和恢复需要对应同一帧。
4. [World.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/Dynamics/World.swift)和[WorldIntegration.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/Dynamics/WorldIntegration.swift)推进位置、接触和速度。[Material.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/Dynamics/Material.swift)处理膜拉伸、剪切、压缩及局部力，[Gas.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/Dynamics/Gas.swift)和[Mouth.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/Dynamics/Mouth.swift)处理净容积、压强和腔内占用。当前仍借助[无障碍参考形状](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/Dynamics/OpenWorldReference.swift)，材料和真实内压有待标定。
5. [Contacts.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/Dynamics/Contacts.swift)、[ContactsMesh.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/Dynamics/ContactsMesh.swift)和[SelfContact.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/Dynamics/SelfContact.swift)分别负责刚体耦合、导入网格与膜层接触。[AssetSurface.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/Dynamics/AssetSurface.swift)重建内外壁，[SurfaceCreases.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/Dynamics/SurfaceCreases.swift)处理局部折痕和着色。物理中面、显示三角面、接触采样面和最终可见图像是四层证据。
6. [SceneDocument.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/SceneDocument.swift)、[SceneProjectFile.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/SceneProjectFile.swift)、[WorkspaceRecovery.swift](https://github.com/KafuuKion/BalloonBox/blob/8f4580f1a94b975444aba365d4377e97f32ca95c/Sources/BalloonBox/WorkspaceRecovery.swift)承接保存、自动暂存和资源恢复。动作语义见[操作历史](../Action-History.md)和[场景文件](../Scene-Document.md)。

## 交接范围

- 本机主线包含12月15日远端基线后至12月27日的改动。旧版[应用交接](../Handoff-Guide-App.md)与[物理交接](../Handoff-Guide-Physics.md)保留设计背景。12月26日17:21的[交接稿](../Continuation-2026-12-26.md)早于常驻物理世界接入，里面列作草稿的核心已落地。最新入口是[开发进展](../Progress.md)。
- [云端增量清单](Evidence/CloudFiles.csv)按文件ID去重，提供真实文件名、来源、更新时间、大小、SHA-256和原链接。仓库保留可以离线查看的结论、表格、环形道具和候选补丁。大模型、诊断截图、构建包、拟合缓存和私人原图留在原存储处。Drive访问权限沿用原设置。
- 复用旧证据时，关注版本、帧路径、单位和失败分母。单个试验的数值门限属于工程记录。新架构可以用更直接、更便宜的证据证明相同的用户需求。
