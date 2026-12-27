# BalloonBox重构交接与经验集

[主线物理开发交接](Compare-2026-12-27.md)汇总产品`50479ee`已完成的改动、实测结果、剩余阻塞和三份独立试验补丁。

2026年12月27日。首次交接提交为`fbd0439`，对应产品源码[8f4580f](https://github.com/KafuuKion/BalloonBox/commit/8f4580f1a94b975444aba365d4377e97f32ca95c)。交接后的本机产品更新见[支撑与折层](../SupportedFolds-2026-12-27.md)、[卷口、贴地与子步统计](../RollSupport-2026-12-27.md)、[接触、颈部与眼孔](../Contact-2026-12-27.md)、[密集折叠和膜层自交](../Folds-2026-12-27.md)、[连续调力、顶板恢复和并行查找](Parallel-2026-12-27.md)，当前本机构建见[开发进展](../Progress.md)。推荐先读本页和[本机失败案例](Native.md)，再根据任务读[云端试验和交付状态](Cloud.md)或[证据与复现](Evidence.md)。

[腔内道具的受力与逐帧自交](ContactReplay-2026-12-27.md)整理交接后的同输入对照、重开横拖、接触收尾的穿面时间、双壁局部翻转及未采用方案。下表记录验收版的表现，开发试验另列。

## 可以直接交给接手者的任务

> 接手BalloonBox的OPEN气球物理重构。以仓库main和[现行需求A区](../BalloonBox-Requirements.md)为准。先按真实使用复现最影响体验的问题。物理计算必须通用，禁止按气球族另写算法。不同材料、网格、口沿、开孔和边界条件通过数据输入。运行时保持可编辑，拖动、充放气、改力、松手、换向和多物体操作不能触发自动暂停、拒绝继续或让气量停住。保留用户主动暂停、保存姿态、授权和资产身份检查。可以改架构，优先用同一输入说明原来哪里错、改后改善了什么、什么情况下仍会失败。交付可恢复源码、影响范围、必要证据和余项。不要把历史试验逐项变成构建门槛。

## 还有什么没完成

|使用场景|最后一次看到的问题|接手时最有用的对照|
|---|---|---|
|气球放空后包住道具|Treble固定环和自由环放空并保持1秒后，中面均为0对，绘制双壁仍有8,520和3,620对。固定环回充时中面一度出现87对相交。|[逐阶段记录](Evidence/SupportedFoldReplay.csv)和[完整双壁](Evidence/SupportedFoldWalls.csv)。分别测放空末帧、保持途中和回充途中。|
|横拖后重新充气|Treble自由环在35%重开，横拖折返，放至30%再回充。372帧中只有最初放空时2帧出现中面自交。|[实际对照](../SupportedFolds-2026-12-27.md)同时记录最长物理边、道具穿入和换侧。|
|密集折叠时交互变慢|Treble放空保持段每物理帧中位耗时为固定环125.54、自由环94.49毫秒。|[分段计时](../SupportedFolds-2026-12-27.md)显示固定环主要耗时在膜层接触，自由环主要在道具贴合。保留运动次序和结果。|
|外形和物理不能同时满足|Treble最大眼孔尖端超出量从3.60降到0.20毫米，仍有两对外壁相邻面转角超过60度。云端新材料多处达到力平衡，形状仍偏。|[现用折痕修正](../Contact-2026-12-27.md)保留原包物理中面和材料厚度。静态目标、数值平衡和实时显示分别检验。|
|跨应用显示与文件恢复|glTF试导丢失体吸收。旧诊断样例的授权书签换签名后可能失效。|保留原件、内容指纹、材质角色和原始项目。用另一进程和另一构建验证。|
|人工和设备验收|本机临时签名、离屏验证和一部分旧版前台记录已留档。|以[人工验收清单](../Manual-Acceptance.md)集中复看交互、气球观感、真实设备、Finder和宿主软件。|

## 当前数据流

1. [OpenBalloonPackage.swift](../../Sources/BalloonBox/OpenBalloonPackage.swift)按固定顺序读取四个端点。D是排空，P是松弛，N是正常，MAX是最大。OPEN指解开，TIED指打结。以四份载荷的内容确认身份。几何批准、材质批准、物理验证分别记录。
2. [OpenBalloon.swift](../../Sources/BalloonBox/OpenBalloon.swift)的`materialInput()`和[AssetShell.swift](../../Sources/BalloonBox/Dynamics/AssetShell.swift)把不同来源转换为材料三角网格、固定口沿、厚度、刚度、压力参考与显示采样。周期环带是否可简化由[RingGrid.swift](../../Sources/BalloonBox/Dynamics/RingGrid.swift)判断。输入格式差异留在这里。
3. [SceneState.swift](../../Sources/BalloonBox/SceneState.swift)接收编辑、计算每个气泵已经经过的时间并发布整帧。[SceneDynamics.swift](../../Sources/BalloonBox/SceneDynamics.swift)维护串行的三维世界，向其中提交气量、拖动、固定、释放和局部施力。读数、视口、项目保存和恢复需要对应同一帧。
4. [World.swift](../../Sources/BalloonBox/Dynamics/World.swift)和[WorldIntegration.swift](../../Sources/BalloonBox/Dynamics/WorldIntegration.swift)推进位置、接触和速度。[Material.swift](../../Sources/BalloonBox/Dynamics/Material.swift)处理膜拉伸、剪切、压缩及局部力，[Gas.swift](../../Sources/BalloonBox/Dynamics/Gas.swift)和[Mouth.swift](../../Sources/BalloonBox/Dynamics/Mouth.swift)处理净容积、压强和腔内占用。当前仍借助[无障碍参考形状](../../Sources/BalloonBox/Dynamics/OpenWorldReference.swift)，材料和真实内压有待标定。
5. [Contacts.swift](../../Sources/BalloonBox/Dynamics/Contacts.swift)、[ContactsMesh.swift](../../Sources/BalloonBox/Dynamics/ContactsMesh.swift)和[SelfContact.swift](../../Sources/BalloonBox/Dynamics/SelfContact.swift)分别负责刚体耦合、导入网格与膜层接触。[AssetSurface.swift](../../Sources/BalloonBox/Dynamics/AssetSurface.swift)重建内外壁，[SurfaceCreases.swift](../../Sources/BalloonBox/Dynamics/SurfaceCreases.swift)处理局部折痕和着色。物理中面、显示三角面、接触采样面和最终可见图像是四层证据。
6. [SceneDocument.swift](../../Sources/BalloonBox/SceneDocument.swift)、[SceneProjectFile.swift](../../Sources/BalloonBox/SceneProjectFile.swift)、[WorkspaceRecovery.swift](../../Sources/BalloonBox/WorkspaceRecovery.swift)承接保存、自动暂存和资源恢复。动作语义见[操作历史](../Action-History.md)和[场景文件](../Scene-Document.md)。

## 交接范围

- 本机主线包含12月15日远端基线后至12月27日的改动。旧版[应用交接](../Handoff-Guide-App.md)与[物理交接](../Handoff-Guide-Physics.md)保留设计背景。12月26日17:21的[交接稿](../Continuation-2026-12-26.md)早于常驻物理世界接入，里面列作草稿的核心已落地。最新入口是[开发进展](../Progress.md)。
- [云端增量清单](Evidence/CloudFiles.csv)按文件ID去重，提供真实文件名、来源、更新时间、大小、SHA-256和原链接。仓库保留可以离线查看的结论、表格、环形道具和候选补丁。大模型、诊断截图、构建包、拟合缓存和私人原图留在原存储处。Drive访问权限沿用原设置。
- 复用旧证据时，关注版本、帧路径、单位和失败分母。单个试验的数值门限属于工程记录。新架构可以用更直接、更便宜的证据证明相同的用户需求。
