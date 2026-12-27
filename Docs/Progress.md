# 开发进展

## 当前接续

2026年12月27日18:01，本机main产品源码`50479ee`。[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-50479ee/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-50479ee/BalloonBox-0.1.0-macOS-arm64-20261227-175102.Dh4I7U.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-50479ee/build-receipt.txt>)。应用、Quick Look扩展本机临时签名和ZIP回读通过。[人工验收](Manual-Acceptance.md)。

- [道具支撑和膜层自交](SupportedFolds-2026-12-27.md)。两版各3,160帧。物理中面自交从421帧降到81帧，原件横拖从198帧降到2帧，放空后余下262帧全为0。三个层次均无穿入环形道具，9次放空重开和1次35%重开通过。[逐帧对照图](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/contact-work/先贴合再分层实测.html>)。
- [绘制双壁](Refactor/Evidence/SupportedFoldWalls.csv)。40份快照交叠合计161,162→104,383对，正常气量及其保持21份清零。仍需处理放空时的双壁交叠、Treble固定环回充中的87对峰值和其他道具。密集折叠时固定环的主要耗时在膜层接触，自由环在道具反复贴合。[本机记录](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/contact-work/README.md>)。

## 12月27日17:36载荷分配试验与16:55卷口交付

2026年12月27日17:36更新[密集折叠逐帧实测](Refactor/ContactReplay-2026-12-27.md)。同一原件上对照5条充放气路径，每版3,160帧。相邻膜点分担载荷的独立候选将有中面自交的帧从421降至137，重开横拖从198降至2。继续处理固定环途中峰值、自由环放空时的显示面和其他腔内道具。

2026年12月27日16:55，本机main与外部重构并行。产品源码`fd7aec7`，[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-fd7aec7/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-fd7aec7/BalloonBox-0.1.0-macOS-arm64-20261227-165105.64Oghj.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-fd7aec7/build-receipt.txt>)。应用与Quick Look扩展采用本机临时签名，严格验签、ZIP解包回读通过。[人工验收](Manual-Acceptance.md)。

- [卷口、贴地和密集折叠](RollSupport-2026-12-27.md)。三族原包共2,788帧，物理中面、摆位网格和完整绘制面均未穿入环形道具，未换侧。与旧版逐帧气量一致，8次放空重开通过。直径2毫米的球能进出三族真实开口。[卷口与贴地穿入时点](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/contact-work/卷口与贴地穿入时点.html>)逐帧区分Round原有的177帧摆位穿入和另外27帧绘制穿入。
- [交叉计时](Refactor/Evidence/ContactSubstepTiming.csv)。每个子步继续计算碰撞，只在最后子步统计要发布的剩余穿入。四次共7,360帧、488份快照的求解结果一致。固定环保持段中位耗时从131.11降至124.52毫秒，内球从49.20升到50.54毫秒。
- [中面自交快照](Refactor/Evidence/RollMiddle.csv)。Round自由环放空保持从38对降到0。Treble固定环放空及保持仍有76和16对，重开横拖回充与自由环贴地拉长仍在处理。将张力施加到所有膜片接触会使部分回充恶化。[本机记录](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/contact-work/README.md>)保留这些独立试验。16:47回看[外部目录](https://drive.google.com/drive/u/0/folders/19R7xPH0fpTeLFplqEFKblRgnC2D-aqw_)的7项名称和更新时间，无新增。

## 12月27日16:11颈部、眼孔与接触查找

2026年12月27日16:11，本机main与外部重构并行。产品源码`6b60216`，[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-6b60216/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-6b60216/BalloonBox-0.1.0-macOS-arm64-20261227-160637.LAdVlk.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-6b60216/build-receipt.txt>)。应用及Quick Look扩展采用本机临时签名，严格验签和ZIP解包回读通过。[人工验收](Manual-Acceptance.md)。

- [接触、颈部与眼孔](Contact-2026-12-27.md)。Treble自由环回充正常时，颈部双壁相交从89对降到0，立即换向路径从93对降到0。复核直接充放气1,788帧、6次重开。[回充后颈部对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/contact-work/回充后颈部对照.html>)和[眼孔与上环实测](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/contact-work/眼孔与上环实测.html>)。最大气量时眼孔右端超出原件轮廓的距离从3.60降至0.20毫米。
- [交叉计时](Refactor/Evidence/ContactTiming.csv)。保持段独立物理计算的中位耗时下降6.5%-15.1%。Treble固定环仍需140.30毫秒。两轮正反顺序各版每次1,840帧、122份快照，物理结果逐值一致。
- 继续追踪放空时的自交和贴地过度拉伸。Treble固定环放空保持1秒后物理中面仍有16对相交。自由环同阶段物理中面相交0对，但显示内外壁相交10,681对，一条材料边长达88.94毫米。35%重开横拖后回充的91对物理相交在1秒内消退。[本机记录](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/contact-work/README.md>)。

## 12月27日14:47密集折叠和卷口支撑

2026年12月27日14:47，本机main与外部重构并行。产品源码`a16083d`，[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-a16083d/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-a16083d/BalloonBox-0.1.0-macOS-arm64-20261227-144331.fuJ6m2.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-a16083d/build-receipt.txt>)。本机临时签名，应用与Quick Look扩展严格验签、ZIP解包回读一致。[人工验收入口](Manual-Acceptance.md)。

- [密集折叠和膜层自交](Folds-2026-12-27.md)。先按原顺序修正保留的接触对，同时只读查找新接触。相同轨迹的四组密集保持场景单帧中位耗时降低2.4%-11.6%。固定支撑改动后，快速排除使四组中位耗时降低7.3%-10.4%，固定环降至159.84毫秒。详见[交叉计时](Refactor/Evidence/FoldOverlap.csv)。密集保持段仍有慢帧。
- 只保留静止固定道具的支撑法向，手持移动沿实际路径扫掠。自由道具被地面抬高后，复核下方余隙及上侧接触。Treble固定环放空自交从272降至76对，保持1秒从214降至16对。应用直接充放气1,120帧没有道具穿膜和换侧，4次放空保存重开保持一致。[膜层自交对照图](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/fold-study/膜层自交对照.html>)和[离屏证据](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/fold-study/README.md>)。
- 自由环有静置的路径在放空时从7增至16对，交线变长，1秒后消除。重开横拖折返再回充的91对也在1秒后消除。下一步分开追踪短距离折层和相隔10-24条网格边的穿入，同时处理密集帧耗时。三族共用同一套计算。最大气量眼孔尖角仍待解决。
- [卷口支撑](Folds-2026-12-27.md#卷口接缝与颈部弯折)与[同向剖面](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/fold-study/卷口接缝对照.html>)。Treble回充正常，固定环的显示相交从25对降至0对，自由环从1,460降至89对。Donut自由环从11降至0对。直接充放气共1,788帧无道具穿膜或换侧，6次重开后保持一致。Treble自由环放空后保持1秒仍有10,681对显示相交。

## 12月27日13:15连续调力与同场运动

2026年12月27日13:15，本机main与外部重构并行。本地产品`7cdb1f3`，[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-7cdb1f3/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-7cdb1f3/BalloonBox-0.1.0-macOS-arm64-20261227-131115.8lwBvk.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-7cdb1f3/build-receipt.txt>)。本机临时签名，应用及Quick Look扩展验签和ZIP解包对比通过。[人工验收入口](Manual-Acceptance.md)。

- [连续调力与同场运动](Refactor/Parallel-2026-12-27.md#连续调力停泵与同场道具)。在原作用点持续调整同向力时，物理世界逐步发布，新参数从下一步生效。停泵、换向和清除施力时保留其他物体的运动时间。三球90个过程读数、15组交叉操作、6组自由下落对照见[本机证据](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/live-load/README.md>)。
- [顶板回摆分析](Refactor/Parallel-2026-12-27.md#拆分整体运动和局部变形)。Treble第9帧以整体回摆为主。按上一受压姿态拟合时，最大气量撤板跳动扩大到30.264毫米。两种速度校正也未改善峰值。保留`34b45df`的求解，停止这一方向的微调。密集折叠的耗时及局部自交、最大态眼孔尖角仍需解决。
- 交接时的[重构经验集](Refactor/README.md)已补充本机增量。外部重构同步时应保留真实经过时间、施力方向、清除动作和各个气泵的分开处理，沿用统一物理计算。

## 12月27日12:21顶板恢复和折叠查找

2026年12月27日12:21，用户要求外部重构与本机main并行。当前产品源码`34b45df`，[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-34b45df/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-34b45df/BalloonBox-0.1.0-macOS-arm64-20261227-121610.Jnfqaa.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-34b45df/build-receipt.txt>)。本机临时签名，应用和Quick Look扩展验签、ZIP解包对比通过。

- [顶板恢复、折叠实测与外部报告核对](Refactor/Parallel-2026-12-27.md)。压入17毫米后继续充气，20和80毫米厚的固定板在三族上首帧最大位移从13.47-15.85毫米降到1.18-1.23毫米，穿入低于0.1毫米需15帧。Treble第9帧仍有5.795毫米的运动。[逐帧图](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-34b45df/顶板恢复与回弹.html>)与[离屏证据](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-27/main-34b45df/README.md>)。
- 自接触候选按原顺序合并，单独对照两轮总耗时均减少，密集折叠慢帧、膜层自相交和眼孔尖角仍在。接下来优先查恢复后的整体摆动与接触响应，沿用三族共用计算。[人工验收入口](Manual-Acceptance.md)。
- [交接基线](Refactor/README.md)保留原结论。外部原型第3项未达到原型颈部相邻帧变化标准，暂不据此替换显示或求解架构。

## 12月27日09:17交接时状态

2026年12月27日09:17，用户决定暂缓本机开发，由外部agent接手重构。开发时段已结束。本轮只做既有结果归并、证据保全和Git交接。产品源码保持`8f4580f`，本机最后签件见下节。

- 从[重构经验集](Refactor/README.md)进入。[本机问题](Refactor/Native.md)覆盖通用物理、折叠接触、气量、局部施力、显示、恢复、摄影和设备。[云端进展](Refactor/Cloud.md)按应用与3D两份详情归并，含R45的11个实际结果、正式材质绑定和glTF核查。
- 最新独立候选smooth77已完成五档捕获和重开。三个眼孔候选均保留为[独立补丁](Refactor/Evidence.md)，未并入产品。正式版仍有密集折叠性能、局部自交和眼孔尖角问题。运行时不自动暂停或拒绝，三族共用物理，详见[现行需求](BalloonBox-Requirements.md)。
- 本机02:21以后发布目录没有变化。完整诊断和大资产仍在原机与Drive。交接目录内含可离线查阅的证据和环形道具。

## 12月27日02:21局部施力提速与本机发行

12月27日02:21，最新本机验签版`8f4580f`。[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-021802.DgI3MX/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-021802.DgI3MX/BalloonBox-0.1.0-macOS-arm64-20261227-021802.DgI3MX.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-021802.DgI3MX/build-receipt.txt>)。应用与Quick Look扩展严格验签、ZIP解包和归档回读通过。使用本机临时签名。

- [人工验收](Manual-Acceptance.md)、[三球同场项目](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/三球同场充放气.bbproj>)、[7份本机样例](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/>)、[材质对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/material/清透粉与原三色对照.html>)及[逐帧位移对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/curvature/横拖后显示位移-tri65.html>)。
- 三族共用求解和局部施力计算。[240个施力帧的两轮对照](OpenWorld-2026-12-26.md#12月27日0218局部施力与撤力)显示，受力分配总耗时减少约82%-83%，整步减少约8%-9%。各节点受力权重一致。
- 物理后续重点为[密集折叠与膜自身相交](Fold-2026-12-26.md)，另有[原件眼孔及新几何适配](Geometry-2026-12-26.md)。用户操作只固定卷口时，撤力后局部形变先消退，球身回摆仍需时间。保留[清透粉材质](Crystal-2026-12-26.md)、[多球同时操作](OpenWorld-2026-12-26.md)和[暂存与恢复](Scene-Document.md#工作区自动暂存与恢复)记录。本轮04:00前安全收尾。

## 12月27日02:09气量与道具占用

[Donut环孔对照](OpenWorld-2026-12-26.md#12月27日0209环孔气腔与保持气量)表明，环孔中央道具占用0毫升，同尺寸道具放入气腔内扣除0.780毫升。保持气量时体积与压力可变。[逐帧表](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/occupancy/气量及占积.csv>)。中间子步统计优化收益不一致，未合入。

## 12月27日02:04贴地显示跳动

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-020024.u2vLUS/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-020024.u2vLUS/BalloonBox-0.1.0-macOS-arm64-20261227-020024.u2vLUS.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-020024.u2vLUS/build-receipt.txt>)。本机临时签名。应用和Quick Look扩展严格验签、ZIP解包回读通过。

- [三球同场](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/三球同场充放气.bbproj>)、[7份验收项目](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/>)、[材质对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/material/清透粉与原三色对照.html>)和[逐帧位移对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/curvature/横拖后显示位移-tri65.html>)。
- 曲率随离地间隙连续恢复，网格边缘按几何关系确定接触方向。三族共用。Treble横拖后回充第73帧的最大显示位移从16.25降到2.64毫米。2915次网格输出检查无道具穿膜或显示顶点低于地面，[实测及限制](Fold-2026-12-26.md#12月27日0200贴地曲面与网格边缘)。
- 物理侧仍有密集折叠性能、局部自相交和脱离支撑时的快速运动。原包最大态眼孔尖角仍在，新几何显示试验独立保留。

## 12月27日01:49施力时保持多球充放气进度

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-014614.McfH7D/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-014614.McfH7D/BalloonBox-0.1.0-macOS-arm64-20261227-014614.McfH7D.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-014614.McfH7D/build-receipt.txt>)。本机临时签名，应用、Quick Look扩展及ZIP解包回读通过。

- [三球同场充放气](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/三球同场充放气.bbproj>)与[7份本机验收项目](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/>)。修复正在计算时施力或清除施力导致所有气球少算一步气量的问题。三球15组操作中最大误差由16.67毫升降至0.000002毫升以内。
- [横拖回充复测](Fold-2026-12-26.md#回到正常气量后继续运行)中，Treble带自由环回充结束时仍有91对膜片相交，继续1秒和2秒的快照均为0。环形道具一直在腔内。密集折叠性能、放空和回充时的局部自相交、最大态眼孔尖角继续跟进。

## 12月27日01:40批量恢复充放气交接包

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-013650.qgCw3D/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-013650.qgCw3D/BalloonBox-0.1.0-macOS-arm64-20261227-013650.qgCw3D.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-013650.qgCw3D/build-receipt.txt>)。本机临时签名，应用、Quick Look扩展及ZIP解包回读通过。

「场景文件」的「从文件夹恢复原件…」一次找回缺失的气球ZIP和USDZ道具，整批可撤回。旧三球项目及气球与道具混合项目均已验证。已按原件指纹为本机正式应用补齐Donut和Treble的两份d12拟合缓存，共42267593字节，见[缓存回读](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/recovery51/cache.txt>)。[恢复方式和实测结果](Scene-Document.md#从文件夹找回气球交接包)。

## 12月27日01:34单球保持与本机验收样例

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-013115.3uqANW/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-013115.3uqANW/BalloonBox-0.1.0-macOS-arm64-20261227-013115.3uqANW.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-013115.3uqANW/build-receipt.txt>)。本机临时签名，应用、Quick Look扩展及ZIP解包回读通过。

- [三球同场充放气](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/三球同场充放气.bbproj>)、[清透粉](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/ClearPink.bbproj>)和[全部7份项目](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/>)替代下文历史项目。另一份构建已恢复18个对象和4张背景。原件须保留在本机可读取的位置。
- 「保持当前气量」只影响选中气球，支持撤回与重做。气量与气体体积分列，额外显示道具的腔内占用。
- 继续处理通用求解的密集折叠性能、Treble放空时局部自相交及最大态眼孔尖角。新几何显示候选独立保留。

## 12月27日01:12多球同时充放气

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-010908.IW4kVq/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-010908.IW4kVq/BalloonBox-0.1.0-macOS-arm64-20261227-010908.IW4kVq.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-010908.IW4kVq/build-receipt.txt>)。本机临时签名。应用及Quick Look扩展严格验签、ZIP解包与归档回读通过。[清透粉同场项目](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/material/ClearPink.bbproj>)、[四态对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/material/清透粉与原三色对照.html>)和[三族环形道具样例](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/ec9e370/>)。

[三球同场充放气](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/58d947d/三球同场充放气.bbproj>)与[项目预览](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/58d947d/三球同场.png>)。压缩项目内嵌背景和Finder预览，三个原版OPEN气球按本机书签读取。已验证重开后的气量、目标、速率、物理状态、材质、取景及继续运行后的气量。[回读记录](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/58d947d/回读.txt>)

- 操作一只气球的速率、停止或换向，其他气球的充放气继续按时间推进。24组双球操作、三族同场与隐藏恢复检查通过。
- 三族共用物理计算。密集折叠时，缩小候选保留范围可降低耗时，但回充或静置自相交增加，保留原计算。待处理的还有Treble放空局部自相交、原包最大态眼孔尖角。新几何显示试验保留独立补丁。

## 12月27日00:33接触修复与本机验签版

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-003023.rQzuOO/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-003023.rQzuOO/BalloonBox-0.1.0-macOS-arm64-20261227-003023.rQzuOO.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-003023.rQzuOO/build-receipt.txt>)。本机临时签名。应用和Quick Look扩展严格验签、ZIP解包与归档回读通过。[清透粉同场项目](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/material/ClearPink.bbproj>)、[四态对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/material/清透粉与原三色对照.html>)和[三族环形道具样例](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/ec9e370/>)。

- 接触移至相邻面后，继续完成位置修正。重绘后的自由环场景的5帧道具穿膜降到0。正式版三族共用物理，原包1628帧与旧版轨迹一致，6次重开通过。仍有密集折叠耗时、Treble放空时膜层自相交、原包最大态眼孔小尖角。
- 新Treble候选在[同机位上环对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/physical-index/candidate-r0/overlays/同机位上环对照.html>)中，最大态开口交并比95.90%，中心偏移0.10毫米，五档运行网格未检出背向相邻面。显示试验改变原包重绘结果，固定环放空时相交面增多，保留独立补丁。正式版沿用原包与原缓存。

## 12月27日00:06清透粉与本机验签版

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-000300.kc2PTU/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-000300.kc2PTU/BalloonBox-0.1.0-macOS-arm64-20261227-000300.kc2PTU.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-000300.kc2PTU/build-receipt.txt>)。本机临时签名。应用及Quick Look扩展严格验签、ZIP解包和归档回读通过。[四态对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/material/清透粉与原三色对照.html>)和[清透粉同场项目](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/material/ClearPink.bbproj>)。

- 12月26日23:46用户已认可六族24态水晶方向，取代下文的待验收状态。新增「水晶乳胶（清透粉）」可选预设，原项目与默认透粉保留。三族同场已通过保存重开、撤销和重做。CPU与Metal四态比较，排空态有两个像素的通道差超过5/255。
- 三族共用物理计算。密集折叠的两次换序比较和新几何对齐试验均保留在独立副本中。密集时求解仍慢，原Treble放空时折层有局部自相交，最大态眼孔有小尖角。新Treble候选的上环对齐还需兼顾旧缓存重绘差异。

## 12月26日23:47共用材料拟合压力项

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-234332.DOJnkL/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-234332.DOJnkL/BalloonBox-0.1.0-macOS-arm64-20261226-234332.DOJnkL.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-234332.DOJnkL/build-receipt.txt>)。本机临时签名。应用和Quick Look扩展严格验签、ZIP解包与归档回读通过。[三份样例](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/ec9e370/>)沿用原包。

两种输入格式共用同一项压力误差。新Round候选最大气量从5284.904升降到55.629升。每秒2升完成无道具循环3337帧，固定和自由环形道具788帧未检出穿膜或换侧。原Round包完整循环2401帧的测量记录逐字节相同。

三份新几何单独存放。新Treble候选直接导入后上环闭合，整体对齐试验已恢复开口，最大态开口仍偏大。原包在密集折叠时仍慢，Treble放空存在局部膜层自相交。

## 12月26日23:08贴地显示和本机样例

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-230319.fsfpoz/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-230319.fsfpoz/BalloonBox-0.1.0-macOS-arm64-20261226-230319.fsfpoz.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-230319.fsfpoz/build-receipt.txt>)。应用与Quick Look扩展严格验签、ZIP解包和归档回读通过。

本机样例[Round](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/ec9e370/Round-自由环形道具.bbproj>)、[Donut](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/ec9e370/Donut-自由环形道具.bbproj>)、[Treble](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/ec9e370/Treble-自由环形道具.bbproj>)。三份项目均已重开、拖动、折返并继续充气。取景包括完整充放气、环形道具近景和部分充气全景。[贴地横拖对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/floor28/贴地横拖对照.html>)已按本版更新。

Treble气嘴固定、气球部分充气时，显示最低点由地面下3.485毫米回到地面。三族固定与自由环形道具1628帧未检出显示顶点低于地面、道具穿膜或换侧。密集折叠时更新仍慢，Treble放空有局部膜层自相交，最大气量附近眼孔右端仍有小尖角。

## 12月26日23:08物理目标增量

已比对[云端物理目标索引r2](https://drive.google.com/file/d/11voT4hKjR7ECQWOlwGaro3_mU-M0B8J0/view)的[本机副本](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/physical-index/BS3D-Current-Physical-Target-Index-20261226-r2.verified.json>)和22:49记录的首版索引。10633字节，SHA256为`a638e98075c5f85b8f7b6237d72b29760297a45ee97dd5fad449326bf638d321`。首版所有字段保留。新增Donut松弛、正常、最大和Treble四态共7份开口内外壁拓扑及约2.2万面的内壁代理信息，还有Round松弛、正常、最大各10万面的独立中面代理信息。索引给出的误差来自双向顶点到三角面的采样。后续可用于形态对比，实际接触与连续碰撞继续用原始物理几何。本次比对范围为两份机器索引。

## 12月26日22:44本机验签版

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-224042.ScFEZy/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-224042.ScFEZy/BalloonBox-0.1.0-macOS-arm64-20261226-224042.ScFEZy.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-224042.ScFEZy/build-receipt.txt>)。应用与Quick Look扩展严格验签、ZIP解包和归档回读通过。

隐藏时舍弃尚未显示的计算结果和排队的时长。重新显示后沿用原来的运行选择和气量目标。运行中到达目标时刷新暂存。三族在[隔离目录复查](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/restore27/暂存回读.txt>)中，隐藏前、隐藏后和重开时的膜状态一致。充气与放气的6次到达均回读一致，分别只保留一份恢复记录。离屏调用覆盖隐藏状态切换、到达通知和暂存读写，快捷键和窗口操作见人工验收。

[三族逐帧位移](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/neck26/逐帧位移.html>)覆盖无道具完整循环5313帧。每秒2升充气时，11.5-12.5升范围内三族底部160毫米的单帧位移最大0.435毫米。起充阶段另做三档速率对照。

## 12月26日22:49物理目标索引

已读取[独立物理目标索引](https://drive.google.com/file/d/1csWONPBZ04zG01NEII5UF6DN6xhp4OnY/view)的[本机副本](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/physical-index/BS3D-Current-Physical-Target-Index-20261226.verified.json>)，8892字节，SHA256为`d75b8564fe000aa28f32303c8be527196cbdc618289caa2c72013757cda802d1`。逐一读取三族四态、历史原件和目标信息，核对静态艺术索引与三份12月4日解开态原包，文件校验均一致。[容量、口径和校验记录](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/physical-index/evidence.txt>)。

- Round最大态的几何中面封口容量由38.308升变为46.018升，增加20.13%。Treble最大态按真实颈部上方2毫米切面的几何腔体容量由24.309升变为27.282升，增加12.23%。两种口径分开使用。
- Donut排空态当前静态目标为打结。解开态物理继续使用历史原件。其正常态有源配对信息，松弛和最大态有主体膜片资料。新索引记录独立几何目标与材料估计，气量与压力仍取原物理包。六族水晶材质试稿待人工验收。

## 12月26日22:22本机验签版

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-221833.y8sTVE/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-221833.y8sTVE/BalloonBox-0.1.0-macOS-arm64-20261226-221833.y8sTVE.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-221833.y8sTVE/build-receipt.txt>)。应用与Quick Look扩展严格验签、ZIP解包及归档校验通过。[贴地横拖对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/contact25/贴地横拖对照.html>)可按帧比较实际接触。

保留重开即拖动的起点，修复拖动自由环形道具时贴地膜片被两个接触面反复推回的问题。五组共100帧拖动、1322帧充放气，均无道具穿膜或换侧。原有三族环形道具直接放空和回充的1628帧记录、6次重开及57份状态文件与22:10版一致。Treble放空时仍有膜层自相交，密集折叠时更新较慢，眼孔右端仍有小尖角。

## 12月26日22:10本机验签版

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-220556.zZ9kmB/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-220556.zZ9kmB/BalloonBox-0.1.0-macOS-arm64-20261226-220556.zZ9kmB.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-220556.zZ9kmB/build-receipt.txt>)。应用、Quick Look扩展、ZIP解包及归档回读通过。[放空与回充剖面](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/resolved23/放空与回充剖面.html>)按本版更新。[眼孔与上环受光对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/surface21/眼孔与上环对照.html>)沿用同一显示算法。

已修复部分充气保存重开后立即拖动导致的道具穿膜。三族24帧拖动、858帧充放气均通过，另测Treble在两次更新间按下再松手8次，全部抵达目标位置。

直接读取应用中面，固定和自由环形道具回充到正常时，三族六份快照均未检出自相交。Treble直接放空时固定环和自由环分别有272、6对自相交。另测每次到目标后保持1秒，Treble自由环回充结束时的自相交由21:17版的227对降为0，固定环放空后保持1秒仍有214对。更早签名版及静态形态索引见下方。

## 12月26日21:17本机验签版

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-211407.l25hZ4/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-211407.l25hZ4/BalloonBox-0.1.0-macOS-arm64-20261226-211407.l25hZ4.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-211407.l25hZ4/build-receipt.txt>)。三族共用同一套物理计算。应用、Quick Look扩展、ZIP解包和归档文件校验通过。保留[眼孔受光改进](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/surface21/眼孔与上环对照.html>)并更新[放空与回充剖面](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/closure/放空与回充剖面.html>)。

固定环形道具回充时，Round和Treble最大单帧位移分别降至14.66和15.85毫米。独立求解的六组回充结束快照未检出膜自身相交。直接采集应用中面后，Treble固定环回充结束有3对轻微相交，固定和自由放空时有320和19对。详见[实测、用时和改动](Fold-2026-12-26.md)及[人工验收](Manual-Acceptance.md)。

## 12月26日21:04静态形态索引

[云端静态形态目录](https://drive.google.com/file/d/1cQb-e7W-1I7hI0_FJQ8eWrhksnsQ9tJ_/view)和[机器索引](https://drive.google.com/file/d/1s6bGFfNTOJctRWIfMzRp6rqE3IvJ4W32/view)由云端任务同步。本机回读了[20:58的索引副本](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/static-index/BS3D-Current-Static-Art-20261226.verified.json)的28条记录，SHA256为`ed38a8e795f4f84fd3dec7d2e4ef142a5fe4e45e9046a6b6966a26de107e8b42`，与同步值相同。索引对应BalloonSpace 2D提交`815efb9`，七族各四态。19个静态形态已更新通过，5个沿用原形，Heart四态保留旧版。云端验收包括Round正常气量去横纹和Donut最大气量颈部加长14毫米。

静态形态与充放气资料分别保留。Donut排空态在新索引中为打结，其他27态为解开。当前物理求解继续使用12月4日的三份解开态交接包，不能把打结静态图形作为解开态的气嘴边界。

## 12月26日21:01本机验签版

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-205728.5oJSUf/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-205728.5oJSUf/BalloonBox-0.1.0-macOS-arm64-20261226-205728.5oJSUf.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-205728.5oJSUf/build-receipt.txt>)。沿用20:37版的通用物理计算和[放空与回充剖面](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/folds/53f1fd1/放空与回充剖面.html>)。[眼孔与上环对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/surface21/眼孔与上环对照.html>)包含五个气量和两种视角下的局部受光改进。Treble最大气量时眼孔右下方长褶的局部对比度由5.547降到4.119，运行时外壁背向对保持0，孔口右端仍有小尖角。应用与Quick Look扩展严格验签、ZIP解包回读和归档校验均通过。见[实测与性能](Fold-2026-12-26.md)和[人工验收](Manual-Acceptance.md)。

## 12月26日20:37本机验签版

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-203321.gp5Ngf/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-203321.gp5Ngf/BalloonBox-0.1.0-macOS-arm64-20261226-203321.gp5Ngf.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-203321.gp5Ngf/build-receipt.txt>)。三族共用物理求解和接触修正。应用与Quick Look扩展严格验签、ZIP解包回读及归档文件校验均通过。

- [实测与性能](Fold-2026-12-26.md)记录12项应用检查。三族固定挡板658帧、腔内方块1628帧、腔内环形道具1628帧未检出道具穿膜或换侧。6次包裹环形道具的存档恢复通过。折层之间仍有局部相交。
- [放空与回充剖面](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/folds/53f1fd1/放空与回充剖面.html>)可查看6组实测。另有[眼孔与上环对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/眼孔与上环对照.html>)及[人工验收](Manual-Acceptance.md)。

## 12月26日19:36本机验签版

12月26日19:36已完成三族通用物理计算，本机签名版源提交`756478e`。[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-192624.mXvuUH/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-192624.mXvuUH/BalloonBox-0.1.0-macOS-arm64-20261226-192624.mXvuUH.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-192624.mXvuUH/build-receipt.txt>)。历史发行版保留。

- 三族共用气量推进、形变和碰撞计算。气嘴进出、两只气球同时充气、混合动作、保存重开、手动暂停与继续、按住换向及触地已在应用中验证。固定挡板658帧，腔内方块放空与回充1628帧，均未检出穿膜或换侧。
- [接触与包裹记录](Contact-2026-12-26.md)含求解耗时、形状依据与验证范围。[交互剖面图](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/contact-view/腔内道具剖面.html>)可查看三族实测中面。观感与设备检查见[人工验收](Manual-Acceptance.md)。
- [VRM贴图检查](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/vrm-workspace/README.md)由隐藏视口完成，464个格心符合预期。构建和测试均已退出。两次放宽物理步长都出现穿膜，保留1/120秒最大子步。密集折叠阶段仍有提速空间。

## 12月26日18:39本机版

12月26日18:39已安全收尾。Treble绕板回弹修正已发布到本机，产品源`f43bd17`。[BalloonBox.app](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-183008.ZTtlO0/BalloonBox.app)和[发行ZIP](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-183008.ZTtlO0/BalloonBox-0.1.0-macOS-arm64-20261226-183008.ZTtlO0.zip)已验签并回读。18:15版`fe0e849`和更早的签名版均保留。

- 15至18升的Treble绕板段，应用显示网格的最大单帧位移从15.40毫米降到1.05毫米。三族同场、重叠后继续、存档续算、快速换向及Round同一次按住66次输入已复验。见[本轮记录和证据](OpenWorld-2026-12-26.md)及[轮廓对比](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/treble-review/Treble对比.html)。
- Round顶着固定方块充气时，[可见窗口实测](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGitf43bd17dd7af75a773e8325079aa53f0da6bef09_passive/passive/frames/onscreen-frame-rate.md)渲染回调60.1帧/秒，视口网格更新30.6次/秒。诊断窗口已关闭，本机计算已退出。手感与设备检查集中在[人工验收](Manual-Acceptance.md)。

## 12月26日原会话交接

12月26日17:17旧路线收口；m12仅编译未运行，round10未启动，75次构建/运行和29份诊断源码快照归档，旧候选不发布。正式签名发行保持`9d77f35cfaf473d98996f7d1b1f043bc2ce8a02f`。已确认转新建空白主会话交接，原会话停止调度，新会话自主决定后续工作。

- round08和round09均1286帧。08回充最大单帧上跳0.275mm，Normal有颈部副鼓包；09降至0.048mm并改善双峰，但耗时88.64秒且D态仍振荡。m11屏幕检查在Treble撤板网格找到真实远邻穿越。
- m10pairs中Donut 0.02N残差达标，Treble和两族板压恢复不合格；存在双层远邻穿越。当前项目方向转为常驻三维世界、整体弹性恢复和有界子步；草稿与未实现项见[12月26日接续](Continuation-2026-12-26.md)。
- 新核心草稿在`/tmp/bbx26/world`；World步进、材料积分、完整接触和SceneState接入尚未实现。后续由新主会话自主决定。

## 2026-12-15本轮工作

- 用户要求持续完成全部工作：本机发版后继续物理；不因人工验收中断，所有人工与设备验收留到最后集中进行。
- **12月15日本机发行版：**[BalloonBox.app](</tmp/bbx15-lifecheck/output/20261215-135754-44752/BalloonBox.app>)与[发行ZIP](</tmp/bbx15-lifecheck/output/20261215-135754-44752/BalloonBox-0.1.0-macOS-arm64-20261215-135754-44752.zip>)。12月15日13:57回执`/tmp/bbx15-lifecheck/logs/release-receipt-9aba287a037b.json`记录版本0.1.0、arm64、最低macOS 26、严格签名校验与ZIP回读通过，ZIP SHA-256：`daa27c4799aa60f237d5572b5800dbcc395cfd9197d932084be82a12bd6f732c`。回执未启动产品App。
- **已核实范围：**水晶三族同场、D84颜色与旧项目回读及CPU/Metal同帧输出沿用12:19水晶基线；窗口、快捷键与恢复证据见[12月15日接续状态](Continuation-2026-12-15.md)。窗口拖动目标命中、⌘W/⌘H本进程监听、隐藏时渲染停用及视口时钟卸载重挂、sheet关系保持均有本机证据。具名／未命名恢复、单份最新附件和旧项目原件不变通过新进程恢复流程检查。快捷键保留、焦点和旧自定义绑定优先经独立模拟键窗口核对，未验证真实前台键盘分发。
- **待集中验收：**从当前发行App实际打开后检查上屏窗口拖动、⌘W／⌘H、原生新建确认弹窗「保存／不保存／取消」、实际菜单和焦点，以及HDR显示、iPhone锁屏、Photoshop、Finder／Quick Look、外接文件系统、VoiceOver与触控板。唯一入口为[人工验收](Manual-Acceptance.md)。HEIC和PSD设备样例是红色乳胶旧样例。
- **物理交接：**本机仍停在12:53安全交接点，等待云端分工结果，不在本机并跑。v3诊断候选、200mm平行棱局部收敛与零穿入检查见接续文档；0.02N局部力补丁仍未验证、未合入主树。整体物理尚未完成。

## 2026-12-12 12:35（GMT+8）剩余工作评估

- 三族缩放和项目重开、VRMA动作验证已通过。12:19源码的产品版构建已中止，仍需完成构建和定向回归。
- Round贴地用0.7米宽板深压，连续续算4次后停在192.43毫米，距目标7.57毫米。实际板位无粗膜穿入，尚未收敛。见`/tmp/bbx12-motion/ccd-700mm/continuation/logs/solve.log`。
- Donut和Treble在最大气量下与宽板的接触仍未稳定。充放气气球局部施力、无外压颈部还在试验。按现有范围粗估，接触与深压2-5人日，施力与颈部3-7人日，构建、复验和清理1-2人日。
- 本轮只评估，不开新线。后续优先用低成本子任务，仅在原有上下文有明显价值时唤醒久置任务。完工后清理项目，先核对`Docs/build`的恢复备份和审计材料。

## 2026-12-12 12:26（GMT+8）安全停工

12:21剩余额度23%，12:26升至100%。按用户本轮要求停止全部工作，不自动恢复。[本轮接续证据](Continuation-2026-12-12.md)记录版本、验证与待续范围。

- 12:19:50源码快照`/tmp/bbx12-main/limited-product-source`包含连续碰撞修复和Round最近成功拟合复用；产品优化构建12:26:30中止，未产生新版包，日志`/tmp/bbx12-main/limited-product-logs/stop.log`。11:04签名版保留。
- 12:02诊断版`/tmp/bbx12-main/low-debug/BalloonBox-Offscreen.app`及同版对象、`low-source`已通过签名自检，不含上述两项后续修改。三族限算力缩放与普通、gzip联合重开通过；公开VRMA相关验证通过，详见接续证据。
- 0.7米板连续碰撞到位仍待核对，旧Donut双压具未再次开启。12:00备份`/tmp/bbx12-preserve/2026-12-12T12-00-19+0800/`不含后续两项修复，以主树及12:19快照为准。

## 2026-12-12 11:57（GMT+8）本轮接续

- 当前基点`main`的`f6f9ad8`，保留工作树。三份原包位于`/tmp/bbx12-verify/originals/`，Donut、Treble拟合缓存位于`/tmp/bbx12-common-fit/`。原件、11:04后源码变化、运行条件及验证见[本轮接续证据](Continuation-2026-12-12.md)。
- 11:02诊断debug、11:04诊断release及产品版均已构建并签名。最终复核产品与Quick Look签名均通过，诊断版自检通过；此前核验发生在打包中。最新源码正以低优先级单作业构建；11:16增量中止后的对象不可直接混链，限制算力的三族尺寸重开测试待本版对象就绪。备份及各版范围见接续证据。
- 工作区、摄影、VRM及锚点和冻结重开已有局部离屏结果。三族物理仍在核对，0.7米板极深压投影后仍穿入约5毫米，Donut、Treble充气脱板后再贴回未完成。局部施力候选在`/tmp/bbx12-local/`隔离试验，尚未合入主树。11:37备份位于`/tmp/bbx12-preserve/2026-12-12T11-37-03+0800/`，不含后续文档。

## 2026-12-12 10:14（GMT+8）切换会话交接

用户要求暂停本轮并转到Codex新会话。6个子任务已停止。接续位置为本机BalloonBox的`main`，基点`f6f9ad8`。开工时干净，现有16个已修改源码文件及2个未跟踪文件，另有本条记录。保留工作树，用`git status --short`和`git diff`核对。上轮合并版本的低负载记录见本文「合并树 d490f51 低负载全量核对」，开头的12月6日数据是历史快照。

### 可以直接发给新会话的提示

> 接续BalloonBox。先读AGENTS、README、现行需求A区、Docs/Progress.md顶部交接和12月8日Milestone 2，核对实际工作树。主agent只做调度、用户体验判断与最终把关，实际开发和验证按难度并行交给Sol、Terra、Luna，用户本轮不设并行上限。旧注释、测试和前任判断只作参考，以原始用户需求为准。先恢复可构建性和验证现有差异，再按实际使用流程补完未完成的事项。无需中途等用户审阅或测试，有阻塞先报告并推进其他工作。2026年12月12日北京时间11:30后，工作仍在进行时，频繁读取同一额度窗口的实际剩余值，发现上涨即通知全部子任务安全停工、保留进度。若接手已过11:30，先读额度。上轮未取得有效基线，读取错误不能当作重置。

### 当前工作树和先后顺序

1. **先构建。** Swift 6.3.3，离屏构建记录在`/tmp/bbx12-verify/logs/`。debug初次在PhotoDepthEditorView生成中间代码时触发SmallVector溢出，调整闭包后的快照在PhotoLightListControls出现同类signal 6，见`snapshot-debug.log`。release尝试期间源码有变化，见`build-release.log`，应在稳定源码上复核RoundOpenDent、RoundOpenInflationCheck、ShellOpenDisplay、ShellOpenInflationCheck、ShellOpenNeck和VRMLegPoseCheck六处类型推断耗时过长。保留计算顺序和检查语义。临时目录中的src是旧快照，最终以本机主工作树为准。
2. **待核对的修改。** 拖入批次取消后结束等待、允许下一张照片导入，人物拖动时减少摄影窗格重复刷新。VRM 0.x明暗分级贴图接入CPU和Metal摄影，新增`Experiments/VRMProbe/make_shading_grade_fixtures.py`，依据[原版MToon着色器](https://github.com/Santarh/MToon/blob/master/MToon/Resources/Shaders/MToonCore.cginc)。Donut和Treble沿用Round的绘制地面修正，新增`Sources/BalloonBox/OpenBalloonDrawingFloor.swift`。ShellDent正在优化自接触候选和矩阵组装，局部对照在`/tmp/bbx12-physics/`。上述修改尚未通过整体验收，当前没有新版本性能结论。
3. **继续实现。** 优先核实拖动凹陷与自由道具响应、错误原件在昂贵拟合前识别、首次拟合取消、长时间操作和撤回。继续三族侧视全程及深压检查、颈部自由形态、Treble眼缝，以及按VRMA播放时刻处理UV动画。工作区、摄影存档与导出的交叉操作按现行需求查漏。Linux按用户原决定暂缓。
4. **原件（10:15更新）。** 用户已交付`/tmp/bbx12-verify/originals/BalloonBox-Round-v11-OPEN-Physics-Handoff-20261204.zip`，并确认与原包SHA-256一致。本机核对为32,453,278字节，SHA-256为`d4964d3c507c7f9a9ed36f3e9b36def2d088348cff69bc34f5fbab9fc04642a1`。压缩包目录中含deflated、puffed、normal、max四态v11中面NPZ，恢复构建后可先跑Round。Donut D20 v5和Treble OPEN仍待交付，文件名见现行需求BX-43。接续先看`/tmp/bbx12-verify/originals/`和用户新给的路径或附件。已有合成VRM及ContactPads在`/tmp/bbx12-verify/fixtures/`，深度HEIC生成遇AVFoundation -11801、底层 -6662。临时目录可能被清理。

## 2026-12-06 里程碑版本（BX-58）

- 版本：`claude/audit-and-dev` 的 `ea2f7e7`（2026-12-06 18:24 构建），发行版构建在系统临时目录 `${TMPDIR}/BalloonBox-build/BalloonBox.app`（`bash Scripts/build_app.sh`）；诊断版用 `BBOX_OFFSCREEN=1`，命令见 README 与 [测试指南](Testing-Guide.md)。此后的工作在这一版之上继续，不冻结。
- 验证层：「离屏」= 诊断版隐藏窗口；「前台」= `--onscreen-*` 可见窗口真实事件；「实机」= 用户本人看过或用过。下列「可用」都至少有离屏证据；没有前台或实机证据的在「待核对」里列出。用户已说明不强求实机测试。
- 两种帧率口径分开记：BX-34 要求的是接触中**画面呈现** 30 FPS，前台实测 117.7–120 FPS，已达到；充放气气球的**凹陷形状**在接触中每秒更新约 5 次（工程自设 30 次/秒，未达到），画面流畅但凹陷形状落后于手上动作。

### 版本内可用

- 工作区与编辑（BX-01、03、04、22–25、28–30、32、35、36、45–48、51）：原生 macOS 窗口，视口铺满整窗，场景与检查器为悬浮玻璃面板，面板与命名布局可记忆；固定与暂停相互独立，多轴操控（可合并移动与旋转，悬停高亮），逐件固定、暂停摆位压膜、暂停穿模高亮并禁止继续；Blender／Maya／自定义导航，Shift 平移、Option 缩放，快捷键可改绑；全操作撤回重做与可跳转历史，步数可设；检查器「尺寸」缩放单个物体（气球保持原尺寸）；Blender 预设下 Option＋左键按住充放气（Shift 换向）。编辑与接触时前台 119–120 FPS。
- 项目与导入导出（BX-08、14、17、37，拖放导入）：`.bbproj`／`.bbprojgz` 整项目存档（可内嵌原图）、保存前提交正在键入的数值与改名；窗口拖放与 Finder 打开项目、USDZ、VRM、姿势；过渡包 18 个静态气球与 2 个艺术候选、三族充放气交接包可导入；照片导出带原片 EXIF（可关并记忆）；分图层 PSD（每物体一层、可编辑蒙版、深度层）与物体 PNG 导出。
- 摄影（BX-05、06、15、16、18–20、26、27、39、41、56）：照片、3D 布景与带深度 HEIC 作背景，按 EXIF 匹配视角；深度可手动修正（笔刷、选区、渐变、还原）；光圈、焦距、清晰范围与七项扩展散景；写实开关（透明、折射、反射、多灯、照片估光），光追与预览在 GPU；HDR 默认开、可关不改原数据；HDR＋深度单张 HEIC；遮挡边缘随景深虚化与涂写蒙版；充放气气球写实不透明度随拉伸（壁厚）变化。
- VRM（BX-07、40）：导入 0.x 与 1.0，摆姿、表情、视线、VRMA 动作、发束与配饰骨链（含 1.0 扩展碰撞器）、局部施力、可移动锚点、姿势库与项目保存；MToon 描边、边缘光、MatCap（里程碑后写实摄影与轻量预览另用法线贴图）；动作播放不因撤回无关编辑而退回。
- 气球物理（BX-02、33、38、42–44、53、54、59，以及 49、50、52、60 的已做部分）：预设与自导 3D 物体挤压气球，持续施力与塑形、多锚点，逐件退出物理；Round v11、Donut D20 v5、Treble 充放气（四态端点一致、颈部跨族统一、放气自排）；三维膜凹陷（固定、拖动、自由道具，自由道具在凹里下沉、停稳或滑落），只握卷边、受压可倒伏，膜自身接触，乳胶 Gent 延伸曲线（无硬上限）；充气被挡不停住气量；物体在气球内（方块、球、导入网格）放空后被包住、再充起；充放气画出形随气量连续、越过 Normal 不跳变，每次新凹陷 0.2 s 内缓入；Round、Donut 顶着上方物体充气时轮廓圆润、无环带、颈部缩进身子（里程碑后 Treble 也不再旋转凹陷位移，BB-D65）。

### 版本内有边界（部分完成）

- 充放气气球的凹陷（BX-34、BX-49、BX-52、BX-53）：画面 119–120 FPS，但凹陷形状每秒只更新约 5–6 次（Normal 下拖动方块，低负载；工程自设 30 次/秒未达到），拖动中墙落后于道具，每次新凹陷在 0.2 s 内缓入。连同自由道具一起的求解每次约 1.1 s：落在 Normal 顶上的自由方块 2 s 内仍在下沉，检查判为既未停稳也未翻落。里程碑后自身接触改为整对组装并加 IPC 步长终止（BB-D66）：2026-12-07 低负载（3.8–7）复测，自由方块一项改前两次不过、改后两次通过（只在「下沉过 50 mm」阈值附近，求解仍约 1.05 s），Normal 压入第一级 60 次迭代降到 9 次，拖动约慢一成，保留；见当前接续「带自由道具的凹陷求解：自身接触整对组装、IPC 步长终止」一条。
- Treble 充到 MAX 顶着固定方块时，凹陷求解卡在方块下的一处自接触折叠（自接触 CCD 每步只许 1–5%），墙停在最后一次解出的形状、不再收敛；Round 改为驱动未到位时保留所显示的墙与气量（BB-D61），Donut 改为不转凹陷位移后在 MAX 倒开并收敛（BB-D63）。里程碑后 Treble 也不再旋转（BB-D65），在 MAX 前于颈部倒开并收敛，见当前接续「Treble 顶着上方物体充气的外形」一条。
- 物体在气球里（BX-50）：方块、球、导入网格（只验证过环面）放空后都被包住、充回放开；腔内自由网格贴墙时每帧主线程 19–25 ms（约 40–50 FPS；里程碑后所改各段少 44–55%，负载下每帧仍 13–36 ms，见当前接续「腔内自由网格道具贴墙时刚性步提速」），一次披覆连同先试的求解 8–13 s。偶见方块离开腔：2026-12-07 在 Round 撤回重做后充回时再现并追到原因（近乎排空的未凹陷墙比方块小，场景把方块抬到墙外），已修（BB-D68），修后 13 次检查与强制再现都留在腔内；Treble「外面压着方块」一项另有两种未追到的失败，见当前接续「BX-50 方块离开腔：低负载再现与追踪」；Treble 固定环面放到 D 途中曾有一次 141 帧墙穿过环面，未再现。
- 充放气过程（BX-59）：Round 越过 Normal 的一帧跳变已除（单帧最大位移 30.2 mm → 0.54 mm）；只在排空附近（D 到 P 只差 0.04 L）一帧走完，形状对气量仍连续。
- 顶着上方物体充气的外形（BX-60，BB-D63）：Round、Donut 的凹陷位移不再按每节点旋转转到画出形上，印章状底座、收腰和环带消失（Round 环带量 6.9 → ≤2.0 mm，颈宽 73 → ≤33 mm）。Treble 仍用旋转（眼缝需要），顶着方块的外形未改：中腰折痕、眼周皱褶、颈部矮领（里程碑后已改为不旋转，BB-D65，折痕与矮领消失）。到 MAX 停泵后顶着方块会绕卷边倒开约 45°、保持接触；Normal 下压深 60 mm 起在颈部弯倒（原为对称压扁），都未经人眼看过。压深 200 mm 时画出网格低于地面 0.2 mm，未处理（里程碑后有一版未验证的改法，在分支 `claude/floor-keep-wip`，见当前接续「压深时画出的壁低于地面」一条）。
- BX-05 写实：没有实拍照片估光效果与复杂 3D 场景的人眼验收。BX-41：摄影面板的呈现（`CAMetalLayer`，BB-D28）与未对齐相对深度上开镜头的预览都已在 GPU（见当前接续「BX-41 第四阶段」「未对齐深度上的镜头」）；成片拷进呈现缓冲并量高光余量仍在 CPU，2026-12-07 起按行带并发（`1e4defc`，每拖动帧省约 0.15 ms，见当前接续「BX-41 呈现交接按行带并发」）。（2026-12-07 清理：原写两者「仍在 CPU」，已过时。）
- BX-07 VRM：法线贴图在写实摄影与轻量预览里用（都在里程碑后），3D 工作区未用；1.0 明暗偏移贴图里程碑后已用（BB-D67），0.x grade 贴图不读；`KHR_texture_transform` 里程碑后在两种摄影与 3D 工作区里用（BB-D69，工作区只核对了写入的 UV），0.x `_MainTex_ST` 不读；材质缺 UV 动画、间接光均衡；3D 工作区用 RealityKit 基础材质、不画描边。扩展碰撞器只用自制夹具核对，待作者原件。
- BX-16：HDR＋深度 HEIC 是否在 iPhone 景深锁屏遮住时钟未验。（2026-12-07 起导出视差带相机标定，`1e4defc`，见当前接续「BX-16 导出视差带相机标定」；里程碑版本不带。）
- BX-37：分图层 PSD 只用 psd-tools 与 ImageIO 回读，Photoshop 未实际打开。
- BX-43／BX-57：Treble MAX 眼缝处约 55 对翻面三角形（近看不可见），N–MAX 眼孔右侧浅褶作为保底保留，继续优化排在后面。BX-44 修后用户未复看。
- 充放气族首次导入：本机没有拟合缓存时 Donut、Treble 第一次打开要拟合 1.5–3 分钟（有旧版缓存时只重画，约十几秒）。
- 按压区与局部施力区重叠时施力层隐藏（待决 3，2026-12-03 用户已决定保持隐藏；原写「现行默认」）。
- BX-01：Linux 工作台整条线暂缓，只做过语法检查。

### 未开始、暂缓或低优先级

- BX-57 Treble 画出形继续优化（低优先级）；BX-53 不受压时颈部改由物理决定（长期）；凹陷求解提速到每秒 30 次（BX-34 工程目标）；乳胶实测内压（待决 21，可选）。

### 待核对（不阻塞本版）

- 只有用户能做的设备或第三方应用核对：见 [待决事项](Pending-Decisions.md) 第 5、6 项与 [测试指南](Testing-Guide.md) 第 5 节（iPhone 锁屏、HDR 屏幕观感、Photoshop、Finder／Quick Look、exFAT／SMB、VoiceOver 与触控板、VRM 作者原件）。
- 前台（本版诊断版，18:24–18:26，负载 4–7）：`--onscreen-ui-check` 第一次 9/10，「照片窗格键盘取点与点击一致」一项的首次点击落点偏了 7.6 pt（本机每分钟自动移动鼠标，可能碰上），重跑 10/10；`--onscreen-frame-rate --round-open` 四个场景 119.0–119.6 FPS，顶着固定方块从 Normal 充向 MAX 时凹陷每秒更新 4.6 次。外形与手感都还没有人眼看过，见待决第 22 项。

### 离屏全量回归（2026-12-06 16:31–17:31，基于 `49e97be`）

- release 诊断版，M1 Pro；同机其他会话负载大（开始 59，结束约 120，峰值约 245），耗时约为 12-05 那轮（负载 6–14）的两倍，充放气三项约 7–8 倍。`OffscreenCommands.swift` 除两条 `--onscreen-*` 外的 46 个命令各以正确输入跑一遍，共 63 次进程（过渡包 18 个气球、检查点四步、EXIF 三阶段、GPU 两种组合分别计），另有 3 次重跑。43 个通过，3 个未过（见表后）。夹具与输入在项目外重新生成。
- 与 12-05 相比没有新命令，新增两个可选参数：`--offscreen-workspace-navigation-check … --open-balloon <Round 交接包>`（通过：Option 按住由 15.83 L 充到 16.33 L，按 Shift 放到 15.50 L，一行历史）、`--offscreen-prop-rigid-interaction-check <Round 交接包>`（通过：腔内 97 mm 方块停在内壁上 0.0076 mm，穿墙 0；球同样）。

  | 命令 | 输入 | 结果 | 耗时 s |
  |---|---|---|---|
  | `--self-check`、`--check-packaged-resources` | 无 | 通过 | 0.1、0.1 |
  | `--offscreen-check`、`--offscreen-layout-check`、`--offscreen-named-camera-view-selection` | 输出 PNG／无 | 通过 | 0.8、12.5、0.1 |
  | `--offscreen-import-check` | ContactPads.usdz | 通过 | 0.6 |
  | `--offscreen-workspace-navigation-check`（及 `--open-balloon`） | depth.heic（Round v11 交接包） | 通过 | 3.7、6.0 |
  | `--offscreen-action-history-check` | ContactPads.usdz、depth.heic | 通过 | 1.1 |
  | `--offscreen-object-png-check`、`--offscreen-fixed-photo-object-edit-check` | 输出目录（后者加 depth.heic） | 通过 | 0.7、2.7 |
  | `--offscreen-prop-rigid-interaction-check`（及 Round 交接包） | 无／Round v11 交接包 | 通过 | 0.1、12.7 |
  | `--offscreen-membrane-check`、`--offscreen-membrane-photo-check` | ContactPads.usdz | 通过 | 1.1、8.9 |
  | `--offscreen-notched-ramp-check` | NotchedRamp.usdz | 通过 | 2.0 |
  | `--offscreen-imported-balloon-check` | Core Round P＋含网格哈希的收据 | 通过 | 3.2 |
  | `--offscreen-static-balloon-import-check` | 过渡包 Core 9＋Additional 9，各配收据 | 18/18 通过 | 2.0–10.0 |
  | `--offscreen-balloon-surface-check`、`-frame-check` | torus 压具，Round P（前者加 Heart Normal #2） | 通过 | 17.5、12.5 |
  | `--offscreen-free-balloon-check` | Round P、Heart Normal #2、round_knot、dense_sphere | 通过 | 14.7 |
  | `--offscreen-carrier-regression-check` | donut.usdz、ContactRod_4mm、round_normal_open、WidePad_r866 | 通过 | 63.6 |
  | `--offscreen-round-open-check` | Round v11 交接包 | 未过（两次），见下 | 292、246 |
  | `--offscreen-shell-open-check` | Donut D20 v5；Treble 交接包 | Donut 通过；Treble 未过（两次），见下 | 252；251、263 |
  | `--offscreen-shell-check` | Round v11 交接包 | 未过（两次），见下 | 466、287 |
  | `--offscreen-project-checkpoint-save`／`-reopen`（原样、`--expect-wrong-usdz`、`--relink-physical-usdz`） | ContactPads.usdz 副本、spring-world.vrm | 4/4 通过 | 0.8、0.8、0.1、0.8 |
  | `--offscreen-photo-check`、`-set-check`、`--offscreen-camera-lens-check`、`--offscreen-photo-export-check` | 照片夹具＋ContactPads；PhotoSet.usdz；depth.heic | 通过 | 1.1、1.2、2.4、1.2 |
  | `--offscreen-photo-exif-check` first／off／on、`--offscreen-photo-hdr-read` | hdr-depth.heic；EXIF 检查写出的 first.heic | 3/3 通过；峰值 Y 2.645，sRGB 外 51 像素（与 12-05 相同） | 1.4×3、0.3 |
  | `--offscreen-photo-lighting-check`、`-shadow-check`、`-receiver-check` | depth.heic | 通过 | 0.8、0.7、1.0 |
  | `--offscreen-photo-occlusion-mask-check`、`--offscreen-photo-present-check` | openize 人像 | 通过 | 5.7、14.1 |
  | `--offscreen-photo-material-light-check` | Round P | 通过 | 88.8 |
  | `--offscreen-photo-gpu-check` | Round P、`--vrm` Alicia 0.51、`--photo` openize 人像 | 通过，20 帧（12-05 为 18 帧）p99 均为 0，超过 8/255 最多 0.0015 % | 693 |
  | `--offscreen-photo-gpu-check --only open-` | Round P＋三个充放气交接包 | 通过，24 帧 p99 均为 0，超过 8/255 最多 0.0020 %，深度不符 0 | 362 |
  | `--offscreen-vrm-photo-check`、`--offscreen-vrm-limb-history-check` | pose-0/1.vrm、depth.heic；Alicia 0.51 | 通过 | 1.3、49.2 |
  | `--offscreen-vrm-spring-check`、`--offscreen-vrm-spring-photo`（含 `--geometry-only`）、`--offscreen-vrm-spring-collider-check` | spring-world.vrm；Alicia 0.51；spring-colliders／-control.vrm | 通过；变化 7,495 像素，其中超过 1/255 的 925（与 12-05 相同） | 41.0、0.4、0.2、0.6 |

- 三项未过与其后的处理：
  - Round 充放气：两次都有两项时限项（Normal 下拖动的凹陷刷新率、落在顶上的自由方块 2 s 内未停稳）；第一次另有 BX-50 腔内自由方块离开腔（离原位 357 mm）。Treble 充放气：两次都是 BX-50 腔内自由方块（穿墙 1–3 帧，或离开腔 307 mm）。合入 BX-50（不凹墙的发布规则与网格披覆）、BX-34、BX-60 之后，三族各跑 1–3 次，腔内各项都在腔内、穿墙帧 0；Round 只剩「落在顶上的自由方块」（见上「版本内有边界」）。
  - `--offscreen-shell-check`（Round 转成的三维膜对轴对称模型）：两次都是「两模型在不同气量突跳」。按提交二分（同输入、低负载）：从 `0987b96`（BB-D43，Round 改用统一颈部与平滑子午线）起，从 P 充起的路径由一次突跳（约 39.5 L）变为三次（0.21、约 4.7、约 15.8 L）；第一、三次两模型相差 0.5 %、0.24 %，约 4.7 L 的一次三维膜（64 段平面三角形）比轴对称（96 段）早 1.7 %，超过检查的 1 %。这是极限点的位置随离散而移，不是物理退化；`02fb885`（BX-54 Gent 尾段）前后数字逐位相同。同一检查的导数核对每次随机取方向、能量差分步长 1e-7 被舍入主导，读数在 2.7e-6 到 1.8e-4 之间漂移（限 1e-4）。检查改为突跳逐一配对、相差 3 % 内，导数方向固定、能量与体积差分改用 1e-5 步长：本版构建（`ea2f7e7`，18:26–18:30，负载 4→53）通过：导数核对四项 1.3e-8 到 2.3e-7；同气量同起点六处两模型压强差至多 12 Pa、节点离子午线至多 2.72 mm；各自从 P 充到 102 % MAX，突跳都是三次且一一配对（0.211／0.212、4.746／4.665、15.843／15.880 L），在 99 %、102 % MAX 处两路径相距 0.48、0.51 mm，三维环向不对称至多 0.07 mm，三维一路 202.5 s。

### 接续方式（随时可中断、可交接）

- 分支 `claude/audit-and-dev`，每个里程碑推送；需要用户决定或只有用户能做的事记在 [待决事项](Pending-Decisions.md)。
- **未合入的分支（已推送到 origin，接手先看，不要忽略）**：都起于 2026-12-06 晚。除已划掉的一项外，都未经验证、未合入 `claude/audit-and-dev`。合入前先把分支合到当前工作分支、构建，再跑下面写的最小核对。观感或手感是否变好要实测才知道的，用 `BBOX_*` 环境变量或设置项做开关合入，默认取证据支持的一边，并在待决事项里请用户验收；不要因为不确定就丢掉。
  - ~~`claude/floor-keep-wip`（`12222f4`）~~：2026-12-07 已核对并合入（`81d9973`），200 mm 一级离地 0.0 mm，见当前接续「压深时画出的壁低于地面」。Donut、Treble 的同类问题未改。
  - `claude/side-carry-wip`（`f534015`）：BX-50 腔内道具的侧别跨帧延续（方块偶发离开腔的候选修法）。2026-12-07 已构建核对：没有修好，不合入；Donut 上找到了在改前改后都能再现的一例，见当前接续「BX-50 侧别延续分支的核对」。同日原因另查到并修好（BB-D68），这条分支不再需要。
  - ~~`claude/present-bands-wip`（`0f50284`）~~：2026-12-07 核对后合入（`1e4defc`），像素与余量逐位不变。
  - ~~`claude/depth-calibration-wip`（`5389e57`）~~：2026-12-07 修改（写不进时不带标定导出；重开成片仍按投影记录）、核对后合入（`1e4defc`）。
  - 后三项见当前接续「停在构建之前的三项」。物理、应用两份交接指南开头也列了这四个分支。
- 交接指南：[物理](Handoff-Guide-Physics.md)（凹陷求解、刚性步与腔内道具、充放气膜与画出形）；[应用](Handoff-Guide-App.md)（工作方式、应用地图、摄影与 VRM 未完成项、待决事项期间怎么做、通用反模式）。每条工作线给出入口、下一步做法、最小核对、试过已放弃的路线和何时停下。指南写于 2026-12-06 晚，与本文件不一致时以本文件为准。2026-12-02 接手时的基线、证据链接和已否定的 Linux 路线，见 [接手基线](Baseline-2026-12-02.md)。
- 每一步是一个能构建、不破坏现有功能的提交，并在本文件当前接续一节留一条带数字和负载的记录；未完成的步骤在记录里写明停在哪里、下一步是什么。
- 在做的工作线：按价值排：① ~~Treble 顶着方块的外形与 MAX 时卡在自接触折处~~（BX-60、BX-49 的余项，里程碑后已做，BB-D65；只余倒开姿态待用户看、负载下一次翻落途中 1 帧穿墙未查，见当前接续「Treble 顶着上方物体充气的外形」一条）；② 凹陷求解提速（BX-34）：杠杆 2b（以共享邻居表作自接触 CCD 的宽相，边界见 BB-D64）、连同自由道具一起的求解约 1.1 s（里程碑后已改，BB-D66：低负载复测后保留，自由方块一项通过但只在阈值附近，高负载仍会不过，见当前接续「带自由道具的凹陷求解：自身接触整对组装、IPC 步长终止」一条）、低负载下的前后交替计时；③ 腔内自由网格道具贴墙时每帧主线程 19–25 ms（`insideContacts` 约占 87%；里程碑后已减去所改各段的 44–55%，负载下每帧均值多数段少约 15–32%，仍超 8.3 ms；其后边求交一段又少约一半（`826457b`），见当前接续「腔内自由网格道具贴墙时刚性步提速」一条）；④ ~~BX-50 偶发方块离开腔的原因~~（2026-12-07 追到并修好，BB-D68；Treble「外面压着方块」一项的两种失败未追，见当前接续「BX-50 方块离开腔：低负载再现与追踪」）；⑤ BX-57 Treble 画出形继续优化（低优先级）。每条线开工前先读对应的 BB-D 行与本文件里的条目。
- 回归检查（诊断版）：`--offscreen-round-open-check`、`--offscreen-shell-open-check`（Donut、Treble）、`--offscreen-action-history-check`、`--offscreen-workspace-navigation-check`、`--offscreen-photo-gpu-check`；前台 `--onscreen-ui-check`、`--onscreen-frame-rate`。参数见 README 与 [测试指南](Testing-Guide.md) 的「命令参数一览」，环境变量、优化前后对照与负载下计时的做法也在那里。时限项在高负载下可能偶发不过，先重跑一次再查代码。

## 当前接续（Claude 接手 · 2026-12-02 起）

- 基点：GitHub main `c023d254`（本机目录原无 `.git`，树 `3f11106a` 与之逐一相同），工作分支 `claude/audit-and-dev`。用户已允许本机开发、安装所需工具链，并在里程碑推送。
- （2026-12-07 清理：本节 12-03 各条里的 subagent 并行上限与额度中断安排是当时的会话调度，已过期；会话内唤醒间隔与工作树路径已删。其后用户在会话中多次调整并行上限，现行上限以用户最近的会话指示为准，不在本文件维护；它与 AGENTS.md「每个本机会话最多 16 个子 agent」（BX-13）怎样并存，待用户定。）
- 构建：本机只有 Command Line Tools，macOS 27.2 SDK 把 `@State` 改为宏而 CLT 不含 SwiftUIMacros 插件，原样构建全部失败。`Scripts/build_app.sh` 未设 `SDKROOT` 且缺插件时改用最新不依赖该插件的 SDK（本机 26.5），签名打包及资源检查已通过。
- 审计结论（2026-12-02，只读，10 路）：
  - **移除（前任自加，无用户来源）**：主程序里 113 个 `--offscreen-*`/`--self-check` 命令行入口和 83 个 `*Check`/`*Audit` 文件（约 2.26 万行，占 Swift 源码 32%），外加生产文件里只供它们用的钩子（`SceneViewport` 尾部约 950 行等）、`BALLOONBOX_PAIRED_WALL_QA` 编译开关分支、打包后自跑资源检查这道构建门。`Experiments/` 的复跑脚本与回执、`Tests/Fixtures` 的检查专用夹具、Linux 摄影伴侣里的 D84 夹具分支和见证 CLI 一并退役到 `__deprecated/`。
  - **放宽（前任自加，挡住用户可见行为）**：局部试验膜、直接塑形、持续施力、气球锚点只认三个资产 SHA（BX-02/07/22/33 都没指定资产）；纯 3D 摄影导出固定 960×640；任何缺件都禁止整张照片和物体导出；面板最大宽度 280/380 pt；双压具绑定的道具不能解除固定。
  - **保留（用户要求或真实保护）**：BX-23 暂停穿模高亮并禁继续；重联时核对源身份；覆盖保存保护与 umask；HDR/深度导出后回读（BX-15/16）；PSD 格式上限；VRM 解码膨胀上限；历史步数由用户设置。
  - **待修缺陷**：内嵌原图在撤回后被遗忘，可能导致无法保存；拖入/打开项目时没有「不保存」选项；在不支持 `RENAME_EXCL` 的卷上保存失败；物体导出忽略写实模式；SDR PNG 被裁到 sRGB。（五项其后都已修，见下文「项目保存与打开 7 项」「摄影导出 9 项」两条。）
  - **编辑掉帧（BX-30/31）**：每次姿态变化都会让 SwiftUI 重建视口、检查器和层级的 body；暂停拖动时每个指针事件都跑一遍完整穿模判定；物理循环在主线程用计时器而非显示刷新驱动；转动把手由 192 个实体组成；默认用 debug 构建打包。
- 2026-12-03 用户澄清：离屏测试部分源于用户本人（GPT 工作时用户常同时用 Mac，只许离屏）。据此改为：通用离屏机制保留，但只编进单独的诊断构建（`BALLOONBOX_OFFSCREEN`），发行包不含；绑定私有资产/回执/单次旧缺陷的历史探针退役到 `__deprecated/`。同时运行的 subagent 不超过 4 个。
- 第一批（2026-12-03）：离屏机制编译隔离与历史探针退役、构建改 release 且去掉构建门；Linux 夹具分支与死命令；项目保存/打开 7 项缺陷；编辑掉帧 4 项。合流后再处理文档失效链接、摄影导出缺陷和资产白名单放宽。（2026-12-07 清理：这七项都已合入，见下面各条与「通用气球表面已合入」一条；删去当时的模型与工作树分派。）
- 已提交 `e44d82d`（Linux）：D84 夹具分支、80×80 切片演示与 `--mode` 退役，导出一律要求 bbID 与 proof；`static_usdz.py` 见证 CLI、render-hdr 无调用的 `read`/`prepare-psd-backdrop` 和逐次打印的 sample 报告删除；`launch-stage.sh` 补查 Qt Python 的 NumPy（原先启动后才崩）。只做了语法检查，Linux 上待确认：`build.sh` 编过 render-hdr、p3-444/main10 HEIC 导出（含顺时针 90° 记录）、PSD 底图、Notes A USDZ 载入、缺 NumPy 的提示。
- 离屏机制隔离（`77130dd`）：发行包按 release 构建，不再含任何 `--offscreen-*`，编入 43,634 行；诊断构建 `BBOX_OFFSCREEN=1 bash Scripts/build_app.sh` 生成 `BalloonBox-Offscreen.app`，保留 32 个通用命令（仓库夹具或任意用户文件即可跑），隐藏窗口、`.prohibited`，不抢焦点。退役到 `__deprecated/` 的是绑定 D84、Donut r866/圆杆、Round P、Heart Normal #2、私有照片、V5 项目、Twist/Alicia/VRMA 指纹的检查，以及双壁 QA 编译分支（`PairedWallExperiment` 保留以读旧 V17 存档，斜双壁载荷仍按不支持拒开）。构建门（打包后自跑、`plutil -lint`、`codesign --verify`）去掉，签名保留。`--offscreen-check` 和 ContactPads 导入两项冒烟通过。旧文档里指向已删命令和移走路径的 22 个链接、70 个命令块已清理（Experiments 下的说明文档保留作历史记录）。
- 2026-12-03 调度：Opus subagent 同时不超过 3 个，sonnet/haiku 不计。
- 项目保存与打开 7 项已合入（`f4cd12b`）：内嵌原图引用移出撤回快照、按指纹存于项目会话，撤回后保存不再回读已删的外部原图；内嵌读失败不再悄悄改外链；新建文件在不支持 `RENAME_EXCL` 的卷上依次回退到 `link` 与 `O_EXCL` 占位（exFAT、FAT、HFS+、APFS 映像实测）；拖入/Finder 打开/打开项目按 macOS 文稿惯例：无改动直接替换，有改动问「保存／不保存／取消」，其中「保存」等同 ⌘S（取代原「保存副本并替换…」）；面板已确认的覆盖照办；关窗或退出被挡时说明原因并可停止导入；拖入批次逐件列出跳过与失败原因，以可关闭的提示呈现。真实保存面板、Finder 打开方式、SMB 卷未验。
- 摄影导出 9 项已合入：纯 3D 出图尺寸取手填值，否则取实测预览区（3:2），保存、「生成完整画面」与物体导出一致，预览档只缩预览；窗口缩放后 300 ms 跟随，「恢复默认」取当前窗口；手填尺寸有上限（照片不超过原长边 2 倍，纯 3D 不超过 8192，并受内存预算约束），面板显示「本机上限」；右键物体导出（单件、合并、批量、PNG、PSD）改走与成片相同的渲染和模式，镜头按帧深度作用于所选物体；SDR PNG 与物体 PNG 改为 16 位 Display P3 并嵌入 ICC；物体层统一用整帧 HDR 余量映射；PSD 紧裁包含被遮挡但可揭回的像素；缺件只在缺背景照片时阻止导出，其余列出缺件后照常导出；深度笔画撤销栈更紧凑，必须合并时明确提示。未验：Photoshop/iPhone 显示、真实 HDR 屏、物体层 HDR 映射（测试场景无高光）、窗口实际缩放。写实静帧的物体导出现在做整帧渲染，debug 下耗时数分钟。
- 两侧面板最大宽度由 280/380 pt 放宽到 640/760 pt（BX-04 要求面板可配置；原上限为前任自定）。合并后发行版与诊断版均构建通过，`--offscreen-check`、`--offscreen-object-png-check`、`--offscreen-layout-check` 通过。
- 编辑掉帧第一轮已合入（BX-30/31）：`objects` 拆成结构与姿态两个观察修订号，拖动时视口自行应用实体变换，不再重跑视口 body、`updateNSView` 和整张检查器（位置旋转移到小子视图，数值仍精确实时）；暂停拖动的穿模判定拖动中最多 10 Hz、取最新姿态，松手立即做一次不带缓存的完整判定，高亮与「继续物理」门禁结果不变，拖动中高亮最多迟 100 ms；物理改由窗口 `CADisplayLink` 驱动（30–60 Hz，保留 1/120 s 子步、0.05 s 上限和长步后让出 8 ms，窗口被遮挡 50 ms 无帧时退回 60 Hz 计时器）；旋转把手 192 个实体合成 3 个，地面网格 58 个合成 1 个，拾取用碰撞形状互不配对；内置膜扫掠的包围盒每步只算一次。隐藏窗口里宿主真实工作区、合成 240 次拖动：每事件主线程 CPU 中位 14.0→10.0 ms，剩余主要是检查器实时数值的 SwiftUI 布局和分栏约束。前台实际帧率未测。未动：VRM 人物拖动仍经 SwiftUI、摄影预览修订号、内置膜每帧整网格重建。
- 诊断版改用独立标识 `local.balloonbox.offscreen`，不读写用户的 BalloonBox 偏好，也不登记文稿类型和 Quick Look。`--offscreen-workspace-navigation-check` 原先在「平移后缩放是独立动作」处失败（基线同样失败）。查明是产品缺陷：重做回到历史末尾后，下一次视口导航会并进被重做的那一行，之后 ⌘Z 会越过刚重做到的视角。已改为撤回、重做和跳转都会断开导航合并（参照 macOS 文本编辑），并按新规则更新检查断言；检查现在通过。
- `--offscreen-action-history-check` 原先在「运行中撤回恢复相机前的精确检查点」处失败（基线同样失败），差异只在物体和物理，相机一致。查明是检查过时：`a1d90de` 已把只改视角的记录改为只恢复相机、物理照常运行（[操作历史](Action-History.md)），检查未随之更新。产品不改；检查改为：撤回、重做视角时物理保持在已运行到的状态，且仍在运行；向前跳到视角行时恢复最近的项目边界（拖动结束）再套用该行视角；从中分支后撤回回到拖动结束的物理和撤回后的视角。带 ContactPads.usdz 和深度 HEIC 全程通过。`Experiments/FixedCameraDepth` 文档里的编译文件列表已跟不上源码，深度 HEIC 改用项目外的独立小程序按同一像素与深度布局生成。
- 2026-12-03 08:00 起：用户授权每个里程碑后直接推送 `claude/audit-and-dev`，自主做完全部待办；需要用户决定或只能用户完成的事项统一记在 [待决事项](Pending-Decisions.md)，其余照常推进。
- 2026-12-03 用户答复：待决的选择稍后统一回复；允许占用屏幕做前台测量（可能无法即时观看）；Linux 工作台整条线暂缓；VRM 测试素材放在 `Docs/BalloonBox-Test-VRM-Handoff/`（Alicia 0.51、VRM 1.0 Twist，SHA 与已退役检查所钉的一致，本机排除在 Git 外）。
- 过渡包导入验证（诊断版 debug，`--offscreen-static-balloon-import-check`）：21 个文件的 SHA 与大小全部和清单一致。18 个静态气球中 14 个直接通过，米制尺寸、居中枢轴、自动选中、默认固定、气嘴 +Y 都在 5e-8 m 内。另外 4 个（Bunny MAX v9、Rabbit-cookie MAX v7／Normal、Treble MAX C）和 2 个艺术候选把 `Geometry` 放在 `MouthAnchor` 下面，而检查只认同级，已放宽为同级或父子皆可（产品导入本来就不限层级）。艺术候选清单里没有尺寸和气嘴收据，按包内说明它们只作摄影。debug 导入耗时 4–56 s、峰值 0.2–1.45 GB，约 77% 花在刚性接触 BVH 构建（约 14 µs／三角面），待 release 实测并优化。
- `--offscreen-vrm-spring-photo`（Alicia）变化像素从 11-26 记录的 1,471 增到 7,349：二分定位为 `d000736`「摄影渲染 VRM 0.x MatCap」，属预期渲染变化而非发束回归。发束步进未变（最大位移、步数相同）；MatCap 按法线取色，使近静止身体网格的微米级法线变化在全身变成 1/255 的舍入翻转。只计大于 1/255 的变化为 907（11-26 为 903）。
- 2026-12-03 约 11:40 额度中断，当时在做的四项其后都已完成：前台帧率第二轮（11:55 合入）；可访问性检查与修复（见下条）；按预览档减少灯光阴影采样（见「写实预览按档减少软阴影采样」一条，`55765aa`）；MToon 描边与 0.x 自发光（已合入并推送）。（2026-12-07 清理：删去当时的工作树路径，这些工作树已不存在。）
  - 此后 subagent 同时最多 2 个（用户指示，永久）。（2026-12-07 清理：其后用户在会话中多次改过并行上限，这一句不是现行规则，见本节开头的清理说明。）
- 可访问性代码层（待办「原生工作区、命名布局与可访问性」；按 Apple macOS 可访问性惯例，仅诊断版离屏验证，未经 VoiceOver 实机验收）：
  - 滑块以行标题为标签并自报带单位的值，旁边的数字对 VoiceOver 隐藏，避免读两遍；没有数字的估光左右、上下、补光配比读百分比，动作时点读「x秒，共y秒」。
  - 坐标框读「行名＋轴＋单位」（如「位置 X（米）」「局部旋转（度） X」），旁边的轴字母隐藏。
  - 3D 视口作为一个元素，标签「场景视口」，值报选中对象和穿入情况（原先只靠橙色描边），帮助说明导航方式与快捷键设置；开启全键盘控制时 Tab 到视口显示系统焦点环。深度画布、点按对焦、快捷键录入也有角色、标签和提示。
  - 灯光列表行改为按钮，可用 Tab 和全键盘控制选中；灯光、姿势、操作历史行报「已选」。复制／删除灯光、姿势改名的完成／取消等图标按钮标明对象，姿势改名可按 Esc 取消。
  - 「无法导出物体」的「好」设为取消按钮，物体导出结果表可按 Esc 关闭。
  - `--offscreen-workspace-navigation-check` 新增断言：聚焦的视口标签为「场景视口」，值含选中对象名。该检查与 `--offscreen-check`、`--offscreen-layout-check` 通过。
  - 待实机：VoiceOver 朗读顺序与措辞、视口选中变化的播报、焦点环外观、Esc 关闭导出结果表；照片与深度画布上的取点只能用指针，尚无键盘替代。
- 2026-12-03 新增低优先级需求 BX-39（遮挡边缘随照片景深虚化、手绘遮挡蒙版并保留到 PSD），排在当前两项之后实现。
- 照片拖动前台实测（2026-12-03 21:5x，release 诊断版，`--onscreen-frame-rate <目录> --photo` 用 iPhone 14 Pro 人像 3024×4032，120 Hz 内建屏，3D 编辑区在照片旁；第一次运行在开头按下时未开始拖动，重跑正常，判为偶发）：
  - 拖动中照片每秒显示新帧：标准 52.7、均衡 42.1、流畅 44.6（姿态更新 59–83 次/秒）；姿态到显示的延迟中位约 20 ms、p95 约 32 ms；三档旧帧回退均为 0；抓起与再抓起首帧都正确。
  - 视口出图 95–115 FPS，无超过 33.3 ms 的帧；拖动中主线程每次刷新 CPU 中位 4.4–10.2 ms。
  - 均衡与流畅：松手后约 45 ms 显示松手姿态的完整帧。标准：松手后要等原尺寸 3024×4032 完整帧（约 290 ms），其间仍显示拖动中最后一帧；120 ms 内再抓起时这一帧被跳过。
  - 已改（离屏用同一照片验证，前台待复测）：标准档松手后约 15–20 ms 先显示松手姿态的拖动尺寸快速帧，再换为原尺寸完整帧；120 ms 内再抓起或抓起后即松手也先补上松手姿态，不再退回旧帧；保存的 HEIC／PNG 与改动前逐字节相同。
  - 合入复查后的两处小改：开启镜头时，快速帧之后仍提前显示原尺寸的清晰合成；VRM 人物拖动不做那次永远显示不出来的提前渲染。照片物体 PNG、固定机位编辑检查通过。前台复测（2026-12-04 凌晨，用户在场并空出前台，release 诊断版，同一 iPhone 14 Pro 人像）：标准档松手后 45.7 ms、最后一次松手后 41.7 ms 先显示松手姿态的快速帧（改前要等约 316 ms 的原尺寸帧），再抓起首帧正确，原尺寸帧随后约 347 ms 到；均衡、流畅松手后约 44 ms 显示完整帧。三档拖动中照片每秒新帧 43–49、姿态到显示延迟中位 21–25 ms，旧帧回退均为 0。均衡档最后一次松手的首帧标 ✗：一张松手前已在渲染的拖动帧在松手后 0.26 ms 到达，姿态 706 比当时显示的 705 新、比松手姿态 707 旧一格，不是回退，44.5 ms 后显示松手姿态。此前 22:5x 三次复测停在开头，是用户正在用 Firefox、系统不让测量窗口成为活跃窗口所致；`--onscreen-frame-rate` 现在先等窗口成为活跃窗口，否则直接说明哪个应用在前台。
- 2026-12-04 用户答复与新需求：待决 9、10 已决（见待决事项）；新增 BX-40（动作播放不因撤回无关编辑而退回，低优先级）、BX-41（摄影渲染用 GPU，必须做）；用户提供 WidePad `Docs/WidePad_r866.usdz`（SHA 与代码钉定的 `580ebb…` 一致，本机排除在 Git 外），用于 Round Normal 持压路径回归。本机只有 Command Line Tools、没有离线 `metal` 编译器，GPU 着色器改为运行时 `makeLibrary(source:)` 编译。
  - BX-40 复查后的修正：播放中撤回或跳转后，未保存判定的基准取恢复后的状态（边界自身在播放就用它的基准，否则用恢复后的时刻与发束），不再沿用之后的实时基准；拖动时间条会更新时间线标记，跨这种拖动的历史边界不再共用。离屏 13 例全部通过（改前 5 例失败），`--offscreen-vrm-limb-history-check`、`--offscreen-action-history-check` 通过。已知偏保守的一处：A 播放中移动 B、播放中保存、撤回再重做，会多一次「未保存」提示，不会丢改动。
- ~~待屏幕解锁且空闲时补测：120 Hz 屏上真实气球按压的前台出图~~ 已于 2026-12-04 上午补测，见下文「前台实测与真实窗口交互检查」：Round P 按压出图 85 FPS、无超过 33 ms 的帧，限制在主线程而非 GPU 或网格上传。
- BX-41 第一阶段：写实静帧的光线追踪改在 GPU 上（2026-12-04，`27503b0` 起；取舍见 B 区 BB-D25）。
  - 设计：
    - `PhotoGPU`（`PhotoGPU.swift`）每个进程一个 Metal 设备、命令队列和计算管线。着色器源码是 `PhotoGPUShader.swift` 里的字符串，第一次需要时用 `makeLibrary(source:)` 编译：本机冷编译 0.8–1.2 s，系统缓存命中约 3 ms。大函数原先全部内联，冷编译要 54 s，现在标了 `noinline`。打开写实开关或打开写实项目时在后台先编译。
    - 几何与 CPU 光追用同一份世界坐标三角形：气球形变后的面、道具、VRM 摆姿网格和描边外壳。每个物体一个三角形加速结构，每帧在上面建一个实例结构（单位变换）。按「物体 ID＋同 ID 内的序号」缓存：完全没变就直接复用；面、材质不变只是顶点动了（拖动、形变、摆姿）就 refit 到新结构，旧结构留给还在追踪的帧，连续 refit 24 次后重建一次；其他变化重建。没有材质也没有写实光学的普通物体作不透明实例，求交时不回调着色器。
    - 缓冲：物体（各缓冲的 GPU 地址）、表面（与 CPU 的 `PhotoRayScene` 同样分普通、材质、光学三类，含光学物体的不透明面）、材质（MToon 参数与纹理槽）、光学参数、添加灯、钥光盘的点和软阴影圆盘图案。纹理走参数缓冲，sRGB 纹理配 9 种寻址与过滤组合的采样器。
    - 内核 `photoTrace` 为每个像素跑完该档全部相机样本，逐分支对应 `PhotoRayTracer.trace`，用单精度。
    - CPU 仍负责：构建请求（每个像素的照片深度，遮挡细分的样本深度和颜色引导，沿用 `PhotoOcclusionSampling`）、写回 `LinearPhotoImage` 与帧深度、BX-39 遮挡蒙版（变化像素再交 GPU 不限深度追踪一次）、镜头、PSD 和 HDR 输出。
    - 调度：整帧切成一块块命令缓冲依次执行，块与块之间窗口服务器和视口能用上 GPU。按已完成块的实测速度把每块定在约 100 ms GPU 时间，但至少 32768 个请求：没有光追硬件时（M1、M2）求交靠大量并发线程掩盖访存延迟，块太小 GPU 大半空转。队列里保持约 400 ms 的工作，CPU 忙时 GPU 也不会空等。任务取消时置一个共享标志，排队的线程一开头就返回。被系统中止的块对半拆开重追，不让整帧退回 CPU。之前试过的做法及问题：
      - 最多 3 块在飞、每块约 20 ms：机器忙时 GPU 要等 CPU 唤醒，流畅档在 0.9 s 到 6 s 之间波动。
      - 一次提交全部块、输出不跟踪依赖：原尺寸 iPhone 导出时，系统以 `kIOGPUCommandBufferCallbackErrorImpactingInteractivity` 中止了部分块，那一帧退回 CPU。
      - 按时间切小块：原尺寸 iPhone 导出在每块约 49000 个请求时用 72 s，每块约 7700 个时用 258 s，约 1400 个时用 513 s。
    - 路由：写实帧默认走 GPU。需要逐射线证据的诊断检查、捕获 PSD 图层的渲染，以及 GPU 出错（取消除外）的那一帧走 CPU。诊断版有三个开关：`BBOX_PHOTO_RENDERER=cpu|gpu` 强制设备，`BBOX_PHOTO_GPU_LOG=1` 打印每帧分段耗时和走 CPU 的原因，`BBOX_PHOTO_GPU_HEATMAP=1` 把画面换成每个像素的路径段数和路径数。发行版不读这些变量，总是优先用 GPU。
  - 功能覆盖：
    | 功能 | 现在 |
    | --- | --- |
    | 普通物体着色；钥光、补光、添加的平行光／点光／面光；各档软阴影（16／4／1 点） | GPU |
    | VRM：MToon 明暗、纹理（底色、阴影色、自发光、MatCap）、顶点色、透明裁切与混合、透明深度写入顺序和作者队列、双面布的 passed 规则、描边外壳 | GPU（第 5 套及以上纹理坐标转 CPU，glTF 常见文件用不到） |
    | 薄膜、实体玻璃的折射与全反射、壁间吸收、表面散射、GGX 光泽反射、灯的镜面像 | GPU |
    | Round P 预设、自定义写实材质、Round Normal H 各面角色 | GPU |
    | 彩色膜阴影；照片地面接收面（单灯与多灯） | GPU |
    | 照片深度遮挡、颜色引导的子像素细分 | 请求在 CPU 构建，追踪在 GPU |
    | BX-39 遮挡蒙版 | 蒙版在 CPU，变化像素的无遮挡结果在 GPU |
    | PSD 分层（逐像素按物体拆分的混合）、物体 PNG／PSD 导出 | CPU（整帧走 CPU 光追） |
    | 诊断检查的逐射线证据 | CPU |
    | 轻量预览光栅及其阴影、照片合成、镜头景深与散景 | CPU（下一阶段） |
  - 精度：诊断命令 `--offscreen-photo-gpu-check <输出目录> <round.usdz> [--vrm …] [--photo …] [--cpu-exports]` 对同一请求 CPU、GPU 各渲一次，比较 SDR PNG 的每通道差（0–255），并写出两张图和放大 16 倍的差异图。逐对看过：CPU 和 GPU 的图肉眼无差别，差异只在硬阴影边缘、薄膜高光边和 Round P 膜阴影里的零星像素。结果（RGB 平均差；最大差；超 2/255、超 8/255 的像素占比；所有场景三通道 p99 都是 0）：
    | 场景 | 档 | 平均差 | 最大差 | >2/255 | >8/255 |
    | --- | --- | --- | --- | --- | --- |
    | 三灯棚拍（乳胶心形、玻璃球、Round P、彩色膜阴影）960×640 | 流畅／均衡／标准＝导出 | ≤0.005 | 17–43 | 0.002–0.003% | 0.0005–0.0011% |
    | Round P 近景 960×640 | 流畅／均衡／标准＝导出 | ≤0.009 | 14–43 | 0.0015–0.0037% | 0.0007–0.0015% |
    | Alicia 0.51（MToon、描边、纹理）＋乳胶心形 960×640 | 三档与导出 | ≤0.0016 | 66–188 | 0.0005–0.0015% | 0.0003–0.0015% |
    | iPhone 人像（对齐深度、遮挡细分、三灯、地面接收面、BX-39 虚化遮挡）720×960 与原尺寸 3024×4032 导出 | 三档与导出 | ≤0.0002 | 6–38 | 0.0004–0.0014% | 0.0001–0.0004% |
    帧深度不一致的像素：VRM 场景 0.0003–0.0005%（2–3 个像素），其余场景 0。VRM 的最大差 188 只在腰侧一个像素，其余差异是腿部条纹边缘 1/255 级的舍入；原因未单独追查，推测是单精度求交在相邻面的边上取到了另一个面。
  - 耗时（M1 Pro，release 诊断版，同一进程里 CPU 和 GPU 交替渲染同一请求，GPU 取第 2 帧起的中位数，含编译后的全部写实流程。测量时机器上另有一个 agent 在编译和跑检查，CPU 数可能偏慢 20–35%）：
    | 场景 | 流畅 | 均衡 | 标准 | 导出 |
    | --- | --- | --- | --- | --- |
    | 三灯棚拍 960×640（CPU→GPU） | 1.96 s → 0.11 s | 11.9 s → 0.30 s | 61.9 s → 1.06 s | 49.4 s → 1.02 s |
    | Round P 近景 960×640 | 2.54 s → 0.12 s | 9.0 s → 0.37 s | 61.3 s → 1.70 s | 74.6 s → 1.63 s |
    | Alicia 0.51 960×640 | 0.40 s → 0.05 s | 0.71 s → 0.09 s | 1.54 s → 0.20 s | 1.56 s → 0.21 s |
    | iPhone 人像 720×960 预览／3024×4032 导出 | 3.9 s → 0.90 s | 8.2 s → 2.1 s | 17.3 s → 4.8 s | 294 s → 72 s |
    GPU 首帧另加编译 0.8–1.2 s；棚拍场景（11 个物体，含 Round P）的加速结构首次构建约 0.9 s，之后不变的物体直接复用。iPhone 场景只快约 4 倍。路径热图（`BBOX_PHOTO_GPU_HEATMAP=1`）显示：近在镜头前、占画面一半的心形（粗糙度 0.35 的乳胶薄膜）和大玻璃球上，每个样本的路径段数和分支数远高于画面其他部分。GGX 反射方向随机，同一 SIMD 组里各条光线的方向和长度差很多。M1 Pro 没有光追硬件（Apple 从 M3 起才有），Metal 用着色器实现求交，这类发散路径的效率低。
  - 其他验证：
    - 发行版与诊断版都编译通过。
    - `--offscreen-photo-material-light-check`（含 Round P）通过，其中不带证据的写实帧都走 GPU：三盏灯各自的地面阴影（偏红 3660、偏绿 4868、偏蓝 16333 像素，没有变亮的像素）、乳胶心形透光 9057/9057、玻璃球折射 11945/12074。它的分档计时用应用自己的预览缓存，三灯（未设写实材质）960×640：流畅 25 ms、均衡 67 ms、标准 400 ms、保存 422 ms。Round P 近景加彩色膜阴影：104、304、1211 ms，保存 1262 ms。交接时 CPU 版流畅档约 0.8 s，标准档要几十秒。
    - `--offscreen-photo-exif-check first|off|on`（iPhone 人像）和 `--offscreen-object-png-check` 通过；这两项只渲染轻量预览，不经过 GPU 光追。
    - GPU 写实帧的 HDR 与深度另在 GPU 检查里核对：以标准档渲染后写 HDR HEIC，系统解码回读高光与宽色域，并读回辅助深度图。
  - 最终调度（每块至少 32768 个请求、约 400 ms 排队）的 GPU 耗时，机器上另有进程占满 2–4 个核：棚拍 103／242／822 ms、保存 829 ms；Round P 近景 129／362／1525 ms、保存 1567 ms；Alicia 53／90／148 ms、保存 162 ms；iPhone 人像 892／1848／3517 ms，原尺寸导出 79 s（300 块，无块被系统中止）。这一版的 GPU 图与上面比较 CPU 时的 GPU 图逐字节相同（VRM 除外，见下条）。
  - 取消：标准档帧开始 150 ms 后取消，任务在 15–35 ms 内结束；紧接着的流畅档帧与单独渲染时一样快。
  - HDR 与深度（BX-15、BX-16）：四个场景的 GPU 标准档帧写成 10 位 HDR HEIC，系统解码回读：棚拍峰值亮度 1.15、Round P 1.42、iPhone 1.50（468 个 sRGB 外像素）；HEIC 辅助深度与帧深度的有效样本数一致（iPhone 691200/691200）。
  - 已知问题：同一请求在同一进程里重复渲染逐字节相同；但 VRM 场景在两个进程之间有 1–4 个像素不同（最大 67/255，位置固定在 Alicia 的颈部和手部附近），CPU 在两个进程间完全相同。推测是重合面的距离正好相等时，GPU 按遍历顺序取面，而加速结构在不同进程里的构建结果不同。下一步：相等距离时按与 CPU 相同的规则（不透明面优先于薄膜）并以实例、面序号定先后。
  - 已修（2026-12-04）：确认是重合面与共边面的精确等距（Alicia 流畅档每帧 51 次首个相机命中、1901 次后续命中另有等距的面，按遍历顺序取）；GPU 求交在距离相等时先取挡住视线的面（含 CPU 的不透明面优先于薄膜），再取实例、面序号小者，彩色膜阴影的等距膜面同样排序；相机与膜阴影查询因此不再走强制不透明的快速路径，只有不透明阴影查询保留。三个进程 Alicia 与 VRM1 Twist 三档 GPU 图逐字节相同；Alicia CPU 对 GPU 最大差 188/81/92 → 5/1/2、帧深度不一致 → 0（精度表里腰侧 188 的像素也是等距所致），颈部、手部那几个像素与 CPU 差 0；棚拍、Round P 近景、Twist 的 GPU 图与改前逐字节相同。GPU 耗时（同一机器交替测）棚拍 104/241/817 → 108/251/825 ms、Round P 近景 131/361/1540 → 134/366/1557 ms、Alicia 52/90/149 → 55/94/156 ms，约慢 1–5%；保留快速路径再按命中距离补查一次的方案慢 15–25%，未采用。
  - 发散路径提速（2026-12-04，`106c4b8` 起；只改 `PhotoGPU.swift`、`PhotoGPUShader.swift`）：
    - 原因（诊断版临时计数，未入库）：iPhone 人像流畅档每个样本平均 15 段，84% 在反射分支上；玻璃球内全反射 167 万次，12 万条路径走满 24 个界面；最贵的像素一个样本 640 段。原内核每个线程按「样本 → 路径 → 段」三层循环追完一个像素，SIMD 组在每层循环出口等最慢的线程，每次求交平均只有 32 条线程里的 6.2 条在干活（19%）。这个场景没有阴影射线，阴影不是瓶颈。
    - 改法：内核每轮循环每个线程只追一段（`stepTrace`），换路径、换样本、换像素都在同一轮里完成，SIMD 组里还有活的线程总是一起求交；线程追完一个像素就从本块的计数器领下一个（每块 32768 个线程，直到本块领完）。空闲线程等到 16 个（或剩下的全部）再一起领相邻像素：逐个领时各线程错开，主命中的阴影射线（标准档每盏灯 16 条）不再与相邻像素同步，棚拍标准档从 0.83 s 变成 1.4 s。一个像素始终由一个线程按样本、路径顺序追完，结果与它在哪个线程上算无关。求交时活跃线程升到约 77%（不等 16 个时约 90%）。另：最近命中查询改为内联（快约 8%，冷编译 0.84 → 1.26 s）；实例加掩码，不透明阴影射线跳过薄膜、玻璃和描边外壳（本来就挡不住），膜阴影跳过描边外壳。
    - 分块：每块收尾时最慢的几个像素几乎单独在跑，原尺寸导出每块约 50 ms。块目标由约 100 ms 改为约 400 ms GPU 时间、排队约 1 s：导出 295 块 → 约 150 块（实际每块约 250 ms），没有块被系统中止；期间另一进程每 8 ms 提交的小 GPU 任务 p99 在 1 ms 内。试过未采用：输出不跟踪依赖、让相邻块重叠（两次试验都有导出帧的块被系统以 ImpactingInteractivity 中止，随后出现 GPU Hang 与 SubmissionsIgnored，其中一帧拖到数分钟）；每块至少 131072 个请求（导出 35 s，但 720×960 预览慢 6%）。
    - 结果：四个场景三档与导出的 GPU 图与改前逐字节相同，与 CPU 的差异因此与上方精度表一致（复核 iPhone 人像三档、Round P 近景三档与导出：p99 都是 0，最大差 5–43，超 2/255 的像素 0.0004–0.0037%，帧深度不一致 0）；两个进程之间逐字节相同；四个场景的 HDR 与深度检查通过；标准档取消后 0–41 ms 结束。GPU 耗时（M1 Pro，release 诊断版，改前改后在同一时段交替测，机器上另有 agent 在跑）：
      | 场景 | 流畅 | 均衡 | 标准 | 导出 |
      | --- | --- | --- | --- | --- |
      | 三灯棚拍 960×640 | 108 → 90 ms | 252 → 222 ms | 830 → 795 ms | 862 → 800 ms |
      | Round P 近景 960×640 | 144 → 106 ms | 400 → 293 ms | 1605 → 1228 ms | 1592 → 1240 ms |
      | Alicia 0.51 960×640 | 73 → 47 ms | 110 → 80 ms | 195 → 140 ms | 178 → 153 ms |
      | iPhone 人像 720×960／原尺寸 3024×4032 导出 | 942 → 491 ms | 1928 → 1077 ms | 3656 → 2109 ms | 81.6–83.1 s → 39.2–44.1 s |
    - 试过未采用：线程组上限强制 1024（寄存器溢出，慢约 30%）；加速结构 `preferFastIntersection`、每块 8192–65536 个线程、线程组 1–12 个 SIMD 组（都无变化）。
    - 剩余开销：求交本身约占帧时间的 87%（每段多求交一次，帧时间多 87%）；其中逐候选回调（排除上一面、重合面，等距取舍）约占 26%（全部按不透明求交的试验图不对，只用来计时）。
    - ~~待用户决定：把分支权重下限从 1/65536 提到 1/4096，CPU（`PhotoTransmission.swift` 的 `minimumBranchWeight`）与 GPU 须同改，超出本次改动范围，未做。~~ 已在 `9c71ff8` 两边同改为 1/4096。GPU 单独试验：iPhone 人像三档 491/1077/2148 → 273/636/1244 ms，棚拍、Round P 近景、Alicia 快 10–35%；与现在的图比，四个场景三档最大差都是 1/255，变化像素 0.04–0.47%（Round P 近景流畅档 1.66%），p99 0，没有超过 2/255 的像素。提到 1/1024 时 Round P 近景流畅档变化 3.3%、p99 变成 1，不可取。
  - 下一阶段：轻量预览光栅改用 Metal 渲染管线；轻量预览阴影（`previewShadowedSurface`）改用同一组加速结构；照片合成和遮挡蒙版改为 GPU 内核；镜头景深与散景上 GPU；PSD 分层在 GPU 上按物体累加；发散路径按材质分批（wavefront）以提高无光追硬件机型上的效率。
- BX-41 第二阶段：轻量预览的光栅、阴影、照片合成与 BX-39 遮挡蒙版改在 GPU 上；遮挡边缘改为沿照片颜色细化（2026-12-04，`ebacb9a` 起；取舍见 B 区 BB-D26）。
  - 设计：
    - `PhotoGPUPreview`（`PhotoGPUPreview.swift`）与着色器 `PhotoGPUPreviewShader.swift`。源码接在第一阶段着色器之后编译成单独的库，复用其记录布局与 `texel`、`baseColor`、`incidence`、`castsOpaque`，不改第一阶段的代码。与第一阶段共用设备和命令队列，预览阴影因此排在加速结构构建之后。载入照片或显示预览时后台编译，本机冷编译约 1 s，系统缓存命中约 1 ms。
    - 光栅：Metal 渲染管线，每个物体画一次。顶点着色器取整个三角形，按 `rasterizePhotoObjects` 的规则算面法线与正反面，普通物体有法线时逐顶点着色、否则整面着色，钥光、补光和添加的灯都算；材质物体在片元着色器里按 `rasterizeMaterial` 采样 MToon（底色、阴影色、自发光、MatCap 纹理，顶点色，透明裁切，描边外壳）。深度用反向的 NEAR/z，硬件在 0.01 m 近平面裁剪，与 CPU 相同。网格按物体与序号缓存，没变就复用。
    - 阴影：非流畅档且有投影的灯时，在第一阶段的加速结构上（同一场景缓存）追硬阴影射线：先在 3 像素网格节点上追，角点一致的格子插值，其余逐像素追，规则同 `previewShadowedSurface`。
    - 合成：逐像素硬深度测试（最近的照片深度样本），写颜色和可见深度。
    - 遮挡蒙版：区域取物体包围盒的投影加蒙版伸展距离（结果不随区域大小变）。虚拟层外延与遮挡源都用跳跃泛洪找最近点（CPU 原用两遍倒角，现改为同样的跳跃泛洪，步长和平局规则相同，两种设备选到同样的点）；颜色引导的边缘细化；实测虚化是两遍可变半径框滤波，累加表用定点整数；涂写蒙版逐物体单独光栅取深度、按最近虚拟像素定归属，笔画在 CPU 上按本帧尺寸栅格化后上传，再做羽化；最后把变化像素沿“物体—底片”轴移到蒙版值（`PhotoOcclusionMatte.apply`）。
    - 写实帧：GPU 写实的 BX-39 蒙版也改用这套核（原先每帧在 CPU 上光栅一遍再算蒙版），仍只把变化像素不限深度重追。CPU 写实路径不变。
    - GPU 出错（取消除外）时，那一帧的预览或写实帧的蒙版改在 CPU 上算，与第一阶段的追踪相同。
    - 一帧只提交一个命令缓冲、读回一次。暂存缓冲与渲染目标放回池中给下一帧用（拖动尺寸原本每帧要新分配约 100 MB）；照片底片按“照片图像＋尺寸”留在 GPU 上。
    - 路由（`PhotoGPUPreview.route`）：PSD 分层捕获、混合或写深度的透明材质（如 Alicia 0.51 的睫毛和刘海）、未对齐相对深度上开镜头（要用投影表面），以及诊断开关 `BBOX_PHOTO_RENDERER=cpu`，整帧走 CPU。设备选择不看编译时机：编译未完时到来的帧等它，同一场景的帧不会在两种设备之间交替。最早一版编译期间先走 CPU，`--offscreen-fixed-photo-object-edit-check` 里拖动帧与直接渲染同一姿态的结果因此出现 1/255 级的不同而失败，已改。
    - 诊断：`BBOX_PHOTO_GPU_LOG=1` 另打印每帧的编码、GPU 执行、等待与读回时间，以及 `renderFrame` 的渲染与输出时间；`BBOX_OCCLUSION_EDGE=off` 恢复旧遮挡边缘，只为前后对照；`--offscreen-photo-gpu-check <目录> <round.usdz> --lightweight [--vrm …] [--photo …] [--edge-photo <照片> …]` 在两种设备上比较轻量预览（960 的三档、拖动、原尺寸、导出，并截取合焦遮挡边缘的放大图）。
  - BX-39 遮挡边缘（用户原意：遮挡边界要有模糊效果，避免硬边缘）：iPhone 的深度图 576×768，照片 3024×4032，每个深度格约 5×5 像素。原先的逐像素颜色拟合在毛发、玻璃等边缘经常拟合不上，退回深度格的阶梯和竖向拖影。现在对齐深度且深度比画面粗时，把逐像素硬遮挡当作粗蒙版，以照片颜色为引导做引导滤波（He 等 2010，按半个深度格分块的快速引导滤波），再在 0.5 处做局部对比度拉伸：颜色能定位的边缘保留照片本身的过渡，定不出的过渡压到 1.25 像素以内。实测虚化（遮挡虚化滑块）在其后叠加，涂写蒙版再覆盖。合成器在这种情况下保留逐像素硬测试，边缘交给蒙版；CPU 与 GPU 步骤相同。
    - 看过的前后对照（同一程序，`BBOX_OCCLUSION_EDGE=off` 为前）：巴哥犬头顶挡住其后 0.3 m 的气球，1344 渲染的截图前是方块阶梯、毛尖压在气球上，后沿毛发轮廓；原尺寸 4 倍放大，前有竖向拖影和整块缺口，后沿毛尖成形、约 1 像素抗锯齿。茶杯杯沿原尺寸放大，前是成块的矩形阶梯，后是平滑的弧形边。
    - 剩余：~~照片边缘像素自身混有背景色，巴哥犬毛尖在气球前留一圈浅色（墙色）；需要按成熟抠图工具的“净化颜色”估计前景色，未做。~~ 已做，见下方「BX-39 遮挡边缘的净化颜色」（BB-D30）。玻璃杯这类透明物体处的深度本身不对，气球仍会从杯身里露出，只是边缘不再成块。
  - 功能覆盖：
    | 功能 | 现在 |
    | --- | --- |
    | 轻量预览光栅：普通物体（逐顶点／整面光照，钥光、补光、添加的灯），MToon 不透明与透明裁切（纹理、顶点色、MatCap、自发光、描边外壳） | GPU |
    | 轻量预览硬阴影（钥光与投影的添加灯） | GPU（第一阶段的加速结构） |
    | 照片合成（深度遮挡）与可见深度 | GPU |
    | BX-39 遮挡蒙版：颜色引导的边缘细化、实测虚化、涂写蒙版与羽化 | GPU（CPU 有同样的步骤作回退） |
    | 写实帧的 BX-39 蒙版 | GPU 写实路径用 GPU；CPU 写实路径用 CPU |
    | 混合或写深度的透明材质（VRM 0.x 常见） | CPU（整帧） |
    | PSD 分层与物体 PNG／PSD | CPU |
    | 未对齐相对深度上开镜头的预览 | CPU |
    | 镜头景深与散景 | CPU（下一阶段） |
    | CGImage 与 HDR／SDR 呈现转换 | CPU |
  - 精度（同一请求 CPU、GPU 各渲一次，SDR PNG 每通道差 0–255；所有场景三通道 p99 都是 0）：
    | 场景 | 档 | 平均差 | 最大差 | >2/255 | >8/255 | 深度不一致 |
    | --- | --- | --- | --- | --- | --- | --- |
    | 三灯棚拍（Round P、心形、玻璃球、立柱、地面，硬阴影）960×640 | 流畅／均衡／标准／导出 | ≤0.0017 | 93–188 | 0.0044–0.0063% | 0.0028–0.0041% | 0.0016% |
    | Round P 近景 960×640 | 同上 | ≤0.0010 | 72–109 | 0.0007–0.0018% | 0.0007–0.0016% | 0.0005% |
    | VRM 1.0 Twist（MToon）＋心形 960×640 | 同上 | ≤0.0033 | 211–247 | 0.0047–0.0054% | 0.0018–0.0024% | 0.0011% |
    | iPhone 人像（三物体、三灯、遮挡虚化 0.6）720×960，原尺寸与导出 3024×4032 | 三档；原尺寸 | ≤0.0013 | 6–136 | 0.0016%；0.0008% | ≤0.0006%；0.0002% | ≤0.0001% |
    | 巴哥犬头部合焦遮挡边缘 960×720，4032×3024；另加涂写隐藏、显示与羽化 | 三档；原尺寸 | ≤0.0001 | 3；135 | 0.0001% | 0 | 0 |
    | 茶杯杯沿遮挡边缘 720×960，3024×4032 | 三档；原尺寸 | ≤0.0002 | 72；170 | 0.0009%；0.0003% | ≤0.0001% | ≤0.0001% |
    每帧只有几十个孤立像素不同：CPU 对普通三角形取闭边界（边上的像素两侧都画），GPU 用左上规则；深度正好相等时 CPU 按颜色取先后，GPU 取先画的。Alicia 0.51 整帧走 CPU，两张图逐字节相同。`--offscreen-photo-occlusion-mask-check`（巴哥犬）在 CPU 与 GPU 上的各项计数完全相同：过渡行数、失焦边缘变化 806 像素（导出 6451）、涂写隐藏 961／显示 920 像素且 0 个落在笔刷外、PSD 软蒙版像素、写实帧失焦边缘 336／合焦 0。
  - 耗时（M1 Pro，release 诊断版，CPU→GPU 中位数，负载 5–8 时测；另有项目的进程间歇占满多个核。负载 20–120 时 CPU 数慢 1.5–2 倍，GPU 数慢约 1.5 倍）：
    | 场景 | 拖动帧（流畅档，物体每帧移动） | 标准档 960 | 原尺寸完整帧 | 导出 |
    | --- | --- | --- | --- | --- |
    | iPhone 人像（三物体、三灯、虚化 0.6）3024×4032 | 88 → 15 ms | 164 → 16 ms | 2130 → 139 ms | 2063 → 142 ms |
    | 茶杯边缘（一个气球、照片光）3024×4032 | 70 → 14 ms | 103 → 14 ms | 1347 → 126 ms | 1373 → 125 ms |
    | 巴哥犬边缘 4032×3024 | 27 → 10 ms | 41 → 11 ms | 504 → 70 ms | 519 → 75 ms |
    | 三灯棚拍 960×640（导出即 960） | 流畅 40 → 14 ms | 575 → 14 ms | — | 718 → 67 ms（高负载） |
    GPU 拖动帧里，GPU 部分 6–10 ms（GPU 执行 3–5 ms），其余是 CPU 上的 CGImage 与 HDR、SDR 呈现转换（两条路径共有，高负载时 10–20 ms），是下一个瓶颈。原尺寸 GPU 帧：编码 3–6 ms（首帧上传网格 38 ms），GPU 执行 47–123 ms，读回 5–17 ms。写实（第一阶段检查，iPhone 720×960）CPU 与 GPU 的差异与第一阶段相同（>2/255 ≤0.0014%），其蒙版改在 GPU 后每帧约 10 ms。
    - CPU 回退的代价：整帧走 CPU 的场景（如带混合材质的 VRM 0.x）也做颜色细化，茶杯场景 720×960 的 CPU 拖动帧从 28 ms 变为约 59 ms（跳跃泛洪约 11 ms、引导滤波约 16 ms）。混合材质上 GPU 后，这类场景也走 GPU。
  - 其他验证：`--offscreen-fixed-photo-object-edit-check`（iPhone 人像；默认路由与强制 CPU 各一次）、`--offscreen-object-png-check`、`--offscreen-photo-occlusion-mask-check`（巴哥犬、iPhone 人像；强制 CPU 与默认路由各一次）、`--offscreen-photo-exif-check first|off|on`（三个阶段用同一输出目录，这是该检查的要求）通过。屏幕锁定，未做前台 `--onscreen-frame-rate`。
  - 下一阶段：镜头景深与散景上 GPU；混合与写深度的透明材质（每像素片段链表，加逐物体自深度与作者队列）；PSD 分层；呈现转换（高光余量、SDR）上 GPU 或直接呈现 Metal 纹理；照片边缘像素的净化颜色（可选）。
- BX-41 第三阶段：混合与写深度的透明材质、镜头景深与散景改在 GPU 上（2026-12-04，`fa46bd2` 起；取舍见 B 区 BB-D27）。
  - 设计：
    - 透明片段（`PhotoGPUPreview.encodeFragmentLists`，着色器 `previewTransparentFragment`）：CPU 的 `rasterizePhotoObjects` 把混合片段存进每个像素的列表，合成时按 `ProjectedFragment.fartherFirst`（远到近，同深度按物体 ID 字符串、再按面序号）逐像素排序。GPU 因此也用逐像素链表，不按物体或队列排序后依次画。不透明与透明裁切的绘制照旧走第二阶段的管线；混合绘制改用只有深度附件的管线，片元着色器在提前深度测试之后用原子计数取节点（线性 sRGB 颜色与不透明度、深度、平局名次），挂到像素表头。同一绘制在同一像素、同一深度出现两次（共边或重叠的面）时，按 CPU 的 `precedes`（半精度颜色比较）只留一个。
    - 写透明深度（VRM 0.x `_ZWrite`）：CPU 在一次绘制内按三角形顺序维护 `transparentDepth`，后来且更远的片段被丢弃，零透明度的片段也写深度。GPU 让每个这样的绘制单独占一个渲染通道，深度附件（memoryless，不占显存）清零后用硬件「≥」测试并写入，与 CPU 的规则相同。作者队列：同一人物较早队列写下的深度挡住后面队列更远的片段；GPU 把每个人物的队列按升序画，片元着色器用原子最小值记下本队列写下的深度，队列画完后并入「较早队列」的深度，后面的队列追加前与之比对。CPU 是全部画完后再剔除，两者等价，所以绘制可以按人物和队列重排。描边外壳沿用 CPU 生成的外壳（队列加一）与双面规则。
    - 合成核对每个像素的链表取深度在最近表面（照片或不透明物体）之前的片段，按 CPU 的顺序逐个取下一个合成；可见深度、遮挡蒙版用的虚拟层深度计入有覆盖的片段；BX-39 蒙版的「无遮挡颜色」同样叠上片段；涂写蒙版的物体深度计入该物体自己的片段。写实帧的 BX-39 蒙版因此也不再因混合材质退回 CPU。
    - 节点数按上一帧同尺寸的实际数加 25% 或物体包围盒投影面积预留，不够时整帧按实际数重画一次。Alicia 0.51 在 720×960 约 2.5 万个片段，在 3024×4032 约 45 万个（14 MB）；实测都没有溢出。诊断开关 `BBOX_PHOTO_FRAGMENT_CAPACITY` 把起始容量压小：设为 1000 时 Alicia 照片场景各档共重画 43 帧，结果与正常容量逐字节相同。
    - 镜头（`PhotoGPULens.swift`、`PhotoGPULensShader.swift`，独立的小库，冷编译约 80 ms）：每个像素的有符号模糊半径仍在 CPU 上按双精度算（原先单线程，现按行分段多核），光圈核（`CameraLensRender.kernel`）与均衡档的盒式轮廓也照旧由 CPU 生成。标准档、原尺寸与导出用的 `scatter`：CPU 把每个源像素的核按行写进近景、远景差分行再前缀求和；GPU 改为等价的聚集，每个输出像素在半径范围内按固定顺序取每个源像素的核在该处的权重累加，近景、远景分开，再按 CPU 的规则合成（远景平均作底，近景按覆盖率叠加，单层近景边缘取最近的清晰像素作背衬）。不用原子操作，同一请求在不同进程逐字节相同。均衡档的圆形光圈仍是两遍可分离盒式扩散（`approximateBokeh`），多边形或旋转光圈仍按带状核散射，两者都在 GPU 上。高光增益、叶片、旋转、柔边、双边缘、猫眼与场曲都取自 CPU 的核；近、远清晰范围在半径里，不变。BX-39 的遮挡边缘仍只带照片自身的虚化，镜头作用在合成之后，与 CPU 相同。
    - 聚集的代价与半径平方成正比。聚集读半精度源颜色（画面本身的存储精度；未虚化像素与清晰背衬仍取全精度源）、每个源一次读出核偏移与半径、每行在光圈外接圆处截止后，原尺寸 3024×4032、半径上限 40 的 GPU 时间从 1.08 s 降到 0.85 s（圆形，空闲时；六叶片 1.04 s）。
    - GPU 出错（取消除外）时，那一帧的镜头改在 CPU 上算；`BBOX_PHOTO_RENDERER=cpu` 同样让镜头走 CPU。`--offscreen-camera-lens-check` 的每次虚化另在 GPU 上算一遍并比较。
  - 功能覆盖：
    | 功能 | 现在 |
    | --- | --- |
    | 轻量预览光栅：普通物体，MToon 不透明与透明裁切 | GPU |
    | 混合与写深度的透明材质（VRM 0.x 的睫毛、眼睛高光、刘海，透明道具）：透明深度顺序、作者队列、写深度规则、双面、描边外壳 | GPU（逐像素片段链表） |
    | 轻量预览硬阴影、照片合成与可见深度、BX-39 遮挡蒙版（含写实帧） | GPU |
    | 镜头景深与散景：标准档、原尺寸与导出（散射改聚集），均衡档（可分离扩散；多边形与旋转光圈为带状散射），全部光圈控件 | GPU；模糊半径与光圈核在 CPU 上生成 |
    | PSD 分层与物体 PNG／PSD、未对齐相对深度上开镜头的预览、非混合却写深度的材质（现有 VRM 读入不会产生） | CPU |
    | CGImage 与 HDR／SDR 呈现转换 | CPU 与 Core Image（见下） |
  - 精度（同一请求 CPU、GPU 各渲一次，SDR PNG 每通道差 0–255；所有场景三通道 p99 都是 0）：
    | 场景 | 档 | 平均差 | 最大差 | >2/255 | >8/255 | 深度不一致 |
    | --- | --- | --- | --- | --- | --- | --- |
    | Alicia 0.51（混合睫毛与眼睛高光、描边）＋心形，棚拍底 960×640 | 流畅／均衡／标准／导出 | ≤0.0039 | 164–188 | 0.0065–0.0081% | 0.0028–0.0031% | 0.0013% |
    | Alicia 0.51 站在 iPhone 人像（茶杯照片，对齐深度，遮挡虚化 0.6，点光）里 720×960；原尺寸与导出 3024×4032 | 三档；原尺寸 | ≤0.0059；≤0.0046 | 114–186；137–205 | 0.0027–0.0033%；0.0010% | ≤0.0027%；0.0008% | 0.0016%；0.0004% |
    | 同上，圆形光圈（f/1.8，柔边、双边缘、猫眼、高光增益、场曲、近远清晰范围，按距离对焦） | 均衡（可分离）／标准（聚集）；原尺寸与导出 | ≤0.0060；≤0.0058 | 76–138；90–127 | 0.0068–0.0084%；0.0030% | ≤0.0039%；0.0009% | 0.0016%；0.0004% |
    | 同上，六叶片旋转光圈（f/1.4，相对对焦，柔边、双边缘、猫眼、高光增益、场曲） | 均衡（带状散射）／标准；原尺寸与导出 | ≤0.0096；≤0.0046 | 109–125；105–147 | 0.0062%；0.0019% | 0.0036%；0.0009% | 0.0016%；0.0004% |
    - 镜头单独比较（`--offscreen-camera-lens-check` 的 12 次虚化：高光增益、柔边、双边缘、猫眼、旋转、场曲、五边形光圈等）：GPU 对 CPU 没有超过 2/255 的像素，最大差 1/255。场景里开镜头后多出的差异像素是 3×3 的小团，围着光栅本身那几个孤立的边缘像素（第二阶段已知的边界规则与等深平局），被半径 1 的虚化摊开。
    - 第二阶段的场景（三灯棚拍、Round P 近景、iPhone 人像、巴哥犬与茶杯边缘、涂写蒙版）重跑，各项与第二阶段的表相同。
    - 确定性：两个开镜头场景各档（流畅、均衡、标准、原尺寸、导出）的 GPU 图在两个进程之间逐字节相同；Alicia 两个场景的 GPU 图在三个进程（含较早的一次构建）之间逐字节相同；同一进程重复渲染都相同。
  - 耗时（M1 Pro，release 诊断版，CPU→GPU 中位数。CPU 数取自比较运行，机器负载 5–20，另一项目的进程间歇占满多核；GPU 数取自空闲时的单独计时。此前这些场景整帧走 CPU，所以 CPU 一栏就是改动前用户看到的速度）：
    | 场景 | 拖动帧（流畅档，人物每帧移动） | 标准档 720×960 | 原尺寸完整帧 3024×4032 | 导出 |
    | --- | --- | --- | --- | --- |
    | Alicia 站在 iPhone 人像里 | 468 → 17 ms | 557 → 23 ms | 8.6 s → 180 ms | 8.5 s → 180 ms |
    | 同上，圆形光圈 | 477 → 18 ms（流畅档不开镜头） | 811 → 35 ms | 62.5 s → 1.15 s | 63.0 s → 1.16 s |
    | 同上，六叶片光圈 | 474 → 18 ms | 1.70 s → 57 ms | 85.7 s → 1.39 s | 78.5 s → 1.51 s |
    - GPU 拖动帧 17 ms：预览命令缓冲 7 ms（GPU 执行约 5 ms），其余是人物摆姿等 CPU 准备；之后的呈现转换另需约 7 ms。原尺寸帧的 GPU 执行约 150 ms，主要是几乎覆盖全画幅的遮挡蒙版；读回 3–17 ms。
    - 镜头：均衡档可分离扩散 3.3 ms，标准档聚集 4.6 ms（720×960，半径 13）、21.5 ms（六叶片，半径 27）；原尺寸 0.85–1.04 s，加上光圈核生成约 30 ms 和读回。CPU 上的同一步要 60–80 s。
  - 呈现转换（本阶段的第 3 项，未改）：拖动尺寸 720×960 时，读回后转 CGImage 0.2 ms，HDR 标记（含 CG 的 `calculatedContentHeadroom`）1.6–2.2 ms，SDR 5.2 ms；原尺寸 2.3、0.7–2.2、约 5 ms，基本是固定开销，不随像素数增长。单独测：`CIContext.createCGImage(deferred: true)` 本身约 5 ms，延后的色调映射在第一次绘制时再花 4.5–8 ms。CG 的高光余量不是简单的分量最大值（同为 2 的红、绿、蓝分别得 1.63、1.91、1.98），色调映射来自 Core Image，换成自写的 GPU 核无法保证与现有输出相同（BX-27），所以没有改。下一步可考虑复用渲染目标的 `CIRenderDestination`，或用 Metal 纹理直接做 EDR 呈现，省掉每帧的 CGImage 往返。
  - 其他验证：发行版与诊断版都编译通过；`--offscreen-camera-lens-check`（生成的方向 6 深度夹具）通过；`--offscreen-fixed-photo-object-edit-check`（茶杯照片，默认路由与强制 CPU）、`--offscreen-object-png-check`、`--offscreen-photo-occlusion-mask-check`（巴哥犬，默认路由与强制 CPU，各项计数相同：失焦边缘 806、导出 6451、合焦 0）、`--offscreen-photo-exif-check first|off|on`（hdr-depth 夹具，同一输出目录）通过。
  - 看过的图：Alicia 棚拍与照片场景的 CPU、GPU 对照（脸部放大，睫毛、眼睛高光与刘海的前后次序一致）；人物站在桌后，桌面与茶杯挡住下半身和手臂；两种光圈的整图；镜头检查里五边形光圈、猫眼、旋转的点光散景（两种设备的形状一致，只差 1–6 个像素的 1/255）。
  - 下一阶段：呈现转换（见上）；镜头聚集按行跨度或分块继续加速；PSD 分层在 GPU 上按物体累加；照片边缘像素的净化颜色（可选）。
- BX-41 光追提速合入（2026-12-04）：持久线程每段一步、同组取相邻像素，车道利用率 19%→77%，输出与第一阶段逐字节相同；随后两套光追分支截止权重改为 1/4096（见 BB-D25）。GPU 中位（release 诊断版）：iPhone 人像 720×960 三档 942/1928/3656 → 283/584/1170 ms；三灯场景 108/252/830 → 65/172/692 ms；Round P 近景 144/400/1605 → 72/222/1067 ms；Alicia 73/110/195 → 38/64/112 ms。改截止后 CPU 与 GPU 仍一致（p99 0，超过 2/255 不到 0.004%），材质与灯光检查通过。
- BX-41 第四阶段：摄影面板直接呈现 GPU 帧，不再每帧做 CGImage 往返（2026-12-04，`9a8756f`、`82d464c`；取舍见 B 区 BB-D28）。
  - 设计：面板的画面改为 `CAMetalLayer`（`PhotoFramePresenter.swift`），`rgba16Float` 扩展线性 Display P3 drawable。帧的像素放在共享 Metal 缓冲（`PhotoFrameImage`）。HDR 开：原值直通，图层标 `contentsHeadroom`（帧的高光余量）、`toneMapMode = .ifSupported`、`preferredDynamicRange = .high`，由系统按屏幕当前 EDR 余量映射，与带余量标记的 CGImage 同一机制；HDR 关：着色器套用 Core Image `CIToneMapHeadroom` 的曲线（按余量用 CI 采样 1024 点成表），再裁到 SDR。只在窗口可见且未被遮挡时呈现，否则只记“待呈现”，不排队任何 drawable 或命令缓冲；新帧覆盖旧帧。`presentsWithTransaction`，与面板其他改动同一次提交。照片本身（选区时）和没有 Metal 设备的帧仍走原 CGImage 路径。
  - 显示帧不再在渲染时生成带余量标记的母版和 Core Image SDR 图；两者在首次读取时用原来的转换生成（保存、导出、PSD、项目预览图读取时）。输出质量帧（标准档原尺寸）仍在渲染线程预先生成母版。
  - 余量：实测 CG 的 `calculatedContentHeadroom` 不是逐像素最大值，而是每边最多 256 个双线性采样（2 的幂格，格心 2×2 预乘平均，边缘钳位），去预乘后取 BT.2020 最大分量。照此实现后与 CG 相对差 ≤1.2e-7。CI 的映射同样按 BT.2020 最大分量对 RGB 等比缩放。
  - 验证（release 诊断版，M1 Pro，负载 6–9）：`--offscreen-photo-present-check <照片> <目录>`（新增）用 iPhone 人像 720×960 拖动帧 40 帧，隐藏窗口 600×800 pt。主线程（帧就绪到呈现）：旧 HDR 提交 CPU 1.06 ms、墙钟 6.5 ms，加首次绘制 0.57 ms；旧 SDR 提交 0.21/2.8 ms，加延后 CI 渲染 2.0/2.6 ms；新 HDR/SDR CPU 0.47–0.49 ms、墙钟 0.73–0.89 ms（等 drawable 0.03 ms，等调度 0.14–0.29 ms；两次呈现紧挨时墙钟可到 3.7 ms）。渲染线程输出步骤 6.3 → 1.5 ms。像素：HDR 与母版逐值相同；SDR 与 CI 的 SDR 图相比（8 位 Display P3 单位）余量 1.01、2、4、12 时平均 ≤0.013、最大 0.043，无超过 1/255 的像素；视图实际呈现与直接编码逐值相同；32 位镜头输出转成相同像素与母版。`--offscreen-fixed-photo-object-edit-check`、`--offscreen-object-png-check`、`--offscreen-photo-exif-check first|off|on`、`--offscreen-photo-occlusion-mask-check`（均用 iPhone 人像）通过，保存的 HEIC/PNG/PSD/TIFF 与改前构建逐字节相同；项目文件只差随机 UUID（改前两次运行之间也如此）。屏幕锁定，未做前台 `--onscreen-frame-rate`；EDR 屏上的实际观感未看。
  - 未做：GPU 预览输出缓冲直接交给显示帧（省掉约 1 ms 的两次拷贝），已试写未接线，已撤回；发行版本次未单独编译。（2026-12-04 复查：这 1 ms 大半是余量采样的半精度转换，已改，见「预览帧交给面板前的转换」；剩下的缓冲分配约 0.3 ms，未做。）
- BX-41 四个阶段合入后的交叉复查（2026-12-04，`f5388d6`、`2a96b87`、`e4be70f`；release 诊断版，隐藏窗口，Alicia 0.51 站在 iPhone 人像里，镜头开；故障注入与复查命令只在临时构建里，未提交）：
  - 修复：取消一帧时若 GPU 镜头正在编码，程序中止（Metal 断言“Command encoder released without endEncoding”）。`CameraLensGPU.blur` 在编码器打开时检查取消；镜头、遮挡蒙版、光追分段在编码器打开时分配失败也一样中止，而不是退回 CPU。现在镜头与蒙版的编码器在任何退出时先结束，光追分段在打开编码器前分配计数缓冲。改前：取消风暴（240 次请求，各档与写实混合，随机 0–600 ms 取消）中途崩溃；已取消的任务调镜头必现。改后：风暴无失败，已取消的镜头抛出取消；三处注入的分配失败都退回 CPU，哈希与相同路由的结果一致。
  - 修复：某尺寸第一帧的透明片段节点按各混合绘制投影框面积之和预留，原尺寸为 4960 万个（1.6 GB），实际只有 44.8 万个，原尺寸首帧或首次导出峰值占用 4.0 GB。首次预留改为最多 2,097,152 个（64 MB），不够时照旧按实际数重画。峰值降到 2.5 GB；输出与旧预留、强制溢出逐字节相同。
  - 修复：镜头原与光栅、光追共用命令队列。原尺寸镜头帧提交后停不下来（约 1 s），被新的抓取取消后，下一拖动帧要等它画完：415–1045 ms，平时 11–16 ms。镜头改用自己的队列后为 12–100 ms，各帧哈希不变。写实光追有取消标志，取消后下一拖动帧 9–18 ms。
  - 已核对、未发现问题：注入无 Metal 设备、四个库编译失败、预览与镜头命令缓冲出错、光追分段停止（每三段一次，或全部），各帧都退回相应设备；分段重追与无故障时逐字节相同；无设备时面板走 CGImage。两个进程之间、以及中间穿插另一张照片与其他尺寸（复用暂存池）后，三档预览与写实流畅档逐字节相同；拖动 refit 的加速结构与重建结果相同。取消风暴后占用稳定在 1.30–1.42 GB，风暴前后同一请求的预览与写实帧逐字节相同。导入、移除 VRM 并换照片 16 轮，第 4 轮后稳定在 0.85–0.87 GB。Metal 图层隐藏时不呈现，可见后只呈现最新帧与当前 HDR 状态，切换 HDR 会重新呈现。
  - 改后复跑（干净构建，发行版也编译通过）：`--offscreen-fixed-photo-object-edit-check`（iPhone 人像）、`--offscreen-object-png-check`、`--offscreen-photo-present-check`（像素结果与第四阶段相同）通过；`--offscreen-photo-gpu-check` 写实（Round P、Alicia、iPhone 人像，16 帧）与轻量（加 `--lightweight` 与巴哥犬边缘，51 帧）通过，三通道 p99 都是 0，超过 2/255 的像素写实不到 0.004%、轻量不到 0.0084%，与此前的表一致。写实那次机器负载 20–60，系统中止了 19 个光追分段，都对半重追成功。
  - 未改：~~已取消的镜头仍在 GPU 上跑完，核内没有取消标志~~（已于当天下午改，见「取消的镜头帧提前停止」）；~~光追因错误（非取消）放弃时不置取消标志，已排队的分段会跑完~~（`df8557a`：放弃时置标志，已排队分段立即返回；帧已被取消时不再退回 CPU 重画）；~~GPU 纹理缓存只在上传新纹理时清掉已释放图像的条目，移除 VRM 后其纹理留到下一次上传~~（已改：写实与预览每帧准备场景时先清掉已释放图像的纹理）。
- BX-41 镜头聚集提速（2026-12-04，`c75f665`；第三阶段「下一阶段」所列一项）：标准档、原尺寸与导出的散景（含均衡档的多边形、旋转光圈）不再逐个源像素取权重。
  - 设计：32×8 线程组每批读 8 条源行（本块列 ±halo，边界重复，与 CPU 相同），在线程组内存里存增益后颜色的前缀和、每个源像素的核编号和同核连续段的终点（`lensRuns` 每行预先算好）。一个 SIMD 组即一条输出行，同步走过窗口里的各段；每个像素把该段的核在这一行按常数跨度加总：相邻跨度首尾相接，所以一行只要首权重、每个内部跨度起点的权重变化和末权重，各乘一次前缀和。光圈核仍由 CPU 按双精度生成（`CameraLensRender.kernel`），改为按行存跨度（行头含非零范围、首末权重和整行权重和，另有每列所在跨度的游标），按核并行生成，不再展开成稠密权重表。下一批源行在求和时预取。仍无原子操作，顺序固定。
  - 开销取决于跨度数：硬边光圈（默认设置）每行一个跨度；柔边与双边缘让核边缘逐像素变化，每个像素一项，是剩余开销的主体（原尺寸六叶片测试场景每像素约 1100 项，同样几何的硬边核约 50 项）。
  - 耗时（M1 Pro，release 诊断版，GPU 中位；机器负载 15–125，只取没有 GPU 报错的运行，改前改后交替跑）：
    | Alicia 站在 iPhone 人像里 | 改前 | 改后 |
    | --- | --- | --- |
    | 720×960 标准档，圆形（半径 13） | 4.6 ms | 4.4–4.6 ms |
    | 720×960 标准档，六叶片（半径 27） | 21.5 ms | 14.1 ms |
    | 720×960 均衡档，六叶片（带状核） | 24.2 ms | 14.1 ms |
    | 原尺寸 3024×4032，圆形 | 850 ms | 315–325 ms |
    | 原尺寸，六叶片 | 1047 ms | 403–406 ms |
    - 均衡档圆形（可分离扩散）3.3 ms，未改。镜头整步（CPU 生成核、上传、GPU、读回）原尺寸圆形 0.96 → 0.41–0.45 s、六叶片 1.16 → 0.52–0.56 s，其中核生成 12–25 ms。同一真实输入换成硬边核（独立测试程序）：原尺寸 841/1039 → 105/133 ms，720×960 六叶片 21 → 7 ms。
  - 精度：求和顺序与前缀和不同，输出不再与上一版 GPU 逐字节相同（相对差 ≤1.8e-4，8 位最多差 1/255）。与 CPU 相比各项和第三阶段的表一致：两个开镜头场景各档 p99 都是 0，标准档、原尺寸与导出超过 2/255 的为 0.0019–0.0068%，均衡档六叶片 0.0062%；`--offscreen-camera-lens-check` 的 12 次虚化 GPU 对 CPU 没有超过 2/255 的像素，最大差 1/255。
  - 确定性：计时日志（`BBOX_PHOTO_GPU_LOG=1`）的镜头行新增输出指纹和核生成耗时。同一进程重复渲染、多个进程（含独立测试程序）之间逐字节相同。
  - 试过未采用：不用线程组内存、直接读全局分块前缀和（每行 3–4 次相依读取，受延迟限制，原尺寸 422/541 ms）；不预取的分块（读取延迟暴露在屏障处）；柔边区逐点读稠密权重、半精度颜色读取（线程组内存加大、占用下降，反而变慢）；展开跨度循环、取消游标（无收益；部分覆盖的行约占三分之一）。
  - 负载很高时（其他进程占满 GPU），普通预览命令缓冲曾被系统以 GPU Hang／Impacting Interactivity 中止，随后按原规则改走 CPU；改前、改后的构建都出现过，与镜头无关。
- BX-39 遮挡边缘的净化颜色：照片边缘像素里的背景色不再留在虚拟物体前（2026-12-04，`6aa445c` 起；取舍见 B 区 BB-D30）。
  - 问题与证据：第二阶段之后，巴哥犬毛尖在气球前仍有一圈浅色（墙色）。原尺寸逐像素看巴哥犬头顶一列（x = 2096）：照片从墙（8 位 181）到黑毛（40）是约 7 像素的渐变，细化后的蒙版却在 y = 1448 一步从 0 到 1，y = 1449–1454 这些约六成是墙的像素按「全遮」原样盖在气球前。只对 0 < α < 1 的像素做「净化颜色」的第一版，原尺寸只改了 1570 个像素，浅边基本不变：原因是 BB-D26 在 0.5 处的对比度拉伸把照片本身的毛尖过渡压成了一级。
  - 做法（成熟抠图工具的两步，CPU 与 GPU 同步骤）：
    1. 覆盖率（Photoshop「选择并遮住」的边缘检测半径、三分图的未知带）：遮挡物合焦时（实测虚化 σ < 0.5 像素；虚化范围外记 −σ，同样算失焦），在细化边缘两侧约两个深度格的带内，取像素在宽窗背景色 B̂ 与前景色 F̂ 连线上的位置作覆盖率，按离边缘远近、两色差、离连线距离、是否落在两端之间降权，带外与不可信处保持细化结果。失焦遮挡物的边缘仍由实测虚化决定。
    2. 前景色（「净化颜色」）：以自动蒙版（覆盖率与实测虚化之后、涂写之前）作 α，用 Forte 与 Pitié 2021 的模糊融合估计 F：宽窗（约四个深度格）在照片上一遍，窄窗（一个块）在第一遍的 F 与 B̂ 上再一遍，都在引导滤波的分块网格上；F 夹在像素与窗口前景均值之间。合成在 `PhotoOcclusionMatte.apply` 末尾加 c·(F − I)，c = t（t ≤ α）或 α(1 − t)/(1 − α)：未涂写时为 αF + (1 − α)·物体，涂写全遮仍是原照片，显露时前景变薄。
    - GPU：新核 `matteForegroundBlocks`（两遍块均值，宽遍另留带宽用的块均值）、`matteCoverage`，`matteApply` 里的 `matteDecontaminate`；盒式平均沿用 `matteBlockBox`（半径改由 `jump.y` 传）；`matteSigma` 在虚化范围外写 −σ。写实帧的 GPU 蒙版另读回自动蒙版与窄遍块均值，由 CPU 的 `apply` 合成。全遮或未遮的像素在窄遍里不做插值估计（两种设备同样处理）。
    - 区域：蒙版区域在原有外延上再加 (宽窗 + 窄窗 + 4) 个块，各窗口不越出区域，CPU（按覆盖像素）与 GPU（按包围盒投影）区域大小不同时结果仍一样。
    - PSD：物体层与蒙版照旧取蒙版 t；这些像素上背景层改为 I + c(F − I)/(1 − W)（W 为各层覆盖之和，记在 `PhotoLayerPixels.plates`，导出「背景」层时读取）。先试过把 c·F 并入物体层：重合成一致，但物体蒙版被抬到 1 − t + c，遮挡蒙版检查「失焦边缘与涂写羽化进入 PSD 蒙版」三张照片都失败，与 BX-39 相悖，已改为现做法。
    - 诊断：`BBOX_OCCLUSION_DECONTAMINATE=off`（仅诊断版）关闭两步；`--offscreen-photo-gpu-check` 的边缘放大图此时带 `-nodecontaminate` 后缀。`BBOX_PHOTO_GPU_LOG=1` 的 CPU 蒙版行新增 sigma、coverage、foreground 三段耗时。
  - 看过的前后对照（同一程序开关前后，放大图在项目外 `bx39-decontaminate-crops/`）：巴哥犬原尺寸 4 倍：前是毛尖外 4–6 像素宽的浅灰带，后是黑色毛尖之间透出气球，毛尖上方 1–2 像素有一层随照片变暗的淡影（照片本身在那里由墙向毛渐暗）；960：前约一像素的浅边，后消失。茶杯杯沿：后的上沿成照片本身那样的软边，没有亮边或暗边；杯身中间那块（深度本身不对，气球从杯身里露出）边界变软并带灰色条纹。涂写场景（隐藏条、带羽化的显露圆）：浅边消失，涂写与羽化照常。CPU 与 GPU 的原尺寸放大图看不出差别。
  - 精度（同一请求 CPU、GPU 各渲一次，SDR PNG）：所有场景三通道 p99 为 0；>2/255：巴哥犬三档、原尺寸、导出与涂写场景 0.0001%，茶杯 0.0009%（720×960）与 0.0003%（原尺寸），棚拍 0.0044–0.0063%、Round P 近景 0.0007–0.0018%（这两组没有照片蒙版，与第二阶段相同）。`--offscreen-photo-occlusion-mask-check` 在巴哥犬上默认路由与强制 CPU 的各项计数完全相同。开关前后（巴哥犬）：失焦边缘变化 806 → 819 像素、导出 6451 → 6606、写实帧失焦边缘 336 → 340、合焦边缘 0 → 0、涂写隐藏 961／显示 920 且 0 个落在笔刷外（不变）；PSD 重合成最大相对差 0.00049，蒙版变化处无不一致；PSD 柔边蒙版像素 2953/4310 → 2960/4354。检查里「虚化强度 0」那一帧在失焦边缘的过渡行数 2 → 8：强度 0 时没有虚化模型，颜色带对所有边缘生效，跟着照片自身的软边走（BX-39 的原意是避免硬边）。
  - 耗时（M1 Pro，release 诊断版，同一时段开关前后交替各两轮，负载 15–38，另有项目的进程占着屏幕与 GPU）：GPU 路线整帧中位数：巴哥犬拖动帧 6 → 7 ms、三档 8 → 9–10 ms、原尺寸 66 → 77 ms、导出 46 → 60 ms；茶杯（720×960）拖动帧 8 → 10 ms、三档 9–12 → 11–15 ms、原尺寸 138 → 171 ms、导出 120 → 153 ms；涂写场景原尺寸 82 → 101 ms。原尺寸的 GPU 执行：巴哥犬约 30 → 43 ms（蒙版区域 1671×2149 → 1739×2217），茶杯约 101 → 135 ms（区域 2794×3878 → 2828×3912，近整幅 11 MP）。CPU 回退：蒙版各步中位数，巴哥犬 960×720 引导滤波 8.1 ms 之外加覆盖率 5.5 ms、前景色 2.9 ms，茶杯 720×960 引导滤波 22.7 ms 之外加 15.9 ms、8.6 ms；拖动帧 23 → 34 ms、58 → 89 ms。
  - 其他验证：`--offscreen-fixed-photo-object-edit-check`（茶杯照片，默认路由与强制 CPU）、`--offscreen-photo-occlusion-mask-check`（巴哥犬默认路由与强制 CPU、茶杯照片默认路由；茶杯照片：失焦边缘 1211、导出 9484、涂写 802／1100 且 0 个在笔刷外、写实帧 466／0）、`--offscreen-photo-gpu-check <目录> round.usdz --lightweight --edge-photo 巴哥犬 --edge-photo 茶杯` 在最终构建上通过。此前几轮高负载运行里见过两次 GPU 命令缓冲被系统以「Impacting Interactivity」终止，那一帧按设计改由 CPU 计算、结果正确：一次是茶杯原尺寸导出（11 MP 蒙版），一次是没有照片蒙版的棚拍首帧（与本项无关）；最终一轮 13 次运行未再出现。发行版本次未单独编译（本项的条件编译差异只在诊断开关与检查）。
  - GPU 分层捕获的接口（PSD 分层另由他人迁到 GPU）：每个蒙版变化像素在 `apply` 的转移之后，取 `PhotoOcclusionForeground.decontaminate(pixel:frameWidth:target:plate:)` 得到份额 c 与前景色 F（GPU 上是 `matteDecontaminate(m, 自动蒙版, 窄遍块均值, local, frame, t, I)`，返回 float4(F, c)，所需缓冲由 `encodeMatte` 以 `foreground: (alpha, lanes)` 返回）；物体层的贡献照常按蒙版转移，再按 `PhotoLayerPixels.blend(…, foreground: c·F, plate: I)` 的规则写 `plates[像素] = I + c(F − I)/(1 − W)`（1 − W ≤ 1e-6 时不写）。
  - 剩余：自动蒙版判为全覆盖、但颜色上与背景无法区分的像素（如黑毛对深色背景）仍按细化结果；按颜色取覆盖率是抠图的固有取舍，靠近轮廓、颜色介于前景与背景之间的前景细节会变得半透。只导出物体（PNG／物体 PSD，无背景层）叠回原照片时，这些像素不含净化色。原尺寸 GPU 帧多 11–34 ms，宽窗盒式平均可改在更粗的网格上算以减负；近整幅的 11 MP 蒙版仍在一个命令缓冲里，屏幕上另有程序争用 GPU 时更容易触发系统的交互看门狗（会退回 CPU），必要时可把蒙版拆成单独的命令缓冲。
- 前台实测与真实窗口交互检查（2026-12-04 07:40–09:20，release 诊断版，MacBookPro18,1 M1 Pro，内建屏 120 Hz，窗口 1600×1000 pt；用户允许占用屏幕、未在场）。
  - 照片拖动（GPU 第二至四阶段之后，`--onscreen-frame-rate <目录> --photo`，iPhone 14 Pro 人像 3024×4032，拖动帧 720×960）：

    | 档 | 照片新帧/秒（姿态/秒） | 姿态→显示 ms 中位/p95/最大 | 旧帧回退 | 视口出图 FPS | 显示链接 FPS | 主线程每次刷新 CPU ms 中位/p95 |
    |---|---|---|---|---|---|---|
    | 标准 | 84.5（89.9） | 11.8 / 22.1 / 42.2 | 0 | 117.1 | 90.1 | 7.2 / 14.5 |
    | 均衡 | 48.1（55.9） | 17.3 / 30.5 / 36.4 | 0 | 91.8 | 55.9 | 5.8 / 26.3 |
    | 流畅 | 49.0（55.6） | 16.7 / 31.7 / 40.4 | 0 | 91.9 | 55.6 | 7.2 / 26.8 |

    - 第二至四阶段前为新帧 43–49/s、延迟中位 21–25 ms：标准档新帧近一倍、延迟约减半；均衡、流畅新帧持平，延迟中位低 5–8 ms。拖动帧渲染中位 8.6–12.8 ms，主线程准备请求 0.01 ms。面板改为 Metal 呈现后，探针（面板 body 换帧）照常记到每一帧，拖动帧全部显示（423/423、241/242、246/247）。
    - 均衡、流畅两档的显示链接只有约 56 FPS（超过 20.8 ms 的刷新 124–126 次）、主线程每次刷新 p95 约 26 ms，标准档 90 FPS；三档主线程 CPU 总量都约 0.7 核，差在每次刷新的耗时分布，未取样定位。
    - 松手：标准档松手时已显示松手姿态，最后一次松手 44 ms 出快速帧、175 ms 出原尺寸帧；均衡、流畅 44–56 ms 出完整帧。流畅档最后一次松手首帧标 ✗：松手后 3.8 ms 到达一张松手前已在渲染的拖动帧（姿态 1097，松手姿态 1098），48 ms 后显示松手姿态，不是回退。
  - 真实气球按压（`--onscreen-frame-rate <目录> round.usdz heart.usdz`）。第一次运行同时用 `sample` 取样，取样挂上时进程停约 1 s，出图被拖慢（Round P 49 FPS），表中取第二次不取样的运行：

    | 场景 | 出图 FPS | 帧间隔 ms 中位/p95/最大 | >16.7 / >33.3 ms | 显示链接 FPS | 主线程每次刷新 CPU ms 中位/p95 | GPU 编码→完成 ms 中位/p95 |
    |---|---|---|---|---|---|---|
    | 空闲、拖动、环绕、接触 | 119.4–120.0 | 8.3 / 8.7–9.2 / ≤17.6 | ≤1 / 0 | 118.0–120.0 | 1.1–2.3 / ≤3.0 | — |
    | Round P 按压 | 85.1 | 8.8 / 26.8 / 28.7 | 122 / 0 | 74.7 | 5.9 / 12.6 | 4.9 / 10.7 |
    | Heart Normal #2 按压 | 91.2 | 8.3 / 23.3 / 24.6 | 128 / 0 | 58.3 | 6.8 / 10.3 | 6.8 / 11.1 |

    - Round P 已无超过 33 ms 的帧（此前约 78 FPS，有超过 33 ms 的帧），膜形状每秒更新约 35 次。仍受限，但不在 GPU，也不在渲染线程：取样（受 `sample` 干扰，只看比例）里渲染线程约 90% 在等工作；主线程约 29% 阻塞在 RealityKit `ARView` 渲染回调的 `RenderThread::waitForFramePacing`，约 25% 是 SwiftUI 布局（其中约 10% 为 `RealityViewportRepresentable.updateNSView` → `WorkspaceARView.updateImportedMembrane`），约 21% 是物理步（`ImportedSheetPress.advance` 约 11%）。RealityKit 在主线程提交帧，主线程一帧的工作超过 8.3 ms 就错过 120 Hz 刷新点、等下一拍。再提速应把膜网格更新移出 SwiftUI 的 `updateNSView`（拖动时已这样做），并缩短主线程上的按压求解。
  - EDR（`--onscreen-ui-check` 最后一项，iOS 18 HDR 样张，帧余量 2.62）：HDR 开时回读面板 drawable，最大 2.674，36% 像素超过 1.0；图层 `wantsExtendedDynamicRangeContent`、`contentsHeadroom` 2.62、`preferredDynamicRange .high`、`toneMapMode .ifSupported`。HDR 关时最大 1.000，没有超过 1.0 的像素，只有 0.02% 恰为 1.0（按色调曲线压缩而非硬裁），图层为标准范围、余量 0。屏幕报告潜在 EDR 余量 16，但显示 HDR 帧的 1.5 s 内当前余量一直是 1.00（交流供电、未开低电量模式），所以无法确认面板上高光真的亮过 SDR 白，仍需人眼看。人像样张本身没有高光（余量 1.0），走 SDR 路径。
  - 真实窗口交互：新增 `--onscreen-ui-check <目录> <深度照片> [HDR照片]`（仅诊断版，约 30 s）。事件放进应用自己的事件队列，由运行循环经 `NSApp.sendEvent` 分发，手势识别器、本地监视器、跟踪循环和响应链的处理与真实输入相同。9 项全部通过：
    - 场景列表双击行：就地出现改名框、名字全选；输入 4242 后 Return 改名；再双击输入 9999 后 Esc 取消，名字不变；右键菜单「重命名」同样进入改名，Return 生效。
    - 灯光列表：本机未开全键盘控制（进程内 volatile 默认值和启动参数 `AppleKeyboardUIMode` 都打不开），行拿不到键盘焦点，改测指针路径：点选添加的点光行后按 ⌫，灯光和场景物体都不变；点选主光、补光行后按 ⌫ 也不变。「聚焦行按 ⌫ 删除该灯」要开全键盘控制才能实测，仍待验。
    - 深度画布（取样工具）：→ 显示取点光标，3 次 Shift+→、5 次 ↓ 移动后 Return 取样 (0.5527, 0.5066)；在同一画布点（中心右 30、下 5 pt）单击取样，坐标与深度完全相同。取样后工具按吸管惯例切到画笔，再取样要重新选取样。
    - 遮挡蒙版：在画布上拖一笔，该物体笔画 0→1；⌘Z（与菜单命令同一函数）撤回后回到 0，深度编辑仍开着。
    - 物体导出：单独紧裁画外的方块弹出「无法导出物体」（所选物体在当前画幅中没有可见像素），Esc 关闭；气球与该方块「分别导出」写出 1 个文件并显示结果表，Esc 关闭。
    - SwiftUI 没有辅助客户端时不建可访问性树，按标签或命中测试都找不到按钮。诊断版为「照片估光／摄影棚灯光」「编辑深度」和灯光行加了 `onscreenCheckFrame` 标记：一个不接收点击的背景 NSView 报告控件在窗口里的位置，检查照此用真实事件点击；发行版里该修饰符原样返回视图。物体导出的保存面板在诊断版里可由检查直接给出目录。
    - 调试中的失败都出在检查本身：先排队释放再直接 `sendEvent` 按下时，手势识别器延后分发按下，`NSTableView` 跟踪循环等不到释放而卡住；按时间戳过滤用户输入时，拼音输入法下 AppKit 会重建按键事件，检查自己的按键也被滤掉。现在不过滤用户输入（运行时勿操作），跟踪循环 2 s 等不到释放时看门狗补发释放并把该项记为失败。
    - 运行期间一个 UserNotificationCenter 系统弹窗（日志里是 TCC 授权请求）占住前台约 20 分钟，检查两次报告该应用在前台，弹窗消失后才完成；其间为确认前台应用用 `osascript` 查询 System Events 的窗口，可能又触发过一次辅助功能授权请求，未作答。
  - 本轮没有发现、也没有修改产品缺陷。可考虑的改进记入待决事项 11：未开全键盘控制时，点选添加的灯后按 ⌫ 不删除。
- BX-41 第五阶段：PSD 分层与右键物体导出（BX-37）的逐物体图层改在 GPU 上采集，两种模式都不再因采集图层整帧走 CPU（2026-12-04；取舍见 B 区 BB-D29）。
  - 设计：
    - 轻量：`PhotoGPUPreview` 的不透明光栅多一个 `r32Sint` 渲染目标，写每个像素的图层物体序号（`previewLayerFragment`，与颜色同过深度测试）。合成之后、套用 BX-39 蒙版之前，计算核 `previewLayers`（`PhotoGPULayerShader.swift`）按 CPU `addVisible` 的顺序取混合片段，记下每个物体的贡献；蒙版改动的像素按 `PhotoLayerPixels.blend` 移向软蒙版（实测虚化、涂写与羽化都在内）。可揭回的被挡像素在写 PSD 时按需取：单独光栅该物体（`previewLayerSource`，无阴影、照片与蒙版）。
    - 写实：光追的 `segment`／`stepTrace` 改为模板。普通核挂空钩子，导出帧与改前构建逐字节相同（材质与灯光检查两张导出的像素 SHA-256 一致）。`photoTraceLayers` 挂与 CPU `LayerSample` 相同的三个钩子：相机路径上的混合表面、终止表面（含膜的光学界面，透射与反射都记给膜）、地面接收面阴影。每个样本结束时按 `accumulate` 折算（引导样本带照片差值），按样本顺序累加。蒙版改动像素的无遮挡重追同样带图层。可揭回像素在只让该物体可被命中的实例结构上追（其余实例掩码为 0），关闭照片深度、接收面与彩色膜阴影，与 CPU `trace(subject:)` 相同。该核单独编译成库，第一次采集时编译（冷编译约 1.3 s）。
    - 记录：每个像素的贡献在线程内按固定顺序累加（至多 8 个物体），写成一个 32 位代码：完全覆盖的单一物体、背景，或共享池中的起点与个数。池位置随调度变，每个像素的内容与顺序不变。池不够时整帧按实际数重来一次（下一帧按此预留）；某像素超过 8 个物体时那一帧走 CPU。
    - 图层矩形按 CPU 规则直接算（轻量为三角形像素包围盒的并，写实为非光学物体三角形包围盒的投影），不为此建 CPU 场景，所以图层矩形与紧裁和 CPU 相同。
    - 路由与回退：GPU 出错（取消除外）的那一帧照旧整帧走 CPU；写 PSD 时某图层的可揭回像素在 GPU 上出错，只这一层改用 CPU（写实第一次需要时建 CPU 场景）。
    - PSD 写入：每个图层的各通道本来就是各自的 ZIP 流，现在分核压缩到内存再按序写入，文件逐字节不变；合成图仍边压边写。写图层时只对混合像素查混合表。
    - 修过的问题：上一会话留下的 Swift 池记录用 `SIMD3<Int32>` 补位，按 16 字节对齐，步长 48，着色器是 32；第一个之后的混合记录全部读错位置，iPhone 人像写 PSD 时越界退出。改为 32 字节，两种采集开始前都核对布局。
  - 功能覆盖：
    | 内容 | 轻量 | 写实 |
    | --- | --- | --- |
    | 可见颜色与逐物体拆分（混合片段、膜、玻璃、接收面阴影层） | GPU | GPU |
    | 被照片和其他物体挡住、可揭回的物体像素 | GPU 单独光栅 | GPU 单独追踪 |
    | 可编辑蒙版：BX-39 实测虚化、涂写、羽化 | GPU | 蒙版 GPU，按蒙版移动记录在 CPU（只改动像素，无遮挡重追在 GPU） |
    | 深度层 | GPU（可见深度或虚拟层深度） | GPU（帧深度） |
    | 镜头虚化像素（PSD 镜头层、物体导出重放镜头） | GPU（第三阶段） | GPU（第三阶段） |
    | 写 PSD（ZIP 编码）、物体选取与紧裁覆盖统计、写实分块回收 | CPU（按通道分核） | CPU |
    | 整帧回退：~~未对齐相对深度上开镜头的轻量预览~~（已上 GPU，见下文「未对齐深度上的镜头」）、某像素超过 8 个物体、GPU 出错 | CPU | CPU |
  - 精度（`--offscreen-photo-gpu-check <目录> <round.usdz> --layers [--lightweight] [--vrm …] [--photo …] [--edge-photo …]`，新增的 `--layers` 在两种设备上各写整帧 PSD 与物体导出：单个物体紧裁 PNG、全部物体合并 PNG、合并整画幅 PSD、逐个紧裁 PSD（批量），用现有 PSD 解析器读回逐层比较。颜色按图层透明度预乘后 sRGB 编码、透明度与可编辑蒙版线性，均按 0–255 计）：
    - 所有文件的图层记录完全一致：层数、名称、顺序、隐藏、矩形、通道。
    | 场景 | 模式 | 文件 | 最大差（RGB／透明度／蒙版） | p99 | >2/255 | >8/255 | 蒙版 >2/255 |
    | --- | --- | --- | --- | --- | --- | --- | --- |
    | 三灯棚拍、Round P 近景、Alicia 0.51 960×640 | 轻量 | 共 33 个 | ≤254／255／255（光栅边上的孤立像素） | 0 | ≤0.034% | ≤0.013% | ≤0.0051% |
    | iPhone 人像 3024×4032（遮挡虚化 0.6）、巴哥犬边缘加涂写与羽化 4032×3024 | 轻量 | 共 12 个 | ≤242／255／255 | 0 | ≤0.0016% | ≤0.0011% | ≤0.0008% |
    | 三灯棚拍（膜阴影、乳胶膜、玻璃）、Round P 近景（Round P 膜）、Alicia 0.51 960×640 | 写实 | 共 33 个 | ≤18／0／0 | 0 | ≤0.0048% | ≤0.0047% | 0 |
    | iPhone 人像 3024×4032 | 写实 | 7 个 | 未比较（CPU 基准未跑完，见耗时） | | | | |
    - 轻量的差异像素与第二、三阶段已知的光栅规则差一致（CPU 闭边界、GPU 左上规则；等深平局），一个边缘像素在一层是物体、在另一设备是背景，所以单像素最大差大。写实只有零星像素差几级。
    - `--offscreen-photo-occlusion-mask-check`（巴哥犬）默认路由与强制 CPU 的 PSD 结果相同：软蒙版像素 气球 2953、气球 2 4310（不开蒙版的基线 299、87），蒙版重新合成与合成图的最大相对差都是 0.00049，不一致像素 0。
  - 确定性：GPU 的 PSD 与 PNG 在不同进程间逐字节相同：轻量 45 个文件（两次运行之间还改了 PSD 写入的分核压缩）、写实 40 个文件（含 iPhone 原尺寸）。
  - 耗时（M1 Pro，release 诊断版；每个导出动作从渲染算起到文件写完，物体导出每个动作各渲染一次。GPU 先渲一张 240 像素的小帧编译着色器，不计时。测量期间另有多个 agent 在编译和跑检查，负载 10–70，CPU 数尤其偏慢且波动大；轻量 iPhone 取负载较低的一次）：
    | 场景 | 模式 | 整帧 PSD | 单个物体 PNG | 合并 PNG | 合并 PSD | 批量 PSD |
    | --- | --- | --- | --- | --- | --- | --- |
    | 三灯棚拍 960×640 | 轻量 | 0.83 s → 0.25 s | 0.67 s → 0.09 s | 0.74 s → 0.15 s | 0.84 s → 0.23 s | 0.93 s → 0.32 s（11 个） |
    | iPhone 人像 3024×4032 | 轻量 | 11.7 s → 7.8 s | 3.9 s → 1.1 s | 4.4 s → 1.6 s | 10.3 s → 6.1 s | 9.9 s → 6.8 s（3 个） |
    | 三灯棚拍 960×640 | 写实 | 145 s → 0.95 s | 65 s → 0.82 s | 65 s → 1.0 s | 118 s → 0.98 s | 116 s → 1.2 s（11 个） |
    | Round P 近景 960×640 | 写实 | 109 s → 1.6 s | 61 s → 1.2 s | 61 s → 1.4 s | 86 s → 1.3 s | 93 s → 1.4 s |
    | iPhone 人像 3024×4032 | 写实 | 约 16 min → 26.6 s | 约 4 min → 24.9 s | 约 4 min → 27.4 s | >7 min（未跑完）→ 24.6 s | 未跑 → 25.1 s |
    - iPhone 写实 GPU：带图层的帧 22.4 s，不带图层的普通导出 21.2 s（记图层约多 6%）；写 PSD 4.2 s。CPU 数按文件时间估：渲染约 4 min，写 PSD 时单线程追可揭回像素约 12 min；会话额度用尽，合并 PSD 之后未跑完，已停止。
    - CPU 写实的整帧 PSD 里，渲染之外还有一大段是写 PSD 时逐层单线程追可揭回像素（棚拍 63 s）；GPU 上这一步并在写入的 0.2 s 里。
    - （以下瓶颈已于当天下午处理，见「PSD 写入并行压缩」）现在的瓶颈：轻量原尺寸是 PSD 写入（iPhone GPU 渲染 0.24 s、写入约 7.5 s，其中 ZIP 约四成、逐像素闭包与混合表查找约三成，`LinearPhotoImage` 读像素时 `SIMD4<Float16>` 转 `SIMD4<Float>` 的系统版本检查约一成）；写实原尺寸是光追本身（iPhone 22 s）。
  - 合入 BB-D30 后（2026-12-04）：`previewLayers` 照 `matteApply` 做同样的净化，蒙版区域内写背景替换值（`PhotoLayerPixels.plates`），写实路径由 CPU 的 `apply` 记录。合入后的构建编译通过，但上面的精度、确定性与检查都是合入前测的；合流到工作分支后补测（`d3a0819`）：`--offscreen-photo-gpu-check --layers --lightweight --edge-photo 巴哥犬 --edge-photo iPhone人像`（涂写蒙版加 BB-D30 净化，各 5 个文件）层数、名称、顺序、矩形与通道全部一致，五通道 p99 都是 0，>2/255 ≤0.0016%，蒙版 >2/255 为 0；`--offscreen-photo-occlusion-mask-check`（巴哥犬）默认与强制 CPU 输出相同；冒烟各项通过。
  - 其他验证（合入 BB-D30 前）：`--offscreen-object-png-check`、`--offscreen-photo-occlusion-mask-check`（巴哥犬，默认与强制 CPU，各项计数与前几阶段相同：失焦边缘 806、导出 6451、涂写隐藏 961／显示 920、写实失焦 336／合焦 0）、`--offscreen-photo-material-light-check`（Round P；地面阴影 3660／4868／16333、心形透光 9057/9057、玻璃折射 11945/12074）、`--offscreen-photo-gpu-check`（三灯棚拍写实三档，p99 0，>2/255 ≤0.0028%）通过。
- PSD 写入并行压缩（2026-12-04 下午，BX-37／BX-41 之后的剩余瓶颈；release 诊断版，M1 Pro，负载 5–6）：
  - 取样：iPhone 人像原尺寸轻量 PSD 写入约 3.1 s，CPU 时间约三分之二在 zlib；其余是逐通道重复调用像素闭包（每个像素算 3–5 次）、背景层每像素查 `plates` 字典，以及 `LinearPhotoImage` 读像素时泛型 `SIMD4<Float16>`→`SIMD4<Float>` 转换每次做的系统版本检查（约一成）。原先一层的各通道各占一核，合成图整条流单线程。
  - 改动：按 pigz 的做法，把每条 ZIP 流按行带切成约 512 KB（单通道）的块，各块在各核上独立做原始 deflate（最快档），非末块以同步刷新收在字节边界，末块结束流，Adler-32 按顺序合并，前面写 zlib 头 `78 01`。一个行带只取样一次，同时填各通道。切分只取决于图层矩形，同样的像素总得到同样的字节。合成图同样分块并行。`LinearPhotoImage` 按分量转换；背景层在没有净化像素时不查字典。
  - 文件仍是合法的单条 zlib 流，但字节与改前不同（同步刷新与块边界），大小 +0.08%。用独立的 Python 解析器（标准 zlib 解压，同时校验合并后的 Adler-32）解出全部 45 个文件的各层各通道与合成图，与改前逐字节相同；PNG 逐字节相同。
  - 耗时（GPU 轻量，`--layers --gpu-only`）：iPhone 人像整帧 PSD 写入 3126 → 855 ms，整个导出 3460 → 1188 ms；所选物体合并 PSD 2411 → 956 ms，批量每件 2919 → 1280 ms；巴哥犬写入 2628 → 591 ms，整帧 2885 → 848 ms。整轮检查 19.1 → 10.7 s。
  - 验证：`--offscreen-photo-gpu-check --layers --lightweight --edge-photo 巴哥犬 --edge-photo iPhone人像`（CPU 对 GPU，经应用自己的 PSD 读取器）与改前同表：p99 全 0，>2/255 ≤0.0016%，蒙版 0，无结构差异；`--offscreen-photo-occlusion-mask-check`（巴哥犬、iPhone 人像）、`--offscreen-object-png-check`、`--offscreen-fixed-photo-object-edit-check` 通过；发行版编译通过。
  - 剩余：zlib 仍是 CPU 主体（32 位浮点压得慢，Photoshop 自己写 32 位时用「带预测的 ZIP」，即字节平面加差分，可再快、更小，但需在 Photoshop 实机确认后再换）；~~物体 PNG 导出约 1.1–1.5 s 主要在 ImageIO 的 PNG 滤波~~ 已改，见下文「PNG 编码并行」。
- 取消的镜头帧提前停止（2026-12-04 下午，交叉复查遗留项）：镜头命令缓冲提交后撤不回，原尺寸一帧在 GPU 上要 0.3–0.4 s，被新的抓取或编辑取消后仍跑完，占着 GPU。现在 `lensGather` 与写实光追一样读一个共享取消标志：每个 32×8 块开始时由一个线程读一次、经线程组屏障广播，置位后尚未开始的块直接返回；`CameraLensGPU.blur` 的等待改为每 4 ms 看一次任务是否已取消并置位（等待本身是同步的，接不到取消回调）。取消后的输出从不读取（随后照旧抛出取消）。
  - 实测（release 诊断版，临时命令，未提交：原尺寸 3024×4032、六叶片、柔边与双边缘、半径上限 40，整帧约 0.46 s）：在开始后 63／128／203／317 ms 取消，分别 6.0／5.1／5.9／1.0 ms 后返回（原先要等到整帧画完）。
  - 不取消时输出不变：`--offscreen-photo-gpu-check --lightweight --gpu-only --only lens-`（Alicia、iPhone 人像）各档 36 次镜头的输出指纹与改前全部相同，原尺寸 GPU 时间 315–400 ms 不变；`--offscreen-camera-lens-check`（按 `Experiments/FixedCameraDepth` 生成的夹具）12 次虚化 GPU 对 CPU 无超过 2/255 的像素；`--self-check`、`--offscreen-photo-present-check`、`--offscreen-fixed-photo-object-edit-check` 通过，发行版编译通过。均衡档的可分离扩散只有约 3 ms，未加标志。
- 均衡、流畅档照片拖动只有约 48 帧（BX-30，2026-12-04 下午；release 诊断版，120 Hz 内建屏，iPhone 14 Pro 人像）：
  - 排查：三档拖动帧尺寸与管线相同（都按流畅档 960 边长），把档位倒序跑，标准档排最后仍是 119 帧、均衡与流畅仍约 58 帧，与顺序无关。主线程取样：约一半时间在 SwiftUI 事务里重排整窗：照片面板每出一帧都重跑整个面板的 body，均衡与流畅档工具栏上「更新预览／生成完整画面」的分体按钮（SwiftUI `Menu` 带 `primaryAction`，AppKit 里是 `NSSegmentedControl`）每次都被重建并要求更新约束；三个面板的 `NSHostingController` 又会发布自身尺寸，于是根视图每帧向分栏控制器要 Auto Layout 特征，走遍整个分栏子树。
  - 改动：分体按钮单独成视图，按显示内容（模型、写实、档位）比较，内容不变时 SwiftUI 不再重建它（操作闭包只指向长期存在的模型和视图状态）；三个面板的宿主不再发布尺寸（`sizingOptions = []`，宽度与最小宽度本来由分栏项给定），`WorkspacePanels` 直接按窗口给的尺寸回答 `sizeThatFits`（窗口最小尺寸仍由根视图的 850×560 决定）。
  - 结果（同一照片拖动，前台，无用户输入）：照片每秒新帧 均衡 48.1 → 116.9、流畅 49.0 → 112.5，标准 110.6（改前上午一次为 84.5，倒序跑时 118.9，标准档本来不受此影响）；姿态到显示延迟中位 11.6–11.7 ms（p95 12.0–16.1 ms，原均衡、流畅 30.5–31.7 ms）；显示链接 113–118 FPS（原均衡、流畅约 56）；主线程每次刷新 p95 7.3–7.5 ms（原 26 ms）；旧帧回退 0。只改面板宿主尺寸时均衡、流畅为 65–68 帧，两处合起来才到 110 以上。
  - 真实气球按压也受益：Round P 出图 85.1 → 100.6 FPS、显示链接 74.7 → 82.6；Heart Normal #2 91.2 → 101.5、58.3 → 81.7；主线程每次刷新 p95 12.6 → 11.5 ms、10.3 → 9.0 ms；空闲、拖动、环绕、接触仍约 120。剩余主要是 RealityKit 在主线程等帧节拍与按压步进。
  - 验证：`--offscreen-check`、`--offscreen-layout-check`（侧栏宽度 224/331 不变，命名布局与窄窗通过）、`--offscreen-workspace-navigation-check`（iPhone 人像）、`--onscreen-ui-check` 9 项全部通过（第一次运行时用户正在操作 Mac，灯光弹出框、深度画布取点和蒙版笔画 3 项受干扰失败，空闲时重跑全过），发行版编译通过。
- 按压时膜网格不再经 SwiftUI 更新（BX-30，2026-12-04；release 诊断版，120 Hz 内建屏）：
  - 原因：视口 body 读取全部膜表面，按压每一步都让 SwiftUI 重算视口 body，并对每个物体走一遍 `updateNSView` → `WorkspaceARView.update`。选中物体的编辑标记也经膜表面读取作画层。
  - 改动：`SceneState` 的膜表面改存不受观察的存储，另设每次变化都加一的 `membraneSurfaceRevision`；作画层单独成为受观察的小表，只在层变化时更新。视口不再在 body 里读膜表面，`WorkspaceARView` 像物体姿态一样直接观察这个计数，按主线程每轮合并一次，只给已有实体换膜网格并更新标记。`update` 仍在新增物体、开关试验膜和压垫细化就绪时处理同一段膜代码（共用一个函数）。照片预览、检查面板和其他读取者照旧观察膜表面。
  - 结果（`--onscreen-frame-rate <目录> round.usdz heart.usdz`，无用户输入）：Round P 按压出图 100.6 → 118.8 FPS、显示链接 82.6 → 102.2、主线程每次刷新 p95 11.5 → 8.3 ms；Heart Normal #2 101.5 → 119.4、81.7 → 108.2、9.0 → 3.7 ms。5 s 内看到新膜形状的刷新 248 与 255 次（约每秒 50 次，早前记录约 35 次）。空闲、拖动、环绕、接触仍约 120。
  - 视口确实跟着按压换膜：离屏的膜检查经 `update` 直接给视口膜面，测不到新的观察路径，`--onscreen-frame-rate` 的按压场景因此加了一项：接触后每 30 次刷新，在排在待应用膜面之后的主线程任务里比较视口正显示的膜面与场景当前膜面，至少一半一致才通过（结果写作 `viewportShowsCurrentMembrane`）。实测 Round P 12/12、Heart Normal #2 16/16（另一检查同时在后台跑，帧率不作数）。
  - 验证：`--offscreen-balloon-surface-check`（torus 压具，Round P 与 Heart）、`--offscreen-balloon-surface-frame-check`（Round P，185 帧与单步一致）、`--offscreen-free-balloon-check`（Round P）、`--offscreen-check`、`--offscreen-layout-check`、`--self-check` 通过，发行版编译通过。
- 预览帧交给面板前的转换（BX-30，2026-12-04）：720×960 拖动帧在渲染后还要约 1.5 ms 才交给面板。微基准拆开：为面板新建并填充共享 Metal 缓冲约 0.46 ms；测量余量（headroom）采样 172k 个半精度像素，用通用 `SIMD4<Float>(SIMD4<Float16>)` 转换约 1.3 ms，按分量转换 0.23 ms（`LinearPhotoImage` 下标早已这样做）。改为按分量转换，结果逐位相同（半精度到单精度无舍入）。`--offscreen-photo-present-check`（iPhone 人像）46 帧中位 1.5 → 0.9 ms，所有 PNG 逐字节相同、余量值相同。复用面板缓冲可再省约 0.3 ms，但要等 GPU 用完才能回收，未做。反方向（单精度到半精度）两种写法同速，未改。
- PNG 编码并行（BX-37 物体导出与保存 PNG，2026-12-04）：保存 PNG 与物体 PNG 由 ImageIO 编码，再按用户记住的压缩档重新压缩数据块。ImageIO 的自适应逐行滤波约占它编码的四分之三（3024×4032 16 位物体层约 1.0 s），而且单线程。
  - 改动：交给 ImageIO 时注明不滤波（`kCGImagePropertyPNGCompressionFilter` = `IMAGEIO_PNG_FILTER_NONE`），ImageIO 只做快速压缩，所有其他数据块（ICC、cICP、EXIF、XMP 等）仍由它写。重压缩时分批（每批约 32 MB 行数据，大图不会整幅解压在内存里）解压并还原各行，再按 libpng 的启发式逐行选滤波（有符号字节绝对值和最小者），按约 512 KB 一段在所有核心上压缩，同 PSD 的做法以同步刷新衔接、合并 Adler-32；分段只取决于图像尺寸，同样的像素总得到同样的字节。隔行图像保留原滤波，单段压缩。PSD 与 PNG 共用同一个分段压缩函数。
  - 结果（独立测试程序直接编译应用的 `PhotoPNGCompression.swift` 与改前版本，iPhone 人像做成的 3024×4032 16 位 Display P3 物体层）：快速 1132 → 310 ms，均衡 1366 → 339 ms，最小文件 2888 → 525 ms；文件大 0.3–0.6%；三档解码像素与改前逐值相同，非图像数据块逐字节相同，两次编码逐字节相同；已带自适应滤波的输入重压缩后像素不变。HDR PNG（iOS 18 HDR 样张转成 5712×4284 BT.2100 PQ）保留 cICP，像素与 ImageIO 原样输出相同。
  - 验证：`--offscreen-object-png-check`（6 个 PNG 解码像素与改前构建逐值相同，同名保护占位文件不变）、`--offscreen-photo-export-check`（深度夹具）、`--offscreen-photo-exif-check first|off|on`（iPhone 人像）、`--offscreen-photo-occlusion-mask-check`（iPhone 人像，PSD 走共用压缩函数）通过，发行版编译通过。
- 写实遮挡蒙版重复描边外壳（BX-41 复查遗留，2026-12-04）：写实帧先给带描边的 MToon 物体加一份外壳再光追；同一组物体（已含外壳）再交给遮挡蒙版（GPU 光栅或 CPU 投影）时，又给原物体各加一份外壳。外壳只由同一个函数生成，现在列表里已有外壳就原样返回，蒙版与光追用的物体一致。只影响「写实 + 带描边的 VRM + 深度照片遮挡」，`--offscreen-photo-gpu-check` 没有这一组合；按代码路径确认。复跑 Alicia 写实（三档 p99 0、超过 2/255 的像素 0）与轻量 Alicia 在 iPhone 人像中（无镜头与圆形光圈，p99 0，超过 2/255 不到 0.003%），与此前相同。同时修了上面「未改」里的纹理缓存一项。
- 照片面板 `nextDrawable()` 是否会卡主线程（同一复查的疑问，2026-12-04，未改）：三个 drawable 都在用时它最多阻塞 1 s。实测等待 0.03 ms；面板只在窗口报告可见时呈现，熄屏、锁屏或窗口被完全遮住时不呈现，每次显示刷新最多呈现一次。按「已交出未上屏」计数来跳过需要在上屏回调不来时另行恢复，引入的风险大于它要防的情况，不改。
- 全量离屏回归（2026-12-04 傍晚，`fecdf6e` 的 release 诊断版冻结副本，Sonnet 子 agent 逐条执行，约 3.5 min）：43 条离屏命令全部通过，包括 `--offscreen-carrier-regression-check`（Donut、4 mm 杆、Round Normal、WidePad）、两条气球导入检查（由 `Scripts/make_balloon_receipt.py` 生成收据）、项目检查点保存与重开、VRM 弹簧与碰撞体、写实与轻量 GPU 对照。首轮两项失败都不是代码问题：`--offscreen-photo-hdr-read` 单独跑时要求高光，公开 iPhone 人像没有（改用 iOS 18 HDR 样张生成的深度 HEIC 通过，峰值 2.65，sRGB 外像素 51，门槛 50，余量与上次相同）；检查点重开须用保存时的输出目录（照 `Docs/Scene-Document.md` 重跑通过）。VRM 夹具脚本互相导入，`python3 -I` 下须把 `Experiments/VRMProbe` 加入路径再运行。
- 空闲时的 CPU（BX-31 曾怀疑过热降频，2026-12-04）：工作区打开、无输入时整个进程约 0.2 核，主线程每次刷新约 0.9 ms；取样中主线程 3 s 里 75% 阻塞在 RealityKit `ARView` 渲染回调的 `RenderThread::waitForFramePacing`（等节拍，不占 CPU），物理时钟在全部物体固定且无按压时不步进。RealityKit 在 macOS 上每次刷新都渲染，没有公开接口按需降帧，应用侧无可省之处。
- 照片画布键盘取点（待决 6 的前台项，2026-12-04）：`--onscreen-ui-check` 新增第 10 项。导入后照片尚未选深度参考点时，单击照片中心选点并让照片取得键盘焦点；→ 显示取点光标，3 次 Shift+→、5 次 ↓ 后 Return，参考点 (0.5495, 0.5059)；回中心单击复位，再在中心右 30、下 5 pt 单击，参考点相同（相距 0.00 pt），焦点始终在照片。局部接收面与地面投影选点用同一取点光标和同一取点函数；点按对焦单击不给照片焦点，仍靠方向键进入。10 项全部通过（运行时 Mac 空闲）。
- 未对齐深度上的镜头（BX-41 剩余的整帧 CPU 路径，2026-12-04）：iPhone 人像导入后、选参考点对齐之前，照片深度是相对值，与场景没有共同尺度；这时开镜头，镜头按每个像素最近的虚拟表面（含有覆盖的混合片段）对焦，其余按照片的相对深度。原先这要 CPU 投影出的物体表面，所以轻量预览整帧走 CPU，写实帧也为镜头在 CPU 上另投影一次物体。GPU 预览的合成核本来就逐像素算出这一深度（遮挡蒙版用的虚拟层深度，与 CPU `nearestVirtualDepth` 规则相同），现在按需读回交给镜头；写实帧用同一 GPU 光栅只取这份深度。镜头的输入从整个投影表面改为这一个深度数组，CPU 回退时由投影表面算出同一数组。
  - `--offscreen-photo-gpu-check` 新增 Alicia 0.51 站在未对齐 iPhone 人像里、六叶片相对对焦的场景，轻量与写实各一（写实只在非 `--lightweight` 时加入）。GPU 对 CPU：轻量各档 p99 0，均衡、标准最大 7/255、超过 2/255 的像素 0.005%，流畅档最大 186／超过 8/255 0.0027%（与第三阶段已记录的光栅边缘差异相同），原尺寸与导出最大 1/255；写实三档 p99 0，均衡、标准最大 5/255。
  - 耗时（M1 Pro，release 诊断版，CPU→GPU）：轻量拖动帧 420 → 4.7 ms，均衡 1.3 s → 41 ms，原尺寸 89 s → 0.78 s，导出 88.6 s → 0.82 s；写实帧里镜头所需的深度 720×960 约 425 → 4 ms，原尺寸 30–68 ms，写实均衡 2.0 s → 110 ms、标准 3.2 s → 180 ms。
  - `--offscreen-camera-lens-check`（深度夹具，含未对齐相对深度）通过，12 次虚化 GPU 对 CPU 最大差 1/255。
- 灯光列表 ⌫ 照 Finder（待决 11，用户 2026-12-04 傍晚决定）：弹出框里没有行取得键盘焦点（未开全键盘控制时点按只选中、不给焦点）且没有文字正在编辑时，⌫ 或向前删除删掉所选的添加灯，同减号按钮，选中行移到原位置的下一盏；选中主光或补光时不响应。实现为本地按键监视（与场景列表的 ⌫ 监视同法）。前台检查发现：点按灯光行不会让弹出框成为真正的键窗口，AppKit 把按键发给其下的工作区窗口，而弹出框显示时工作区窗口的第一响应者就是弹出框窗口，所以监视同时接受发往弹出框和其父窗口的按键，场景列表此时拿不到 ⌫；任一窗口的第一响应者是文字编辑器时放行；有行取得焦点（全键盘控制 Tab 到某行）时交给该行原有的 `onDeleteCommand`，删除该行的灯。场景物体始终不受影响。`--onscreen-ui-check` 的灯光两项改为要求点选的添加灯被删除、主光补光不变、场景物体不变，删除前先在场景列表点选物体（列表取得焦点）；10 项全部通过。同一轮 EDR 项：画面余量 2.62、drawable 最大 2.674，屏幕报告的当前余量仍是 1.00，观感仍待人眼确认（待决第 6 项）。
- BX-42 Round v11 解开态充放气，第一步物理内核（2026-12-04）：
  - 输入：交接包 zip（或解压目录）里四态 `*-midsurface.npz`，程序直接读 zip/npz，不另存派生件。四态都是「每环 256 点」的环格网，0–48 环是四态完全相同的卷边，膜从 48 环起；按口沿中心配准，交接说明里的布局横移因此自然去掉。P、Normal、MAX 是回转面（同环半径差 ≤0.9 mm），D 是压扁的。
  - 模型（工程判断，记 B 区性质）：P 以上为轴对称不可压 Gent 超弹膜＋等温理想气体，以 P 为无应力参考形（交接建议的跨族参考）；控制量是「气量」（1 个大气压下的升数），用能量极小求稳定平衡，过压力峰值也不跳。刚度沿子午线 10 个控制点、Gent 极限各一组，用 Normal、MAX 两个端点的子午线拟合（导入时约 1.5 s）；拟合后物理本身距批准形 Normal ≤10.3 mm、MAX ≤20.0 mm，显示时再按体积在 P→Normal→MAX 之间渐入一个修正，使四个端点与批准形一致（端点宽高误差 ≤0.1 mm）。P 以下膜松弛，形状按体积沿 P→D 的塌陷取形：D 的赤道恰是 P 的圆周等周长压成的椭圆（70×14 mm），面积差 0.6%，可作为等距塌陷的依据；这一段是几何近似，没有求重力下垂与自接触。
  - 气体：充气按设定流量；放开气嘴时按孔口流量（喉径 10.53 mm、流量系数 0.6、空气密度 1.2 都是假设）由表压推出，膜松弛（到 P）后不再自行排气，再往下按设定流量挤出。剪切模量 0.35 MPa × 参考壁厚 0.270589 mm 只决定压力大小，不影响形状，均为假设而非实测乳胶；压力曲线呈典型乳胶气球形态（峰约 5.7 kPa，在 0.2 L 附近，Normal 2.6 kPa，MAX 3.3 kPa）。未做材料历史（Mullins 软化、永久变形）、漏气、结、阻尼与膜的惯性；这些都留有接口位置，未声称已验证。
    - 与 BS 2D 对照（2026-12-06，只读）：大气压、等温、流量系数 0.6、未拉伸壁厚（0.271 mm）、Normal 气量（15.4 L）一致；喉径 BS 取 8 mm（推测），这里 10.53 mm 取自资产几何，证据更好，不改。剪切模量（这里 0.35 MPa，BS 的 Mooney–Rivlin 小应变等效约 0.40 MPa）与 Normal 表压（这里 Round 2.6 kPa，BS 4.07 kPa）两边都不是实测，未改，见待决 21。出流按大气密度 1.2 计，物理上应按腔内密度 1.2·(1 + p/atm)，现做法出流快了 √(1 + p/atm)：Round Normal 约 1.3%，Donut MAX（20.5 kPa）约 10%；低优先级，未改。
  - 网格：双壁按不可压变薄（`h = h₀/(λ₁λ₂)`），口沿端面封闭，Normal 网格 12.3 万顶点、24.6 万三角形，边全部成对，壁材料 2.97 cm³（交接参考 3.04 cm³）。
  - `--offscreen-round-open-check <交接包> <输出目录>`：四个端点的气量、体积、表压、高宽与批准形对照，一轮「2 L/s 充到 MAX → 放开 → 挤到 D」，逐步耗时（均 0.53 ms，最差 9.6 ms）与侧视图。结果：充到 MAX 19.7 s，放开后 10.6 s 回到 P、再 0.2 s 到 D；通过。
- BX-42 第二步，接入工作区（2026-12-04）：
  - 「添加对象」→「导入充放气气球（Round v11）…」接受交接包 zip 或解压目录，在后台读包、拟合（约 2 s），可撤回（「导入充放气气球」）。新物体类型 `roundOpen`，固定在口沿，不可解除固定；物体原点取 MAX 气球外框的中心，口沿在外框底面中心不动，外框（MAX 宽 × 高）供选取轮廓、聚焦和摆放使用。
  - 检查器：「目标气量」滑块在排空／松弛／正常／最大之间按气量对数均匀分布，四个端点按钮，「充放气速率」0.1–5 L/s，当前气量、内部容积、相对气压与状态只在读数子视图里随物理刷新。物理运行时气量每步朝目标走（充气按速率，放气按孔口流量，松弛后按速率挤出）；暂停或「参与物理」关闭时直接取目标。目标与速率是结构字段（可撤回），当前气量随姿态走（与位置同类，运行中的变化不进撤回）。
  - 视口用 `LowLevelMesh`，拓扑不变，每次气量变化只重写顶点和点选框；摄影与导出用同一网格。当时它没有刚体碰撞体：道具、人物、其他气球都穿过它，穿模检查也不计它（2026-12-05 起道具会与它接触，见下方「充放气气球参与接触」）。
  - 存档：`roundOpenBalloon` 记录交接包书签和四个 npz 的合并 SHA-256，以及气量、目标、速率；重开时重新拟合，指纹不符或找不到即列为「资源未找到」，可「重新关联…」（选 zip 或文件夹，核对指纹，气量与摆位不变）。旧版本读不到这一类型会拒绝整个文件，不会悄悄丢掉物体。
  - `--offscreen-round-open-check` 增加场景部分：放置 → 运行物理充气 2 s（气量正好多 2 s × 速率）→ 存为 JSON、在新工作区重开（气量、姿态、外框相同）→ 暂停时目标设为 D 立即生效 → 四个端点的网格都在外框内 → 隐藏窗口的工作区视口聚焦这只气球，按 D、P、正常、最大各渲染一张，红色像素数 P < 正常 < MAX。
  - 结果（release 诊断版，约 30 s）：通过。充气 2 s 由 15.847 L 到 17.847 L；项目 2732 字节，重开后一致；外框 399.6 × 617.9 mm，四个端点的网格高度在中心上下 −310.4 至 +309.0 mm（卷边比口沿低约 1.5 mm）；视口红色像素 D 36771、P 35655、正常 124360、MAX 226908（画面左上角入镜的默认心形气球各张相同）。目测四张：口朝下，形状由小到大连续，法线和明暗正常。
  - 前台帧率（`--onscreen-frame-rate <目录> --round-open <交接包>`，M1 Pro 120 Hz，真实工作区窗口，气球选中、检查器读数在刷新）：起初每次气量变化都在主线程重建 12.3 万顶点网格（离屏 5.8 ms），以 5 L/s 充气 82 FPS、放气 85 FPS，主线程每次刷新 12.8 ms、醒着 96%，同时拖别的物体会没有余量。改为后台建网格、只显示最新一份（建网期间到来的旧请求丢弃），并让运行步、检查器和后台建网各自从最近 4 个已解姿态里取用，不再互相覆盖重解：充气 106 FPS、放气 112 FPS，主线程每次刷新 5–6 ms，超过 16.7 ms 的帧 61／42 次、超过 33 ms 的 0 次；视口比气量晚 2 次刷新（约 17 ms）。从静止形重新求一个姿态约 120 ms，只在首次或跳跃时发生。同一构建的 `--offscreen-check`、`--offscreen-action-history-check`、`--offscreen-prop-rigid-interaction-check`、`--self-check` 均通过，运行充气时每帧一次。
- BX-42 求解器加固（2026-12-04，做 BX-43 三维膜时发现）：Round v11 拟合出的 MAX 紧挨着颈部「突然伸长」：沿充气方向，颈部在 39.549 L（MAX 为 39.545 L）一下伸长约 5 cm，顶部同升约 5 cm；伸长后放气，颈部保持伸长到更低气量（滞回）。原求解器（不检查正定、整步牛顿）在 37–39.5 L 会因出发点不同落到不同平衡：以 2 L/s、120 Hz 充到 MAX，颈部比拟合形长 47 mm，而显示修正是按拟合形算的，MAX 时便与批准形不符；5 L/s 时却正好落在拟合形。从 P 直接求（重开项目、撤回时）在 39.0、39.15 L 落到伸长分支，在 39.3、39.45 L 又落到另一个形。
  - 改动（`InflationMembrane`）：每步牛顿要求含气体项的整体 Hessian 正定，否则加阻尼，因此不再收敛到鞍点。负主元个数与 Sherman–Morrison 分母取自同一个不选主元的带状 LDLᵀ，原来的选主元 LU 去掉。每次迭代任一节点移动不超过形体尺寸的 2% 加 1 mm。从已知平衡出发时，先沿分支切线（d形/d气量 = atm/V·H⁻¹∂V）预测，再校正。
  - 结果：0.1–5 L/s、60/120 Hz、从 P 或 Normal 充到 MAX，全部落在拟合的 MAX。从 MAX 放到 Normal，颈部每帧变化 ≤1.4 mm，到 Normal 与直接求的姿态一致。从 P、从 Normal 直接求与逐帧充气在 36–39.45 L 之间一致（0.1 mm 内）。每帧最慢 1–6 ms（一次 19.5 ms），拟合 1.7 s。颈部伸长点高于 MAX，目标气量到不了，应用里不会出现。
- BX-43 第一步，三维膜求解器（2026-12-04）：`InflationShell` 是三角网格上的不可压 Gent 膜加等温气体，与 Round 轴对称模型同一套物理，可用于任意形状（Donut、Treble）。它用 Accelerate 稀疏 LDLᵀ 加秩一气体项求解，同样做正定检查、限步长和切线预测。
  - `--offscreen-shell-check <Round交接包> <目录>`：把拟合好的 Round 子午线绕轴转成 48 等分的三角网格（4609 节点、9168 三角形），沿子午线用同一刚度，与轴对称模型对照。（2026-12-05 起改为检查 Round 凹陷实际用的那份三维膜：按画出网格的列角隔四列取一列，64 段，6145 节点、12224 三角形，见第二步里「Round v11 凹陷」。）
    - 导数对中心差分：能量与体积 ≤1e-4，Hessian 6e-8。
    - 同一气量、同一起始形：0.2 L（压力峰）到 25 L，节点离轴对称子午线 0.06–0.29 mm；99% MAX 处 1.9 mm（已近颈部伸长点）。环不对称 0.00 mm，单次求解 0.2–0.6 s。
    - 各自从 P 充到 102% MAX：两个模型都在 MAX 附近颈部伸长一次（轴对称 39.549 L，三维 39.457 L，相差 0.23%），之后相差 0.38 mm。三维全程轴对称（最大环不对称 0.00 mm），70 步 24 s。
  - 调试所见：没有正定检查时，三维路径在 5–11 L 和 29–36 L 会把顶部歪向一边（环不对称 17–40 mm），能量只比对称形高 0.3–5 mJ（总能量约 15 kJ）。那是牛顿收敛到了鞍点或很浅的局部极小，不是物理；加检查后消失。
  - 下一步（已做，见下条）（BX-43 次序：Round → Donut → Treble）：Donut 的壁面与口沿分离、粗代理网格、按 Normal/MAX 拟合刚度、显示修正。
- BX-43 第二步，Donut D20 v5 解开态充放气（2026-12-04）：同 Round 的物理（三维 Gent 膜＋等温气体，`InflationShell`），不另写环形特例。工程取值记在 B 区 BB-D31。
  - 输入：交接包 `BalloonBox-Donut-D20-v5-OPEN-Physics-Supplement-20261204.zip` 里四态的双壁网格，程序直接读 zip。在卷边底面以上 1.75 mm 处切开：P 的卷边约在 1.65 mm 处卷完，MAX 从约 1.6 mm 起张开。切口以上分出外壁和内壁（封闭体积大的在先），以下是卷边。批准外壁体积 D 0.0125、P 0.0467、Normal 8.5609、MAX 19.2797 L。
  - 膜：P 的外壁粗化成 4159 节点、8288 三角形的代理网格，切口一圈 32 节点固定。刚度用 24 个中心的平滑对数场加 Gent 极限，在 Normal、MAX 的批准体积下求平衡，拟合到批准外壁。导数取平衡自身固定体积的 Hessian，每轮只解试探步。
  - 结果：12 轮收敛，Gent 极限 111。显示修正之前，物理本身距批准外壁：Normal 中位 4.0、90% 8.4、最大 14.8 mm；MAX 中位 12.6、90% 30.2、最大 47.1 mm。
    - 表压：0.6 L 附近峰值约 4.7 kPa，Normal 4.4 kPa，13.5 L 时 6.5 kPa，MAX 20.2 kPa。
    - 气量（1 个大气压下）：D 0.0122、P 0.0466、Normal 8.93、MAX 23.1 L。
    - 形态：环先鼓，颈部到 Normal 仍是细管（与批准形相同）；Normal 与 MAX 之间，颈部从环那头鼓起，到 MAX 成粗管。批准的 MAX 约等于 P 整体放大 7.45 倍，颈部也在内，所以颈部必须鼓开，压力因此高。
    - 弃用的方案：先前把 MAX 表压的软上限定在 10 kPa，拟合代价更低（4.3，现为 5.7），但它把颈部变软，0.6 L 时颈部就鼓成比环还大的梨形，不像真实气球。
  - 显示：代理网格 Loop 细分两次，每壁 66,367 顶点。
    - 修正：把拟合形非刚性配准到批准外壁。先在代理网格上做五轮，边刚度 100→1 逐轮放松，只信朝向一致的最近点；再在细分网格上做三轮（1→0.1）。配准结果在 P、Normal、MAX 之间按体积对数渐入。画出的外壁离批准外壁：Normal 99% 在 0.011 mm 内、最远 0.2 mm；MAX 99% 在 0.04 mm 内、最远 2.3 mm（在环孔最窄处）。四个端点的外形范围与批准形相差 ≤0.1 mm（Normal ±160.2 ±68.8 × 355.3 mm，MAX ±208.5 ±88.6 × 563.4 mm）。
    - 改用配准之前，逐点取最近点的修正在 Normal 的颈环相接处撕出楔形缺口，0.6 L 时皱成一团。配准最后一轮的刚度若停在 3，MAX 的环孔最窄处只有约三条代理边，孔口张不到批准的大小，在孔内留下一道约 19 mm 的褶；放松到 1 和 0.1 后消失。
    - 壁：外壁按面积伸长变薄，壁厚取 P 两壁间距的中位数，内壁由外壁内移而成。
    - 卷边：取 P 的原样，粗化到 0.3 mm，用拉链带接到内外壁；带上每个三角形按它与壁或卷边共用的边定向，网格的边全部成对。
    - 规模：13.7 万顶点、27.5 万三角形，每个姿态 5–11 ms。
  - P 以下：膜松弛，显示形逐点由 P 过渡到 D 的外壁，塌陷比例按体积表取，D 处 0.0122 L。气体进出同 Round，口内半径 5.26 mm。
  - 导入与缓存：同 Round，用「导入充放气气球（Round v11、Donut）…」导入。
    - 首次导入在后台拟合约 3–4 分钟，工具栏显示阶段与轮数，可取消。结果按交接包指纹存到 `~/Library/Caches/<应用标识>/ShellOpen/`，再次导入约 0.6 s，重开项目同样读缓存。
    - 缓存文件按不可信数据解码，逐项核对长度，尾部不得有多余字节；格式或推导改变时换编号，旧文件作废。`BBOX_SHELL_CACHE=off` 可关闭缓存。
    - 存档类型字符串仍为 `roundOpenBalloon`，旧文件不受影响。选入 Treble 包时提示暂不支持（进气口尚未标定）。
  - `--offscreen-shell-open-check <Donut交接包> <目录>`（release 诊断版，由 Sonnet 子代理按 Round 的检查编写），结果通过：
    - 载入：缓存为空时首次 214 s，第二次 0.76 s；缓存编码后再解码，快照与 Normal 网格逐位相同（21 MB）。
    - 端点：四个端点的范围与批准外壁相差 ≤0.1 mm。
    - 一轮充放气：2 L/s 充到 MAX 用 11.6 s，放开后 4.2 s 到松弛，再 0.2 s 挤到 D。
    - 网格：Normal 网格的边全部成对；先前拉链带有 151 条边同向重复，按共用边定向后修好。
    - 场景：放置、充气 2 s、存档重开、暂停时设目标都正确。
    - 视口：红色像素 D 26769、P 25172、Normal 142386、MAX 259173。
  - 同一构建的 `--offscreen-round-open-check`、`--offscreen-action-history-check`、`--offscreen-check` 通过；正式版构建通过。
  - 未做：Treble。也没有做 Round 已有的前台帧率实测，以及材料历史、漏气、自接触与重力下垂。
- BX-43 第三步，Treble 与共用改进（2026-12-04 晚至夜）：
  - Treble 进气口标注（交接包要求「从各原双膜识别口缘、回折和向内颈，补真实进气口标注并单独保存」）：
    - 四态的卷边都与 Round 标准卷边相同，最低处是一圈平的底环（6144 个顶点，半径 6.63 mm），取它的中心作进气口，口轴为 +z。
    - 原坐标（mm）：D (−16.56, −0.06, 7.11)，P (0, 0, −0.79)，N (−71.64, 0, −0.79)，MAX (0, 0, −0.79)。N 与交接包 N 文件里的 `mouth_origin_m` 一致；D、P、MAX 原件没有记录。
    - 程序读包时按此把每态的进气口移到原点，标注只存在这里和代码里，不改原件。Donut 用同一规则，结果与原先相同。
    - 在卷边底面以上 1.75 mm 处切开，四态都恰好分成外壁和内壁。批准外壁体积：D 0.0099、P 0.0609、N 8.8522、MAX 24.3113 L。
  - 共用的拟合改动（Donut、Treble 都用）：
    - 刚度初值按拉普拉斯定律设定：一处膜在多大压力下鼓起，取决于刚度与半径之比。细管（颈、Treble 的上环）比主体难鼓得多，而一处还没鼓起时，形状对它的刚度几乎没有导数，拟合看不到它。所以初值让刚度与 P 上该处的内切球半径成正比（相对中位数，限制在 1/5 到 5 倍），各处在差不多的压力下鼓起，拟合再从这里加硬或放软。
    - Gent 极限的初值按 MAX 与 P 的体积比取：两族的 MAX 都接近 P 的整体放大，等比伸长 λ = (V_MAX/V_P)^(1/3)，极限 J = 2λ² + λ⁻⁴ − 3（Donut 约 108，Treble 约 105）。
  - 共用的显示改动：配准改为双向。原来只有每个显示顶点找批准面上最近的点；现在批准面上的采样点也各自拉住离它最近的顶点，于是没有顶点自己找到的那部分批准形，也能把膜拉过去。
  - Donut 用以上改动重新推导：6 轮收敛，Gent 极限 109，N 表压 3.6 kPa，MAX 约 20.6 kPa；画出的外壁离批准外壁 Normal 最远 0.06 mm，MAX 最远 2.3 mm。
    - 诊断版 `--offscreen-shell-open-check` 从空缓存重跑通过：首次载入 92 s（原 214 s），第二次 0.6 s；缓存往返快照与网格逐位相同；四个端点外廓与批准外壁相差不超过 0.1 mm；Normal 网格无未配对边；充放气循环与视口截图正常。
  - Treble 的物理：
    - 不加先验时（Gent 极限从 185 拟合到 208），上环始终不鼓，颈部到 N 已鼓成泡。
    - 加拉普拉斯先验后，上环随主体一起鼓起并保留孔，颈部到 N 仍是细管、MAX 时才鼓开，与批准形的次序一致。表压：0.7 L 时约 4.4 kPa，N 3.6 kPa，MAX 6.2 kPa。
    - 拟合距批准外壁：24 个中心时 N 中位 5.8、最远 29 mm；48 个中心时 5.3、最远 21.6 mm。
    - 推导约 2–5 分钟（每态 1–2 百万三角形）。
  - Treble 的显示，第一版（未提交）：MAX 与批准形一致，N 不行——上环在外沿撕成「C」形，主体压在下部球上的内折处长出鳍状尖片，0.7 L 左右也皱。
  - 原因：物理在 N 附近有两个分支。
    - 从 P 充到 N，一直是「柠檬」形：主体不扭，上环的眼被挤成一条缝；到 9.3 L 才突跳成批准的扭转形。
    - 拟合自己的 N 平衡在扭转分支上（距批准外壁中位 5.8 mm），但这个分支只在 N 的气量附近存在：从它往下减一步气，就跳回柠檬形。
    - 所以原来是在把柠檬形配准成批准 N，修正动辄 100 mm，撕裂和尖片都由此而来。
  - 改法：
    - 充气表：P 到 N 照旧从 P 充；在 N 的气量处再放一个拟合的 N 状态，从它充到 MAX。原来在 9.3 L 的突跳因此正落在 N 上。
    - 粗配准改为以 P 为参照的局部仿射非刚性配准，做法取自 Amberg、Romdhani、Vetter（2007）的 optimal-step NICP：
      - 每个节点带一个仿射映射，把 P 上该处附近的形状映到当前形，初值取起始形相对 P 的形变梯度。
      - 刚度只约束相邻节点映射之差，逐轮放松（1、0.5、0.25）。均匀伸长、转动和长大都不受罚，所以物理挤闭的眼能重新张开，不会撕。
      - 细配准仍是原来的双向配准。
    - 起始形：N 的配准可以从多个物理状态起步，即 N 的两个状态，以及体积在 N 的 3 倍以内的较大状态（隔一取一，按体积立方根绕进气口缩到 N 的大小）。同一节点在各状态是同一材料点，所以都是合法起点。几个起点并行配准，取两向距离（节点到批准面、批准面到膜）最小的一个。Treble 选中约 11 L 的状态，那时眼已张开。
    - 原型（代理网格配准后细分并细配准）：N 节点到批准外壁最远 0.14 mm，批准外壁到膜最远 0.26 mm，无翻面三角形；MAX 为 0.64、0.88 mm。上环成完整的圆环，眼张开，内折干净。
  - 中间态：
    - N 到 MAX：画物理形加修正（N、MAX 两端各一份，按尺寸即体积立方根渐入，世界坐标）。这一段物理在批准的分支上，颈部过了 N 才鼓起，画面连续、干净。
    - P 到 N：先试了同样画物理形加修正。Treble 在 1–3 L 画出一个圆胖的柠檬形，上环附近起皱，再扭回批准 N；而且画出的体积是物理体积的近两倍（1.19 L 气画成 2.2 L，2.7 L 画成 5.4 L），两种形状叠在一起。
    - Donut 在 0.3–2.6 L 也显出物理的不均匀：环凹凸、孔偏在一边。
    - 所以 P 到 N 改为逐点从画出的 P 直线移到画出的 N，按尺寸推进：Treble 画出的体积与物理体积相差 ≤2%，Donut ≤0.1%，形状一路干净，Treble 保持卷曲、下部球和张开的眼。这一段的气量、体积和表压仍由物理决定，只是不画物理的形状。
    - 修正原来按局部法向和切向分解、按体积对数渐入，现在改为世界坐标、按尺寸渐入：大修正按对数渐入，会在气球还小时提早出现。
    - 壁厚改为按画出的表面相对 P 的面积变薄（原来按物理节点）。
  - 应用：导入菜单改为「导入充放气气球（Round v11、Donut、Treble）…」，载入 Treble 不再拒绝；离屏检查按族名出报告，并加了「Normal 接缝」一项：N 的气量下方与正好在 N 时，画出的表面最多相差多少。
  - 验证（诊断版 `--offscreen-shell-open-check`，空缓存）：
    - Treble：首次载入 147 s，第二次 0.37 s；缓存往返逐位一致；四个端点与批准外壁差 ≤0.1 mm；N 表压 3.2 kPa，MAX 5.6 kPa；Normal 接缝 0.003 mm；2 L/s 充到 MAX 12.8 s，放开 6.0 s 到松弛；Normal 网格 138368 个顶点，闭合；场景存档重开、视口截图正常。通过。
    - Donut：首次载入 101 s；端点差 ≤0.1 mm；N 3.8 kPa，MAX 20.5 kPa；接缝 0.002 mm；放开 4.5 s 到松弛。通过。
    - 两次从空缓存拟合，Gent 极限与迭代数略有不同（Treble 130.5／20 轮与 131.8／19 轮，Donut 109.0／6 与 109.4／8），应是并行求和次序造成的；缓存后结果固定，端点不受影响。
    - 离屏渲染十一个气量（P 到 N 按尺寸四等分，N 两侧，N 到 MAX 三等分）：P 到 N 两族都平滑长大；N 到 MAX 颈部逐渐鼓起。Donut 在 N 往上三分之一处颈部有细碎的明暗斑，Treble 下部球在 N 往上三分之二处有浅波纹。以上结果已提交（`bc8da13`）。
  - N 到 MAX 颈部的碎斑（2026-12-04 夜）：
    - 原因：细配准让批准面上的每个采样点拉住离它最近的顶点，顶点因此沿批准面零散错开（Donut N 修正的顶点尺度切向起伏中位 0.17 mm，法向只有 0.01 mm）。在端点上看不出，但修正加到另一个姿态上（N 的修正加到颈部已鼓粗的 N 往上三分之一）时，切向错开变成法向的皱。按物理逐点进度在 N、MAX 两个画出形之间插值也一样皱，所以问题在两端画出形本身的对应关系，不在加法。
    - 改法：细配准之后，每个顶点沿批准面滑动，让它相对该端点物理形的位移与邻点一致。每步把位移向邻点平均值移一半，只取切平面内的分量；每 20 步投回批准面（最近点朝向不一致时退回原处），共 120 步。每个顶点离细配准的结果不超过 1.5 mm，投影后新出现的翻折（见下条）退回。端点仍在批准面上，接缝不变。
    - 效果（离屏，N 往上三分之一）：Donut 法向粗糙度最大值 0.28→0.13 mm，近看颈部由碎皱变平滑。Donut 的 P、N、N 往上三分之一、三分之二、MAX 五个画出形都没有翻折，也没有超过 30° 的折角。首次载入 Treble 约多 10–20 s。
  - Treble 配准的褶（2026-12-05 凌晨）：
    - 现象：代理网格固定以后，Treble 的细配准在眼和内折处把表面折出相邻两三角形朝向相反的「翻折对」：N 粗配准后 15–30 对，细配准后 55–81 对；MAX 0–13 对变成 73–87 对。画出的 N 在眼边有黑点，N 往上三分之一、三分之二眼沿有缺口。
    - 试过但撤回：松弛时只防单个三角形翻面，折痕处反而由 55 对增到 186 对；松弛后另加一遍展开修复，MAX 由 82 对增到 105 对；N 多加一个由 MAX 的配准缩小而成的起点，它的两向距离 19.7 mm，远不如原来最好的 6.2 mm，没被选中。
    - 改法：每一步都不许新增翻折。①细配准每轮解完后，原本朝向一致、解后变成相反的相邻三角形对，把它们的顶点退回本轮之前，循环到没有新翻折为止。②松弛每轮投影后同样处理。③粗配准挑起点时，每个翻折对在两向距离上加罚 0.05 mm。
    - 效果：Treble 画出的 N 翻折对 196→7，MAX 94→2；N 往上三分之一 133→80，三分之二 139→130。Donut 各态仍为 0。
    - 剩下：N 与 MAX 之间仍有翻折，全部集中在上环的眼洞内壁（洞内一圈，外面只在眼沿看到细裂纹）。这一带物理把眼挤小，批准形的眼张开，修正最大，世界坐标的修正加到中间态的物理形上就会错开。在离屏原型里比较了另外三种画法（N+33%／N+67% 的翻折对；现行为 80／130）：
      - 两个画出端点之间按体积直线过渡：45／3；
      - 按各点的物理进度在两端之间插值：36／52；
      - 修正随物理表面的局部转动旋转：186／100。
      三种都不能在整段消掉翻折。
    - 改法（推导号 9）：推导时把 N 与 MAX 之间表上的每个物理状态按现行画法画一遍，凡相邻三角形折过 60° 的角点都记下，再向外扩六圈，权重由 1 逐圈减到 1/7。运行时在这一片里对混合后的修正做 40 步邻点平均（每步走一半，乘以权重和强度 min(1, 8w(1−w))，w 为 N 到 MAX 的尺寸进度）。强度在 N 与 MAX 处为 0，所以两端仍在批准面上；物理形本身不动，只平滑修正。Treble 这一片约 4700 个顶点（共 6.6 万），全在上环的眼一带；Donut 没有。
    - 效果：离屏原型里 N 到 MAX 二十等分，翻折对由 56–142 降到 1–21，折过 60° 的相邻对由约 300 降到 6–42。用应用本身的代码（推导号 9 的缓存）把 N 到 MAX 四十等分：中间态翻折对 0–21，Donut 全程 0；N 往上三分之一、三分之二的眼保持张开，眼沿的缺口和细裂纹消失。画一帧外表面 Treble 中位 2.2 ms（最多 3.6 ms），Donut 0.8 ms。
    - 仍有：MAX 的眼沿有一道短折痕（这次推导 15 对，推导号 8 那次 2 对），N 有 7–10 对；数目随拟合末位的差别（见下「推导可重复」）而变。批准外壁本身在这些地方就有折痕：Treble 批准的 Normal 外壁（94 万三角形）自带 14 个翻折对、51 个折过 60° 的相邻对，MAX（81 万）没有翻折，但眼沿一带有 18 个折过 60° 的相邻对，P 都没有。画出的网格约 6.6 万顶点，比批准外壁粗，照这样的折痕取形就会出几个翻折对，不再追。
  - 推导可重复：
    - 同一交接包在两个进程里推导，代理网格的三角形和位置不同（同一序号最远差 100 mm），Gent 极限也略不同。Sonnet 子代理查出原因：代理网格翻边按字典的键序走，而 Swift 的散列每个进程不同；另有几处按集合顺序求和，只差末位。改为按三角形顺序遍历边和开口、按序号排序邻点后，代理网格两次逐位相同。
    - 拟合仍有末位差别：两次推导的第一步代价在第 4–5 位不同，Donut 最终 Gent 极限 109.744 与 109.736。限 vecLib 单线程（`VECLIB_MAXIMUM_THREADS=1`）后两次逐位相同，所以来自 Accelerate 多线程稀疏分解的求和次序。这个设置作用于整个进程，会拖慢实时膜求解，所以不在应用里设；缓存保证同一台机器上结果固定。
  - 拟合的停止条件：
    - Treble 在新代理网格上首次载入用了 632 s。拟合第 27 轮（约 2 分钟）已基本收敛，之后三轮的试探步都没降代价，退回从 P 重新充气，分别用了 625、64、65 s，代价只降 0.03%。
    - 原来相对改进低于 0.01% 才停；改为连续两轮各低于 0.1% 就停。按这次的记录会停在第 26 轮，代价比跑满高 0.09%。
  - 缓存推导号改为 9。
  - 验证（诊断版 `--offscreen-shell-open-check`，空缓存，同时有两个子代理在编译）：
    - 推导号 8（`4a203d8`）：Treble 首次载入 187 s（无负载时 161 s），第二次 0.39 s；Gent 极限 145.3，27 轮；N 2940 Pa，MAX 4327 Pa。Donut 首次 124 s（无负载时 93 s），Gent 极限 109.7，7 轮；N 3896 Pa，MAX 20375 Pa。均通过。
    - 推导号 9（加眼一带的平滑）：Treble 首次载入 224 s，第二次 0.50 s；Gent 极限 145.5，29 轮；四个端点差 ≤0.1 mm；N 2930 Pa，MAX 4300 Pa；Normal 接缝 0.002 mm；放开 6.3 s 到松弛；Normal 网格闭合。Donut 首次 147 s，第二次 0.64 s；Gent 极限 109.7，7 轮；端点差 ≤0.1 mm；接缝 0.002 mm；放开 4.4 s 到松弛。均通过。首次载入比无负载时慢约一半，是因为同时在编译。
    - 旧缓存清理（`0106184`）：每次推导号变动，每份交接包会在「缓存」里留下一份不再读取的旧文件，约 20 MB。现在读到或写好当前推导号的文件后，删掉同一交接包更早推导号的文件；更晚的保留，留给可能还在用它的新版程序（并行开发的工作树也靠这一点不互相删）。
  - 前台帧率（2026-12-05，`--onscreen-frame-rate <目录> --round-open <交接包>` 直接接受 Donut、Treble 包，读缓存 0.5–0.7 s；M1 Pro 120 Hz，真实工作区窗口；同时有子代理在编译，负载 11–22）：
    - Treble 以 5 L/s 充到 MAX 98.5 FPS、放开 99.7 FPS；Donut 100.6、104.5 FPS。超过 33 ms 的帧都是 0；主线程每次刷新中位 2.6–7.0 ms；视口比气量晚约 2 次刷新。
    - 与 Round v11 在无负载时的 106／112 FPS、主线程 5–6 ms 同一水平，不另作优化。（后来查出主线程多出的几毫秒是检查器读数引起的表单重新布局，已改，三族都约 119 FPS，见下一条「接触」里的前台帧率。）
  - 未做：人眼验收（待决事项 13、14）。
- BX-42、BX-43 充放气气球参与接触，第一步（2026-12-05）：Round v11、Donut D20 v5、Treble 在当前气量下有一张刚性接触面，随充放气变化；道具碰到它被托住、推开或挡住。上面第二步「它没有刚体碰撞体」一句由此作废。工程取值记在 B 区 BB-D33。
  - 接触面：取画出网格的外壁，粗化后交给导入道具已在用的 `ImportedRigidContact`（三角形 BVH，球、盒、网格接触与严格穿模判断都现成）。
    - Donut、Treble 取膜的代理节点：细分每次都把起始节点留作前几个顶点，它们正好在画出的面上。8288、8351 个三角形。
    - Round 在卷边以上沿圈、沿子午线各隔四点取一点，加顶点，6208 个三角形。（Round 凹陷后改取凹陷用三维膜的节点：每个子午线节点一圈、沿圈隔四点，12224 个三角形，见第二步里「Round v11 凹陷」。）
    - 卷边和内壁不计：卷边只是固定口沿周围几毫米，内壁在外壁以内一个壁厚。
    - 由已建好的画出网格取接触面，每份 0.7–1.4 ms（Donut 首份 5.7 ms）；只在道具外框进入气球 MAX 外框外扩 2 cm 时才要。
  - 接入：刚体求解（`PropRigidDynamics`）把它当不动的网格，与固定道具同样逆质量为 0；暂停穿模高亮与「继续」拦截（BX-23）、摆放穿模（`refreshPlacementPenetrations`）都计入它。
  - 锁步：场景里有自由道具，或有固定道具进入上述范围时，下一份气量的接触面连同画出网格在后台建好才发布。等待期间的时间累积（上限 8 步），平均速率不变。于是运行中的接触、视口和暂停检查用的是同一面墙。没有道具时照旧每帧推进。
  - 固定道具挡住充放气：下一份气量的墙若新穿入固定道具（与开始推进时已有的穿入比），气量停住，检查器状态显示「被固定道具挡住」（悬停说明：移开道具、解除固定或把目标气量调回去即可继续）；移开、解除固定或改向后继续。借鉴游戏引擎里运动学物体的做法：它推开动态物体，扫掠被静态几何挡住时停下（kinematic body、move-and-slide）。
  - 接触容差：气球与道具之间取 0.1 µm（其他道具对按尺寸取，最多 20 µm）。按原容差，刚体求解留下约 20 µm 的重叠，暂停时的严格穿模检查会把托在上面的道具判为穿入。
  - 检查：`--offscreen-round-open-check` 与 `--offscreen-shell-open-check` 共用新的「接触」一节（release 诊断版，三族都通过）。三族都满足：暂停时方块插进 Normal 墙 2 cm 被高亮并拦住继续，抬到墙上 2 cm 不报；每帧逐一检查自由方块，没有一帧穿入墙；每项结束暂停复查都没有穿入；固定方块移开后气量继续。Donut 的 +x 侧在 Normal 往上 2 L 内向里收 11.5 mm，所以「旁推」取未来 2 L 外扩最快的一侧。

    | | Round v11 | Donut D20 v5 | Treble |
    |---|---|---|---|
    | 画出顶点离接触面，Normal 99%／最远 | 0.51／0.73 mm | 0.27／0.73 mm | 0.72／3.42 mm |
    | 同上，MAX | 0.67／0.84 mm | 0.57／1.44 mm | 0.88／5.81 mm |
    | 接触面所围体积／画出体积，Normal | 15.382／15.448 L | 8.535／8.561 L | 8.822／8.852 L |
    | 固定方块在 Normal 顶上 20 mm，5 L/s 充气停在 | 17.889 L，墙离方块 0.14 mm | 9.712 L，0.28 mm | 11.466 L，0.38 mm |
    | 自由方块落在顶上 5 mm，1 s 后离顶 | −0.0001 mm | −0.0001 mm | −0.0001 mm |
    | 自由方块在旁 2 mm，2 L/s 充 1 s：墙外扩／方块被推开 | 5.61／3.61 mm | 29.55／27.40 mm | 67.93／65.93 mm |
    | 主线程每帧（有方块／无道具，均值，最慢） | 0.51／0.47 ms，0.61 ms | 0.07／0.03 ms，0.18 ms | 0.07／0.02 ms，0.12 ms |

    - Round 前一次运行主线程均值 0.90／0.83 ms、最慢 4.3 ms，差别来自机器负载。Round 每帧在主线程求一次轴对称平衡，本来就占 0.5–0.8 ms；接触本身约增加 0.05 ms。
    - 同一构建的 `--offscreen-check`、`--offscreen-action-history-check`、`--offscreen-prop-rigid-interaction-check` 通过。
  - 这一步不模拟的（检查器说明、README、教程已同步）：
    - 膜不因接触凹陷；被压时气压不升高；道具不改变气球的形状和体积。（三族都由下一条第二步改变，Round 见其中「Round v11 凹陷」。）
    - 气球不与人物、其他气球接触，仍不受重力下垂。
    - 卷边和内壁不参与接触。整个摆进腔内的道具不算穿模（外壁是不封闭的面），运行时按壁面接触推，未验证。
    - 运行中拖动导入道具时，移动箭头和旋转环的扫掠（`rigidMotionLimit`）只在导入气球处停下，拖动途中不会被充放气气球挡住。
    - 自由道具夹在墙与地面或固定道具之间时，两边都不动，充气仍会把它压进墙里；暂停时 BX-23 会高亮并拦住继续。
  - 前台帧率（2026-12-05，`--onscreen-frame-rate <目录> --round-open <交接包>` 加了第三段：气球旁放一个自由方块，再以 5 L/s 充到 MAX，走锁步；三段都选中气球，检查器读数照常更新。M1 Pro 120 Hz，同时有子代理编译和其他会话的探针，负载 10–140）：
    - 剖析（`sample` 附着前台进程）：选中气球充放气时，主线程约三分之一的时间花在检查器表单的重新布局上。当前气量、内部容积、相对气压每帧换字，SwiftUI 的 `LabeledContent` 文字一变，整张表单就重测尺寸。
    - 改法：照位置、旋转实时字段的现成做法，读数改为 AppKit 文字（`LiveReadoutText`）。它自己读当前气量，每次显示刷新至多换一次字、至多 60 次/秒，只重画这几行，不重算 SwiftUI 视图，也不重新布局。两者共用的刷新逻辑提出为 `LiveDisplayRefresh`。读数用等宽数字，按最宽的读数定理想宽度，长标签换行时读数仍在同一行；状态行「被固定道具挡住」的后续操作移到悬停说明。
    - 结果（渲染 FPS，主线程每次刷新 CPU 中位）：

    | | 充到 MAX | 放开 | 旁有自由方块，充到 MAX（锁步） |
    |---|---|---|---|
    | Round v11，改前 | 103.1，6.5 ms | 103.8，6.5 ms | 111.4，5.2 ms |
    | Round v11，改后 | 119.3，3.3 ms | 119.9，3.3 ms | 118.6，3.0 ms |
    | Treble，改后 | 119.6，2.6 ms | 119.6，2.6 ms | 119.3，2.6 ms |
    | Donut，改后 | 119.6，1.5 ms | 118.8，1.3 ms | 118.9，2.7 ms |

    - Treble、Donut 改前选中时也是 93–102 FPS、主线程 5.7–7.0 ms。锁步不拖慢帧率，视口比气量晚 1–2 次刷新（无道具时约 2 次）。四行读数合计每秒换字 125–165 次。
    - 测量结束时检查四行读数和位置、旋转字段都显示了值，并存一张窗口截图（截图里 3D 视图是空白）。
  - 未做：人眼看托住、推开、挡住的手感。
  - 凹陷的设计（当时的下一步；已实现，见下一条「第二步：凹陷」，Round 之后改用三维膜，也凹陷）：
    - 物理：把道具接触作为能量项加进 `InflationShell` 的牛顿／LDLᵀ 能量最小化，用罚函数或 IPC 式障碍函数（Li 等 2020），与等温气体一起求。膜被压处凹进，腔体积变小，气压随之升高。这是安全气囊仿真「控制体积加接触」的做法（LS-DYNA、Abaqus）。
    - 道具：膜对自由道具的反力（约为表压乘接触面积）作为柔性接触力交给刚体求解，取代现在的刚性投影。固定道具不再挡住充气，而是把膜压凹。
    - 显示：画出形等于不计接触的画出形，加上代理节点的接触位移按细分模板映射到画出顶点。必须分开算，因为 P 到 N 画的是直线过渡，不是物理形。
    - Round：改用三维膜（`--offscreen-shell-check` 中 Round 转成的三维膜与轴对称模型相差 0.3 mm 内），或者保持刚性。
    - 代价：约 4000 节点的单次求解要 0.2–0.6 s（`--offscreen-shell-check`），从上一平衡热启动也难到 120 Hz。求解放在主线程外，沿用这次的锁步发布，有接触时以较低频率更新；或只解接触区附近。
    - 要改 `InflationShell`、`ShellOpenInflation`、`ShellOpenDisplay`，这次约定不动这几个文件，留给主会话决定。
- BX-42、BX-43 充放气气球接触，第二步：凹陷（2026-12-05）：Donut D20 v5、Treble 的膜在道具压上处凹进，腔体变小、气压升高；固定道具不再挡住充气，自由道具的重量压出凹陷。Round v11 起初仍按第一步的刚性墙，之后改用三维膜，同样凹陷（见下「Round v11 凹陷」，B 区 BB-D38）。工程取值记在 B 区 BB-D36。
  - 物理（`ShellDent`）：道具接触作为一个能量项，与 Gent 膜、等温气体一起做牛顿／LDLᵀ 能量最小化。接触能是 IPC 的截断对数障碍（Li 等 2020）：激活距离 0.5 mm 外为零，靠近时无界增大，取膜点对道具面、道具角对膜三角形、边对边；每步先限位（节点至多 5 mm），再用加性 CCD（Li 等 2021）让任一对至多闭合五分之四，所以接受的一步永不穿过。这就是安全气囊仿真「控制体积加接触」的做法（LS-DYNA、Abaqus）。
  - 求解区：气嘴 0.1 m 内的颈部固定，其余节点全部求解，整面膜按自身刚度吸收凹进去的体积，气压升高不需要远场模型。Donut Normal 压 10 mm，腔体积只少 4.2 mL，别处略鼓出；表压升 52 Pa，正是等温气体 4.2 mL／8.56 L × 约 105 kPa。
  - 接触用画出的墙：P 到 N 画的是批准形的直线过渡，N 以上在物理上加修正，所以障碍对的是画出的节点，位移再按每个节点画出一环与物理一环之间的最优旋转转到物理（变形迁移，Sumner、Popović 2004）。插值来的表态不是严格平衡，其剩余力作常量载荷抵消：道具都在激活距离外时凹陷严格为零，已批准形状、拟合缓存和推导号都不变。
  - 显示和接触面：画出形 = 无接触画出形 + 代理节点位移经细分模板映射到画出顶点；被平滑留在盒、球内的细分顶点推到面外 0.01 mm。接触面直接取求得的节点。视口、刚体求解的接触墙、暂停和摆放穿模（BX-23）看同一面凹进的墙；求解在主线程外，沿用第一步的锁步：下一份「气量＋凹陷」解好才发布，道具移动时在同一气量下重解。
  - 固定道具被移动时，从上次凹陷时它的位置以强弹簧推到新位置（IPC 的移动边界条件）；墙已穿入时先沿平均法线退出再推入。自由道具以刚体质量的重量竖直下压并可下沉；未接触时下沉方向没有刚度，无主元 LDLᵀ 会停在零主元上，牛顿步里按「重量／激活距离」取刚度（修正牛顿）。膜从侧面多于从下方碰到它（立在地上靠着气球）时不压凹，交给刚体按第一步推开。
  - 适用范围：只靠颈部固定的气球压得太深会整只弯倒（Donut 顶部在 11.4 L、约 24 N 处越过极限点，反力随后下降，墙一路折穿自身、跑到地面以下），膜压扁到一定程度会折叠（Treble 的卷曲）。两者都要自身接触和地面接触，不模拟。所以凹进的墙移动超过道具伸入深度的 1.5 倍加 3 mm，或有不小于平均面积一半的三角形翻转超过 120° 时，求解判为失败，墙保持上一次，按第一步处理：充气停住，检查器显示「被固定道具挡住」，固定道具被拖进去则暂停时 BX-23 高亮。
  - 一并修正的问题：限位放在 CCD 之后，自由道具未接触时整步可达数米，CCD 会对整面膜逐对细分，求解卡住；暂停时改的气量没有丢弃还在解的旧请求，继续运行后气量被拉回去；五次 Donut 检查中有一次，翻倒的自由方块移走后，旁边的自由方块 1 s 内没被推开、气量不动；推断是凹陷要等还在解的求解（时限 2 s，失败重解再 2 s）结束才放开，未直接确认。现在道具都离开时凹陷立即放开，求解与重解共用 1 s 时限，之后 Donut 两次、Treble 一次都通过。
  - 检查：`--offscreen-shell-open-check` 的「接触」一节，固定方块那项换成凹陷各项（release 诊断版，Donut、Treble 通过）：

    | | Donut D20 v5 | Treble |
    |---|---|---|
    | 固定方块在 Normal 顶上逐 2 mm 压入（气量不变）：凹深，表压，腔体积 | 2／4／6／8／10 mm：2.16／4.14／6.14／8.14／10.14 mm，+8／+18／+28／+39／+52 Pa，−0.7／−1.4／−2.3／−3.2／−4.2 mL | 2／4／6 mm：2.92／5.33／7.74 mm，+2／+4／+6 Pa，−0.2／−0.3／−0.5 mL；8 mm 时卷曲会折叠，墙不再凹，充气停住，暂停高亮 |
    | 最深一步接触面／画出面离方块 | 0.095／0.001 mm | 0.204／0.001 mm |
    | 移开后 | 2 帧复原，画出顶点与无接触墙差 0.000000 mm | 同左 |
    | 固定方块在 Normal 顶上 20 mm，5 L/s 充向 MAX | 墙凹进；11.10–11.14 L 时伸入 37.0–38.2 mm、凹 48.5–51.3 mm、方块受约 22 N、比无接触 +249 Pa，再充会弯倒，停住；移开后继续 | 14.36–14.40 L 时伸入 18.2–18.7 mm、凹 27.9–28.6 mm、1.1 N、+11 Pa，再充卷曲折叠，停住；移开后继续 |
    | 自由方块（0.343 kg）落在顶上 | 凹 8.03 mm，膜的反力 3.365 N 等于重量，+39 Pa，−3.15 mL | 不凹（卷曲会折叠），按刚性墙托住，离顶 −0.0001 mm |
    | 自由方块在旁 2 mm，2 L/s 充 1 s | 推开 20.2–24.4 mm，无一帧穿入 | 推开 42.3 mm，无一帧穿入 |
    | 单次求解（含画出网格和接触面） | 压入 54–170 ms，充气中 140–410 ms，自由方块 70–200 ms | 压入 55–215 ms，充气中 100–370 ms |
    | 主线程每帧均值 | 0.03–0.25 ms | 0.03–0.11 ms |

    - 每格都无一帧穿入，暂停复查都无穿入。求解时间随机器负载变化（同一构建两次运行，Donut 压入 54 与 150 ms）。有接触变化时内容约 3–20 次/秒更新，未达 BX-34 的 30 次/秒（之后提速，见下「接触中的更新频率」）；主线程每帧均值仍在 0.3 ms 内（负载高时偶有 3–8 ms 的单帧），帧率不应受影响，未在前台测。没有道具时不走这条路，与之前相同。
    - 0.7 m 的方块是气球高度的两倍，平放在 Donut 十几厘米宽的顶上：刚性墙上它停在不稳定平衡，墙一变软就翻倒（膜的抗倾刚度约 0.15 N·m/rad，小于重力力矩 1.2 N·m/rad），2 s 内转过 16°–82°（随求解快慢）。膜的抗倾刚度是按接触斑大小的估算。所以检查只要求它先落进一个承住重量的凹陷，全程不穿入。
    - 截面图（`dent-section.png`）里 Donut 顶部被压成贴住方块的平面，不是尖坑；充向 MAX 停住时整只略向一侧偏，Treble 卷曲截面有小折角，在允许范围边缘。
    - 表中是多次运行的范围；最后一个构建 Donut 跑两次、Treble 一次都通过。`--offscreen-round-open-check`、`--offscreen-shell-check`、`--offscreen-prop-rigid-interaction-check`、`--offscreen-check` 在前一构建上通过，最后一个构建只改了道具离开时放开凹陷和求解时限，不走这几条命令的路径。
  - 不模拟：膜自身接触、膜与地面接触（所以折叠或弯倒处按刚性墙）；凹陷求解里自由道具只竖直下沉，无摩擦、不转动，翻倒由刚体步做；膜对自由道具的反力不直接交给刚体，刚体仍对凹进的墙做刚性接触；Round v11 当时仍刚性（已改，见下「Round v11 凹陷」）；不与人物、其他气球接触，不受重力下垂。
  - 前台帧率（合入后，`--onscreen-frame-rate <目录> --round-open <交接包>` 加第四段：放到 Normal，在顶上 2 mm 放固定方块，再以 5 L/s 充向 MAX；M1 Pro 120 Hz，负载 8–13）：三族都是渲染 119–120 FPS，没有超过 33 ms 的帧，主线程每次刷新中位 0.9 ms。Donut 5 s 内凹着充到 10.72 L（6 次发布，约每 0.8 s 一次），Treble 到 12.03 L（11 次）；Round 仍是刚性墙，方块一碰到就停住气量。前三段同时复测仍约 119 FPS。凹陷在求解期间画面照常，只是新的凹陷按求解速度出现，远低于 BX-34 的每秒 30 次内容更新。
    - 这一段的气量按求解跳着走，不要求视口每次刷新跟上，只要求气量动过或被挡住。前三段的视口跟随改为「每隔至少 30 次刷新、遇到气量变化就取样」，原先固定每 30 次取一次，锁步下会全部落空。
  - 接触中的更新频率（BX-34，2026-12-05；工程取值见 B 区 BB-D37）：
    - 测下来整面膜一次牛顿迭代约 6–7 ms（LDLᵀ 数值分解约 5.5 ms），慢在每次求解前的准备（每个新气量重建符号分解 40–130 ms）和起点离解太远，不在求解规模。所以仍解整面膜，不改成只解接触附近：评估过局部区加远场柔度，Donut 顶部让开（极限点）和 Treble 整只摆动都要整面膜才算得出，局部区会漏掉；整面求解本身给出准确的气压升高，不需要远场体积补偿。
    - 借用的做法：起点按 IPC，从上一个无穿入状态出发；气量变了或道具动了，先用预测起点——离上次道具 1 cm 内的墙留在原处、随道具平移，1 cm 外把凹陷带到新气量的无接触墙上，中间线性过渡（像时间步进求解器用上一步外推作初值）。颈部的固定节点留在分解里作单位行（有限元保留约束自由度的做法），求解区多留 1 cm 颈部，充大时颈部边界在这 1 cm 内移动就沿用同一符号分解（宽相加厚包围盒的做法）；数值分解复用上一次的存储（Accelerate `SparseRefactor`）。每个气量的无接触画出面和壁厚只算一次；显示凹陷的那一帧就请求下一次，求解线程不空等一帧；节点标架并行、单元计算不分配内存；接受一步后阻尼减半而不是除以十（压折附近每次被拒都多一次分解）。
    - 评估过、未采用：局部区（见上）；渐进发布（先发粗解再补）——整面求解已在 15–40 ms，而刚体接触、视口和暂停检查都要看同一面解好的墙，未收敛的墙可能已在道具里。Treble 眼部平滑改成并行未见变快，保留串行（每个新气量的画出面实测见下「画出面提速」：约 2.4 ms，不是 28 ms）。
    - 结果：`--offscreen-shell-open-check` 的「接触」一节新增拖动与充气两行，并把压入、拖动、充气显示的凹陷与同一气量、同一道具下从无接触墙起、容差 10⁻⁹ 的重解对照。下表是带计时的诊断版，同一台 M1 Pro，离屏帧循环约每帧 9–10 ms；「前」是 `8744228`：

      | | Donut 前 | Donut 后 | Treble 前 | Treble 后 |
      |---|---|---|---|---|
      | 固定方块从顶上 2 mm 以 10 mm/s 拖进（Donut 到 8 mm、Treble 到 6 mm，气量不变）：每秒显示的凹陷，每次耗时（其中求解），迭代中位 | 19.3 次/秒，34 ms（25 ms），3 次 | 36.3 次/秒，21 ms（15 ms），2 次 | 15.4 次/秒，38 ms（29 ms），4 次 | 26.1–27.5 次/秒，26–30 ms（21–25 ms），3 次 |
      | 5 L/s 充向 MAX，顶着顶上 20 mm 的固定方块 | 6.3 次/秒，135 ms，11 次 | 9.9 次/秒，79 ms，8 次 | 7.3 次/秒，103 ms，7 次 | 9.9–12.0 次/秒，41–43 ms（最慢 227 ms），5 次 |
      | 与重解之差：表压升高，凹深 | — | 压 10 mm、拖动 0.00 Pa、≤0.001 mm；充气 +264.67 对 +264.65 Pa，58.921 对 58.915 mm | — | 压 6 mm 0.00 Pa，7.751 对 7.739 mm；拖动、充气 0.00 Pa、≤0.006 mm |
      | 道具移开后复原 | 1 帧，差 0.000000 mm | 同左 | 同左 | 同左 |

    - 主线程每帧均值前后都在 0.1 ms 内。拖动时约四分之三的帧里方块比显示的墙超前一次求解（墙解好才显示），每段结束暂停复查都无穿入。压入各步的凹深、表压与改动前相同。
    - Donut 充气现在停在 11.22–11.27 L（伸入 40.6–41.8 mm、凹 58.9–62.8 mm、方块受 23.0–23.5 N、+265–273 Pa），原为 11.10–11.14 L、约 22 N：每次求解的气量步变小，停得更接近极限点（11.4 L、约 24 N），与重解一致。Treble 停在 13.94–14.19 L、0.8–0.9 N，与前相同范围。
    - 不带计时的 release 诊断版复跑：Donut 拖动 43.1 次/秒（每次 20 ms，求解 15 ms）、充气 10.8 次/秒；Treble 拖动 25.9 次/秒、充气 12.3 次/秒；与重解之差同上（凹深 ≤0.012 mm，表压 ≤0.02 Pa）。同一构建的 `--offscreen-round-open-check`（Round 仍是刚性墙）、`--offscreen-prop-rigid-interaction-check`、`--offscreen-check` 通过。
    - 前台复测（合入后，`--onscreen-frame-rate <目录> --round-open <交接包>` 第四段新增「显示的凹陷」计数；M1 Pro 120 Hz，负载约 9–10）：5 L/s 充向 MAX、顶上 2 mm 放固定方块，Donut 显示 6 次凹陷、每秒 9.4 次，到 10.72 L 停住；Treble 6 次、每秒 10.0 次，到 11.93 L 停住；Round 仍按刚性墙停住。四段都是渲染 119–120 FPS，没有超过 33 ms 的帧，第四段主线程每次刷新中位 0.9–1.0 ms。改前同一段约每 0.8 s 才出一次凹陷。
    - 画出面提速（2026-12-05，`ShellOpenDisplay`）：分段计时（`-DDENT_PROFILE`，按调用线程分开记）显示，Treble 每个新气量的无接触画出面和壁厚（`taut`）在离屏诊断版里每次约 2.4 ms，不是原记的 28 ms：充气顶着方块那一段里它建了约 90 次（每个新气量一次），求解只有 8–10 次，原先把总耗时按求解次数分摊了。结果不变的改法：眼部平滑在紧凑的局部副本上做（平滑区 4620 个顶点及其外圈邻点，邻点表连续存放，每顶点系数每次先乘好，两个缓冲交替，不再每步拷回），每个顶点仍按原顺序加邻点；每顶点面积先并行算每个三角形的份额，再给每个顶点按三角形顺序相加（与原来逐三角形累加同序），壁厚并入这一遍；修正的混合与加到细分面上并行。平滑本身按块并行反而更慢（每步调度多于计算），保留串行。旧、新诊断版交替各跑 3 轮取中位（同机另有重负载，负载 14–23）：

      | Treble，每个新气量（ms） | 前 | 后 |
      |---|---|---|
      | Normal 到 MAX 之间（13.2、17.2、21.3 L）整次 | 2.45 | 1.51 |
      | 其中：眼部平滑 | 1.29 | 0.87 |
      | 修正混合 | 0.18 | 0.09 |
      | 细分（未改） | 0.16 | 0.14 |
      | 加修正 | 0.18 | 0.08 |
      | 面积与壁厚 | 0.61 | 0.31（负载高时 0.5–0.6） |
      | P 到 Normal 之间、Normal、MAX 整次 | 0.80、1.15、1.15 | 0.40、0.63、0.63 |

      Donut 没有平滑区，整次 1.21–1.39 → 0.95–1.08 ms，面积与壁厚未见变快（约 0.67 ms）。相同性：旧、新诊断版在两族各 7 个气量（P 上方 2%、P 与 Normal 的几何中点、Normal、Normal 到 MAX 的四分之一、二分之一、四分之三、MAX）上的画出面、壁厚和整张网格的 Float 顶点逐字节相同（Treble 38 218 208、Donut 37 952 768 字节）；两包的 `--offscreen-shell-open-check` 都通过，与气量、几何相关的各行与改前相同，只有随实时步进变化的拖动、充气、自由方块各行在两版各自的复跑范围内。该检查新增一行 Normal 到 MAX 中点的无接触画出面和壁厚耗时（不带计时的诊断版，负载约 15–20：Treble 1.79 ms、Donut 0.82 ms）。场景里每段约 90 次合计少约 0.1 s，充气顶着方块的凹陷频率变化在噪声内（Treble 9.2–9.8 → 9.7–10.1 次/秒）：耗时主要在求解。
    - 求解提速（2026-12-05 下午，取舍见 B 区 BB-D37）：按 `-DDENT_PROFILE` 分段计时找时间花在哪。充气顶着方块时，Round 每次求解约 11 次数值分解（整面膜约 13 300 个未知量，每次 LDLᵀ 6.3 ms、回代 0.9 ms），其中只有 4 次是迭代，约 5 次是第一步的阻尼从 0、10⁻⁸ 起逐级乘十、被拒（矩阵不正定）；每个新气量的底座约 16 ms，其中无接触画出网格 11.5 ms。Treble 每个新气量的眼部节点标架约 100 ms（串行），之后迭代 16–20 次，其中八成多带阻尼（第一步要到约 10⁻³，之后每步减半，要十几步才降到 0）。Donut 7–8 次迭代，多是每步 5 mm 上限截短的步。
      - 改了三处，所解的结果都不变：第一步的阻尼先试 0，被拒则从上一次求解第一步所取的阻尼处找（低它一级被拒就试它，被接受就往下逐级试到被拒），像内点法从上一次的惯性修正起步（IPOPT），但取到的与逐级上爬的同一级——阻尼加在每个对角元上，某一级被拒则更低的都被拒；诊断版在 36 次第一步上逐次核对，全部相同。Round 充气时每次求解的分解 11.5 → 7.6 次（中间一版实测；定稿先试 0，0 被拒时多一次，按此推算约 8.6 次，未单独测）。Treble 眼部加宽的标架按节点并行，各节点的邻圈仍按升序收集，结果相同，每个新气量约 100 → 25–30 ms（负载约 10）。Round 每个新气量的无接触画出网格直接写入数组（原先每个四边形拼一个临时数组）、每列的三角函数只算一次，11.5 → 约 2 ms；诊断版把新旧两种网格逐次比对，173 次的顶点、法线、索引逐字节相同。
      - 结果（离屏 release 诊断版，改前 `be44c53` 与改后交替各跑两次，同时段负载 7–14，同机另有别的构建和检查在跑）：

        | 5 L/s 充向 MAX，顶着顶上 20 mm 的固定方块 | 改前 | 改后 |
        |---|---|---|
        | Round：每秒显示的凹陷，每次中位（其中求解），迭代中位 | 9.4–10.9 次/秒，84–99 ms（81–95 ms），4 次 | 12.9–13.1 次/秒，66–70 ms（63–67 ms），4 次 |
        | Treble | 3.6–4.4 次/秒，240–305 ms，23 次 | 6.5 次/秒，170–186 ms，16–20 次 |
        | Donut（每段只显示 5 次） | 7.9–8.5 次/秒，90–91 ms，8 次 | 7.9–8.3 次/秒，96–100 ms，8 次 |

        同一时段改前的其余几次：Round 10.5–10.6、Treble 5.3–5.6、Donut 7.6–9.8 次/秒；中间一版（阻尼先从上次处找、0 放在后面）Round 14.8–15.6、Treble 3.7–7.9 次/秒，但 Treble 拖动多一次分解，所以改成先试 0。拖动三族前后范围重叠（Round 22–27、Donut 27–31、Treble 12–16 次/秒），拖动时气量不变，只经过阻尼探查。三族压入各步与改前逐项相同；充气停住的气量 Round 26.33–26.37 L（改前 26.37 L）、Donut 11.057 L（同）、Treble 14.53–14.57 L（改前 14.57–14.65 L），随每次求解的气量步在这个范围内变；显示的凹陷与重解相比表压差 ≤0.02 Pa、凹深差 ≤0.006 mm。`--offscreen-round-open-check`、`--offscreen-shell-open-check`（Donut、Treble）、`--offscreen-prop-rigid-interaction-check` 通过，自由方块各行（BB-D39）照常通过。
      - 评估过、未采用：按上一步的趋势外推整面膜作起点（延续法的割线预测，原列为余下的一项）——Round 迭代不减，停住提前约 1 L，Donut 外推起点多被拒，Treble 迭代变多；第一步阻尼直接从 10⁻⁴ 起或沿用上一次的——Round 充气走到另一支（方块受 175–316 N 仍不停住），改变所解的结果；之后每步先试不加阻尼（IPOPT 的做法）——Treble 迭代 16.8 → 8.4 次/求解，但 Round 每次多约 1.5 次分解、停住提前 0.5–1.4 L；之后每步减到十分之一、或只试一次不加阻尼，三族都不见好处。
    - 余下：充气顶着道具 Round 约 13、Treble 约 6.5、Donut 约 8 次/秒（上段同时段数字；绝对值随负载变），未达 30 次/秒。现在每次分解 4–6 ms（整面膜 11 000–13 300 个未知量），Round 每次求解约 8–9 次、Treble 约 18 次；Treble 余下的是之后各步阻尼减半太慢（见上，先试不加阻尼会改变 Round 的结果），Donut 是每步 5 mm 上限；道具推进、先退出再推入的起点要多解几次。前台未测：`--onscreen-frame-rate` 第四段新增 `dentsShown`（显示的凹陷数与每秒次数），留待前台复测；本次提速也未在前台复测。
  - Round v11 凹陷（BX-42，2026-12-05；工程取值见 B 区 BB-D38）：固定道具、拖动的道具和压在上面的自由道具都把 Round 的膜压凹，腔体变小、气压升高，行为与 Donut、Treble 相同（零凹陷、移开复原、不穿入、暂停与摆放检查看同一面墙、凹不下去时停住、求解在主线程外）。
    - 三维膜：把轴对称膜的无应力子午线（P）按画出网格的列角绕轴转一周，隔四列取一列（64 段），每个子午线节点一圈（96 圈加顶点），6145 个节点、12224 个三角形；每圈三角形取该单元的刚度，Gent 极限相同，第 0 圈（卷边顶上的固定圈）固定。这样每个节点正好是画出外壁的一个顶点：画出的子午线在节点之间插 Catmull–Rom 点，卷边以上第 2j 圈就是子午线节点 j，所有圈都转在同一组列角上。`--offscreen-shell-check` 改为检查这份膜（原为 48 等分，见上 BX-43 第一步），通过：同气量同起始形，Normal 处节点离子午线最远 0.21 mm、圈不对称 0.05 mm、表压 2620 对 2617 Pa；各自从 P 充过 MAX，颈部在 39.488 L（轴对称 39.549 L）突跳，102 % MAX 处两条路径相距 0.26 mm（原 48 等分 0.38 mm），99 % MAX 处 1.61 mm（突跳前）；一路圈不对称至多 0.08 mm。
    - 不另解三维平衡：每个气量的物理形就是轴对称平衡转一周，它与三维平衡之差按 BB-D36 作常量载荷抵消（插值表态本来就这样处理），没有道具时凹陷严格为零。多边形圈围住的体积比轴对称面少约 0.16%（64 段的弦），按原气量算表压会高约 160 Pa；所以交给求解的气体量折算成「这份膜在该形状下的表压等于轴对称表压」的量，凹陷的表压从未凹时的表压接着升。
    - 求解直接用 `ShellDent`，没有改它：颈部固定、IPC 障碍、预测起点、锁步发布、失败判定和 1 s 时限都同 BB-D36、BB-D37。`OpenBalloon` 把凹陷底座、凹陷网格和接触面推广到两族。
    - 画出：节点位移沿子午线按画出子午线本身的 Catmull–Rom 插到画出圈，沿圈同样按 Catmull–Rom（周期，每段四列）插到画出列；内外壁同移，壁厚保持未凹时的；插值留在盒、球内的画出顶点推到面外 0.01 mm（同 Donut、Treble）；法线按该处外壁（中心差分）的转动旋转，未移动处法线不变。卷边在固定圈以下，不动。没有道具在激活距离内时显示的就是原来的网格（同一函数、同一缓存），逐字节相同。
    - 接触面：刚体接触面改取这组节点和三角形（原为沿圈、沿子午线各隔四点，6208 个三角形），刚体、凹陷求解和凹进的墙用同一组节点，与 Donut、Treble 一样。Normal 画出顶点离它 99% 0.35 mm、最远 0.46 mm（原 0.51／0.73 mm），MAX 0.46／0.58 mm（原 0.67／0.84 mm）；建一份 1.4–1.5 ms。
    - 检查：`--offscreen-round-open-check` 的「接触」一节，原「固定方块挡住充气」一项换成与 Donut、Treble 相同的凹陷各项（共用代码按 `dents` 分支），另加一项放气越过 P（见下）。release 诊断版，三次运行（同时有其他会话，负载 7–19）：

      | | Round v11 |
      |---|---|
      | 固定方块在 Normal 顶上逐 2 mm 压入（气量不变）：凹深，表压，腔体积 | 2／4／6／8／10 mm：2.26／4.25／6.25／8.25／10.25 mm，+6／+12／+18／+25／+32 Pa，−0.9／−1.8／−2.7／−3.8／−4.8 mL；最深一步接触面、画出面都离方块 0.250 mm |
      | 移开后 | 1 帧复原，画出顶点与无接触墙差 0.000000 mm |
      | 固定方块从顶上 2 mm 以 10 mm/s 拖进到 8 mm | 28.5–31.5 次/秒，每次 21–26 ms（求解 18–23 ms），迭代中位 2–3 次 |
      | 5 L/s 充向 MAX，顶着顶上 20 mm 的固定方块 | 墙凹进；25.47–26.22 L 时伸入 69.2–75.9 mm、凹 69.5–76.1 mm、方块受 39.8–41.9 N、比无接触 +256–273 Pa，再充整只弯倒（继续求得的墙跳到约 250 mm 并折穿自身），停住；移开后继续。9.1–14.7 次/秒，每次中位 71–86 ms（最慢 1.04 s，弯倒前一次用满时限） |
      | 与重解之差：表压升高，凹深 | 压 10 mm：+32.37 对 +32.37 Pa，10.250 对 10.249 mm；拖动：+25.32 对 +25.32 Pa，8.249 对 8.249 mm；充气中途 21.4–21.6 L：+111.99 对 +111.98 Pa、32.793 对 32.791 mm 等，差 ≤0.01 Pa、≤0.002 mm |
      | 放气：从 P 上方 5%（0.093 L）放向 D，固定方块仍在 Normal 顶上（在 MAX 外框内） | 3 帧到 D（0.046 L），没有停住 |
      | 自由方块（0.343 kg）落在顶上 | 凹 7.96 mm，膜的反力 3.365 N 等于重量，+24 Pa，−3.60 mL，停在凹里（离凹进的墙 −0.0001 mm），不翻 |
      | 自由方块在旁 2 mm，2 L/s 充 1 s | 墙外扩 5.51 mm，推开 3.51 mm |
      | 主线程每帧均值 | 有凹陷 0.02–0.17 ms；充气无道具 0.48 ms（轴对称求解本身，与之前相同） |

    - 每格都无一帧穿入，暂停复查都无穿入。表压升高与等温气体一致：4.8 mL／15.448 L × 约 104 kPa = 32 Pa。
    - 充向 MAX 停住处从无接触墙重解，会把方块一次推入 72 mm，落到弯倒的一支，所以这一项在检查里注明后改取充气中途的凹陷对照；Donut、Treble 的重解在停住处可行，仍取停住处，输出不变。
    - 截面图：压 10 mm（`dent-section.png`）顶部被压成贴住方块的平面；充向 MAX 停住时（`dent-rising-section.png`）顶部压下约 7 cm、压平的一段约 14 cm 宽，身子向两侧鼓出，在颈部固定区的边缘（离气嘴 0.1 m）有一道折角，这是 BB-D36 颈部固定的规则，深压时在 Round 上看得出。
    - 首次载入：三维膜（连同 `ShellDent` 的准备）64–132 ms，应用载入共 2.05–3.23 s（推导本身 1.9–2.1 s），不需要缓存；Donut、Treble 的拟合缓存与推导号不变。
    - 一并修正（三族，交叉操作复查时发现）：P 以下膜松弛，没有平衡可凹，凹陷求解原先对这种气量一律判为失败，而放气按孔口流量正好停在 P 的气量（松弛）。所以有固定道具在 MAX 外框内（例如仍放在 Normal 顶上）时放气，气量会停在 P、检查器显示「被固定道具挡住」，尽管墙在离道具远去。这是按代码推断，改前没有单独复现。现在松弛气量按第一步的刚性墙处理：墙的节点不在固定道具里就照常推进，在里面才停住。「接触」一节加了上表最后一行，三族都 2–3 帧到 D。
    - 最后一个构建上 `--offscreen-round-open-check`、`--offscreen-shell-open-check`（Donut、Treble：压入各步的凹深、表压、体积与之前记录的相同，凹深差 ≤0.01 mm；拖动和充气每秒次数随负载变化，Donut 拖动 25–34、Treble 14–19 次/秒）、`--offscreen-prop-rigid-interaction-check`、`--offscreen-check` 通过；`--offscreen-shell-check` 在前一构建上通过，最后一个构建只改了松弛气量的处理和接触检查，不走它的路径。
    - 不模拟：同 BB-D36（膜自身接触、膜与地面接触、自由道具只竖直下沉）；松弛（P 以下）时没有平衡，不凹，按第一步的刚性墙（见上）。未做：前台帧率（`--onscreen-frame-rate` 第四段的 Round 部分，原为刚性墙停住）、人眼看凹陷的观感。
    - 前台复测（合入后，`--onscreen-frame-rate <目录> --round-open <Round 交接包>`，M1 Pro 120 Hz，负载约 9）：第四段（顶上 2 mm 固定方块，5 L/s 充向 MAX）原先方块一碰到就停在 15.85 L，现在凹着充到 25.01 L，显示 29 次凹陷、每秒 11.3 次，最后弯倒处停住；渲染 119.4 FPS，没有超过 33 ms 的帧，主线程每次刷新中位 1.1 ms。前三段 119–120 FPS 不变；Donut 同次复测第四段每秒 9.4 次，与合入前相同。
  - 未做：手感和凹陷在视口里的观感；Treble 卷曲在允许范围边缘的样子。
  - 下一步（按对用户的影响排序，工程取舍，不另请用户决定）：
    1. Round v11 改用三维膜，与 Donut、Treble 一样凹陷：已做（见上「Round v11 凹陷」）。排在第一：Round 是用户排在最前的一族（BX-43 次序 Round → Donut → Treble），在 Donut、Treble 凹陷后又是唯一不凹的一族。前台已复测（见该条「前台复测」）。
    2. 接触中的更新频率达到 BX-34 的每秒 30 次：部分完成（见上「接触中的更新频率」及其「求解提速」）。拖动固定道具 Donut 36–43、Treble 约 26–28、Round 28–32 次/秒（较轻负载时）；充气顶着道具，同时段交替实测 Round 9.4–10.9 → 12.9–13.1、Treble 3.6–4.4 → 6.5 次/秒，Donut 约 8 次/秒未变（第一步阻尼从上次处找、Treble 眼部标架并行、Round 无接触网格提速，所解结果都不变）。没有改成只解接触附近（会漏掉让开和整只摆动）。按上一步外推整面膜作起点已试过，不见好处（见该条）。余下：Treble 之后各步的阻尼规则（先试不加阻尼可使迭代减半，但会改变 Round 充气停住的气量，需另找不改结果的办法）、每次分解的耗时、前台复测。Treble 眼部平滑已提速（每个新气量的画出面 2.45 → 1.51 ms，结果逐字节相同；原记 28 ms 是误摊），不是瓶颈。
    3. 膜对自由道具的推力交给刚体求解，取代刚性投影；自由道具在凹陷里也能滑动和转动：已做（见下「自由道具在凹陷里移动」）。
    4. 膜自身接触与膜和地面的接触，让深压（Round 约 26 L、Donut 约 11.4 L 处整只弯倒）和 Treble 卷曲处也能凹，而不是按刚性墙停住。
- 自由道具在凹陷里移动（BX-42、BX-43，2026-12-05，release 诊断版，取舍见 B 区 BB-D39）：落在充放气气球上、只靠这面墙托住的自由方块，现在由凹陷求解作为刚体移动：在凹里下沉、回弹、停稳，或滑下、翻落，带摩擦和转动；道具与凹陷一起发布，不会互相穿过。原先（BB-D36）凹陷求解里自由道具只竖直下沉，刚体再对凹进的墙做刚性接触，方块在凹里不能滑动或转动。
  - 交叉情况：快速运动（表面速度超过 0.1 m/s）、球体、同时靠着地面或别的物体的道具仍按 BB-D36 以重量下压；墙在它下面会折叠时改按刚性墙托住，不再反复凹下又弹回（Treble 顶上的卷曲）。
  - 验证（三族检查的「接触」一节，`--offscreen-round-open-check`、`--offscreen-shell-open-check` 通过）：

    | | Round v11 | Donut D20 v5 | Treble |
    |---|---|---|---|
    | 自由方块（0.343 kg）落在 Normal 顶上 5 mm | 第 75 帧停在 13.18 mm 深的凹里，膜的推力 3.351 N 对重量 3.365 N；再放 2 s 不动、不再求解；带着它的凹陷 18 次，求解中位 31 ms。凹深与按重量下压的 13.24 mm 相当（BB-D43 改形前约 8 mm） | 压凹后从脊上翻落（转 100°，底离地 36 mm）；14 次，中位 62 ms | 墙在第一步就会折叠，按刚性墙托住，离顶 −0.0001 mm |
    | 停在凹里时充 2 L 再放回 | 顶面升 24.55 mm、方块升 23.66 mm，放回同样；方块底离凹进的墙至多 0.29 mm | — | — |
    | 方块斜靠 33–35° 坡面、离 1 mm | 2 s 移开 556 mm、转 57° | 2 s 移开 520 mm、转 55° | 2 s 移开 532 mm、转 54° |

    各情况无一帧穿墙，暂停检查无穿模；球体落顶上照旧滚落。数字取自与 Treble 眼孔（BB-D44）合并后的构建；合并前 Treble 的方块先凹下约 2.6 mm、约 0.7 s 后才因墙会折叠被托回顶面，合并后第一步就判为会折叠。`--offscreen-prop-rigid-interaction-check`、`--offscreen-check`、`--offscreen-action-history-check`、`--offscreen-vrm-limb-history-check`（Alicia）通过。
  - 一并修正检查：原先取方块第一次速度为零的帧，那是第一次回弹的最低点，之后它还会动，Round 因此被误判没停住；现在取此后一直不动的起始帧。
  - 未验：未上屏；道具在凹里按凹陷的更新频率跳步（每秒约 10–35 次），前台观感未看。
- 充放气不因道具停下（BX-49，2026-12-05，release 诊断版，取舍见 B 区 BB-D46）：
  - 去掉气量停住与检查器状态「被固定道具挡住」。凹陷求解慢时，等待时间计入下一步，气量保持设定速率；只有固定或拖住的道具时，让开的凹陷照样显示，折穿自身的不显示，改显示不凹的墙。
  - 第一轮只去掉停住：固定方块悬在 Normal 顶上 20 mm、以 5 L/s 充向 MAX，1800 帧（15 s）后 Round 只到 32.0／40.0 L、Donut 16.8／23.2 L、Treble 22.3／25.3 L。原因是每次求解只计入至多 8 帧的气量，而求解要 0.13–1 s。Treble 还显示过一个折穿自身的让开凹陷。改为计入等待时间（至多 2 s）、不显示折叠的凹陷后，三族都到 MAX：Round 702 帧、Donut 487 帧、Treble 560 帧。
  - 到 MAX 时 Round 显示被压平的凹陷，但凹陷只覆盖求解区域，区域外的墙穿过方块；Donut、Treble 显示不凹的墙。三族暂停时都标出穿模，移开方块后凹陷消失。期间穿过方块的帧数 Round 306、Donut 311、Treble 402。
  - 压进 Normal 顶 2–10 mm、拖进、自由方块落下与侧放、球、地上方块被推、放空到 D 各项与改前一致；`--offscreen-prop-rigid-interaction-check`、`--offscreen-check`、`--offscreen-action-history-check` 通过。
  - 同时做了 BX-51 无冲突的一项：视口里 Control＋左键按右键处理（点按开菜单，拖动环绕）。其余冲突列在待决事项第 17 项。
- 物体在气球内部时放气、再充气（BX-50，2026-12-05，release 诊断版，取舍见 B 区 BB-D47）：
  - 检查：`--offscreen-round-open-check`、`--offscreen-shell-open-check` 末尾加一节。在 Normal 空腔里离墙最远处放固定方块（Round 97 mm、Donut 48 mm、Treble 80 mm，各离墙约 36、18、30 mm），以 2 L/s 依次放到 D、充回 Normal、放到 P、充到 P 与 Normal 之间一半；再解除固定，放到 D、充回 Normal。逐帧查显示的墙是否穿过方块，每段末查气量是否到位、暂停是否判穿模、墙是否包着方块（D、P 须包着，Normal 须已放开）。
  - 第一轮只加墙内墙外判断与气体扣除：Round 墙包着方块收到 6.4 L，之后一步气量较大的求解失败，下一次从无记忆的墙起算，方块落到墙外。保留包着道具的墙作起点后，墙包到 3.2 L；更低的气量求不出，又有一次收敛的凹陷三角形横过方块的棱。由此加入披覆与「求得的墙穿过道具即算失败」。
  - 披覆的第一版每轮各节点走满 3 mm、边按平均法修正（Jacobi），边被拉长到限值的 5–20 倍，墙上部分节点甩到离画出位置 0.4–0.8 m，方块从拉长的三角形之间漏出（D 时缠绕数为 0）。改为每轮走十分之一、逐边修正、超出 5% 退回（应变限制）后，D 时墙从气嘴成锥形撑到方块上、包住方块，最远离画出位置 0.25 m 左右。
  - 结果（固定方块）：三族四段均到位，无一帧穿墙，暂停无穿模；D、P 时墙包着方块，充回 Normal 时已放开。Round 放气时约 7–9.5 L 起由凹陷求解转为披覆，充气时约 13 L 放开、12.6 L 以下重新由求解压凹。披覆一次耗时中位约 40–85 ms（三族），连同先试的凹陷求解最长约 1.1 s。
  - 自由方块：起初三族都从墙里落出（Round 落下 360 mm），刚体对充放气墙只按外侧接触。BB-D48、BB-D52 之后，三族都随放气被包住，充回 Normal 时放开，无一帧穿墙（见下文「气球内的自由道具」）。
  - 未验：未上屏；披覆形状只看过 Round 的剖面散点，Donut、Treble 未看图。
- 气球腔内的自由道具不再落穿墙（BX-50 道具一侧，2026-12-05，release 诊断版，取舍见 B 区 BB-D48）：
  - 刚性步按道具中心在墙的哪一侧来碰墙：腔内的方块、球、导入网格碰墙的内侧，落到内壁上停住；腔外道具照旧。
  - `--offscreen-prop-rigid-interaction-check` 可选再给 Round v11 交接包：Round Normal 腔中放手的 97 mm 方块落下 71.6 mm 停在内壁上（离壁 0.0076 mm，末速 0.00000 m/s），100 mm 球落下 97.5 mm 停住（末速 0.00003 m/s），绕数始终约 1，穿墙帧 0；改前方块落下 248.8 mm、穿墙 17 帧后落在墙外，球留在里面但以 0.011 m/s 来回晃。不给交接包时这一段跳过。`--offscreen-round-open-check` 通过，侧放方块等外侧数字与改前相同。
  - 未完成：整套场景里腔内静止的方块约 1 s 后被凹陷求解（BB-D39）当作墙托着的道具接走，按外侧处理而移出腔外，需墙侧处理（见 BB-D48）；放气挤住道具、再充气未测；未上屏。前两项已由 BB-D52 处理，见下条。
- 道具压过局部凹陷时，气球在颈部弯倒、靠在地面上（BX-49 后续，2026-12-06，release 诊断版，取舍见 B 区 BB-D49）：
  - 凹陷求解加了地面（场景 y = 0，与道具同一种 IPC 障碍，步长按地面间隙截断）。只有固定或拖住的道具时，颈部固定（0.1 m）的一试让开或起折，就松开颈部（只捏住气嘴 2 cm）、先侧倾 5 mm 再解；松开后改查真自交，不穿过自身就收。颈部固定的墙起折但未自交，按让开显示，再从它弯倒。
  - 时限截断或让开的凹陷，道具与气量不变时接着解，至多 12 轮；续解求不出时保留已显示的凹陷。原先静止场景里截断的凹陷不再续解。
  - `--offscreen-round-open-check`、`--offscreen-shell-open-check` 的凹陷段加了「pressed deeper」：Normal 下按 20、40、60、80、100、120、160、200 mm 逐级压，记录凹陷、盒受力、最低画出点离地高度、是否穿盒，到求不出的深度要求暂停标出，出 `dent-deep-section.png`（沿侧倾方向的剖面，含地面）；显示的凹陷穿盒时同 BB-D46 超出范围的穿插，要求暂停标出，深压段到此结束（合入时由「记为失败」改定）。5 L/s 充到 MAX 一段加了 MAX 后继续续解的帧数和其间穿墙帧数。
  - 结果（本机负载约 170，三族都与改前版本同时跑）：加压 2–10 mm 三族数字与改前相同。深压：Round 60 mm 内颈部固定收敛（16.4 N），80 mm 弯倒但未收敛、穿盒，100、120 mm 未收敛、穿盒，160 mm 求不出；Donut 40 mm 收敛，60 mm 未收敛不穿，80 mm 求不出；Treble 20 mm 未收敛，40 mm 求不出。5 L/s 充到 MAX 的穿墙帧：Round 1/878（改前 206/710），Donut 290/452（改前 307/481），Treble 219/518（改前 190/511）；三族都按速率到 MAX，MAX 时墙仍穿过盒子（与改前相同）。只有 Round 明显减少。
  - 其他：`--offscreen-prop-rigid-interaction-check`（带 Round 交接包）、`--offscreen-check`、`--offscreen-action-history-check` 通过，腔内方块、球的数字与 BB-D48 相同。三族检查除 BX-50「free」段外，还因深压穿盒（Round）和「free box dropped」在 240 帧内未停稳（三族）而失败；后者同时跑的改前版本 Donut 也失败、Round 在第 216 帧才停稳，方块都停在顶上未穿墙，推测是负载下求解慢（每次 0.3–1.1 s），这条路径不经弯倒与续解，但未在低负载下复跑确认。Treble 拖入 8 mm 后显示的凹陷 8.551 mm，参考解 8.742 mm（改前两者相同），可能停在续解保留的未收敛凹陷上，未查。
  - 下一步：先按用户 BX-52（凹陷平滑过渡）去掉尖角。剖面图上 Round 深压在颈部固定区边缘（离气嘴约 0.1 m）坡度在一小段内转过，Donut 同样，下瓣右侧一处小折。压平段两端与侧壁相接处的紧角不符合 BX-52：图中盒子比气球宽，用户说明此时接触边缘应是气体撑起的圆润过渡（只有比接触面小的道具，其边角处膜才紧贴转折）。原因已查到：图中的压平面不是求解结果。该步凹陷未收敛（解出约 32.5 mm，盒子压下 120 mm），而 Round 画出网格把落进道具的画出顶点一律推到道具面外 0.01 mm（`RoundOpenInflation.dentedMesh`，在 `RoundOpenDent.swift`，本意只修插值的亚毫米误差），整片被推成贴盒的平面，两端成角。做法拟为：①深压要真正收敛，宽盒压下时由气体与膜求出圆润的接触边缘；②画出网格的推出只修插值误差（限定在毫米以内），不再把未收敛的穿插推成假平面，穿插照 BB-D46 留给暂停标出；③颈部不再固定（用户 BX-53：只固定卷口与打结处，颈部随气体重新分布自由膨胀，深压时可撑到 MAX）：凹陷求解只固定卷边，颈部节点全部参与。2026-12-05 自查同类限制：凹陷求解的颈部固定 0.1 m 及「道具碰到的颈部节点外扩 4 cm 加入」（`ShellDent.support`、BB-D36，Round 同用，`RoundOpenDent.swift`）；本条弯倒时捏住气嘴以上 2 cm（`looseSupport`，超出卷边）。两处都改为只固定卷边。未发现其他限制：充放气物理（Donut、Treble 的 `InflationShell`、Round 的轴对称膜）只固定卷边处的一圈；披覆只固定卷边；材料伸长极限按 MAX 拟合，颈部可撑到 MAX 而不超过。画出规则（P 到 Normal 逐点过渡、Normal 到 MAX 的颈部按 BX-44 认可颈部混合、BB-D45 颈部光顺）只决定不凹时的画法，凹陷位移在其后叠加，不限制颈部随凹陷膨胀；弯倒由此自然出现，地面接触（本条）随之起作用；求解规模变大，提速（BB-D50）更要紧；④松弛态（低于 P）的披覆也须平滑，并给剖面加可量的平滑度（只量离开接触面的膜：相邻三角形二面角或剖面转角的最大值，对照不凹的墙），不按计时。其后求解提速（BB-D50），Donut 在 MAX 的颈部固定解与续解收敛都靠它；再做膜自身接触，Round 80 mm 以上的弯倒要它。低负载下复跑「free box dropped」与 Treble 拖入 8 mm 两处。
  - 未完成：弯倒后颈管受压起皱穿过自身，没有自身接触只能不收；求解慢使弯倒与深压在 1 s 时限和 12 轮内收敛不了，盒被留在原位之外而穿墙；各次检查里气球都没碰到地面，地面接触未验证；未上屏。
- 凹陷求解的阻尼上爬改为跳着找（BX-34，2026-12-05，release 诊断版，取舍见 B 区 BB-D50）：阻尼要往上加时（第一步，或之后某步当前阻尼被拒），不再每级乘十逐级试，而是先试参照值低一级、再成倍往上跳、最后二分；取到的阻尼与逐级上爬相同，迭代路径和所解结果不变，只少做被拒的数值分解。
  - 分段计时（`-DDENT_PROFILE`）：充气顶着方块时三族的时间大多在数值分解（Round 一段约 13.7 s 分解对 3.5 s 装配）。Round 停住段每次求解 4 次迭代、6 次分解，多出的 2 次是第一步被拒的 0 和 10⁻⁵；Treble 第一步或中途被拒时要逐级爬十级左右；过了极限点（Round 约 26 L、Treble 约 15 L、Donut 约 11.4 L），每个气量的求解多半用满 1 s 时限，Treble 每次从退出起点推入 25–40 步（每步 5 mm 上限）后折穿而被丢弃，显示不凹的墙。
  - 验证（气量每次固定走 1/30 s，以便逐个气量对照新旧）：三族凡收敛的凹陷与改前相同（打印精度内无差）；每次更新的数值分解 Round 停住段 6.03 → 5.03、Treble 有凹陷的一段 14.8 → 13.3、Donut 7.44 → 7.11，迭代数不变。`--offscreen-round-open-check`（Round）、`--offscreen-shell-open-check`（Donut、Treble）除 BX-50「free」一段外通过，改前同样只失败这一段；`--offscreen-prop-rigid-interaction-check`（带 Round 交接包，数字同 BB-D48）与 `--offscreen-check` 通过。
  - 实时（新旧诊断版同时各跑，三轮，负载 40–250，远高于 BB-D37 记录时的 7–14）：充气顶着方块时墙托住的凹陷 Round 每秒 4.2 → 4.4、4.7 → 4.6、3.2 → 4.1 次；Treble、Donut 每轮只托住 3–4 次，分不出。拖动 Round 16.1 → 14.6、16.0 → 14.3、17.3 → 13.5，Treble 7.6 → 6.5、6.3 → 7.0，Donut 14.1 → 12.4、14.0 → 15.0 次/秒。拖动时每次求解都从不加阻尼起、不上爬（逐次追踪核对），这次改动不经过；Round 拖动的差别来自时序：某次求解稍慢，方块下次走得更远，之后每次 3 次迭代而非 2 次，每次迭代用时相同（18–23 ms）。
  - 余下（未达每秒 30 次）：①Treble、Donut 第一步要大阻尼（10⁰–10²）时，之后每步减半，要 20–30 步才降下来；降得快（除以十，或先试不加阻尼）会改变 Round、Donut 让开的气量（见 BB-D50），需另定取舍。②过了极限点后每个气量用满时限，Treble 每次推入后又丢弃折穿的墙；要提速就得改这一段显示什么（例如方块和气量方向不变时不再每个气量重解），会改所解结果，待定。
  - 低负载复测（2026-12-06 00:20–01:37，改前改后交替各两次，按 before、after、after、before；每次只跑一个，1 分钟负载 6–14，超过 15 的三次各重跑一次）：充气顶着方块时显示的凹陷 Round 中位数每秒 4.35 → 4.2、墙托住的 11.2 → 11.6；Donut 5.95 → 7.65、5.95 → 9.6；Treble 2.7 → 3.15、2.7 → 3.15。拖动 Round 23.0 → 24.2、Donut 21.5 → 30.1、Treble 18.9 → 20.9 次/秒。各族改前第一次最慢，去掉这一次后前后相近，次与次之间的差别与前后之差同量级：本条省下的分解在实时次数里看不出明显收益，也没有变慢。Round 充气每次求解中位数 62–70 ms（一次 110 ms），最慢约 1.02–1.04 s。12 次都只失败 BX-50「free」一段。
  - 未验：前台。
- Treble 画出形 N–MAX 眼孔右侧褶痕与 MAX 翻面（BX-43，2026-12-06，接 BB-D44 的未验项，诊断版，取舍见 B 区 BB-D51）：
  - 褶痕：Normal 到 MAX 之间原只平滑两端修正的混合，物理在中间气量自己起的褶（眼孔压成缝，缝尖右侧）留在画出面上。改为平滑画出面相对一条光顺路径的偏离（多分辨率编辑的「基形 + 细节」，Kobbelt 等 1998）：路径从 Normal 画出形直到 MAX 画出形，MAX 端只在缝尖揉皱处（急弯角点 4 圈）先把修正平滑；颈部仍以物理为基，在颈部范围外 40 mm 内过渡到路径。¾ 的长棱和平行细纹消失，只剩从眼孔尖向右的一道短沟（MAX 认可外壁缝合处同样有）；½ 的放射褶变短变浅；¼ 眼孔右侧仍有小暗痕，往卷曲右缘的碎褶与改前相近。
  - MAX 翻面：端点画好后，背对的三角形对及 4 圈在认可面上切向松弛（复用 `slid`，同各向同性重网格化的切向松弛，Botsch 与 Kobbelt 2004），离面超过 0.1 mm 的节点退回，只在背对减少时采用。MAX 背对 64 → 55（重画逐次差约 ±10，未回到 BB-D44 前的 15），P、Normal、MAX 离认可外壁最大仍为 0.000 mm。拉成光滑片的做法能减到 10–15 对，但片离认可孔道 5–8 mm、针孔边缘参差，未采用。
  - D 未改：槽口下缘小起伏和右上腰部 0.4–0.6 mm 离面是小于画出三角形的轮廓特征，两种再投回试法要么翻面增 185 对、要么看不出变化。
  - 检查：`--offscreen-shell-open-check` 新出 `shell-open-eye.png`（眼孔再放大 3.3 倍、左上方打光）和各气量画出外壁的背对、弯过 30° 对数及端点离认可外壁距离；`shell-open-deflated.png` 加右上腰部斜光放大。缓存派生 11 → 12，旧文件只重画、不重新拟合；重画和每帧画出面的耗时未测（本机多 agent 共用）。
  - 数字（同一缓存拟合，改前读出、改后重画）：背对／弯过 30°，¼ 0/2 → 0/41，½ 0/60 → 0/139，¾ 6/111 → 20/203，MAX 64/439 → 55/431；弯过 30° 增多推测是路径按比例带入 MAX 缝的尖细结构，未逐对定位。Normal seam 0.004 mm 不变；D 离面节点 16 → 18（最深 0.60 mm），属重画波动。Donut 全部数字与改前相同，放大图逐像素相同。Treble Normal 压入五步全部成形（2.35–10.83 mm）。`--offscreen-shell-open-check` Treble、Donut 除 BX-50「腔内自由方块放到 D」外都通过（Treble 自由方块落顶一项一次未过、重跑通过；改前程序跑 Donut 同项也未过过）。`--offscreen-check` 通过。改前改后的放大图在诊断目录（不入库）。
  - 未验：未上屏；¼–½ 眼孔右侧仍有浅褶；MAX 背对仍约 55；D 两处未改。
- 气球内的自由道具：放气包住、充气放开与交叉操作（BX-50，2026-12-05，release 诊断版，取舍见 B 区 BB-D52）：
  - 检查：BX-50 一节在固定方块四段之后解除固定，以 2 L/s 放到 D，第 100 帧暂停 60 帧再续；在 D 时把方块横拖 20 mm（80 帧），按住 60 帧后放手；存档重开，再往 P 放 240 帧；以可撤回的操作充回 Normal，撤回、重做，再充回 Normal；放到 P；充到一半；从外面把一个固定的 100 mm 方块由墙顶上方 2 mm 压进 10 mm 并按住，最后提走。逐帧查显示的墙是否穿过腔内方块，各段末查暂停是否判穿模、墙是否包着、方块是否在腔内。拖动时墙落后于方块（BX-49 允许），只计墙追上之后的穿墙帧；没走到暂停帧即算失败。
  - 起初的问题：整套场景里腔内静止的方块约 1 s 后被凹陷求解接走、移出腔外。改成以重量压墙后：Round 0.5 L 时方块落进按旧位置铺的披覆，被从颈部推出 71 mm；充气时求解让方块沉下、发布时方块还在原处，墙从下面穿过它（Round 一次 61 帧）；充回时从披覆起算求不出，Donut 到 Normal 墙仍披在方块上；撤回、重做、存档重开后墙显示为不凹，穿过包着的方块。修改中又见：Donut 沉到的位置本身穿墙 22 mm，方块被甩出；Donut、Treble 内壁上的方块被刚性步带过墙；第一版检查里 Donut、Treble 在第 240 帧前已放完，暂停没有测到。各项处理见 BB-D52 ②–⑥。
  - 结果（三族都是：每帧穿过方块 0，暂停不判穿模，方块始终在腔内；D、P 时墙披覆着方块，充回 Normal 时已放开；撤回、重做各一次，墙都包着方块、不穿；固定方块四段与改前一样通过）：

    | | Round | Donut | Treble |
    |---|---|---|---|
    | 方块／离墙 | 97／36 mm | 48／18 mm | 80／30 mm |
    | 放到 D（暂停在第 100 帧） | 340 帧，暂停时 5.420 L，方块未动（解除固定时墙披覆着它，就地停住） | 281 帧，4.132 L，方块先落下 28.5 mm 停在墙上 | 216 帧，1.862 L，方块未动 |
    | D 时拖动：方块超前于墙的帧，放手后墙追上 | 91／140，1 帧 | 94／140，1 帧 | 77／140，1 帧 |
    | 存档：文件／其中墙（字节） | 102492／73740 | 70559／49908 | 70827／50196 |
    | 充回 Normal：帧数，方块离放置处 | 1144 帧，167.2 mm | 601 帧，33.7 mm | 671 帧，68.8 mm |
    | 撤回重做后再充回 Normal | 1162 帧，166.9 mm | 619 帧，33.0 mm | 643 帧，70.6 mm |
    | 放到 P／充到一半（帧） | 685／551，一半时仍披覆 | 316／334，一半时为凹陷 | 390／427，一半时已放开 |
    | 外压第二个方块：超前于墙的帧，墙追上 | 13，第 121 帧 | 180，第 202 帧 | 153，第 175 帧 |

  - 全部检查：`--offscreen-round-open-check`、`--offscreen-shell-open-check`（Donut、Treble）、`--offscreen-prop-rigid-interaction-check`（给与不给 Round 交接包；给时方块落下 71.6 mm、球 97.5 mm、穿墙 0，与 BB-D48 相同）、`--offscreen-check`、`--offscreen-action-history-check` 通过。
  - 未验：未上屏。帧数在本机高负载下测得（同时跑着其他 agent 的检查），其中凹陷求解的等待随负载变，只作对照。导入网格道具不撑披覆、暂停中改目标气量、缺失气球重新关联后存下的墙不保留，见 BB-D52 未做。
- 气球内的导入网格道具、缺件气球存下的墙与不凹墙的发布（BX-50，2026-12-06，release 诊断版；承接 BB-D52 未做，取舍补在 B 区 BB-D48、BB-D52 末尾）：
  - 缺件后重新关联：打开项目时充放气气球的交接包缺失（未关联），检查点里它包着或压着道具的墙原样保留：缺失期间再存档照写，撤回、重做随历史保存；「重新关联…」到同一交接包后，气量与节点数相同就按存下的节点显示这面墙，道具不判穿模，与找到交接包时打开相同。原先重新关联后显示不凹的墙，穿过被包着的方块。检查在「存档重开」之后加一段：同一文件把气球的书签改指一个已删除的同名文件再打开，须列为缺失、再存档墙不变，重新关联后墙包着方块、不穿、暂停不判穿模，再往 P 放 240 帧无穿墙帧。三族通过。
  - 不凹墙的发布：凹陷求解得到「无接触」或该气量建不出时，墙原先直接显示为不凹，不看腔内自由道具，而求解期间刚性步移动了道具。Round 检查的逐帧追踪里，放气时见两次这样发布的墙穿过腔内方块（各在第 7.03 L、13.15 L，方块离请求位置 3.8、1.6 mm），刚性步把它推回；更深的一次应是此前 Round「撤回重做后充回 Normal」偶发失败的来源（方块被推出腔外，9 帧穿墙；Round 负载 7–44 时见过，同期另一次运行通过，诊断版连续重复这一段 7 次未再现，原因按此推测，未直接再现）。其后的「放到 P」「充到一半」「外面的方块」三项失败都是方块已在腔外的后果。改法（B 区 BB-D52 末尾）：发布前用暂停时的严格判定查腔内自由道具；现处不穿就留在现处；穿了就依次试请求位置、请求位置上提 2、5、10、20、30 mm（凹陷求解认作「能让开」的范围），取第一个不穿的放下并静止；都不行才不发布这次结果、恢复原来显示的墙。
    - 中间两版的教训（逐帧追踪所见）：第一版先试请求位置，不论现处穿不穿：墙放开后自由方块每次发布都被拉回请求位置（Treble 充回 Normal 一路悬在 0.3331 m，下落 0.7–4 mm 又被拉回），到目标气量才落下。第一版也没有上提：墙放开陷在自身重量凹里的环面时，不凹的墙穿过它，每次都不发布，气量停在 D（Treble 2400 帧不动）。两处都已改掉，见上。
  - 外压一项的检查改法（只改检查）：原按开始时显示的墙顶上方 2 mm 起共压下 12 mm；包着内方块的墙在途中放开、下落超过这个数时（Treble 6 次见 1 次），外方块碰不到墙，凹陷只计 1 个道具。改为每帧下 0.1 mm，直到碰到显示的墙（至多 60 mm），再压 10 mm 并按住，报告碰到处。这次三族都在开始的墙顶下 0.1 mm 碰到，凹陷计 2 个道具。
  - 腔内网格道具碰墙的内侧（`PropRigidDynamics`）：原先只取 26 个方向的支撑点，墙可从点间穿过。改为同方块：本子步内够得着墙的那几片（网格接触层次的叶）的每个顶点、它们的边越过墙的段、墙在网格内的顶点；子步第一遍列出，道具移动不超过 0.5 mm 时后几遍只重测已过墙或离墙不远的顶点。环（检查用的环面）的包围盒中心在孔里，墙披在环上时会从两面凹进孔中，中心随之读作外侧：Donut 上一次被当作外侧道具，墙穿过它 59 帧、暂停判穿模。现在网格不包住包围盒中心时，改取从中心沿轴的射线穿过的第一段网格的中点来判内外（刚体与凹陷求解两侧同样取）。
  - 网格道具撑披覆：新 `MeshProximity` 给道具网格建包围体层次（最近点、是否包住、三角形是否相交、线段穿过处，约对数时间；原先每次查全部三角形，对披覆太慢），并给出上条的内点。凹陷求解里用它的部分在 `ShellDent.swift`（`Obstacle.Mesh` 带上层次，`wrap` 不再把网格道具排除在披覆外，过墙判断与内外判断用网格的内点）；交回时因该文件正由别的工作线修改而单列为补丁，随 BX-50 分支一并合入主分支后网格道具撑披覆。带上这部分改动的诊断版：
    - 检查加可选参数：`--offscreen-round-open-check <交接包> <输出目录> [道具.usdz]`、`--offscreen-shell-open-check` 同；给出时 BX-50 一节末尾把该网格缩放到方块的大小放进 Normal 空腔，固定、自由各放到 D、充回 Normal。用环面（3584 三角形）：
    - 结果（三族都是：每帧墙不穿环面，暂停不判穿模，环面始终在腔内，D 时墙包着，Normal 时已放开）：

      | | Round（负载 47–76） | Donut（16–81） | Treble（52–118） |
      |---|---|---|---|
      | 环面 | 116×35×116 mm | 58×17×58 mm | 96×29×96 mm |
      | 固定放到 D／充回 Normal（帧） | 321／1009 | 963／1296 | 1094／1304 |
      | 自由放到 D 时每帧主线程：均值／95% | 19.6／82.7 ms | 22.2／71.7 ms | 25.3／71.9 ms |
      | 披覆一次连同先试的求解：中位／最长 | 12.9／14.2 s | 8.5／9.9 s | 10.6／12.8 s |

    - 同一 Round 的低负载一次（7–15，改内点前）：自由放到 D 每帧均值 18.9 ms、95% 23.7 ms，披覆连同先试的求解中位 5.1 s。
  - 其他检查：`--offscreen-action-history-check`（ContactPads）、`--offscreen-prop-rigid-interaction-check`（带 Round 交接包；腔内方块落下 71.6 mm、球 97.5 mm、穿墙 0，与 BB-D48 相同）通过（负载约 86–106）。分支头（不带 `ShellDent` 改动，不给网格，发布规则为第一版）的 Round 检查在负载 82–117 下整套通过。最终版（带 `ShellDent` 改动的诊断版，给环面，负载 63–125）：BX-50 方块各项三族全过（含撤回重做后充回 Normal；外压一项 Treble 在开始的墙顶下 5.0 mm 才碰到墙，正是改检查要接住的情形）；网格各项 Round、Donut 全过，Treble「固定环面放到 D」途中 141 帧显示的墙穿过环面（结束时包着、暂停不判穿模），见下；Round 另有前面外侧一项「free prop neither rests in its dent nor falls clear」未过，同负载下改前也见过，这次的改动不经过它。分支头最终版（不带 `ShellDent` 改动）：Round 负载 32–71 下 BX-50 各项全过，前面「a fixed prop dragged into the wall does not dent it」未过（改前基线同一检查负载 14–67 时也未过）；`--offscreen-action-history-check`、`--offscreen-prop-rigid-interaction-check` 通过。
  - 检查的网格一段又加了存档重开：环面自由放到 D 后存档、重开，墙包着环面、不穿、暂停不判穿模，再往 P 走 240 帧不穿（Round、Treble 通过；高负载下这 240 帧内气量还没动，披覆一次连同先试的求解要 8–18 s）。
  - 合入主分支后（BX-50 分支与 `ShellDent` 网格披覆一并，接在 BB-D61、BB-D62 和斜面检查修正之上；发布规则里的气量改用求解结果的气量，以合 BB-D61）带环面复跑：Round（负载 114→246）BX-50 各项（方块与环面）都通过，未过的只有两项时限项（Normal 下拖动的凹陷刷新率、落在顶上的自由方块 2 s 内未停稳），与合入前相同；Donut（246→47）、Treble（47→20）整套通过，Treble 腔内方块、环面各段穿墙帧都是 0、都在腔内。合入前的 `49e97be` 上全量回归里 Treble 的自由方块两次离开腔或穿墙 1–3 帧（见「2026-12-06 里程碑版本」的回归表），合入后这一项通过。
  - 未做与边界：腔内自由网格道具贴墙时每帧主线程 19–25 ms，超过 120 Hz 一帧的 8.3 ms；采样（Treble 一整次检查，主线程）里刚性步的腔内接触 `insideContacts` 占网格一段 `advance` 的约 87%，其中每子步重列靠墙的部分约一半，墙在网格内的顶点约四分之一，边越过墙约一成，未优化。方块偶发离开腔：Round（原代码，9 帧穿墙）与 Treble（第一版改法，0 帧穿墙，方块离放置处 294 mm）各见一次，都在「撤回重做后充回 Normal」，带追踪的诊断版这一段共重复 14 次未再现；Treble 那次没有穿墙帧，说明还有别的出路（推测是一帧内整个越过墙，或判内外的射线经口沿），未查明。墙放不开道具时（无处不穿）这次结果不发布、气量等下一次，连续不发布时气量会停住。Treble 上固定环面放到 D 途中一次 141 帧墙穿过环面（负载 63–88，前四次同一项都是 0），固定道具不经这次的发布规则，属待合入的 `ShellDent` 网格披覆部分，未查。带孔网格只验证了环面。未上屏。
- BX-45–48 交叉操作复查（2026-12-05 晚，BX-21，用户试用前；release 与 debug 诊断版）：按真实用法过了 Shift／Option+左键拖动、检查器「尺寸」、操控轴悬停高亮和悬浮面板，修了三处：
  - 尺寸框键入的值会丢：「尺寸」原用 SwiftUI 数值框，失去焦点后要到下一次界面更新才提交。键入宽度后直接在视口点另一个物体，同一次按下里选择已换，键入值被丢弃；在视口背景按下拖动镜头时，迟到的提交作为新操作结束了刚开始的拖动（这一下拖不动，点按也不再取消选择）。改前在隐藏窗口复现：方块宽度键入 300 后按 Tab 正常提交，键入后在视口选另一物体，宽度仍是 250 mm。现改用位置、旋转同款的 AppKit 数值框（`LiveCoordinateField`），照 macOS 文本框结束编辑即发送动作的做法，焦点离开的当下提交给原物体；球体直径、道具与人物的缩放同样（BB-D41 ①）。
  - 悬浮面板下的轴被点亮：视口的跟踪区按视口整块矩形报告指针，不管上面浮着的面板、按钮条和视口控件（AppKit 跟踪区不按遮挡裁剪），物体的轴伸到检查器或场景面板下时，指针停在面板上也会把轴点黄，而这时按下点的是面板。现在靠近把手时再按窗口自身的点按判定确认这一点归视口（BB-D40 ③）。
  - 窄窗口拖面板边缘不跟指针：两侧面板已等比收窄时，拖一侧边缘只改它记住的宽度，另一侧按记住的较宽宽度把让出的地方收回去。按改前代码计算，1100 pt 宽窗口、记住 300／400 pt（显示 281.6／378.4 pt）时，场景面板边缘左拖 20 pt，场景面板窄 20.6 pt、检查器反而宽 20.6 pt；只点按边缘不移动，场景面板窄 9.2 pt、检查器宽 9.2 pt，并记一行「调整面板宽度」。现照分隔栏的做法设显示宽度，另一侧保持当前显示宽度（其记住的较宽宽度随之改成显示宽度）；只点按不改、不记历史（BB-D42）。
  - 复查后未见问题（读代码；已有检查覆盖处见各条）：Option／Shift 按下后中途松开或加按，动作仍按按下时定；Maya 的 Option+左键环绕、自定义预设（左键组合须带 Option）的悬停与按下一致；Shift+Option、Control+左键不导航；拖动中窗口失焦清掉待定导航；撤回移除被悬停物体后，高亮在下次显示控件时复位；悬停只在视口内（「3D物体编辑」下方照片与 VRM 四肢叠层不在视口范围）；检查器数值框有焦点时 ⌘Z 归文本框、⌫ 不删物体；打开项目与面板宽度各自一行历史，各自撤回；运行中改尺寸时凹陷键含道具尺寸，会重解。
  - 验证：`--offscreen-layout-check <png>` 新增两段并通过——在隐藏窗口的真实工作区里，方块宽度键入后按 Tab、在视口选另一物体、在背景开始拖动镜头三种离开方式都提交给方块，拖动不被打断；Esc 与非数字不改、不记历史；选中物体的 Y 轴在中间悬停点亮，物体移到检查器下后，指针在检查器上不点亮它；无窗口段新增窄窗口（1100 pt，300／400）场景面板边缘左移 20 pt 后场景面板正好窄 20 pt、检查器不变。`--offscreen-check`（原悬停各项）、`--offscreen-workspace-navigation-check`、`--offscreen-action-history-check ContactPads.usdz`、`--offscreen-vrm-limb-history-check`（Alicia 0.51）通过。
  - 需上屏：真实指针在面板、按钮条上时轴确实不亮（离屏是直接送鼠标移动事件，未经跟踪区），视口顶部 28 pt 标题栏带内悬停与按下是否一致；新尺寸框的排版（标签较长）；窄窗口拖边缘的手感。未测：运行中把压在地上的自由物体改大（中心不动，底面陷入地面，由刚体步推出）。检查器里仍用 SwiftUI 数值框的局部锚点世界坐标（提交时要求选择未变），推测同样会在视口换选择时丢键入值，属原有行为，未测未改。（其后已换成 AppKit 坐标框，见「锚点坐标与人物局部施力的键入值不再丢失」一条。）
- 人物拖动不再经 SwiftUI（BX-30，2026-12-05，release 诊断版；补第 21 行「未动」一项）：
  - 查明：`2a1ddbf` 已把人物拆成结构与姿态修订号，但视口在 `updateNSView` 里仍读人物姿态（选中人物时锚点、发束尾端标记用 `vrm.subject(withID:)` 取位置）。SwiftUI 把 `updateNSView` 里读到的可观察属性也算作依赖，于是拖人物的每个事件都让视口再更新一次（240 次拖动 240 次，盒子 0 次）。拖人物锚点标记时更甚：锚点数组是视口的 SwiftUI 输入，人物表单也读它；每个事件还无条件写锚点穿入与发束错误、并改发束状态修订号，视口、整张检查器和人物表单每事件都重算。
  - 改动：上述读取改用只观察结构的访问器，位置照旧由视口自己的姿态观察跟随（与道具相同）。人物锚点像人物本身一样拆成结构（哪些锚点、附着处、启用）与目标两个修订号：视口不再从 SwiftUI 取锚点，改在姿态观察里一并跟随；人物表单只观察结构，各锚点的目标滑块与数值移到小子视图里实时读；移动锚点只在值变化时写穿入与错误，也不再改发束状态修订号（发束播放和本地暂停不变，同人物位置编辑）。借鉴：Apple Observation 的依赖规则（视图只依赖求值时读过的属性，`updateNSView` 也算），以及 react-three-fiber 等三维编辑器的通行做法——高频变换直接写场景对象，不经声明式状态。
  - 测量：`--offscreen-vrm-limb-history-check` 新增一段，隐藏窗口宿主真实工作区，暂停物理，盒子与人物各按移动箭头、旋转环拖 240 次（约 60 Hz），再拖一个发束锚点标记，打印每事件主线程 CPU，并断言单行历史、撤回重做、检查器数值跟随、视口只为按下和穿入轮廓变化更新。Alicia，中位数（同机前后版本交替；其他会话并行编译，负载均值 100–240，10 核。重负载下的计时只作参考，按用户 2026-12-05 21:30 的要求，待减少并行后复测）：改前人物移动 9.54 ms、240 次视口更新（盒子 8.52 ms）；改后四次运行人物移动 8.3–9.0、旋转 8.5–10.1 ms，盒子 8.8–8.9、8.7–9.2 ms，视口更新 0。锚点标记改前 15.7–16.2 ms、238 次更新，改后 7.4–8.2 ms、0 次；改前采样主线程约 45% 在 SwiftUI 属性图更新，锚点求解本身约 1%。Twist（VRM 1.0）改后人物移动 6.7–7.5、旋转 7.0–8.5、锚点 4.4 ms（盒子 8.7–9.4、8.8–9.0 ms）；其锚点拖动有 7 次视口更新，正好是拖动中锚点穿入人物碰撞体、橙色轮廓变了 7 次。空闲时每 16 ms 主线程本身约 2.3–3.4 ms，已含在各数里。
  - 验证：上述检查（Alicia、Twist）、`--offscreen-action-history-check`（ContactPads）、`--offscreen-workspace-navigation-check`、`--offscreen-check` 通过；`--offscreen-vrm-spring-photo`（Alicia）前后输出逐字节相同（最大发束位移 0.0041836984 m）。
  - 低负载复测（2026-12-06 01:00 前后，当时分支头的 release 诊断版，每人物两次，1 分钟负载 6–11）：每事件主线程 CPU 中位数 Alicia 人物移动 7.2–8.1、旋转 7.5–8.3 ms，盒子移动 5.8–6.0、旋转 5.2–6.1 ms，发束锚点标记 6.4–6.6 ms；Twist 人物移动 5.0–6.2、旋转 5.4–8.3 ms，盒子 5.0–5.2、5.6–7.8 ms，锚点标记 2.7–3.5 ms；空闲每 16 ms 主线程 1.8–2.3 ms，已含在内。视口经 SwiftUI 的更新除 Twist 锚点标记的 7 次（穿入轮廓变化 7 次）外都是 0，与上面相同。比高负载下的数低约一至三成，结论不变。这版尚无下条的发束尾端与施力箭头两项。
  - 未验与未动：前台帧率未测。检查器里锚点目标行默认收起，检查未展开看过。摄影窗格与 3D 编辑并排时，拖人物仍让照片窗格的 body 每事件重算一次（`PhotoPreviewDelivery.Revision` 读 `vrm.revision`，道具拖动不读），照片本身仍由拖动渲染按帧取最新姿态；这条路径按前台测量调过（BB-D28），没有前台测量不改。发束尾端拖动（`publishSpringPose` 无条件写穿入并改发束状态修订号）与局部施力方向拖动（`vrmForceDraft` 是视口的 SwiftUI 输入）大概率仍每事件经 SwiftUI，未测未改。肢体拖动只在照片窗格的 SwiftUI 覆盖层里，按设计每事件重算该层。
- 发束尾端与局部施力方向拖动也不再每事件经 SwiftUI（BX-30，2026-12-06，release 诊断版；接上条「未测未改」两项）：
  - 查明：`--offscreen-vrm-limb-history-check` 拖动段新增两项后实测，240 次拖动事件里视口经 SwiftUI 更新，发束尾端 239 次（Alicia；Twist 也是 239 次，其中锚点穿入轮廓只变 10 次），施力箭头末端 239 次（两人均同）。尾端：`publishSpringPose` 每事件无条件写锚点穿入集合、清动作检查点，并改发束状态修订号；视口经 `selectedVRMSpringPosePick`（读局部暂停）与穿入轮廓都读到它们。箭头：`vrmForceDraft` 整个是视口的 SwiftUI 输入，`update` 里还直接读草稿。
  - 改动：尾端摆姿只在值变化时写穿入与检查点，按人物编辑处理，不改发束状态修订号（这时人物发束必已单独暂停，播放与暂停状态都不变；Esc 退回起点同此）。施力草稿像锚点一样拆成结构（有无、所属人物、附着处、力度、启用、是否有效）与方向两个修订号：视口只从 SwiftUI 取不含方向的施力，方向在姿态观察里自己跟随，箭头颜色改读未追踪的草稿；人物表单也只观察结构，方向三个数值框自己读实时方向（与下条合并后为 AppKit 坐标框）。画面不变：拖动中箭头、尾端手柄每帧跟随，松开、Esc、应用与撤回的行为同前。
  - 计数（与负载无关）：发束尾端 Alicia 239 → 0、Twist 239 → 10（等于该次轮廓变化 10 次）；施力箭头 239 → 1（第一次事件生成草稿，应用按钮出现、箭头变青，按设计经 SwiftUI 一次；检查在拖动前先量草稿出现本身引起的更新数，量得 1，按此放行）。检查同时断言：尾端拖动一行历史、视口手柄随动、撤回重做；箭头拖动只改草稿不记历史、视口箭头随动，应用为一行、撤回重做；两者 Esc 都不留历史并复原。
  - 验证：上述检查（Alicia 0.51、VRM 1.0 Twist）、`--offscreen-vrm-spring-check`（合成 spring-world.vrm）、`--offscreen-action-history-check`（ContactPads）通过（各自以退出码 0 结束）。
  - 未验与未动：前台帧率与每事件耗时未测（并行负载高，只报计数）。尾端拖动时检查器的发束摆姿滑块经 `springSwingAngles` 读 `revision`，摄影窗格经 `PhotoPreviewDelivery.Revision` 读 `vrm.revision`，两者仍每事件重算（滑块本就要实时显示角度；摄影窗格同上条，未改）。施力方向数值框跟随拖动只经代码核对（检查的数值框计数只覆盖坐标框）。场景物理运行中的尾端拖动、两人同台时的两种拖动只按代码路径核对（穿入按人物逐个比较，草稿带所属人物），检查只在物理暂停、选中一人时拖动。
- 锚点坐标与人物局部施力的键入值不再丢失（BX-21，2026-12-06，交叉操作复查，承接 `c9b8468` 的尺寸框）：
  - 查明：气球「局部锚点（试验）」展开后的世界坐标 X/Y/Z 与人物「弹簧骨局部施力」的方向 X/Y/Z、力度都还是 SwiftUI 文本框，失焦后要到下一次界面更新才提交。键入后直接在视口点另一物体时，选中已经换了，提交时「仍选中原物体」的判断不成立，值被丢掉；人物施力还会在换选中时连草稿一起清掉。施力键入后不按回车直接点「应用施力」，按钮也不会让文本框失焦，应用的是键入前的草稿。另外所有坐标框（位置、旋转、尺寸、锚点）回车后仍保持焦点，这时 ⌘Z 落到文本框自己的撤回上，对物体什么也不做，要先点开别处才能撤回。
  - 改动：两处都换成位置、旋转、尺寸已用的 AppKit 坐标框，编辑结束即提交（视口点按先取得焦点、再改选中，所以值先落到原物体）；提交只核对项目未换，锚点仍按原气球和序号写一行「移动局部锚点」历史。人物施力的键入值进入该人物的草稿；「应用施力」「保存停用设置」「启用施力」「取消调整」先结束键入再动作，与检查器里不按回车直接点「应用」的常见做法一致。换选中时草稿照旧整体放弃（原设计，未改）。坐标框没有未提交的键入时，⌘Z／⌘⇧Z 交给项目历史，回车后紧接 ⌘Z 撤回刚提交的值，同 Keynote、Xcode 检查器；正在键入时仍撤回文字。旧的 SwiftUI `ObjectCoordinateField` 已无引用，删去。
  - 验证：release 诊断版 `--offscreen-layout-check <png>` 在尺寸框一段后新增锚点一段并通过：隐藏窗口的真实工作区里加一只气球和一个锚点，X 键入后在视口点另一物体、回车两种方式都提交给原锚点，回车一行历史，回车后紧接 ⌘Z 撤回到上一值、框内同步，Esc 不改。隐藏窗口里点不开锚点行的展开箭头（SwiftUI 不为它建视图），诊断版用一个开关让新锚点行展开显示，正式版不受影响。`--offscreen-action-history-check ContactPads.usdz` 通过。两条命令都以退出码 0 和各段「passed」结束，不输出「Result:」行。
  - 未验与需上屏：人物局部施力没有离屏覆盖（布局检查里没有 VRM），需上屏：方向、力度键入后直接点视口他物、直接点「应用施力」、点「启用施力」开关、Esc。真实点击下锚点框与 ⌘Z 的表现，锚点行的展开与排版。人物「视线」目标位置与人物锚点目标的 X/Y/Z 仍是 SwiftUI 文本框，未改，同样要等下一次界面更新才提交；视线目标写给当前活动人物，场景里有两个人物时，键入后直接点另一个人物，迟到的值可能落到新选中的人物上（按代码推断，未复现），宜照本条改。（其后已改，见下一条「人物视线目标与人物锚点目标的键入值不再丢失或落错人物」。）
- 人物视线目标与人物锚点目标的键入值不再丢失或落错人物（BX-21，2026-12-06，承接上条）：
  - 改动：人物检查器「视线」的目标位置 X/Y/Z 与「人物锚点」展开后的目标 X/Y/Z 换成 AppKit 坐标框，编辑结束即提交，视口点按改选中之前值已落到原人物。视线目标经 `setLookTarget` 写给当前活动人物，提交时再核对项目未换、活动人物仍是键入时的那位，否则不写（不会落到新选中的人物上）；锚点按人物与锚点编号写入，不依赖选中。各写一行原名历史（「移动视线目标」「移动人物锚点」），值未变不记；Esc 不提交，回车后紧接 ⌘Z 撤回走上条的项目历史路由。锚点目标仍由 `VRMAnchorTargetControls` 读实时值，视口拖动标记只刷新这几行与数值框，不重算整张表单。
  - 验证：release 诊断版构建通过；`--offscreen-vrm-limb-history-check`（Alicia 0.51）以退出码 0 结束（不输出「Result:」行）。现有离屏检查都不驱动这两组数值框，没有离屏覆盖。
  - 需上屏：两个人物同台时，视线目标与锚点目标键入后不按回车直接点另一人物，值应落到原人物、各一行历史；回车后 ⌘Z、Esc；拖动视线目标或锚点标记时数值框跟随；两组框的排版。
  - 同类自查（2026-12-06）：其余 `TextField(value:format:)` 数值框都在带「应用」的草稿编辑器里（照片添加灯光的位置、对准、强度、大小与角度，主光与补光草稿，材质吸收强度，相机深度），只有人物「姿势」的骨骼局部旋转直接写入人物。疑其与施力框同样会在键入后直接点「应用」时丢值。本机（Darwin 27）用一个独立的小程序实测：这种 SwiftUI 数值框每次键入都把解析出的值写进绑定，未结束编辑前绑定已是新值。所以这些草稿编辑器直接点「应用」不丢值，不改。会丢值的只是像原「尺寸」框那样提交到当前选中物体、提交又要等下次界面更新的框，已全部换成 AppKit 坐标框。
    - 骨骼局部旋转因此改了：它的绑定每次写入都记一行「调整骨骼姿势」（历史不合并），键入 −30 先把骨骼摆到 −3，留下两行历史，⌘Z 回到 −3 而不是原角度（按小程序实测的逐键写入与历史不合并推断，未在应用内复现）。现换成同款 AppKit 坐标框，编辑结束时提交一次给键入时的那根骨骼和那个人物（提交时核对项目未换、活动人物未变），一行历史；Esc 不提交。验证：release 诊断版构建通过，`--offscreen-vrm-limb-history-check`（Alicia 0.51）以退出码 0 结束；现有离屏检查不驱动这组框。需上屏：键入后回车、直接点视口、换骨骼，⌘Z 一次回到原角度。
- 保存、关窗、退出、打开项目和操作历史先提交数值框里已键入的值（BX-21，2026-12-06，承接上几条）：
  - 用户看到的：在检查器的位置、旋转、尺寸、锚点、视线或骨骼框里键入数值，不按回车直接按 ⌘S，存下的是键入前的值，框里却仍显示新值；接着 ⌘W 或 ⌘Q 不会问是否保存，键入值就丢了。打开或重新载入项目、点「操作历史」跳转也不含这次键入；跳转后再点别处，迟到的提交会作为新操作，把可重做的行丢掉。
  - 原因：AppKit 坐标框（`LiveCoordinateField`）在结束编辑时才提交，而菜单快捷键和窗口按钮都不改变第一响应者；保存、离开判断（`hasUnsavedProjectChanges`）只收拢进行中的拖动（`finishGesture`）。
  - 改动：照 macOS 文稿在保存前先提交正在进行的编辑（NSEditor `commitEditing`）：保存与另存、离开工作区和替换项目前的改动判断、重新载入、打开「操作历史」时，先把正在编辑的坐标框按回车同样的方式提交（一行历史、焦点保留，无效文字照回车处理为不改）。草稿编辑器（带「应用」）和层级就地改名不在此列，未改。
  - 验证：只有 release 诊断版构建通过。按代码路径推断，未在应用内复现，也没跑离屏检查（额度用尽）；建议先跑 `--offscreen-layout-check <png>`、`--offscreen-action-history-check ContactPads.usdz` 确认无回归。
  - 需上屏：位置框键入 1.5 不按回车直接 ⌘S，重开项目应为 1.5；键入后直接 ⌘Q 应先问是否保存；键入后点「操作历史」应已多一行。
  - 同次复查发现、未改：①层级就地改名进行中按 ⌘S 或 ⌘Q，同样不含新名（SwiftUI 文本框在失焦后的下一次更新才提交）。②「摄影」菜单的「移除VRM人物」移除的是最近选过的人物（`vrm.activeID`），选中方块时也显示，标题不写是谁，场景有多人时可能移错（可撤回）；宜在标题里写出人物名。两项已改，见下两条。
- 场景面板就地改名在保存、关窗、退出、打开项目和操作历史前提交（BX-21，2026-12-06，接上条①）：
  - 用户看到的：在场景面板双击一行或右键「重命名」，键入新名不按回车直接按 ⌘S，存下的是旧名，行里却仍显示新名；接着 ⌘W 或 ⌘Q 不问是否保存，新名丢失；点「操作历史」也没有这一行。开着操作历史时打开或拖入另一项目（不先询问），改名被取消，坐标框里键入的值也被丢弃（打开会换掉框的归属），⌘Z 回到原项目时不含它们。
  - 原因：就地改名是 SwiftUI 文本框，只在回车、失焦或换选中时提交；菜单快捷键和工具栏按钮不改变第一响应者，上条的提交入口只按第一响应者找 AppKit 坐标框。开着操作历史打开项目不经改动判断，所以上条的提交也不经过。
  - 改动：上条的提交入口改为通用的 `EditsInProgress.commit()`：坐标框照旧按第一响应者找；其他进行中的编辑在开始时登记一个提交闭包、结束时注销（同 AppKit `NSEditorRegistration` 的 objectDidBeginEditing／objectDidEndEditing）。就地改名开始时登记；保存与另存、离开判断、重新载入、点「操作历史」时，按回车同样提交（一行「重命名对象」或「重命名人物」，改名框关闭，同 Finder 在别处操作时结束改名；空名仍保留原名）。替换项目（打开、拖入项目）在换掉前也先提交，坐标框与改名都成为原项目里的一行，⌘Z 回到原项目时在。草稿编辑器（带「应用」）仍不在此列。
  - 验证：独立小程序（不入库，本机 Darwin 27、SDK 26.5，不显示的窗口）实测：List 行里的 SwiftUI 文本框键入后未结束编辑，绑定已是键入的文字；从视图外调用登记的闭包，提交一次、文本框随即移除，之后失焦引起的回调不重复提交。release 诊断版构建通过，`--offscreen-layout-check <png>`、`--offscreen-action-history-check ContactPads.usdz` 以退出码 0 结束。现有离屏检查不驱动场景面板改名和开着操作历史时的打开，应用内未复现。
  - 需上屏：改名键入后不按回车直接 ⌘S，重开项目应为新名；直接 ⌘Q 应先问是否保存；直接点「操作历史」应已多一行「重命名对象」，改名框关闭。开着操作历史，位置框键入 1.5 或改名进行中直接打开另一项目，⌘Z 回到原项目应含 1.5 或新名。中文输入法组字（拼音尚未上屏）时按 ⌘S，未确认的组字不在绑定里，推测不计入（未测）。
- 「摄影」菜单移除人物改为作用于选中的人物（BX-21，2026-12-06，接上上条②）：
  - 用户看到的：场景里有两个以上人物时，「摄影」菜单的「移除VRM人物」移除最近选过的人物，即使当前选中的是方块或另一行；菜单不写移除的是谁。可撤回，但容易移错。
  - 改动：照「编辑 > 删除」作用于当前选中项、Finder「移到废纸篓」在没有选中时变灰的做法：只选中一个人物时为「移除人物「名称」」，移除这个人物（与场景面板「从场景移除」同一路径，一行「从场景移除「名称」」，⌘Z 可撤回）；场景里有人物但没选中人物或多选时，「移除VRM人物」保留但变灰；没有人物时不显示（同原来）。检查器人物一节的「移除VRM人物」按钮本来就作用于检查器里的人物，未改。
  - 验证：release 诊断版构建通过，`--offscreen-vrm-limb-history-check`（Alicia 0.51）以退出码 0 结束；现有离屏检查不打开这个菜单，未在应用内点过。
  - 需上屏：两人同台，选中 A 后打开「摄影」菜单应为「移除人物「A」」，点后移除 A，⌘Z 回来；选中方块或同时选中两人时该项变灰。
- 拖入文件夹、压缩包或一批不支持的文件时的提示（BX-21，2026-12-06）：
  - 用户看到的：把充放气气球交接包（.zip）或解压后的文件夹拖进窗口，只得到「「…」的文件类型不受支持。」，不知道交接包要从「添加对象」导入；一次拖入交接包解压出的全部文件时，每个不支持的文件各占两行，提示框很长。
  - 改动：拖入时不支持的文件合成一份报告（照 Finder、「照片」导入时汇总说明而不逐个列出）：文件夹和 .zip 一段，说明不能直接拖入，充放气气球的交接包（Round v11、Donut、Treble）请点按场景面板的「+」，选「导入充放气气球（Round v11、Donut、Treble）…」；其他文件一段，写明可以拖入的类型。每段最多列 5 个名字，之后为「等 N 项」。能导入的文件照常处理，其失败仍逐个报告。没有改成直接接受拖入的 .zip 或文件夹：同一拖放里的 .zip 未必是交接包，直接按交接包读会对任意压缩包报交接包错误。
  - 验证：release 诊断版构建通过；离屏检查不经拖放，未在应用内拖过。
  - 需上屏：分别拖入交接包 .zip、文件夹、十几个不支持的文件、混有 USDZ 的一批，看提示与导入。
- 灯光弹出框：开关灯或改别的灯不再丢掉未应用的编辑（BX-21，2026-12-06）：
  - 用户看到的（按代码路径推断，未在应用内复现）：在「照片估光／摄影棚灯光」弹出框里改了添加灯的强度、位置等，未点「应用」，点列表里这盏灯的开关比较开与关，编辑框回到已应用的值，键入的值没了。主光、补光同样：拖了主光左右或改了补光倍率未应用，点任一盏灯的开关、添加或删除灯、应用另一盏灯的编辑，主光与补光的草稿都被换回已应用值。
  - 原因：两处草稿在已应用的灯光有任何变化时整体换成新值，包括不属于草稿编辑范围的列表开关和添加的灯（添加灯的「应用」写回整盏灯，含开关）。
  - 改动：照检查器在同一对象被别的控件改动时保留进行中的编辑：外面只改了开关（添加灯），或只改了开关与添加的灯（主光与补光）时，草稿保留其余编辑，只同步这几项，「应用」时也用当前开关；撤回、重做、「应用」「还原」改到草稿里的项时，仍换成当前已应用值（同原来）。地面校正方向的原有处理不变。
  - 验证：release 诊断版构建通过，`--offscreen-layout-check <png>`、`--offscreen-action-history-check ContactPads.usdz` 以退出码 0 结束；这两个检查不打开灯光弹出框，没有离屏覆盖。
  - 需上屏：添加一盏点光，改强度不应用，点它的开关两次，强度框仍是键入值，点「应用」后灯为开且强度为新值；主光左右拖一下不应用，切补光开关、添加一盏灯，主光滑块位置不变；⌘Z 撤回开关时草稿也保留。
- 同次复查未见问题（BX-21，2026-12-06，读代码，未上屏）：深度编辑在照片被移除或撤回导入时随照片重置工具状态（`install` 新建 `PhotoDepthToolSession`），撤回时进行中的套索与笔画由历史令牌和 `photoSourceRevision` 核对取消；灯光弹出框里选中的添加灯被删除或撤回时，列表把选中换回主光，编辑框随之换掉。充放气检查器没有键入框（目标气量滑块、四个刻度按钮、速率菜单），滑块经 `WorkspaceHistorySlider`，拖动中撤回由历史令牌接管，气球被删除时读数取不到对象只显示空。本机静态资产窗口在准备或导入中按「取消」或 Esc 会取消转换与导入（两处都响应任务取消）。
- 只握卷边与膜自身接触（BX-53、BX-55、BX-54，2026-12-06，release 诊断版；取舍见 B 区 BB-D53、BB-D54）：
  - 拉伸（BB-D53）：Gent 的 −ln q 在 q < 0.004 处按二阶泰勒多项式延伸，张力倍数起点 250（BS 2D 的上限），之后继续增大；q ≥ 0.004 不变。
  - 颈部（BB-D54，按用户选定的 Pending-Decisions 20 ①）：凹陷、弯倒求解只握卷边；凹陷远超道具伸入时从偏离卷边 5 mm 的起点再解，不再拒绝；膜与自身接触（IPC 点–三角形、边–边障碍，加性 CCD），共用节点或相隔一条边的对与未凹时已在作用距离内的对不计。
  - 提速：自身接触最初让 Round 每次求解约 1.9–2.5 s，分段计时里 CCD 占大头（一段充气 4.5 s 对分解 0.9 s）。改为扫掠包围盒的空间哈希、线搜索沿用同一步的候选、邻居表带 4 mm 余量、循环里不再为每对分配小数组并读平铺的邻接后，Round 按压每次求解 0.85–0.95 s → 0.28–0.45 s（8–9 次迭代，负载约 7–12）。
  - 结果（三族依次各跑一次，04:28–04:36，负载 7–14）：
    - Donut：`--offscreen-shell-open-check` 全部通过。压 2 mm 整只倒开 41 mm（标为弯倒，地面不受力），4–10 mm 倒开 62–101 mm，表压不升；拖动显示 2 次凹陷（每次约 0.64 s）；充气顶着方块每秒 0.5 次。
    - Round：只余拖动一项失败。按压 2–10 mm 凹 2.43–10.98 mm、收敛；深压 20 mm 收敛（0.5 s），40 mm 起倒伏、用满 1 s 未收敛；拖动时一次求解 0.79 s（25 次迭代），拖动结束后才显示；充气顶着方块显示 8 次、每秒 1.0 次，每次约 1.08 s（32 次迭代中位数）；自由方块落下后压凹、随倒伏滑落。
    - Treble：余拖动与 BX-50「外面的方块压在包着方块的墙上」两项。按压 2–10 mm 整只倒开约 60 mm，每次用满 1 s 未收敛（46–55 次迭代），表压 +82 Pa；外压一项这次凹陷没能在 120 帧内追上方块（显示为 0 个道具的凹陷），前一版本同一段通过，属时序，未查。
  - 拒绝自查（BX-55）：见 BB-D54 ③。整套检查中求解后仍有穿过自身而被拒的：Treble 3 次、Donut 6 次。（同日稍后查明并修正，见下「自身接触的 CCD」）
  - 拖动与充气中的更新（BB-D55，同日稍后）：固定、拖着的道具与气体每次求解限 0.1 s，显示走到的墙并接着算，静止后以 0.1 s 一轮续解；从墙外推入道具的求解仍可用 1 s；新请求打断正在算的求解。查明的原因：Donut、Treble 拖动前还在算上一步深压的 1 s 续解，整段拖动都在排队。三族离屏检查全部通过（负载 9–19）；拖动每秒 5.6–6.8 次（原 0–1），充气顶着方块 Round 5.1、Donut 2.4、Treble 3.1 次/秒。Treble 充气到 MAX 时显示的墙没有凹陷、穿过方块（暂停标出），已查，见下条。
  - 自身接触的 CCD（BB-D56，同日稍后）：上述被拒与 Treble 在 MAX 显示不凹的墙同源。带追踪的诊断版看到：Treble 一路充气时的凹陷每次只解 0.1 s、未收敛但已偏倒；到 21 L 求得的墙穿过自身被拒，改从不凹的墙把方块推入，丢了偏倒，25 L 与 MAX 两次推入也穿过自身，MAX 显示不凹的墙。穿过的三角形对在未凹的墙上相距 11–65 mm，不是被排除的近对；原因是自身接触的加性 CCD 至多 60 个子步，用尽时放行余段。倒伏中折处的膜被压到纳米级、相对滑动毫米级，60 个子步远走不完。只改为停在走到处，求解会在折处停住（Treble MAX 每轮 2–4 次迭代、墙不再变）；改为子步用尽时按四点共面的三次式精确检查余段（Provot 1997）。道具对的同一放行试改后，倒伏时墙沿方块滑动的步被截到千分之几，按压 2 mm 51 次迭代只凹 1 mm，而道具是实体、穿入在步后的能量里即被退回，故道具对不改。
    - 结果（release 诊断版，负载 9–14）：三族 `--offscreen-round-open-check`、`--offscreen-shell-open-check` 通过（Donut 首次因自由方块 2 s 内只转 4° 未过，单独重跑两次通过；同负载下改前程序同一检查另有 BX-50 两项未过）。5 L/s 充到 MAX 顶着方块：穿过方块的帧 Treble 209 → 0、Donut 203–206 → 0，MAX 后 Donut 240 → 0，暂停不再标出；墙压在方块下、在颈部倒向一侧。仍未收敛：Treble 表压 43 kPa（无接触墙 4.4 kPa）、Donut 31–32 kPa（20.4 kPa），盒受力读数 10⁵–10⁶ N 是未收敛态的障碍读数，静止续解 10 s 不变。Round 同项弯倒 297 → 320 mm。按压、深压、拖动数字与改前相近。
    - MAX 顶着方块停住的原因（同日追踪 Treble MAX 后的续解，诊断版，负载约 12）：牛顿步要走 15–20 mm（截到 5 mm），而接触 CCD 只放行其 0.05%–0.9%，每次迭代墙只动 2–25 µm，残差不降反升（5.8×10⁷ 到 10⁹–10¹⁰）。倒伏判据也不触发：它只看凹陷是否远超道具伸入深度，墙紧贴方块时两者相等。推测主因是自身接触的 Hessian 只取每对各节点的对角块（BB-D54，因稀疏模式按网格固定），牛顿看不到贴在一起的两层膜须一起动，步向一再把接触对往一起推，再被 CCD 截短。改法候选：IPC 通行的整对 Hessian（投影为半正定，稀疏模式随接触对变），或按最小间隙调高障碍刚度（Li 等 2020 的自适应刚度）。属求解器结构改动，未做；复查条件同 BB-D56。
  - 受压单元的 Hessian（BB-D57，同日稍后）：追踪改正了上条推测。MAX 顶着方块停住的主因是被压扁的三角形（面积比约 0.08）弹性 Hessian 的负曲率（单元最小特征值 −10⁵ 到 −7×10⁵）：分解因此被拒，阻尼升到平均对角的 50–5000 倍，整面墙每步只走微米级，墙跟不上气体；只把自身接触换成整对 Hessian、膜不处理，MAX 不变。改为：分解拒绝未滤波的矩阵时，先把受压三角形的初应力项滤成半正定（负主应力取绝对值）、从无阻尼再试，该次求解余下都用它，仍被拒才加阻尼；不被拒的求解与原来相同。试过未用：IPC 整对自身接触 Hessian（接触集合一变就要重做符号分解，约一次数值分解的时间，Round、Donut 反而变慢）、处处置零或处处取绝对值的滤波（Treble 的 BX-50 自由方块不稳）、自适应障碍刚度（无改善）；数字见 BB-D57。
    - 结果（release 诊断版，多与改前程序同时跑，1 分钟负载多在 10–42）：三族检查最近一次均通过，道具刚体、离屏、操作历史检查通过。Treble：MAX 顶着方块表压 47.4–60.6 → 35.5–37.2 kPa（无接触墙 4.36 kPa），仍未收敛；深压改前 40 mm 穿过方块，改后 40 mm 不穿、60 mm 穿过；拖到 8 mm 后的凹陷三次中两次与从未凹墙新解一致（改前 0 次）。Donut：深压改前 80 mm 穿过，改后到 200 mm 不穿；MAX 34.9 → 32.5 kPa（无接触墙 20.4 kPa）。Round 与改前相同，只是改后 5 次中 1 次在 MAX 显示铺在方块上的墙并穿过方块（其后 3 次未再现，原因未追踪）。按压、拖动、充气速率在负载噪声内。数字见 BB-D57。未上屏。
    - 余下：MAX 顶着方块仍未收敛，属跟踪问题（两次 0.1 s 求解间气体增约 1 L，牛顿每次只走 2–4 步、每步截到 5 mm），改法涉及 BX-49，待定（BB-D57）。BX-50 外压一项在 Treble 上偶尔给出 0 个道具的凹陷，原因是该项按当时显示的墙顶定压入深度，见 BB-D57。Round 在 MAX 偶发铺在方块上的墙，再现时追踪（已查明并修正，见下条）。
    - 充气顶着方块的跟踪与 Round 铺平穿盒（BX-49，同日稍后，release 诊断版，取舍见 B 区 BB-D61）：
      - Round 铺在方块上的墙：某次求解失败后从不凹的墙重来，方块先沿法线退出到墙外（退出距离从 1 mm 倍增，174–200 mm 的伸入要退 256 mm），再由弹簧拉回，每步至多 5 mm，至少 51 次迭代；Round 每次迭代 33–100 ms，1 s 时限内走不完。求得的墙只避开了半途的方块，却与原处的方块一起显示，于是铺平、穿过方块，之后从这堵墙起算也收不回。改为：推入未到位的结果不显示，保留正在显示的墙与它的气量（泵在此等），下次从推到处接着推；累计 6 s 求解仍未到位时照旧显示推到的结果，泵不会停住。场景发布的气量改取结果对应的气量，显示的墙与气量始终是同一状态。
      - 再现与验证（追踪版在 MAX 附近每次求解以 1/4 概率丢掉起点，负载 55–60）：改前续解 516 帧中 347 帧穿过方块，显示凹 65 mm（新解 300 mm），暂停标出；改后两次丢起点都分 4–5 次求解推到位（方块离原处 196 → 136 → 94 mm 等），1200 帧 0 穿，暂停不标出。
      - Donut、Treble 在 MAX 不收敛的原因（追踪 5 L/s 充气，负载 6–20）：每次迭代截短步长的是自身接触 CCD，不是方块：Donut 的迭代中自身接触截短 510 次、方块 45 次、不截 82 次，Treble 397、39、38 次。Donut 约 15–16 L、Treble 约 17.6–19.6 L 起残差由约 10³ 跳到 10⁵–10⁸ 后不再下降；紧贴的自身接触对（间隙 10⁻¹¹–10⁻¹⁰ m，Treble 一次 11 对中 9 对为边–边）在方块正下方的折处（Treble 离地 418–445 mm），被夹在方块与充气的膜之间；牛顿步要走 4.5–5 mm，其中使这些对靠近的分量约 0.4 µm，远大于间隙，CCD 只放行 1%–5%。
      - 试过未用（数字见 BB-D61 ④）：按残差停住气量（墙未到位时泵等墙）使充到 MAX 慢 7–30 倍，墙只多跟踪一段后照样卡在同一折处；把牛顿步中使自身接触对靠近的分量投影掉，Treble 更差。
      - 前后对照（`--offscreen-round-open-check`、`--offscreen-shell-open-check` 完整检查，改前程序与改后程序先后各跑一次，5 L/s 充到 MAX 顶着方块）：

        | 族 | 改前（负载） | 改后（负载） |
        |---|---|---|
        | Round | 615 帧到 MAX，表压 3155 Pa（+109），凹 177 mm，11.6 N；穿盒 0／续解 0；显示凹陷每秒 3.7 次，求解中位 247 ms、1 次迭代（56–112） | 607 帧，3054 Pa（+8），在颈部倒伏凹 467 mm，1.6 N；0／0；每秒 4.4 次，201 ms、2 次迭代（10–24） |
        | Donut | 362 帧，31.9 kPa（+11.5 kPa），64 万 N 读数；0／0；每秒 5.4 次，165 ms、4 次迭代（98–24） | 374 帧，41.7 kPa（+21.4 kPa），77 万 N；0／0；每秒 4.6 次，180 ms、2 次迭代（24–72） |
        | Treble | 413 帧，42.9 kPa（+38.5 kPa），254 N；0／0；每秒 2.3 次，227 ms、1 次迭代（80–125） | 431 帧，43.9 kPa（+39.5 kPa），445 N；0／0；每秒 2.5 次，215 ms、1 次迭代（72–80） |

        Donut、Treble 充气途中没有推入（追踪里唯一一次推入是检查自己的新解参照），本条改动不经过它们的这一段。Donut MAX 表压改前两次 30.7、31.9 kPa，改后两次 41.7、41.8 kPa（一次为追踪版）；按代码路径两者相同，推测差别来自时序（未收敛的墙随每次 0.1 s 求解走到哪而不同），样本少，未再细查。Round 倒伏与否随时序变化（BB-D56 同项 297–320 mm）。
      - 检查（15:04–15:30）：改前程序三族完整检查通过（负载 24–125）。改后程序第一次 Donut 通过（负载 24–72）；Round（负载 10–24）BX-50「free 撤回重做后充回 Normal」有 132 帧穿过腔内方块而未过，Treble（负载 72–80）BX-50 free 三段与外压一项未过；两族重跑（负载 80–125）都通过。这几段只有腔内的自由方块（按重量或作刚体），没有推入弹簧，结果都按到位处理、发布的气量与请求相同，不经本条改动，按「先重跑一次」处理，未改代码。重跑时 Round MAX 3220 Pa（+174 Pa）、盒受力读数 15.7 kN（未收敛态的障碍读数，前两次 11.6、1.6 N），Treble 37.8 kPa（+33.4 kPa）、92.6 N，穿盒均 0。`--offscreen-action-history-check ContactPads.usdz` 通过（负载 125）。
      - 余下：Donut、Treble 在 MAX 顶着方块仍卡在自身接触折处，表压按显示的墙体积算，高于平衡（无接触墙 Donut 20.4 kPa、Treble 4.36 kPa）；墙与气量一致、不穿方块、泵不停。显示的墙没有凹陷（墙未碰到方块）或有自由道具时，推入未到位仍照旧显示推到的结果。未上屏。
  - 余下：仍未达每秒 30 次；倒伏中的求解要几十次迭代，需更好的起点或更少的迭代；颈部画法仍用已认可的形状（Pending-Decisions 18，长期由物理决定）。
  - 未验：未上屏。
- 打开项目时重新拟合的进度（2026-12-05，交叉操作复查）：这台 Mac 上没有充放气气球的拟合缓存时（换了电脑、清过缓存、程序更新了推导号），打开含 Donut、Treble 的项目或「重新关联…」要重新拟合 1.5–3 分钟，原先这期间界面没有任何提示，像是卡住。现在工具栏显示与导入相同的进度，如「本机无拟合缓存，重新拟合 Treble，需几分钟：拟合材料，第 12 轮」；有缓存时不出现。同一项目里多只同一交接包的气球按顺序恢复，第二只读第一只刚写的缓存，不会重复拟合。缓存文件先写临时文件再改名，中途退出不会留下半个文件；导入中取消，拟合在下一轮停下。验证：诊断版 `--offscreen-shell-open-check`（Donut，存档重开走改过的恢复路径）与 `--offscreen-check` 通过；冷缓存时工具栏的显示只编译过，未在前台看过。
- 充放气气球的写实材质（BX-05 × BX-42／BX-43，2026-12-05；取舍见 B 区 BB-D34）：
  - 菜单：检查器「写实静帧材质」与「摄影」菜单里，Round v11、Donut、Treble 解开态气球可选「预览外观（不透明）」（默认）、「透明膜测试材质」、「Round P柔亮粉色」和「自定义参数」。Round Normal H 不提供，它靠一份载体网格上逐面标注的角色。自定义参数从红色乳胶开始（与预览同色，不透明度 0.55，折射率 1.52，粗糙度 0.35，膜厚「按模型内外壁」）；这是外观起点，不是实测乳胶。
  - 计算：充放气网格是封闭、朝外绕序的实体：外壁朝外，内壁反向，开口由口沿（Round）或气嘴卷边与接缝（Donut、Treble）封住，壁厚按面积伸长反比变化。写实光追本来就把这种网格当一层乳胶：外壁、内壁各是一次介质界面，两壁之间按吸收计算。气嘴卷边同样当乳胶，不像 Round P 原件那样把卷边当不透明物体（那份面序号只属于 Round P 原件）。CPU 光追不改，只放开菜单、起点和存档。
  - GPU 修正：GPU 光追穿过透光面后，原先从命中点起至少走 64 个末位单位（2 m 内约 7.6 µm）才接受下一次命中。这比充气后的单层壁还厚（Donut 正常约 7.7 µm、MAX 约 4.7 µm），会跳过内壁：两壁之间的吸收一直累到空腔对面，远侧内壁的粉色表面光被吸收掉，膜投影也漏算内壁。首次对照 Donut 粉色，GPU 气球面整体比 CPU 暗约 10/255，>2/255 正常 2.8%、MAX 12.8%。现改为从精确命中点出发，最短距离按离开该面平面 8 个末位单位折算到射线方向，以原 64 个末位单位为上限；膜投影的步进下限同改为 8 个末位单位（参照 Ray Tracing Gems 第 6 章，按表面平面而不是沿射线的固定距离偏移）。
  - 存档：预设记在摄影配置原有的 `materials`，自定义记在 `customMaterials`。校验原先只许导入物体带预设，现在也许 `roundOpenBalloon`，版本号不变。代价：`93ce6fb` 到本改动之间的构建会拒开带预设的充放气气球项目（自定义不受影响；更早的应用本来不认 `roundOpenBalloon`）。移除气球时原本就会清掉它的材质。
  - 验证（release 诊断版，`--offscreen-photo-gpu-check <目录> round.usdz --only open- --open-balloon <交接包>`，三个交接包从主工作树只读；布景为地面、后墙、七根竖条，摄影灯光与膜投影开）：
    - 菜单、自定义起点、改粉色参数后仍按内外壁、撤回与重做、保存后在新会话重开（气球与预设都在）均通过，项目 3.27–3.29 KB。默认预览外观下 1420–2251 条光线停在气球上、不穿壁。网格有符号体积在 N 与 MAX 都为正、几乎不变：Round 2.974／2.962 cm³，Donut 1.948／1.949，Treble 2.621／2.624。
    - 透过气球两侧四层壁、打到后墙的光线（每组 900 条以上；色比为出射相对入射）：

      | 气球 | 状态 | 乳胶路程 | 粉色 G/R | 粉色 B/R | 红色起点 G/R |
      | --- | --- | --- | --- | --- | --- |
      | Round | 正常 | 17.0 µm | 0.9889 | 0.9931 | 0.9426 |
      | Round | MAX | 10.9 µm | 0.9929 | 0.9956 | 0.9629 |
      | Donut | 正常 | 15.4 µm | 0.9900 | 0.9938 | 0.9481 |
      | Donut | MAX | 9.5 µm | 0.9938 | 0.9961 | 0.9674 |
      | Treble | 正常 | 17.5 µm | 0.9886 | 0.9929 | 0.9410 |
      | Treble | MAX | 9.7 µm | 0.9936 | 0.9961 | 0.9668 |

      松弛态 P 的壁厚得多（Round 675 µm、Donut 483 µm、Treble 499 µm，粉色 G/R 0.64–0.73）。充到 MAX 时透光色调确实更浅。但粉色预设的观感主要来自每次进入界面 0.91 的表面散射份额，它不随壁厚变；透见的背景只占约 0.7%，所以整只气球的颜色几乎不变（Donut 透到后墙的像素均值正常 (227.7, 158.3, 180.9)、MAX (222.5, 154.8, 177.0)）。若要变薄在外观上可见，需把散射改成随厚度的体散射，会改 Round P 已记录的外观，留给用户决定。（2026-12-06 用户要求随拉伸变化，已改，见本条「不透明度随拉伸」。）
    - CPU 对 GPU（960×640，流畅、均衡、标准、导出四档）：p99 全为 0；>2/255 Round 0.0005–0.0007%，Donut 0.0003–0.0015%，Treble MAX 0.0011–0.0029%、正常 0.037%（集中在上环的眼底一小片，正常态的眼近乎闭合、两侧内壁几乎相贴，单精度与双精度的穿越次序不同）；>8/255 都不超过 0.002%。标准档 GPU 136–329 ms，CPU 5.2–8.1 s。
    - 既有场景（三灯棚拍、Round P 近景）新旧着色器的 GPU 帧 99.999% 以上像素逐位相同，最大差 4/255（1 个像素）；对 CPU 仍是 p99 0，>2/255 不超过 0.0037%，与改前相同。
    - 看过的图：三种气球粉色正常与 MAX 的 GPU 标准档与差异图、红色起点与预览外观的 CPU 证据图、Treble 眼底差异处的放大。
  - PSD 分层与物体导出（2026-12-05）：`--offscreen-photo-gpu-check <目录> round.usdz --layers --open-balloon <交接包> --only open-<族>-pink-<态>` 对穿「Round P柔亮粉色」的 Round v11、Donut、Treble 正常态和 Round v11 MAX，在 CPU、GPU 上各写完整 PSD、单物体紧裁 PNG、合并 PNG、画布物体 PSD 和逐物体紧裁 PSD 并逐层比较；另用同一请求在导出尺寸 960×640 上的 CPU 光线证据取轮廓（首个界面落在气球上的像素），其中最低 1 cm 记为气嘴，穿过四个界面（前后两层壁）的记为透过两层壁。结果：
    - 气球在每个文件里都有自己的非空图层；完整 PSD 与画布物体 PSD 中该图层（透明度×蒙版）在两种设备上都盖住 100% 的轮廓、气嘴和透过两层壁的像素，轮廓内平均透明度 0.997–0.998；轮廓外另有 208–323 个覆盖像素，即轮廓边缘的子采样覆盖（紧裁 PSD 与 PNG 的覆盖像素数正好等于轮廓加这些边缘像素）。紧裁 PSD 与 PNG 尺寸等于轮廓外框（±2 px）：Round 正常 190×236（轮廓 30612 px，气嘴 44，两层壁 30583）、Round MAX 256×388（62415／44／62400）、Donut 213×240（35933／56／35920）、Treble 183×238（22680／38／22669）。看过三种正常态 GPU 单物体 PNG 与 Round 合并 PNG：轮廓完整，气嘴细颈在内，Donut 中孔透空。
    - CPU 对 GPU：Round、Donut 的气球图层 p99 0、最大 1/255、>2/255 为 0；Treble 气球图层 >2/255 131 px（0.30%）、最大 8/255、>8/255 为 0，合并 PNG >2/255 0.037%，与上面写实静帧对照里 Treble 正常态眼底那一片相同。合并 PNG >2/255：Round 正常与 MAX 0.0007%、Donut 0.0015%；>8/255 都不超过 0.0015%。各文件 GPU 0.2–1.0 s，CPU 6–58 s。
    - 未查：Donut、Treble 的 MAX 态（场景已在诊断里，`--only open-` 即可一并跑）；镜头效果、照片背景或遮挡物前后关系下的气球图层；真实窗口里的导出操作。
  - 未做：真实窗口里的材质菜单与编辑器操作；人眼验收。轻量预览不受影响（材质只作用于写实静帧）。
  - 不透明度随拉伸（BX-56，2026-12-06，`1b4eb8c`；取舍见 B 区 BB-D58）：「不透明度」（每次进膜的散射份额）改按当处的真实壁厚变化，s(h) = 1 − (1 − s₀)^(h/h₀)，h₀ 为 Round v11 正常态壁厚的面积加权中位数 7.44 µm。充得越大、膜越薄越透；放气的厚壁几乎不透。照片网格逐顶点带壁厚，CPU 与 GPU 同式。检查器「不透明度」的说明写明此值对应正常充气的壁厚。薄膜模式、静态气球、导入模型不变。
    - 壁厚（面积加权中位）：Round 正常 7.44、MAX 4.54 µm；Donut 6.76、4.39；Treble 8.07、4.38。按此「Round P柔亮粉色」单层透过的份额由正常约 9%（Donut 11%、Treble 8%）到 MAX 约 23%（Donut 25%、Treble 25%）。
    - 验证（release 诊断版，`--offscreen-photo-gpu-check <目录> round.usdz --only open- --open-balloon <交接包>`，三族，负载 12–40）：通过；新增要求 P 的厚壁几乎不透光（透过两层壁到后墙的光线 Round 6、Donut 9、Treble 20 条，正常态 1254、1474、946 条），并报告面积加权壁厚。透过两层壁的像素均值（后墙为蓝灰）：

      | 气球 | 正常 | MAX | 改前正常→MAX |
      | --- | --- | --- | --- |
      | Round | (216.1, 150.9, 173.2) | (206.6, 145.8, 168.5) | — |
      | Donut | (227.6, 158.4, 181.0) | (215.8, 152.1, 175.3) | (227.7, 158.3, 180.9)→(222.5, 154.8, 177.0) |
      | Treble | (216.3, 151.6, 173.9) | (208.1, 146.9, 169.8) | — |

      正常态与改前几乎相同；MAX 透出更多后墙，变化约为改前的 2–2.5 倍（此布景后墙较暗，所以变透显为略暗、偏蓝；亮背景前则显为变浅）。CPU 对 GPU 四档 p99 全为 0，>8/255 不超过 0.002%，与改前相同。`--offscreen-action-history-check` 通过。
    - 未做：人眼看观感；明亮背景（窗、白墙）前的对照；PSD 分层下的气球图层（`--layers`）本次未跑。
- 2026-12-03 需求对照（A 区与代码）找到的缺口，按用户影响排序：
  （这是 2026-12-03 的快照，已被后文各条取代，不代表现状。）
  1. ~~未固定气球上的持续施力、塑形与锚点（BX-33、BX-07）~~ 已做，见下方「自由气球的持续施力、塑形与多锚点」。
  2. 写实材质只给导入 USDZ，内置气球、球体、方块不可选，也没有可调参数（BX-05）。
  3. ~~VRM 动作只能拖到某一时刻~~ 已做：每人可播放、暂停、循环、变速（0.25–2×），由显示时钟驱动，不受全局物理暂停影响，人物发束暂停照旧；照片取当前帧；循环与速度可撤回并随项目保存（默认值不写入，旧文件不变）。用用户提供的 Alicia 0.51、VRM 1.0 Twist 和生成的 VRMA 离屏验证。播放中项目显示为未保存的问题已修（见下文「VRM 动作播放不再让项目显示为未保存」）。
  2. ~~写实材质只给导入 USDZ，内置气球、球体、方块不可选，也没有可调参数（BX-05）~~ 已做，见下方「写实材质与多灯」。
  3. ~~VRM 动作只能拖到某一时刻~~ 已做：每人可播放、暂停、循环、变速（0.25–2×），由显示时钟驱动，不受全局物理暂停影响，人物发束暂停照旧；照片取当前帧；循环与速度可撤回并随项目保存（默认值不写入，旧文件不变）。用用户提供的 Alicia 0.51、VRM 1.0 Twist 和生成的 VRMA 离屏验证。已知：播放中项目显示为未保存（时间每帧变化）。
  4. ~~拖入照片与 `.vrma` 被拒~~ 已做：图片进入照片背景导入（含按 EXIF 调整相机），`.vrma` 给选中或唯一人物，多人时选人；同批顺序为项目→资源→姿势与动作，可撤回。
  5. ~~快捷键~~ 已做：G 移动、R 旋转、小键盘 . 与 F 聚焦、小键盘 4/6/8/2 以 15° 环绕、P 暂停／继续（不用空格，避免与全键盘控制按空格按下按钮冲突）、⌥⇧Z 作画参考视图；均可在导航设置改绑，文字框聚焦时不触发；Delete 删除整个多选，一步撤回。
  6. ~~作画参考的干净视图~~ 已做：视口工具栏铅笔按钮与「视图导航」菜单，隐藏地面、网格、把手、穿模描边和标记，只显示模型；作为偏好记住，不改场景、历史和摄影。
  7. ~~多个独立灯（交接待办所列，A 区未明写）~~ 已做，见下方「写实材质与多灯」。
  已确认实现：HEIC／JPEG 质量与 PNG 三档记忆，EXIF 开关记忆，EXIF 相机匹配可撤回，手填分辨率与「应用窗口尺寸」，七项高级散景，写实与 HDR 开关，固定气球持续施力五要素，锚点启停与重定位，VRM 多锚／局部力／发束暂停／姿势匹配／表情视线，移除物体，合并把手开关，BalloonSpace 图标，导航预设与 Mouse 4，历史面板，项目文件与内嵌，Quick Look，BX-38，逐件固定，预览档，PSD 分层与右键导出，深度编辑。
- 2026-12-03 用户补件：
  - `Docs/BalloonBox-Requirements-Supplement-2026-12-02.zip` 内的现行需求、需求历史、待办与交接需求摘要和仓库现有文件逐字一致，没有新增条目。
  - `Docs/BalloonBox-Balloon-Asset-Transition-2026-12-02.zip` 是气球资产过渡包：18 个既有静态载体、2 个只作摄影的艺术候选、真实 4 mm 杆。用户说明气球 3D 物理尚未完成，目前只有这个过渡包。已解压到项目外 `/private/tmp/claude-501/bbwork/asset-transition/`，两个 zip 均未纳入 Git（本机 `.git/info/exclude`）。
  - 核心卷的 `donut.usdz` 即代码白名单里的 Donut P r866（`d8d60e…`），`round.usdz` 为 Round P，`heart.usdz` 为 Heart Normal #2。
  - 包内说明（资产侧，非 A 区用户原话）：各族物理另行交付；现有接触与锚点只对身份匹配的载体有效；新物理不能以静态模型能打开为充分条件；摄影物体（含艺术候选）应可逐件关闭物理，且与「固定」、全局暂停是三种不同控制。
  - 据此，通用局部形变、施力、塑形与锚点改为逐件显式开启，标注「通用近似」，不改既有身份匹配行为，不涉及充放气。
  - 用户随后确认「逐件关闭物理」是本人原话，记为 BX-38；没有物理的气球仍须能参与摄影。下一项由主会话实现。
- 2026-12-03 00:30 调度：用户要求在安全节点收口 Opus subagent，本地 04:20 前由主会话自己做（简单任务可交 sonnet/haiku），之后 subagent 合计不超过 2 个；不在 subagent 中途换更贵的模型。
- 通用气球表面已合入（`f3c3957`）：
  - 每个气球合成一张可变形壳（按原接触索引的顶点与面顺序，单部件网格原样使用，所以 Donut、Round、Heart 的身份哈希不变）。按压、塑形、持续施力、锚点都作用在这张壳上，不再按资产哈希放行。
  - 新的贴合按压（`ImportedSheetPress`）把进入道具的顶点推到道具表面外，周围平滑过渡，适用于任意形状、任意数量的道具。双层壁的两层沿同一按压方向（道具指向气球中部）让开。
  - 除 Donut P r866 外，局部试验膜开关一律标「（通用近似）」，默认关。
  - Donut 封闭气室与双压具、Round Normal H 的持压求解、旧文件的精确回放规则仍按资产身份处理。
  - 项目文件新增可选字段：`sheet`（按压位移）、锚点 `radiusMetres`；含这些状态的文件写为 V21，旧文件照常打开。
  - 真实资产离屏检查（过渡包的 Round P、Heart Normal #2 与内置心形，环形夹具作压具）：Heart Normal #2 和内置心形暂停后都不再被判穿模。Round P（53×87×53 mm）被方块压后暂停仍被判穿模的问题已修（`cef1de7`）。原因有二：
    - 按压上限是中间尺寸的 0.35 倍（18.7 mm），超出上限的顶点被丢掉、回到原位而不是停在上限，压得越深形变越少。
    - 侧壁顶点沿近水平的法线穿过整个道具。
    现在每个进入道具的顶点取「自身法线」与「按压方向」中较短的出路，最多推到壳中线并在那里保持。
  - **剩余问题：**
    - Round P 的施力区和按压边缘的包围盒相差 0.23 mm 重叠，按既有规则施力被隐藏。
    - 性能：真实资产被大道具深压时，单步 p95 在 debug 下约 1.8 s。最慢的是停稳后的一次整壳穿模复核：按最大位移统一放大全部节点包围盒，Round P 上需 9 s。下一步按移动后的顶点重算节点包围盒，并用简化代理计算按压。
  - 26 万三角面的致密球被大道具拖压时，物理每步 p95 约 26 ms，达不到接触 30 FPS；需要简化代理。
- 贴合按压性能已提交（`6d55e2c`、`b9af00a`，检查 `775fb7c`）：
  - 停稳与暂停的穿模复核改用 `ImportedRigidContact.Deformation`：按移动后的顶点重算每个节点的包围盒，不再按最大位移统一放大；此模式下壳的包围盒还在道具自身坐标系里再比一次（倾斜的大道具在壳坐标系里的包围盒会罩住小气球的大半）。只用于通用贴合按压：压具停稳后的复核每次建一份；暂停判定每个贴合壳建一份，壳的显示顶点不变时拖动道具复用。Donut、Round 及其他调用仍用原来的统一放大查询。
  - 共用窄相加速，结果不变：一对三角形里壳的三角形整个落在道具三角形平面一侧（超出容差）时，跳过相交、接缝、共面三项（按同一量度这三项必为假）；已检查面的集合改为数组；包含探测不再分配数组。
  - `ImportedSheetPress` 改为稀疏集合上的稠密数组（槽位、位移、速度、目标推量），边缘最短路用用后复位的稠密暂存；场景和局部膜原地推进，不再每步复制整张顶点数组；进入道具的顶点的出射射线和位移后法线用 `DispatchQueue.concurrentPerform` 分核计算，每个顶点只写自己的槽。积分、移除规则、边缘衰减和保存格式（逐顶点运动）不变，旧 `sheet` 状态照常读入。四种配置下保存的按压运动与改动前逐项相同。
  - 实测（release 诊断版，`--offscreen-balloon-surface-check`，环形压具压内置心形，方块压导入壳，压入 3 cm，260 步；单步 中位/p95/最大，暂停复核）：
    - 内置心形＋Round P：6.9/39.7/314 ms → 4.5/13.1/36.8 ms；暂停复核 352 → 15 ms。
    - 内置心形＋Heart Normal #2：1.6/11.4/108 ms → 1.5/4.6/12.3 ms；153 → 9 ms。
    - 内置心形＋26 万面致密球：1.7/27.1/90 ms → 1.6/9.0/11.6 ms；133 → 7 ms。
    - 三壳同场（内置心形、Heart Normal #2、Round P）：8.9/45.8/299 ms → 6.0/16.0/46.5 ms，超过 33 ms 的步 30 → 1；暂停复核 438 → 21 ms。
  - 现在的最大一步是恢复物理后的第 0 步（尚未接触，非按压）；按压中最慢的步约 19 ms（三壳）。接触中每步余下的大头是施力、塑形、锚点三层在按压上的合成显示（`ImportedSurfaceForce.makeDisplay`/`publishSurface`、`ImportedSurfaceAnchor.surface(over:)`），本轮未动。按 1/120 s 子步，30 FPS 每帧要跑 4 步，Round P 正被压入时 p95 约 13 ms/步，仍达不到 BX-34；压具停住后每步约 1.5 ms。debug 构建未复测。
  - 检查新增：打印上述计时；要求放大与重算两种查询结论一致、压具再深 3 mm 两者都判穿模；暂停时把压具推深 3 mm 须高亮并挡住继续、放回后清除（BX-23）。施力区不动只在合成显示确实隐藏了施力层时记为已知问题，不判失败。
- 接触中每步开销（BX-34）已提交（`6f5facf`、`9ca555a`、`6e4f9dc`、`af5886c`），结果不变：
  - 恢复物理后第 0 步的 37 ms 来自持续施力的载荷块：原先在第一步才建，Round P 的密网格上约 28 ms。现在设定或恢复施力时（暂停中）就建好，第一步按同一键取用；建块不再为盒内每条边建数组，先剔除脚印外的面。
  - 显示合成：按压上的施力/塑形层和锚点两段合成都记住所用的层表面。层未重新发布时按编辑存储复用，场景比较也在同一存储上直接结束。锚点改用稠密槽位读写；贴合按压发布时记下编辑包围盒，供各层分离判定。
  - 施力显示：用开放寻址的序号表代替字典查找，法线分核计算（每个顶点按原面序求和，数值不变）。移动顶点和块帧未变时保留已发布的显示，显示包围盒在发布时定下。
  - 贴合按压的推量搜索按道具自身朝向剔除节点和面（余量远大于舍入；倾斜方块的轴对齐包围盒罩住 Round P 约 10 万顶点，盒内约 3 万）。叶子分核读取，首次相遇仍按原顺序保留；出射射线复用遍历栈。边缘最短路用缓冲指针索引，堆按相同比较下沉，等距的出堆顺序不变。
  - 核对：两组配置保存的项目（UUID 归一后）、全部摄影图和视口图与改动前逐字节相同，检查全部通过（屏幕可出图的时段视口截图也通过）。致密球、三壳同场和刚体道具检查的结果同样一致。
  - 实测（release 诊断版，同上检查，与改动前同机交替各 3 次取中；单步 中位/p95/最大）：
    - 内置心形＋Round P：4.96/14.10/37.5 ms → 2.82/7.94/11.7 ms。
    - 内置心形＋Heart Normal #2：1.58/4.58/12.1 ms → 0.22/2.52/5.3 ms。
    - 单次：致密球 1.73/8.95/11.8 → 0.34/6.59/7.6 ms；三壳同场 6.16/17.29/46.6 → 3.07/9.63/12.0 ms。
  - 现在 Round P 的最大一步是压具停稳后的一次穿模复核（约 11.7 ms，一次性）；正被压入时每步约 8 ms，其中边缘最短路约 2 ms、推量搜索约 2–3 ms 仍有串行部分。三壳同场 p95 仍超过 8.3 ms。检查逐步合成显示；应用内每帧只合成一次，4 步一帧的实际开销低于 4 倍单步。
  - Donut 双压具、封闭气室在新合成之前返回，Round Normal H 的求解未改；但本机没有覆盖这些载体的现行离屏检查，未复测。未采用静置时降低保持积分频率（会改变保存状态）。debug 构建未复测。
- 性能第二轮已合入：
  - 检查器的位置与旋转改为自读姿态的 AppKit 小字段。人物与物体一样拆分结构与姿态；摄影工具栏只读身份；刚体对之间先比包围盒再复制。
  - 隐藏窗口实测主线程中位：拖动物体 7.5→0.8 ms，拖动 VRM 15.6→1.5 ms，8 物体接触物理每 tick 4.9→0.22 ms，44 物体 6.2→0.64 ms，显示写实摄影面板时 6.9→0.21 ms。600 tick 后的终态与改动前逐位相同。
  - 聚焦坐标字段时会全选文字（AppKit 默认行为）。
- 屏幕在 00:49 至 07:0x 期间锁定，RealityKit 不出图，截取视口的离屏检查一直停在「snapshot deadline」。用户解锁后已在 `afe4097` 上补跑并全部通过：`--offscreen-check`、ContactPads `--offscreen-import-check`、`--offscreen-object-png-check`、`--offscreen-fixed-photo-object-edit-check`，以及过渡包 Round P、Heart Normal #2 加内置心形的 `--offscreen-balloon-surface-check`（含视口截图）。视口里 Round P 顶面压平、Heart Normal #2 顶部压平且侧面有施力凸起，与摄影顶点一致；压平区边缘略有锯齿。以下检查在基线就失败、尚未查：`--offscreen-action-history-check`（运行中撤回相机后的检查点）；`--offscreen-vrm-limb-history-check`（生成的测试人物没有脚趾骨）。
- BX-38 逐件物理开关已实现：
  - 检查器「参与物理」、场景列表右键「退出物理／参与物理」，列表行用 ⊘ 标出。
  - 退出物理的物体保持姿态，不作物体也不作障碍，不参与膜与按压，暂停穿模判定忽略它；缺件时也不挡物理。3D视口和摄影照常显示。
  - 开关记入撤回历史；项目文件只在关闭时写 `physicsOff: true`，旧文件和旧版应用不受影响。
  - VRM 人物不提供此开关，已有独立的发束暂停。Donut 双压具试验绑定的气球与压具须先移除试验，才能退出物理。
  - 离屏检查：退出物理的未固定方块在重力下不动，上方方块穿过它落到地面；恢复后重新支撑；文档字段写读正确。
- 前台帧率实测（BX-30/34，2026-12-03 08:56，release 诊断版）：
  - 新增诊断命令 `--onscreen-frame-rate <输出目录> [round.usdz] [heart.usdz]`（仅 `BALLOONBOX_OFFSCREEN`）：在主屏前台打开约 1600×1000 pt 的真实工作区窗口（视口 1215×948 pt，2430×1896 px），每个场景预热 1 s、测 5 s，共约 40 s 后关窗退出。合成鼠标经 `window.sendEvent`、每个显示刷新一次；用户本人的输入在测量期间被丢弃（本次为 0）。
  - 计量：渲染帧＝ARView `postProcess` 回调（加一次直通拷贝），另记该命令缓冲的 GPU 完成时刻和 `SceneEvents.Update`；窗口 `CADisplayLink` 记录主线程实际服务的刷新及每次刷新间的主线程 CPU。本机 M1 Pro 内建屏最高 120 Hz，渲染不在主线程。
  - 结果（渲染 FPS；帧间隔 中位/p95/最大 ms；超 33.3 ms 帧数；主线程刷新 FPS；每次刷新主线程 CPU 中位/p95 ms）：
    - 空闲：59.2；16.9/22.2/26.0；0；55.8；2.5/4.6。
    - 拖动气球本体：58.4；16.9/23.4/26.8；0；29.9；7.4/10.3（5 s 内 150 个拖动事件，气球移动 0.54 m）。
    - 中键环绕：58.3；16.8/22.3/25.1；0；53.6；2.9/5.4（偏航变化 3.2 rad）。
    - 物理接触（内置气球落到固定方块，三箱堆叠，两球）：58.0；17.5/23.2/26.0；0；29.9；7.8/9.9。
    - Round P 局部试验膜、方块 0–3 cm 往复压入：54.8；18.7/36.0/43.7；30；34.2；14.9/24.5。
    - Heart Normal #2 同上：58.8；15.7/28.3/34.6；1；22.5；13.1/17.5。
  - 解读：RealityKit 在各场景都按约 60 FPS 出图，GPU 完成同速，渲染不是瓶颈。拖动和物理接触时主线程只服务了约 30 次/秒刷新（拖动事件和物理发布都按此频率），即画面虽 60 帧，内容每秒只更新约 30 次，BX-30 的拖动未达 60；环绕基本达标。BX-34 的 30 FPS 在出图层面达到，按压真实资产时主线程每次刷新 CPU 中位 13–15 ms、p95 达 24.5 ms，内容更新 22–34 次/秒，处在边缘。最大余项是主线程每次刷新的工作：拖动约 7 ms（隐藏窗口测得每事件 0.8 ms，差额应在前台的提交与布局），按压时再加上贴合按压与合成显示。
  - 局限：只跑一次；ProMotion 下 `>16.7 ms` 计数受抖动影响，另记超 20.8/41.7 ms 的计数；主线程「醒着」比例由运行循环观察者估计，空闲时也近 100%，不可用；直通拷贝略增 GPU 负担；按压中的方块由 `setPosition` 移动而非鼠标拖动；未测 debug 构建和外接屏。
- 自由气球的持续施力、塑形与多锚点（BX-33、BX-07）：
  - 塑形在气球自身坐标中，固定、自由、退出物理都显示并随气球移动。解除固定不再停放持续力：它照常局部变形，合力加在作用点（随气球转动的跟随力），产生漂移和转动。旧档在自由气球上停放的力保持停放，检查器可「恢复施力」。
  - 启用的锚点以软点约束（5 Hz、临界阻尼，Box2D soft step）把锚定材料点拉向目标，产生力和力矩；局部膜补足剩余差距。一个锚点可绕它摆动，两个以上稳住朝向。每个气球可有多个锚点，检查器为锚点列表，视口每个锚点一个标记。Round Normal 持压求解只在恰好一个锚点时运行。
  - 工程估计（`FreeBalloonDynamics`）：有效质量 = 1.5×排开空气 + 14 g/m² 乳胶皮；球体阻力系数 0.47；转动阻尼 1.5/s 加形阻；接触去掉 18% 转速。只在有力、锚点或转速时启用，无驱动的自由气球沿用原预览下落。新施力草稿在自由气球上默认 2 倍预览重量。
  - 项目 V22：自由气球上的力、气球转速、一个气球多条锚点记录时才写 V22；其余场景版本和字节不变，旧档照常读。
  - 离屏 `--offscreen-free-balloon-check`（Round P、Heart Normal #2、round_knot、dense_sphere）通过：漂移到墙并停住、压墙时凹陷、偏心转动、单锚点保持（距目标 2.63 mm）并释放后下落、双锚点搬运 100 mm、撤回／重做、V22 存读后续 60 步一致、退出物理不动且保留塑形。固定气球 `--offscreen-balloon-surface-check` 与改动前：数值相同，10 张图逐字节相同，项目语义相同；高负载下计时与基线交替测量无回归。
- VRM 动作播放不再让项目显示为未保存（修正上文第 3 项的已知问题）：播放属于走带而非编辑，关窗、退出、打开与重新载入的未保存判断，对物理暂停时正在播放的人物，改用开始播放或最近一次保存时的动作时间与发束检查点（实测每帧变化的是发束 `presentedOrientations`）；暂停在新帧、拖动时间、其他编辑或物理运行过发束后仍算改动，保存照旧写当前帧。用 VRM 1.0 Twist 和生成的最小 VRMA 离屏验证：保存后播放、暂停再保存后播放、播放中保存、一次性动作播完重播都不算改动；暂停在新帧、暂停时拖动、播放中拖动、播放中运行物理都算改动。
- 大气球导入提速（`37a179a`、`3351b2a`，结果不变）：
  - 刚性接触索引：重合顶点改用开放寻址表焊接，边配对改为按焊接后的较小端点分桶、桶内排序（与原全量排序同序），面与节点改存 32 位，单部件直接共用顶点数组。层次包围盒的大子树分核并行构建，再按原先序拼接，结果与调度无关；划分时顺带求出两半的包围盒。表面的焊接复用同一张表，邻接改为单遍计数并按原面序填充，几何身份哈希的字节流不变。
  - 等价核对（release 诊断版，改动前后各一份临时探针，未入库）：torus、dense_sphere、round_knot 三个夹具和 Core Round P、Core Heart Normal #2、treble_normal_open、donut_normal_r789_open 共 7 个资产，29 项指纹逐位相同：面序、节点、顶点、放置标记与样本，表面焊接、邻接、身份，以及球体接触、放置穿透、近邻顶点、射线经过的面、与球／方块／torus 道具的成对接触与放置判定（含稀疏位移和重算包围盒两种形变查询）、外壁接触。
  - 实测（M1 Pro，release 诊断版，读入加视口准备；改动前后交替各 5 次取中位，同机其他会话负载 19–30）：
    - Round P（27.9 万面）：0.765 → 0.726 s；峰值 RSS 327 → 309 MB。
    - Heart Normal #2（74.1 万面）：1.543 → 1.469 s；826 → 819 MB。
    - treble_normal_open（195.7 万面）：1.778 → 1.493 s；888 → 768 MB。
    - donut_normal_r789_open（342.4 万面）：3.259 → 2.556 s；1485 → 1311 MB。
    - 其中索引构建 62→31、144→73、488→269、983→456 ms，表面 23→9、69→23、227→100、475→222 ms（3 次取中位）。剩余主要是 USD 读入与网格提取，未改。
  - 合入 `claude/audit-and-dev` 后 `--offscreen-balloon-surface-check`（torus 压具，Round P、Heart Normal #2）与 `--offscreen-prop-rigid-interaction-check` 通过；当时同机负载约 170，计时无参考意义。debug 构建未复测。
- V20 物理状态、跨接触恢复与演员独立状态（BX-14、BX-25、BX-07、BX-38，2026-12-03）：
  - 用临时离屏探针（未入库）在 debug 诊断版逐项核对，输入为 Alicia 0.51、VRM 1.0 Twist、过渡包 Round P、ContactPads 和内置心形。以下无丢失：同一 VRM 导入两人（一人锚点、一人发束暂停）的存开、撤回重做、移除一人再撤回、两人缺件后重联一人；自由方块压住心形贴合按压时运行中存开后继续、跨接触撤回、跳到导入前再重做；缺碰撞 USDZ 重开保持暂停可编辑，重联后继续与连续运行一致；被压的 Round 自身缺件时也一样；BX-38 退出物理的自由、固定、导入和缺件物体存开撤回；含贴合按压、多锚点、自由气球施力和人物锚点的 V22 项目存开再存逐字节相同。
  - 查到并修复两处（`8e55380`，规则记为 BB-D23）：通用贴合按压未停稳时暂停、撤回或重开会被判穿模，挡住继续；重开丢掉停稳时加大的避让，继续后与连续运行不同。修复后暂停中推深 3 mm 仍高亮并阻止继续，重开后也一样。旧版存下的运行中挤压重开后仍会被拦。
  - 历史面板点当前行会回到该行完成时，之后运行的物理随之回退，并取消正在载入的导入。这与文档一致，未改。现有 `--offscreen-balloon-surface-check` 在「压具再深 3 mm 必须穿膜」处失败。那一步只是对模拟结果做几何查询，与本次改动无关；原用的环形夹具已退役，换方块或 4 毫米杆都过不了。
- VRM 作者材质、丢失动作重联与同源多人（BX-07）：
  - 写实静帧的两面布料：作者常用重合的正反两片面做两面布（Alicia Solid 衣裙 512 对、颈饰 2,236 对）。相机射线越过背面后从交点外侧重新起算，会跳过因单精度蒙皮舍入而略近的正面，透出内衬，呈白蓝噪点。现保留交点后方单精度舍入范围内的面，只排除已越过的面。Alicia 背面 900×600 裙摆区与轻量预览的差异像素 14,047 → 1,000（余为边缘与明暗差）。轻量预览和工作区原本正常。`--offscreen-vrm-photo-check` 通过。
  - 材质对照：Alicia（0.x）、Twist（1.0）在轻量预览、写实静帧和工作区按正面、头部近景、3/4、背面逐张查看。Twist 写实与文件自带缩略图的肤色、发色、发顶自发光高光和颈部阴影一致，纹理方向与 sRGB 正确；Alicia 的 BLEND 睫毛、写深度刘海和 MatCap 正常。两件原件都没有 MASK 材质。未做：MToon 描边（两件都有，两种摄影都不画）；0.x 的 `_EmissionColor`/`_EmissionMap` 未接（Alicia 为黑）。工作区沿用 RealityKit 基础 PBR，比 MToon 偏白，取样确认不是色彩空间错误。
  - 丢失动作：重命名时书签跟随文件，照常打开；复制到别处并删原件后显示缺件，人物位置、姿势、表情、发束检查点和动作记录原样保存，缺件时另存再开仍保留。内容不同的 VRMA 按同一指纹规则拒绝。重新关联一人时，同时恢复记录相同 SHA-256 的其他缺件人物，各回到自己的时点、循环、速度和发束，一步撤回。缺件时用「导入VRM动作…」或拖入同一文件也按重新关联处理，不再从 0 秒重来。缺件提示每个文件只列一次。
  - 同源多人：场景列表为同名人物显示位置，同处再加序号，与同名 USDZ 一致。两份 Twist 分别设骨骼、表情、手势、动作和发束暂停：选中行驱动对应人物；工作区 RealityKit 网格与各自姿势逐顶点一致；两种摄影各显各姿；撤回一人的编辑、移除一人、撤回移除及重开都不影响另一人。
  - 测试素材：CC0 动作 `success-cheer.vrma`、`drink-water.vrma`（作者へすい／rerofumi，取自固定版本 voxavatar 转存，SHA-256 与其清单一致），放系统临时目录，未入库。验证用临时离屏程序，未入库。
- 写实材质与多灯（BX-05、交接待办「多个独立灯」）：
  - 材质：除 VRM 外，每个物体（内置心形、球体、方块、导入 USDZ）都可在检查器「写实静帧材质」或「摄影」菜单选材质。导入物体保留三种研究预设，任何物体都可选「自定义参数」：表面颜色、不透明度（表面散射份额）、每毫米吸收颜色与强度、膜厚、折射率、粗糙度；「从预设开始」以现有预设为起点。膜厚可选「按模型内外壁／实心」或「薄膜（指定厚度）」。薄膜每次穿越按双面 Fresnel 反射和膜内吸收计算，光线方向不变；按模型计算时在界面折射，在成对壁间或实心体内吸收。粗糙度使场景反射走确定性 GGX 微面，灯光高光按灯的视角大小与粗糙度合成。内置网格没有法线时按面积加权平滑（方块保留棱）。只作用于写实静帧。
  - 灯光：估计的主光、补光为列表前两行，可开关、不可删除。可添加平行光、点光、面光，也可复制、删除；每盏灯可设方向或位置、面光对准点、颜色、强度、大小和是否投影。主光可复制为独立灯光。写实静帧逐灯追踪阴影，有大小时用 16 点圆盘采样（与主光面积光相同；编辑预览均衡、流畅档减采样，见下文「写实预览按档减少软阴影采样」）；照片接收面按开／遮光比合成。轻量预览在标准、均衡档按 3 像素网格每灯追踪一次硬阴影，角点不一致或深度不连续的格逐像素追踪；流畅档不算阴影。导出始终用标准档（BX-27）；HDR 路径未改（BX-15）。
  - 存档：照片配置新增 `customMaterials`，灯光记录新增 `keyEnabled`、`fillEnabled`、`lights`，均为可选键，只在使用时写入，版本号不变。旧文件照原样打开；旧版应用读新文件会忽略这些键（材质回到预览外观，只剩主光与补光）。撤回走项目快照。
  - 默认输出：未加灯、未改材质时，写实静帧与改动前逐像素相同。轻量预览在开启摄影灯光时多了主光投影（新增的预览阴影），关闭灯光时不变。
  - 验证：诊断命令 `--offscreen-photo-material-light-check <输出目录> [balloon.usdz]`，Round P 用过渡包原件（项目外）。布景为地面、后排竖条、内置心形、球体和 Round P（另设近景机位）。
    - 默认对照：把同一检查的默认部分放进改动前的源码（`claude/audit-and-dev` `5f3ef67`，项目外临时副本）构建。6 张写实静帧逐字节相同，包括无灯、主光与补光、Round P 原材质、柔亮粉色、粉色加透明膜阴影、透明膜无灯。未开灯的轻量预览也相同；开灯的轻量预览不同，原因是新增了主光投影。既有 `--offscreen-photo-lighting-check`、`--offscreen-photo-shadow-check`、`--offscreen-photo-receiver-check` 在两版都通过，全部 PNG 逐字节相同，JSON 只差随机 UUID。
    - 三盏彩灯：红点光在左前，绿面光在右前，蓝平行光在后。480×320 的地面上，开关逐灯投影后有 28,664 像素变暗、0 像素变亮。按失光通道分，红、绿、蓝主导的阴影像素分别为 3,660、4,868、16,332。关掉主光和补光后只剩彩灯与彩色阴影。轻量预览同样逐灯投影，变暗 29,669 像素。
    - 材质：内置心形用红色乳胶 0.1 mm 薄膜，不透明度 0.35。心形像素全部透见后方且不偏折，平均色 (162, 55, 74)。球体用实心玻璃，99% 像素在第一面折射超过 2°，可见倒置的竖条。Round P 用蓝色吸收内外壁，近景 98% 像素透见，平均色 (61, 108, 183)。
    - 存档与撤回：项目写出 `customMaterials` 与 `lights`，版本仍为 2。新会话重开后，材质、灯光和摄影配置相同，重渲染逐像素相同。撤回回到无灯、无材质，并与默认图逐像素相同；重做可恢复。
    - 耗时（同机另有进程）：debug 诊断版整套 61 分钟，480×320 的三灯写实静帧约 6 分钟；release 诊断版整套约 3 分钟。
    - 本轮修正：「透明玻璃」起点原带每毫米吸收，72 cm 实心球几乎全黑，现改为无吸收。吸收强度可直接输入小数。轻量预览阴影原按 3 像素网格插值，边缘呈阶梯，现改为边缘格逐像素追踪。
    - 未验：真实窗口中的灯光列表与材质编辑器操作；照片背景（含深度、接收面）下的多灯；透明膜投影开启时的彩灯；VRM 与多灯同框；HDR 导出回读。
- MToon 描边与 0.x 自发光（BX-07，2026-12-03，`4360f5e`、`94a0bca`）：补上上文「材质对照」未做的两项。
  - 两种摄影为带描边的 MToon 材质在原网格后追加一份外壳：沿顶点法线外推、只画背面（inverted hull）。外壳沿用原网格的纹理坐标、透明模式和所属人物，照片深度、其他物体的遮挡、PSD 物体图层与蒙版及深度输出都把描边算作人物；外壳不投影，不加自发光和 MatCap。三个角宽度都为 0 的面（宽度贴图清零的脸内）不生成外壳，免得与两面材质的背面重合。工作区仍用 RealityKit PBR，不画描边。
  - 1.0 读 `outlineWidthMode`（`worldCoordinates` 为米，`screenCoordinates` 为画面高度的比例）、`outlineWidthFactor`、`outlineWidthMultiplyTexture`（G 通道）、`outlineColorFactor`、`outlineLightingMixFactor`；0.x 读 `_OutlineWidthMode`（1 为厘米，2 为画面高度的 0.5%×宽度，远于 `_OutlineScaledMaxDistance` 不再加宽）、`_OutlineWidth`、`_OutlineWidthTexture`（R 通道）、`_OutlineColor`（sRGB）、`_OutlineColorMode`、`_OutlineLightingMix`。描边色 = 描边颜色 × lerp(1, 表面受光色, 混合系数)。0.x 的 `_EmissionColor`（按 UniVRM 迁移规则视为线性）与 `_EmissionMap` 按 1.0 自发光接入两种摄影和工作区。本机打不开规范网页，公式按 UniVRM 着色器的已知写法实现，未逐行对照原文。
  - 离屏核对（debug 诊断版，临时探针未入库）：两件原件各渲正面、3/4、头部近景和脸部特写，两种摄影都渲。与改前同机位相比，变化只在轮廓、发束边缘、下颌、领口和袖口的细线上（每帧 0.2–1.8% 像素），脸内、眼、口和衣面不变；深度覆盖每帧只多出描边一圈（约 1.2k–3k 像素），没有像素失去深度。Twist 脸部特写的下颌是约 2.4 像素（0.8 mm）的深红线，与自带缩略图一致；发束之间也出线（头发声明了同样的描边），缩略图的头发没有，可能是作者截图时关了头发描边。Alicia 耳、鼻、脸颊为暖棕细线，与缩略图相符。全身取景时 0.5–0.8 mm 不到半个像素，只让边缘略暗。前方方块在两种摄影、人物 PNG 图层和 PSD 人物层里都挡住描边。给 Alicia 头发设 `_EmissionColor` 与 `_EmissionMap` 的临时副本在两种摄影里都发光。
  - 最终诊断版：`--offscreen-vrm-photo-check`（重叠 7,787／7,270，与原记录相同）、`--offscreen-object-png-check` 通过；`--offscreen-vrm-spring-photo`（Alicia）通过，可见像素 11,008（原记录 10,893），12 步变化像素 7,395（原记录 1,471，属另查的已知漂移，未追）。
- VRM 1.0 扩展碰撞器（BX-07，2026-12-06，`c26fac9`，release 诊断版；取舍见 B 区 BB-D59）：
  - 改变：碰撞器写了 `VRMC_springBone_extended_collider` 的平面、内部球或内部胶囊时，原先只读基础形状。导出工具给这类碰撞器写的基础形状只是回退（远处零半径球、极大球），发束因此不受约束，如裙摆穿过地面平面、本应留在内部胶囊里的发束跑出。现在按扩展形状约束：平面把关节球留在法线一侧，内部球与胶囊把关节球留在形状内，平面法线随碰撞器节点按逆转置变换。版本不是 "1.0"、缺形状或数值无效时仍用基础形状。人物锚点的穿入判定同样把内部形状之外和平面背面算作穿入。
  - 依据：规范固定在 `c24d76d` 的 README.ja.md（距离公式、法线默认 `[0,0,1]`）与 three-vrm 3.6.1 的读取规则（只收 "1.0"，球、胶囊、平面依次取第一个）。
  - 核对：`--offscreen-vrm-spring-collider-check` 在原检查后从同一夹具改出两份变体（三束发各挂平面、内部胶囊、内部球；扩展版本写成 "2.0" 的回退变体），生产读取与求解各跑 120 步。挂上的尾点最小余量：平面 −1.1×10⁻⁷ m，内部胶囊与内部球 −2.4×10⁻⁷ m，都在单精度舍入内；未挂的对照越界 0.351、0.148、0.0150 m。回退变体的碰撞器与原夹具逐项相同。原检查部分结果不变（球与胶囊间隙 −1.3×10⁻⁷、−1.6×10⁻⁷ m，胶囊接触点在轴段中点，第 24 步恢复到第 25 步）。同版 `--offscreen-vrm-spring-check`（spring-world，暂停 40.4 s 仍在第 14 步，第 15 步与单步参考最大差 0.57 µm）、`--offscreen-vrm-spring-photo`（Alicia：可见 11,008 像素，12 步变化 7,495、超过 1/255 的 925，与全量回归记录相同）、`--offscreen-vrm-limb-history-check`（Alicia）通过。
  - 未验：没找到用扩展碰撞器的作者原件，只用自制夹具变体；未上屏看。关节半径大于内部形状半径时按零余量处理（BB-D59）。
- MToon 边缘光与 1.0 MatCap（BX-07，2026-12-06，`a8aea5c`，release 诊断版；取舍见 B 区 BB-D60）：
  - 改变：带边缘光的 VRM（0.x `_RimColor`，1.0 `parametricRimColorFactor`）在两种摄影里轮廓处变亮，原先读不到。1.0 的 `matcapTexture` 原先不读，现在两种摄影都画，并乘 `matcapFactor`。边缘光乘遮罩贴图（`rimMultiplyTexture`，0.x `_RimTexture`），并按受光混合系数（`rimLightingMixFactor`，0.x `_RimLightingMix`）与受光相乘：轻量预览取该点白色表面的受光；写实静帧本来不给 MToon 颜色打光，按白光计。1.0 MatCap 按规范并入边缘光项，同受遮罩和受光影响；0.x `_SphereAdd` 仍单独相加。工作区仍是 RealityKit PBR，不画边缘光和 MatCap。
  - 同时补读：1.0 `transparentWithZWrite`（BLEND 时写深度，走 0.x 写深度透明的同一路径）与 `renderQueueOffsetNumber`（写深度时取 0–9，排在 2501 之后）；`KHR_materials_emissive_strength` 及其前身 `VRMC_materials_hdr_emissiveMultiplier` 乘到自发光系数上。
  - 公式（固定版本 `c24d76d` 的 MToon 1.0 规范；0.x 默认值按 UniVRM 迁移规则）：边缘光 = MatCap × matcapFactor + 边缘色 × pow(saturate(1 − N·V + lift), max(power, 10⁻⁵))，再乘遮罩和 lerp(1, 受光, mix)。1.0 默认 power 5、lift 0、mix 1，0.x 为 1、0、0；0.x 边缘色按 sRGB 转线性。1.0 MatCap 坐标按规范缩放 0.495，0.x 保持 0.5。CPU 投影、CPU 光追和 GPU（写实与轻量共用 Metal 材质记录）同改。
  - 核对：公开样本 Seed-san（vrm-specification `c24d76d` 的 samples，SHA-256 `624d0d554bc205bbdc33e22a68a2c3c20edebb3e573011ead8878a65e5329b23`，放项目外，有 3 种材质带边缘光或 MatCap）跑 `--offscreen-photo-gpu-check --vrm`：写实四档 p99 0、最大 7/255、超过 8/255 的像素 0；轻量五档 p99 0、超过 8/255 0.0034%，最大差是光栅边上的孤立像素，去掉边缘光的副本同样有（0.0036%，最大 243）。与去掉这 3 种材质边缘光和 MatCap 的副本同机位比，写实标准档 6,945 像素变化（2,309 超过 8/255），轻量 6,299（1,869），集中在机械臂与关节的轮廓；放大看是轮廓处的细微提亮，脸与衣面不变。Alicia（0.x，无边缘光）写实与轻量的 GPU 对照与此前记录相同（写实 p99 0、最大 5/255；轻量超过 8/255 不到 0.0031%），12 步发束摄影结果也不变。
  - 未验：没上屏；没和 UniVRM、three-vrm 同机位对照；`transparentWithZWrite` 与发光强度只按代码路径确认（手头样本没有写深度的 1.0 透明材质，Seed-san 的发光强度未单独测量）。
  - MToon 仍未做（按可见影响排序）：法线贴图 `normalTexture`（Twist 皮肤和头发、Seed-san 都有；需要切线与 TBN，CPU 两条路径、GPU 写实与轻量都要加，MToon 分段明暗下影响较小）；`shadingShiftTexture` 与 0.x `_ShadingGradeTexture`（需按线性数据取样，GPU 目前按颜色贴图取）；UV 滚动和旋转（`uvAnimation*`、0.x `_UvAnim*`，静帧没有动画时间，0 时刻无变化）；全局光均衡与 0.x `_IndirectLightIntensity`、`_LightColorAttenuation`（MToon 在两种摄影里没有单独的间接光项）；`KHR_texture_transform`。发束方面 `VRMC_springBone_limit` 规范尚为草案、没有样本，未做；`VRMC_springBone` 只收 "1.0"，"1.0-beta" 未收（`VRMC_vrm` 也只收 1.0）。
- 前台帧率第二轮（BX-30/34，2026-12-03 10:30–11:00，release 诊断版，同机前后版本交替各两次；其他会话并行编译，负载均值 30–120）：
  - 剖析：本机只有 Command Line Tools，没有 `xctrace`，用 `sample` 附着前台进程（1 ms 采样本身会拖慢主线程，只看占比，不用其帧率）。拖动和接触时主线程的时间主要在两处：RealityKit 自己的引擎节拍（主线程上更新、生成渲染图并在 `waitForFramePacing` 等待，按屏幕最高刷新率运行），以及 Core Animation 提交里检查器实时坐标字段的文字布局和重绘；SwiftUI 基本不参与。ARView 的 `__preferredFrameRate`、`__enableAutomaticFrameRate` 用独立小程序实测在 macOS 上不改变出图频率，未采用。
  - 修改（结果不变）：
    1. 物理时钟原先每一步后都要空出 8 ms 才接受下一次刷新，步长超过约 8.7 ms 时物理发布就降到每两帧一次（按压时如此；内置气球接触每步仅约 2–3 ms，不受影响）；回退计时器还把长步当作没有刷新，在刷新之间插步。现在只在步长超过一帧（1/60 s）后让出 8 ms，与原计时器「长步后让出」一致；显示链路驱动的步结束前视为链路仍在。子步、时长上限、暂停与恢复不变。
    2. 实时坐标字段原先在每次姿态变化后的下一轮主线程改文字：拖动随 120 Hz 指针事件重排重绘，按压时与物理步挤在同一轮。现在值变化时只标记，由字段自己的显示链路每帧最多刷新一次（≤60 Hz），连续变化时链路不停，静止一帧后暂停；窗口不可见时照旧。显示的数值不变，60 Hz 屏上每帧都更新。
    3. 诊断：每个场景记录字段文字变化次数，按压场景记录「看到新膜形状的刷新数」作为内容更新率。
  - 结果（前→后，两次均值；主线程刷新/s、内容更新/s、每次刷新主线程 CPU 中位/p95 ms）。60 Hz 用仅本进程有效的显示配置临时切到同分辨率 60 Hz，测量进程退出即恢复：
    - 60 Hz 拖动 59.4→59.8，CPU 5.5/5.8→5.6/5.9；物理接触 59.4→59.8，内容 59.2→59.6；环绕、空闲均约 60，不变。
    - 60 Hz Round P 按压：主线程 40.8→57.9，膜更新 28.1→47.7，CPU p95 18.3→14.8，最长帧 32→26 ms，出图 59.9。Heart Normal #2：47.5→59.0，40.5→52.1，p95 11.7→9.6。两次都无超过 33.3 ms 的帧。归因（开关逐项关掉）：按压的提升主要来自字段改为按帧刷新。
    - 120 Hz 拖动 115.9→117.4，物理接触 110.9→114.6（物理内容 57.3→58.0），出图约 118–120。Round P 主线程 67.3→77.2、膜更新 26.4→39.6，但出图 89.5→78.3，两次中一次有 3 帧超过 33.3 ms（最长 38 ms）；本日所有 120 Hz Round P 测次合计，旧版 6 次共 4 帧（最长 52 ms），新版 7 次共 8 帧（最长 38 ms）。Heart 主线程 63.7→68.6，内容 35.6→35.5。
    - 原测的「拖动／接触 29.9」在一次解锁后紧接着的旧版测量里复现：屏幕模式仍为 120 Hz（刷新周期 8.33 ms），但系统按 60 Hz 推进所有显示链路，约 40 s 后恢复；其间旧版拖动 29.9、接触 29.6、CPU 7.4/8.3。强制 60 Hz 模式下不出现。显示链路回调在 AppKit 的更新周期内派发，旧字段在周期外另起一次提交，可能使下一次回调晚一帧；新版在这一状态下的表现待下次解锁后测。
  - 局限：负载高且波动；该 60 Hz 推进状态无法按需触发；120 Hz 下 Round P 按压以出图帧数换内容更新率；`--offscreen-check`、`--offscreen-prop-rigid-interaction-check`（输出与旧版逐字相同）、`--offscreen-workspace-navigation-check` 通过。
- 写实预览按档减少软阴影采样（BX-27/30，2026-12-03，`55765aa`；检查计时 `c80f797`）：
  - 原先有尺寸的灯在三档都对每个相机采样追踪 16 条阴影射线，这是写实预览的主要开销。现在标准档仍取 16 点；均衡档从同一旋转图案的每个等面积四分环各取一点（序号 0、4、11、15，平均半径平方与 16 点相同），共 4 点；流畅档只取光源中心，即硬阴影（参照 3D 软件视口关闭软阴影的做法）。档位在建追踪器时定下，物体表面、照片接收面、透明膜投影和主光面积盘一并减采样。档位说明与 README 已同步。保存始终用标准档。
  - 实测（release 诊断版，`--offscreen-photo-material-light-check` 加过渡包 Round P，三盏彩灯，960×640，每档 4 次取后 3 次中位，同机负载约 9 且有其他程序占满一核）：全景 标准 28.8→28.2 s，均衡 14.7→4.1 s，流畅 11.1→0.77 s（改前 4 次在 7.4–11.2 s 间波动）；Round P 近景开透明膜投影 标准 41.7→40.3 s，均衡 20.8→5.7 s，流畅 10.4→1.34 s。
  - 保存图不变：两个场景的完整导出像素 SHA-256 与改前相同（`40b1ad19…`、`c8c28216…`），导出 PNG、标准档预览和检查的其余 16 张图逐字节相同，项目文件除随机 UUID 与键序外相同；检查通过。
  - 与标准档相比（每像素最大通道差，8 位）：均衡平均 0.28/255，0.5% 像素超过 8/255（近景 0.79/255、0.8%），肉眼看不出；流畅 1.09/255、3.7%（近景 2.52/255、9.1%），面光的宽半影变成硬边，位置和颜色不变。
  - 余量：均衡 4 s、流畅 0.8 s 仍远达不到 BX-30 的 60 FPS；剩下的是相机采样本身和 Round P 等密网格的追踪，本轮未动。
- 合流后集成审计（2026-12-03，基于 `e6f1745`）：
  - 用临时离屏探针（未入库）在 debug 诊断版逐项核对，输入为过渡包 Round P、torus 夹具、VRM 1.0 Twist 和一段生成的两骨 VRMA。以下各编辑都恰好记一步，撤回、重做后项目逐字段相同，每步存档都通过校验：自定义与预设材质、添加点光、关主光、关点光、BX-38、自由气球施力、两个锚点及移动、动作单次播放与变速、解除固定、多选删除（同时清掉被删物体的材质）、G/R 工具。
  - 存档与缺件：全部合在一起写为 V22，读回、重开后再写出的项目与原项目相同。自由气球的原件删掉后重开为缺件，再存仍保留施力、两锚点、转速、退出物理和自定义材质；重新关联后这些状态都恢复。
  - 物理：运行中让压具退出物理，贴合按压完全松开，重新参与后照常压入。被压气球退出物理时保持压形；把压具再推深 10 mm 不判穿模，存档重开也不挡继续。暂停中让气球重新参与物理时按 BX-23 高亮，并挡住继续。撤回「解除固定」、撤回删除压具后，压形照原样恢复，不会被误判为穿模。
  - 修复（`a3b798f`）：写实静帧的薄膜分支（随可编辑材质加入）没有清空两面布料规则的「已越过面」列表，薄膜反射因此看不到相机光线从背面越过的单面表面。合成场景（背对相机的红色单面方片，后面放 0.1 mm 薄膜）中，看见方片的薄膜光线从 0/2688 变为 1554/2688。`--offscreen-photo-material-light-check` 增加了这条断言；其余默认图与材质场景的像素摘要与修前相同。
  - 修复（`17bdd21`，BX-38）：步进循环早已把退出物理的物体排除在障碍之外，但两个共用判定仍拿到全部物体：Round Normal 原载体的施力区判定（步进和显示都用），以及按压旁施力、塑形层能否显示的判定（显示和选施力点时用）。结果是 Round 旁一个退出物理的方块就能让施力失效。现在这两个判定自己跳过退出物理的物体。在 `round_normal_open.usdz` 上施 2 mm 的 Round 力，方块盖住施力区：没有方块时位移 2.000 mm；方块退出物理时修前 0.000 mm，修后 2.000 mm；方块参与物理时照旧被挡。按压旁图层判定是同一原因，一并改正，但未单独复现。
  - 修复（`1c34d77`，BX-38）：物理运行中用旋转环转动导入物体，或用合并把手边移边转时，会在第一次接触另一类导入物体时停下。这一截停没有看 BX-38：退出物理的气球或道具仍会挡住拖动，退出物理的被拖物体也仍会被挡。现在双方都参与物理时才截停，暂停摆位仍按 BX-23 判定。Round P 与 4 mm 杆，运行中向气球移动并转 0.01 rad：双方都参与物理时照旧停在 0.41；任一方退出物理时修前停在 0.41，修后走完全程（1.0）。
  - 未证实：Round Normal 持压求解（`prepareRoundPadTranslation`、`prepareRoundPadRefinement`）同样不检查 BX-38，退出物理的 WidePad 或 Round 可能仍被持压。WidePad 原件不在本机，无法复现，未改。（2026-12-04 已复现并修复，见「WidePad 持压与 BX-38」。）
  - 设计待定：动作播放中撤回任意编辑，会把动作退回该编辑开始时的时刻并停止播放，因为历史按项目快照重建人物。这与「播放属于走带」的说法不一致，已记为[待决事项](Pending-Decisions.md)第 9 项。
- 人物改名、摄影菜单重联动作、照片键盘取点（BX-28，2026-12-03）：
  - 改名：场景层级双击行或右键「重命名」就地改名（参照 Finder 与 Blender 大纲），Return 或点别处确认，Esc 取消，空名不改；检查器也可改。原「重命名对象…」弹窗改为同一就地编辑，人物与物体共用 `renameObject`，各为一步撤回。人物名只在不同于文件自带名称时写入可选键 `avatars[].name`，版本号不变，旧文件照原样打开；姿势、拖入匹配和重联仍按指纹，名字只用于显示（列表、选人、PSD 图层、缺件行与提示）。缺件人物显示保存的名字，重联菜单同时写出原件文件名。
  - 重联动作：「摄影」菜单在缺件人物之后，按缺失的 VRMA 内容（SHA-256）每个文件列一项「重新关联动作「…」（使用者）…」，场景层级右键该人物也有同一项；都走「人物设置」原有的逐字节核对重联，同一文件缺失的人物一步恢复。
  - 键盘取点：照片与深度画布获得焦点时，方向键移动取点光标（每次 1 点，Shift 10 点，参照 macOS 编辑器的微移），Return 或空格在光标处取点，Esc 取消。首次按键只在可见画面中央显示光标。覆盖深度取样、渐变取样、多边形顶点、点按对焦、深度参考点、局部接收面和地面投影选点；深度画布上空格仍按住平移，轻按且未平移才取点。光标用系统键盘焦点色，VoiceOver 读到位置（深度画布另报此处深度），取点后播报结果；全键盘控制下显示焦点环，与视口一致。点按对焦、接收面和投影校正开始时照片接管键盘焦点。
  - 验证（debug 诊断版，临时离屏程序未入库；Alicia 0.51、VRM 1.0 Twist 各一遍）：同一文件两人改名、撤回、重做、改回文件名不写键、存开、旧文件、缺件后按 SHA 重联保留名字；两人共用的 VRMA 缺失时菜单只列一项，内容不同的文件被拒，重联后两人各回到 0.5 s 与 1.25 s，一步撤回与重做；隐藏窗口里键盘取样与画布 AppKit Option-点按在同一位置取到相同样点与深度，照片深度参考点与点按处理函数对该位置的结果相同。隐藏窗口不把合成点按交给 SwiftUI 手势，所以场景层级的双击与右键菜单、真实点按未在界面上验。`--offscreen-check`、`--offscreen-layout-check`、`--offscreen-workspace-navigation-check`（含生成的深度 HEIC）通过。VoiceOver 实机朗读未验。
- 诊断命令全量回归（2026-12-03 13:00–13:35，基于 `8ca1772`，release 诊断版，M1 Pro，同机其他会话负载约 9；屏幕锁定，但视口截图未遇「snapshot deadline」）：`OffscreenCommands.swift` 的 36 个命令各以正确输入跑一遍，共 57 次进程（18 个过渡包气球、检查点四种重开、EXIF 三阶段分别计）。修复后第二轮全部通过，耗时为单进程墙钟秒数。

  | 命令 | 输入 | 结果 | 耗时 s |
  |---|---|---|---|
  | `--self-check`、`--check-packaged-resources` | 无 | 通过 | 0.5、0.0 |
  | `--offscreen-check`、`--offscreen-layout-check`、`--offscreen-named-camera-view-selection` | 输出 PNG／无 | 通过 | 0.5、0.6、0.0 |
  | `--offscreen-import-check` | ContactPads.usdz | 通过 | 0.8 |
  | `--offscreen-workspace-navigation-check` | depth.heic | 通过 | 0.7 |
  | `--offscreen-action-history-check` | ContactPads.usdz、depth.heic | 通过 | 0.4 |
  | `--offscreen-object-png-check`、`--offscreen-fixed-photo-object-edit-check` | 输出目录（后者加 depth.heic） | 通过 | 0.6、0.7 |
  | `--offscreen-prop-rigid-interaction-check` | 无 | 通过 | 0.0 |
  | `--offscreen-membrane-check`、`--offscreen-membrane-photo-check` | ContactPads.usdz | 通过 | 0.4、2.6 |
  | `--offscreen-notched-ramp-check` | NotchedRamp.usdz | 通过 | 0.8 |
  | `--offscreen-imported-balloon-check` | Core Round P＋含网格哈希的收据 | 通过 | 1.0 |
  | `--offscreen-static-balloon-import-check` | 过渡包 Core 9＋Additional 9 个气球，各配收据 | 18/18 通过 | 0.6–2.4 |
  | `--offscreen-balloon-surface-check` | torus 压具，Round P、Heart Normal #2 | 通过 | 9.4 |
  | `--offscreen-free-balloon-check` | Round P、Heart Normal #2、round_knot、dense_sphere | 通过 | 8.0 |
  | `--offscreen-project-checkpoint-save`／`-reopen`（原样、`--expect-wrong-usdz`、`--relink-physical-usdz`） | ContactPads.usdz 副本、spring-world.vrm；重开前把副本换成同名 NotchedRamp | 4/4 通过 | 0.3、0.3、0.0、0.4 |
  | `--offscreen-photo-check` | 照片夹具目录＋ContactPads.usdz | 通过 | 0.6 |
  | `--offscreen-photo-set-check` | PhotoSet.usdz | 通过 | 0.6 |
  | `--offscreen-camera-lens-check` | depth.heic | 通过 | 0.8 |
  | `--offscreen-photo-export-check` | depth.heic | 首轮失败→修检查后通过 | 0.7 |
  | `--offscreen-photo-exif-check` first／off／on | hdr-depth.heic | 首轮失败→修产品、检查和夹具后通过 | 0.6×3 |
  | `--offscreen-photo-hdr-read` | EXIF 检查写出的 first.heic | 首轮失败（连带）→通过 | 0.2 |
  | `--offscreen-photo-lighting-check`、`-shadow-check`、`-receiver-check` | depth.heic | 通过 | 0.4、0.4、0.5 |
  | `--offscreen-photo-material-light-check` | Core Round P | 通过 | 476 |
  | `--offscreen-vrm-photo-check` | pose-0/1.vrm、depth.heic | 通过 | 0.9 |
  | `--offscreen-vrm-limb-history-check` | Alicia 0.51 | 通过 | 0.1 |
  | `--offscreen-vrm-spring-check` | spring-world.vrm | 通过 | 40.9 |
  | `--offscreen-vrm-spring-photo`（含 `--geometry-only`） | Alicia 0.51 | 通过，12 步变化 7,395 像素，其中超过 1/255 的 922 | 0.4、0.1 |
  | `--offscreen-vrm-spring-collider-check` | spring-colliders／-control.vrm | 通过 | 0.5 |
  | `--onscreen-frame-rate` | — | 未跑：会在前台打开可见窗口，本轮只许隐藏窗口 | — |

  - 修复与归类：
    - 产品缺陷（`0f40b6c`）：带 HDR 高光的画面导出 HDR HEIC 时，CoreImage 在 PQ 色彩描述里嵌入 HDR 元数据，解码后的色彩空间没有标准名称；深度 HEIC 的自检按名称比对而拒收自己写出的合格 10 位 PQ 文件，实拍 HDR 带深度照片因此无法保存为 HDR HEIC（报「编码后的HEIC缺少10位PQ主图」）。改为检查 PQ 传递函数。
    - 检查过时（`a752b20`）：`6e43d95` 已让 SDR PNG 保持 16 位 Display P3，`--offscreen-photo-export-check` 仍要求 8 位 sRGB。
    - 检查缺陷（`87dccd3`）：EXIF 检查按标准化后的输出路径命名偏好域，而 `/private/tmp` 只在目录存在后才被去掉 `/private`；first 阶段先于建目录，off/on 读到另一个域。改为先建目录。
    - 已知漂移（`2b8e7ed`）：`--offscreen-vrm-spring-photo` 同时报告全部变化像素和超过 1/255 的变化像素，后者 922，与此前记录的 907（11-26 为 903）相近。
    - 夹具（`0296db9`）：本机三张实拍样张没有同时具备 HDR 高光、拍摄 EXIF 和深度的；EXIF 检查的 HDR 回读又要求超过 50 个 sRGB 外像素，本轮夹具为 51 个，余量很小，换夹具时需留意。
  - 夹具做法（均在项目外临时目录生成）：
    - 深度 HEIC：`swiftc -O Experiments/FixedCameraDepth/make_fixtures.swift -o make-fixtures && ./make-fixtures <目录> [带增益图的实拍HDR.heic]`。原 `main.swift` 的编译行已不能编译。第二个参数用 openize iOS 18 样张（`iphone-test/openize-ios18`），另写 `hdr-depth.heic`：保留原 EXIF 与增益图，加入合成相对视差。
    - 气球收据：`python3 Scripts/make_balloon_receipt.py <目录> <气球.usdz>…`，用 `usdcat` 读出尺寸与气嘴。与过渡包清单自带的 3 件（Bunny MAX v9、Rabbit-cookie MAX v7／Normal）一致；单网格逐顶点法线的 14 件另有网格哈希，本轮只用 Round P 的网格哈希跑过 `--offscreen-imported-balloon-check`。
    - USDZ：`/usr/bin/usdzip --arkitAsset` 打包 `Tests/Fixtures` 的三个 usda；VRM：`python3 Experiments/VRMProbe/make_*.py <目录>`（不能加 `-I`，脚本互相导入）。
- 诊断命令全量回归（2026-12-05 02:02–02:19，基于 `5b1c797`，release 诊断版，M1 Pro，同机其他会话负载约 6–14）：`OffscreenCommands.swift` 除两条 `--onscreen-*` 外的 43 个命令各以正确输入跑一遍，共 67 次进程（18 个过渡包气球、检查点四种重开、EXIF 三阶段、Donut 与 Treble 两个交接包、GPU 两种组合分别计）。一轮全部通过，无重跑。耗时为单进程墙钟秒数。夹具按上一轮做法重新生成在项目外；Round P 即过渡包 `Core/Assets/round.usdz`，Heart Normal #2 即 `heart.usdz`。

  | 命令 | 输入 | 结果 | 耗时 s |
  |---|---|---|---|
  | `--self-check`、`--check-packaged-resources` | 无 | 通过 | 0.6、0.0 |
  | `--offscreen-check`、`--offscreen-layout-check`、`--offscreen-named-camera-view-selection` | 输出 PNG／无 | 通过 | 0.5、0.5、0.0 |
  | `--offscreen-import-check` | ContactPads.usdz | 通过 | 0.8 |
  | `--offscreen-workspace-navigation-check` | depth.heic | 通过 | 1.6 |
  | `--offscreen-action-history-check` | ContactPads.usdz、depth.heic | 通过 | 0.4 |
  | `--offscreen-object-png-check`、`--offscreen-fixed-photo-object-edit-check` | 输出目录（后者加 depth.heic） | 通过 | 0.4、0.8 |
  | `--offscreen-prop-rigid-interaction-check` | 无 | 通过 | 0.1 |
  | `--offscreen-membrane-check`、`--offscreen-membrane-photo-check` | ContactPads.usdz | 通过 | 0.4、2.6 |
  | `--offscreen-notched-ramp-check` | NotchedRamp.usdz | 通过 | 0.7 |
  | `--offscreen-imported-balloon-check` | Core Round P＋含网格哈希的收据 | 通过 | 1.0 |
  | `--offscreen-static-balloon-import-check` | 过渡包 Core 9＋Additional 9 个气球，各配收据 | 18/18 通过 | 0.6–2.9 |
  | `--offscreen-balloon-surface-check` | torus 压具，Round P、Heart Normal #2 | 通过 | 8.5 |
  | `--offscreen-balloon-surface-frame-check` | torus 压具，Round P | 通过 | 4.5 |
  | `--offscreen-free-balloon-check` | Round P、Heart Normal #2、round_knot、dense_sphere | 通过 | 7.9 |
  | `--offscreen-carrier-regression-check` | donut.usdz、ContactRod_4mm.usdz、round_normal_open.usdz、WidePad_r866.usdz | 通过 | 34.9 |
  | `--offscreen-round-open-check` | Round v11 交接包 zip | 通过 | 34.6 |
  | `--offscreen-shell-open-check` | Donut D20 v5 交接包 zip；Treble 交接包 zip | 2/2 通过（拟合缓存已热） | 36.8、34.1 |
  | `--offscreen-shell-check` | Round v11 交接包 zip | 通过，102 % MAX 处两条路径相距 0.38 mm | 30.1 |
  | `--offscreen-project-checkpoint-save`／`-reopen`（原样、`--expect-wrong-usdz`、`--relink-physical-usdz`） | ContactPads.usdz 副本、spring-world.vrm；重开前把副本换成同名 NotchedRamp | 4/4 通过 | 0.4、0.4、0.1、0.4 |
  | `--offscreen-photo-check` | 照片夹具目录＋ContactPads.usdz | 通过 | 0.5 |
  | `--offscreen-photo-set-check` | PhotoSet.usdz | 通过 | 0.6 |
  | `--offscreen-camera-lens-check` | depth.heic | 通过 | 0.9 |
  | `--offscreen-photo-export-check` | depth.heic | 通过 | 0.5 |
  | `--offscreen-photo-exif-check` first／off／on | hdr-depth.heic（openize iOS 18 样张＋合成视差） | 3/3 通过 | 0.9×3 |
  | `--offscreen-photo-hdr-read` | EXIF 检查写出的 first.heic | 通过，峰值 Y 2.65，sRGB 外 51 像素 | 0.2 |
  | `--offscreen-photo-lighting-check`、`-shadow-check`、`-receiver-check` | depth.heic | 通过 | 0.5、0.4、0.6 |
  | `--offscreen-photo-occlusion-mask-check`、`--offscreen-photo-present-check` | openize 人像（iPhone 14 Pro） | 通过 | 2.7、9.8 |
  | `--offscreen-photo-material-light-check` | Core Round P | 通过 | 49.5 |
  | `--offscreen-photo-gpu-check` | Round P、`--vrm` Alicia 0.51、`--photo` openize 人像 | 通过，18 帧对比 p99 均为 0，超过 8/255 最多 0.0015 % | 376 |
  | `--offscreen-photo-gpu-check --only open-` | Round P＋`--open-balloon` Donut、Round、Treble 三个交接包 | 通过，24 帧对比 p99 均为 0，超过 8/255 最多 0.0020 %，深度不符 0 | 168 |
  | `--offscreen-vrm-photo-check` | pose-0/1.vrm 等合成 VRM、depth.heic | 通过 | 0.6 |
  | `--offscreen-vrm-limb-history-check` | Alicia 0.51 | 通过 | 0.4 |
  | `--offscreen-vrm-spring-check` | spring-world.vrm | 通过 | 40.9 |
  | `--offscreen-vrm-spring-photo`（含 `--geometry-only`） | Alicia 0.51 | 通过，12 步变化 7,495 像素，其中超过 1/255 的 925 | 0.3、0.2 |
  | `--offscreen-vrm-spring-collider-check` | spring-colliders／-control.vrm | 通过 | 0.5 |
  | `--onscreen-frame-rate`、`--onscreen-ui-check` | — | 未跑：会占用屏幕，本轮只跑离屏 | — |

  - 与上一轮比：`--offscreen-photo-material-light-check` 从 476 s 降到 49.5 s（未查原因）；`--offscreen-vrm-spring-photo` 超过 1/255 的变化像素 925（上一轮 922），仍在已知漂移内。
- Delete 按焦点作用（`db0e976`）：摄影灯光列表的行（可访问性改动后为可聚焦按钮）有键盘焦点时按 ⌫ 会删掉选中的场景物体。原因是灯光列表在弹出框里，弹出框是独立的键窗口；它未处理的 ⌫ 经弹出框锚点进入工作区窗口，那里 SwiftUI 的焦点仍在场景列表，于是触发列表的 `onDeleteCommand`，而 `WorkspaceSceneSelectionCommand` 只排除了文本框、面板和表单。现按 Finder 的做法，Delete 作用于焦点所在视图：场景列表的 Delete 与 Esc 命令只在列表本身是键窗口第一响应者时生效；灯光行自己处理 Delete，删除添加的灯（同减号按钮），主光、补光行不响应。隐藏窗口不能成为键窗口，弹出框路由未能离屏复现；已确认 SwiftUI 列表底层是 `NSTableView`（`SwiftUIOutlineListView`），构建与全量回归通过。真实窗口待验。
- 公开 iPhone 实拍照片的摄影管线验证（2026-12-03，release 诊断版，macOS 27.2.1）：
  - 照片存放在项目外的 `/private/tmp/claude-501/bbwork/iphone-test/`，不入库。来源、许可和 SHA-256 见同目录 `SOURCES.txt`：
    - A：iPhone 14 Pro 人像，iOS 17.4.1，3024×4032。带 576×768 相对视差（含内参）和 Apple 增益图。取自 [openize-heic-net](https://github.com/openize-com/openize-heic-net) 测试样本，Openize License（BSD-2 衍生）。
    - B：iPhone 13 Pro 人像，iOS 16.2，4032×3024。带 768×576 视差、增益图和 GPS。取自 [pillow_heif](https://github.com/bigcat88/pillow_heif) 测试样本，BSD-3-Clause。
    - C：iPhone 16 Pro，iOS 18.5，EXIF 方向 6。带 Apple 与 ISO 增益图，真实余量 2.68，无深度。与 A 同源。
  - 没找到同时带真实 HDR 高光和深度的公开原片。A、B 的增益图缺 Apple maker 48（HDRGain），本机 Core Image 和 ImageIO 都展开不出高光，因此 HDR 用 C 验证，深度用 A、B 验证。
  - 验证方式：临时离屏探针（未入库，副本在上述目录的 `harness/`）。按界面路径用 `startPhotoImport` 导入，把默认气球放到主体后面，用一笔深度笔刷修正，导出四种格式（EXIF 开、关各一份），再用 ImageIO 回读。
  - 修复（`9d7d6cf`，BX-15/16）：画面有高于 SDR 白的高光时，「HDR HEIC」带深度导出会报「编码后的HEIC缺少10位PQ主图」。原因是本机编码器此时给 10 位主图标的是 ICC（BT.2020 PQ 加 HDR 元数据），该色彩空间没有名字，而回读按名字核对。A 与 C 加气球后都会触发。改为核对 BT.2100 传递函数。
  - 各项结果：
    - BX-06：A 中玻璃杯挡住气球 101,449 像素，桌沿挡住气嘴。B 中狗背挡住气嘴 27,888 像素。最终深度与每个像素实际可见的表面一致。
    - BX-26：导入和按 EXIF 调整相机各记一行历史，可单独撤回、重做。A、B 用深度标定取景，并设镜头为 6.86 mm、f/1.78 和 5.7 mm、f/1.5。C 取景 24 mm。在导入时关闭此选项，只记一行，镜头不变。
    - BX-15：HDR 默认开启。C 关闭 HDR 后显示余量为 1.0，母版仍为 2.62，导出与开启时逐像素相同。存档重开后保持关闭，母版一致，重新开启即恢复高光。HDR HEIC 的回读峰值 2.67，独立进程读得 2.66。
    - BX-16：HDR HEIC 与自适应 HEIC 各在一个文件里写入画面（10 位 PQ；或 P3 底图加 ISO 增益图）和全幅视差。视差回读与 1/最终深度的相对误差中位为 0.03%，p99 为 0.54%（HEVC 有损编码）。超过 10% 的深度边缘中，前后顺序保留了 99.98% 以上。
    - BX-17：EXIF 开启时，品牌、型号、拍摄时间、镜头、光圈以及 B 的 GPS 都与原片一致；关闭时都不写，HDR、深度和尺寸不变。方向 6 的 C 导出为正向 4284×5712。`--offscreen-photo-exif-check` 的 first、off、on 三个进程在 A、B 上都通过，选项在进程之间被记住。
    - BX-18：用一笔经过历史记录的笔刷，把遮住气球的玻璃杯沿、狗背改为后方深度。被遮挡像素 A 从 101,449 降到 71,950，B 从 27,888 降到 122，变化全在笔刷范围内。原深度和原文件的 SHA 不变，撤回、重做逐像素复原，导出与重开都使用修正后的深度。
    - BX-37：PSD 为 32 位，含背景、气球层和隐藏的深度层。气球层蒙版已启用：可见处为 1；被挡处为 0，但保留可揭回的像素。深度层与最终深度逐值一致，EXIF 资源随开关。
  - 检查修正（`184a8d6`）：
    - `--offscreen-photo-exif-check` 原先在 first 阶段输出目录还不存在时就计算偏好域名。标准化路径只在目录存在时去掉 `/private`，所以 off 和 on 阶段用了另一个域，在 `/private/tmp` 下必然失败。
    - 该检查原先无条件要求回读有高光，没有高光的实拍深度照片过不了。现在只在导出的母版有高光时才要求。
  - 未验：
    - iPhone 照片 App 的景深锁屏（前景遮住时间）需要用户的设备。导出的视差只带 Accuracy/Quality/Filtered，不带相机标定。
    - `--offscreen-photo-export-check` 和 `--offscreen-camera-lens-check` 仍绑定生成的夹具：前者要求深度类型和固定坐标，后者要求 128×192、方向 6，不接受真实的 iPhone 视差照片。
- 贴合按压每步开销第三轮（BX-31/34，2026-12-03，`27db091`、`eed2255`、`83974fa`，结果不变）：
  - 剖析（临时计时，未入库）：Round P 正被压入时每步约 8 ms，其中推量搜索 2.3、边缘最短路 2.1、按压发布 0.9、积分 0.25，其余是施力发布 1.1 与图层合成 0.5；停稳后的一次复核为重算包围盒 2.2＋穿模查询 7.7 ms。
  - 修改：
    - 推量搜索：遍历的顶层按遍历顺序拆成子树，各核自走、自读、去重并判断顶点是否在道具内，只剩按顺序合并首次相遇是串行。
    - 边缘最短路：四周邻点都接触的接触顶点不会改动任何邻点，分核找出。之后先只从接触边界开始搜：距离与搜索次序无关，来源只在两条路径从不同来源恰好等长时才取决于堆的次序；一遇到这种并列就退回堆原来的次序重搜（与旧算法同序）。剖析运行中 Round P 未遇到并列。
    - 积分和发布（恢复、标记、按顶点序扫描、法线）分核，按顶点号分段写，避免多核写同一缓存行；接触中心仍按顶点序串行求和。
    - 停稳复核直接用显示顶点数组重算包围盒（叶子分核），不再建稀疏字典。穿模查询把顶层以下的节点对分给各核，各线程自带栈和已探面标记，任一线程找到穿越就全部停下；判定与串行相同，小查询仍串行。
    - 并行循环经 `Adjacency.withBuffers` 读邻接：每核每次取数组切片都会对同一存储做引用计数，实测这种争用曾让一次发布慢到 14 ms。施力显示改用位图给顶点排序（与 `sorted()` 同序），`OrdinalTable` 的值按插入顺序紧凑存放。
  - 实测（release 诊断版，`--offscreen-balloon-surface-check`，torus 压具，改前改后同机交替各 3 次取中位，其他会话负载 5–10；单步 中位/p95/最大）：
    - 内置心形＋Round P：2.84/7.89/11.29 → 2.27/5.91/6.58 ms。原最慢一步是停稳复核（约 12 ms），现在最慢的是压入中的步。
    - 内置心形＋Heart Normal #2：0.21/2.77/5.15 → 0.18/2.35/3.80 ms。
    - 三壳同场：3.15/9.92/12.26 → 2.50/7.80/11.20 ms。
    - 检查单独计的穿模查询：Round P 重算 1.9＋查询 7.8 → 1.8＋1.4 ms，填充式查询 78 → 13 ms；Heart Normal #2 查询 1.3 → 0.3 ms。暂停复核总计（约 4.5 ms、三壳 9 ms）未变，主要花在建稀疏位置和重算上。
  - 核对：三种场景各 3 对、`--offscreen-free-balloon-check`（Round P）1 对。保存的项目按记录排序、UUID 归一后相同，`sheet` 逐顶点运动逐项相同（Round P 34,851、Heart Normal #2 13,666、内置心形 477）；全部摄影与视口 PNG 逐字节相同；BX-23 各判定相同（停稳不判穿模、两种查询一致、再深 3 mm 判穿模、暂停推深高亮并挡住继续）。自由气球检查输出除计时外逐字相同。改前的输出在两次运行间也只差记录顺序与 UUID。
  - 余量：未达 p95 4 ms。Round P 压入中每步仍约 5.5–6 ms：推量射线约 1 ms（已分核）、边缘最短路约 0.9 ms（约 7 千个边缘顶点的堆搜索）、按压发布 0.65、施力发布 0.85（Round P 的施力被按压盖住但仍在衰减，每步重建）、合成 0.45。三壳同场主线程花在施力发布和图层合成（施力叠塑形、锚点叠按压时各复制一遍编辑）上的时间多于按压本身，本轮未动。应用内每帧多个子步都发布按压（检查每次只走一个子步，不受影响），可改为每帧只发布一次。屏幕锁定，前台帧率未复测；debug 构建未测。
- 每帧只发布一次显示（BX-34，2026-12-03，`68b4f44`、`4c58957`、`842ca35`，检查 `2237c80`）：
  - 贴合按压每步只做求解要读的部分：施力分离判定所需的编辑包围盒按移动顶点一次分核求得（各副本位置相同，最值与次序无关）；碰撞位置在停稳复核前和帧末才刷新；法线与显示在每次 `advance(by:)` 的最后一步之后建一次。积分、接触、停稳复核逐步不变。
  - 施力被按压盖住时（与合成相同的判定）保留位置与包围盒、不建显示；有调用者要显示时再建并保留。
  - 新检查 `--offscreen-balloon-surface-frame-check`：同一项目开两份，一份每帧 4 次单步，一份每帧一次 4 步；按压、往复 2 mm、静置三段每帧比对放置、显示表面、按压摘要，末尾比对保存字节和 BX-23 判定。改前改后都通过。
  - 实测（release 诊断版，内置心形＋Round P，每帧一次 4 步，往复按压段，临时计时未入库）：按压发布 3.1–3.2 → 1.1 ms/帧（位置 0.31＋显示 0.48＋每步包围盒 0.35）；整帧墙钟 7.9–8.0 → 6.0 ms，进程 CPU 34.8 → 24.5–25.2 ms。合成本来就每帧一次（约 0.45 ms），未变。
  - 本场景施力在按压旁衰减时仍可见（计数：每次发布都判为显示），所以「盖住不建」未触发，施力发布约 0.45 ms/帧未降；单步检查（Round P）同样。上一轮记的「施力被盖住仍每步重建」在现行代码上未复现。
  - 核对：单步 `--offscreen-balloon-surface-check`（三壳）5 张摄影 PNG 逐字节相同，保存项目（UUID 归一、记录排序后）相同，判定与数值除计时外逐字相同；视口截图因屏幕锁定停在 snapshot deadline。以上核对在加入每步包围盒（`842ca35`）之前完成；之后只复跑了帧检查（等价通过）和单步 Round P 检查（数值相同），未复跑 PNG 比对和其他检查。

- BX-39 遮挡虚化与遮挡蒙版（2026-12-03，低优先级，独立 worktree）：
  - 自动虚化：遮挡由照片挡住物体时，按挡住物体那一侧（较近的照片表面）的虚化量把硬遮挡柔化；对焦处保持原样。虚化量从照片本身测：在 1536 与 768 两个尺度上对强颜色边缘做梯度比（Zhuo–Sim，重模糊 1 像素）得高斯半宽，配到边缘较近一侧的逆深度，按逆深度分段取中位，再按「模糊按平方相加」拟合焦点与每单位逆深度的模糊量（Lightroom 镜头模糊的焦点范围思路；薄透镜弥散圆与手机人像虚化都随逆深度线性增长）。比照片自身对焦边缘还窄的模糊（至少 1 个分析像素）按对焦处理。不读 EXIF，逆深度直接用深度图原值，不需米制。估计只依赖照片原深度和画幅比例，与预览档和输出尺寸无关；「遮挡虚化」0–300% 乘这个估计，默认 100%。
  - 取舍：开启「镜头」景深时，遮挡只带照片自身的虚化，不再加镜头弥散圆。镜头已对整幅合成（含照片）按深度散射，前景照片边缘会盖到物体上；再把镜头弥散圆加进遮挡会重复计算。
  - 合成：先按原逻辑合成硬遮挡，再在物体附近（包围盒加最大模糊半径）求遮挡场：虚拟深度按最近像素外延过轮廓，避免柔化让轮廓透过前景；每个像素取最近遮挡像素的模糊量，两遍可变宽方框（积分图）近似高斯；模糊不到半像素的像素保持原值，所以对焦边缘逐字节不变。改变的像素按凸组合移动：遮挡增加时向照片底图缩放，减少时向「无照片遮挡」的结果混合。轻量预览直接用投影表面算无遮挡结果；写实静帧只对变动像素再追踪一次（深度上限取无穷）。颜色与 PSD 图层贡献用同一组系数，所以 PSD 重合成与成片一致。流畅档不做自动虚化（同它不做镜头），涂写的蒙版各档都生效；保存与导出用标准档。
  - 遮挡蒙版：按物体保存（对应 PSD 的物体图层蒙版，参照 Photoshop 图层蒙版：黑隐藏、白显示、橡皮擦回到自动）。笔画以照片归一坐标存为折线（模式、直径占短边比例、硬度、不透明度），渲染时按各自尺寸栅格化；同一笔内取最大覆盖不叠加（Photoshop 不透明度笔画）。「蒙版羽化」是该物体整张蒙版的高斯柔化（Photoshop 蒙版属性的羽化），随时可改。蒙版归属：该物体是此像素最近的虚拟表面处，轮廓外按最近虚拟像素延伸。
  - 界面：深度编辑工具新增「遮挡蒙版」（对齐深度后可用，选中即切到「遮挡」显示，遮挡预览改用 1280 长边）。可选物体、隐藏/显示/自动、笔刷直径、硬度、不透明度、蒙版羽化、遮挡虚化与「自动」复位、清除蒙版；X 切换隐藏/显示；方向键移动取点光标、Return/空格点一笔（同点按），VoiceOver 播报结果；每一笔一条操作历史，Esc 取消进行中的一笔。
  - 文件：照片记录 `photography` 新增可选键 `occlusionMasks`（按物体的笔画与羽化）与 `occlusionBlur`（仅在不为 1 时写），没有涂写时两键都不写；旧文件按自动打开。注意：旧项目里带可测景深的深度照片，重开后遮挡边缘会按自动虚化显示。
  - 验证（release 诊断版，新检查 `--offscreen-photo-occlusion-mask-check <深度照片> <输出目录>`，自动在深度图里找最虚和对焦的遮挡边缘，各放一只气球）：pillow pug（iPhone 13 Pro 人像）与 openize 人像（iPhone 14 Pro）都通过。pug：前景垫子边缘 σ≈2.0 像素（1344 长边），头顶毛发边缘 0；对焦边缘 60×60 区域与硬遮挡逐像素相同，虚化边缘变动 806 像素，全尺寸导出变动 6610 像素，写实静帧变动 337/0 像素；流畅档与硬遮挡逐像素相同。隐藏、显示两笔改变的像素全在笔刷范围内（961/920 像素，范围外 0）。三步撤回、三步重做逐像素回到对应状态；存为项目再打开后蒙版相等、成片逐像素相同。PSD 自读：按图层蒙版重合成与 PSD 合并图最大相对差 0.00075，虚化边缘与羽化处的物体蒙版有中间值。人像：背景椅子边缘 σ≈3.6 像素，玻璃杯边缘 0。看过裁切图：硬遮挡在虚化前景后是锯齿硬边，自动虚化后与前景自身边缘同样柔和；对焦的头顶保持锐利。
  - 既有检查：`--offscreen-fixed-photo-object-edit-check`（合成照片与 pug）、`--offscreen-object-png-check`、`--offscreen-photo-material-light-check`（Round P）在改动前后的发行诊断版上都通过；输出图像逐字节相同，差别只在计时和项目文件里的随机物体 ID。
  - 风险与未验：界面未上屏（只离屏构建通过）；虚化估计依赖强颜色边缘，平淡照片可能测不到（此时不自动虚化，涂写与羽化照常）；柔化处会透出照片里前景边缘原本混着的背景色（与 Photoshop 羽化蒙版相同，没有背景重建）；涂写蒙版只能在有深度并已对齐的照片上用，人物（VRM）暂不在蒙版物体列表中；物体移除后其蒙版仍留在照片记录中（撤回移除可恢复，不影响渲染）。
- 资产专用载体路径复验（2026-12-04，基于 `060a6d2`，release 诊断版）：
  - 做法：在项目外的临时副本里恢复退役的 Donut 局部膜、试验气室（含宽压具持压）、双压具、封闭续算、暂停摆位、刚性接触和杆检查，只按现行 API 改最小处，用过渡包原件（Donut `d8d60e43…`、4 毫米杆 `0d5c7c64…`）运行。同一套输入也在交接点 `c023d25` 上构建运行，作同机基线。原 `ExactTracks.json`、双压具位姿文件和 V8 签名项目不在本机，改用原网格的摆位判定重建：杆沿孔轴穿过，或偏 X 到孔壁切点外 0.1–1 毫米；10×10×4 毫米压垫放在管顶 ±Z；V8 封闭双压具项目由连续运行现场生成。
  - 结论：两版本的全部回执除随机 UUID 外逐字节相同。近两天的通用壳、贴合按压、并行查询与 BVH、每帧发布、BX-38 和自由气球改动没有改变这些路径，未改产品。

    | 路径 | 记录 | 现值 | 判定 |
    |---|---|---|---|
    | 气室静置／开放受压／封闭受压容积 | 45.573563／44.942053／45.257533 毫升 | 相同 | 一致 |
    | 封闭表压、对侧外壁、局部压入 | +0.708 千帕、1.740 毫米、2.280 毫米、11 像素 | +707.5 帕、1.7396 毫米、2.279859 毫米、11 像素 | 一致 |
    | 宽压具持压平台（292 步） | 2.279923 毫米、704.473 帕，漂移 0.078 帕 | 2.279859 毫米、707.545 帕，漂移 0 | 交接前已不同，断言全过 |
    | 宽压具回退 0.3 毫米 | 1.979921 毫米、611.494 帕 | 相同 | 一致 |
    | 刚性接触、居中穿孔、偏置首触 | 居中无响应，首触落在独立判定的采样 | 同（重建轨迹第 40 个采样） | 一致 |
    | 双压具顺序／同时压放（14 项） | 全过 | 全过，每侧 942 顶点，编辑不重叠 | 一致 |
    | 封闭双压具存档半步续算 | 与连续运行、独立容积积分一致 | 同 | 一致 |
    | 暂停摆位、历史恢复、杆落体与检查点 | 全过 | 全过 | 一致 |
    | 局部膜压住后暂停或重开再继续 | 原轨迹通过 | 重建轨迹被 BX-23 拦 | 交接前已如此，见下 |

  - 差异一（既定改动）：默认心形与 Donut 同在原点。`ba062bb`（11-28，BX-23）起，预览气球按球形代理与附近道具判穿模，而这些检查签于 11-26，没有删除心形，于是物理无法继续。暂停摆位检查当时已改为先移除心形，其余检查照此处理。
  - 差异二（交接前已有）：宽压具持压平台值比记录少 64 纳米、多 3.1 帕，后段不再漂移。`c023d25` 与现行逐位相同，本机没有更早的历史可二分，原因未查清。全部断言（漂移 <5 微米、<2 帕）仍通过。
  - 差异三（交接前已有，待用户决定）：杆压住 Donut 局部膜后，暂停或存档重开再继续会被 BX-23 判穿模挡住。单片压形只让顶点和面心离开道具，弯曲的杆仍可在三角面内凸出：偏置 0.1 毫米时采样接触只剩 0.11 微米，精确判定仍判穿。偏置 1 毫米时，孔壁线接触约 9 毫米长，超出 3 毫米压片，残留 650 微米。原签名轨迹不在本机，无法确认当时是否也会被拦。24 毫米平压具保持后可以继续。通用贴合按压已有 BB-D23 的「运行中位姿」规则，Donut 单片压形还没有；2026-12-04 已采用（BB-D24），见下文。
  - 新增诊断命令 `--offscreen-carrier-regression-check <输出目录> <donut.usdz> <rod.usdz> [round_normal.usdz]`。只用通用 API 复跑以上要点，不含历史探针。24 毫米压具和压垫在输出目录生成为 GLB。release 诊断版 21 秒通过，覆盖：
    - 杆穿孔不压膜，暂停时也不判穿；偏置压移在独立判定的第 47 个采样起压，锚点滑移 1.244 毫米。
    - 存档后在新场景重开，两边撤杆回弹 120 步逐步一致。
    - BX-38：杆退出物理即松开，深入 3 毫米也不拦；重新参与后同一位姿判穿、双方高亮并挡住继续。
    - 气室容积、表压、对侧外壁按上表核对。封闭存档重开后下一步一致。
    - 界面路径的双压具：顺序压放，压垫绑定时不能退出物理。封闭对压 +2.037 帕，回弹中半步存档，重开后续算一致。
    - Round Normal H（`round_normal_open.usdz` 为 `c66bedd4…`，与代码钉住值一致）：2 毫米施力实测 2.0000 毫米，内外壁同移，卷边不动。方块参与物理时盖住施力区为 0，退出物理后回到 2.0000 毫米；重新参与后判穿并挡住继续。锚点材料点距目标 3.27 纳米；存档重开后 30 步一致。
  - Round Normal 持压（WidePad）：WidePad 原件（`580ebb80…`）不在本机，未能复现。只在临时副本里把 SHA 门改指生成的方块压垫后，参与物理时也没有进入持压求解（直接判穿暂停），实验不成立。`prepareRoundPadTranslation`／`prepareRoundPadRefinement` 确实不检查 BX-38，但没有运行证据，未改。（2026-12-04 用户提供原件后已复现并修复，见下文。）
- Donut 杆压原位继续（BX-22/23，BB-D24，2026-12-04，release 诊断版）：
  - 改前复现：4 毫米杆沿偏置 0.1 毫米和 1 毫米两条轨迹压住 Donut 局部膜后，原位暂停即判穿，存档重开后杆与 Donut 高亮，「继续物理」被挡。
  - 做法：沿用 BB-D23。单片压形记下运行中最后一步压着它的道具和位姿（局部膜状态的可选字段 `runningTool`，格式版本不变）。道具停在该位姿时按运行中挤压判，不算暂停穿模。
  - 改后：原位暂停、撤回暂停中的推深、存档重开都能直接继续；重开后 30 步与连续运行逐步相同。暂停中再推深 0.1 毫米仍高亮双方并挡住继续，重开后也一样；移回原位即可继续。改前版本存的文件（无该字段）重开后仍被拦。
  - 双压具两侧持压时暂停可直接继续，本来就没有这个问题，未改。
  - `--offscreen-carrier-regression-check` 的杆段改为原位继续，不再撤杆；加入 1 毫米轨迹和双压具持压暂停。
- WidePad 持压与 BX-38（2026-12-04，release 诊断版，原 WidePad `580ebb80…` 与 `round_normal_open.usdz`）：
  - 复现：Round 前壁加锚点，WidePad 宽面朝 Z、边缘离锚点 1 毫米（同 V20 摆法），运行中沿宽面法向拖过相切 0.5 毫米。改前，压垫退出物理或 Round 退出物理时，压垫下的外壁照样被压下 0.2813 毫米，与参与物理时相同。
  - 修复：持压求解、细化准备、延后判定和释放都只认参与物理的压垫和 Round。运行中压垫退出物理即松开，暂停中退出则在继续物理时松开；Round 退出物理时保持已有压形，压垫不再压它，也不让它回弹。重新参与物理时重新准备细化。摄影照常显示两者。
  - 改后：参与物理时照旧持压 0.2813 毫米；压垫或 Round 退出物理时 Round 不动（0.0000 毫米），不暂停、不高亮。暂停中重新参与物理、两者已在同一位姿穿入时，按 BX-23 高亮双方并挡住继续，移开后可继续。暂停中让持压的压垫退出物理时压形保留到继续物理才松开（一次性探针确认，未编入检查）。
  - 检查新增第五个可选参数 `WidePad.usdz`，缺省或哈希不符时跳过；release 诊断版全程约 30 秒。
- BX-40 撤回不让动作退回（2026-12-04，debug 诊断版）：撤回、重做或跳转时，人物的动作片段不变且其间没有拖动时点，就保留当前时点和播放状态，其余照记录恢复（循环和速度照常恢复，发束随恢复的物理回到记录）；导入、清除、重联动作，拖动时点，或人物移除再加入时仍按记录时点暂停恢复；未保存判断沿用播放基准，撤回无关编辑回到存档状态时不算改动。用 Twist 和生成的最小 VRMA 离屏验证：撤回、重做灯光，撤回速度，两人中撤回另一人的骨骼，时点都不退回并继续前进；撤回动作导入恢复原片段和时点；物理运行时发束回到编辑时的 40 步、动作照常播放；存档重开不变；`--offscreen-vrm-limb-history-check` 与 `--offscreen-action-history-check`（ContactPads）通过。
- BX-40 编入检查（2026-12-05，诊断版）：上条的验证原是一次性探针，现并入 `--offscreen-vrm-limb-history-check <人物.vrm>`，在四肢历史之后用同一 VRM 放两人、自写两段最小 VRMA，按真实操作走一遍。一人播放、另一人中途暂停时，撤回和重做道具材质与另一人的移动，播放者的时点、画面和播放都保持，暂停者停在原时点。撤回速度只恢复速度。物理运行中撤回，发束回到边界步数，动作照常播放；撤回「继续物理」只暂停物理，动作继续。播放中保存后撤回唯一的改动，不算未保存。跳转跨过两次道具移动时保持播放；跨过拖动时点时回到所落行的记录时点并暂停；撤回拖动则回到拖动前的时点。移除人物或换片段后撤回，按记录时点暂停恢复。Alicia 0.51 与 VRM 1.0 Twist 都通过，各约 1 秒，发束回到第 36 步。实现未改动；待决第 9 项标为已实现，取舍记入 B 区 BB-D32。
- BX-20 光圈形状与焦外旋转分开（2026-12-05，release 诊断版，BB-D35）：
  - 改前：「焦外旋转」滑块只有一个值 `rotationRadians`，身兼两职。多边形光圈时它只把多边形整体转一个角度，离轴拉伸被关掉，所以叶片光圈做不出焦外旋转；圆形光圈时同一值驱动随像场增强的离轴拉伸，才是真的旋转散景。BX-20 不认同一效果换标签，这一项其实只对圆形光圈成立。
  - 改后：`rotationRadians` 只表示叶片角度，面板「叶片角度」只在选了叶片时显示；新增 `swirlRadians`，即「焦外旋转」，所有光圈都有。焦外旋转沿用原圆形光圈的公式，多边形光斑按同样方式拉伸。CPU 光圈核、均衡档（多边形或有焦外旋转时走二维光圈）和 GPU（可分离快路只在圆形且无焦外旋转时用）同步改。随像场变化的光圈核只由口径蚀和焦外旋转触发，叶片角度全画面共用一个核。
  - 兼容：项目、检查点的摄影配置和镜头设置文件走同一解码。撤回历史在内存里存同一结构，不经旧格式。没有 `swirlRadians` 的旧文件：圆形光圈的旧角度移为焦外旋转、叶片角度归零；多边形光圈的旧角度保留为叶片角度，焦外旋转为 0。之后切换光圈形状，两个值各守原义。
  - 验证（`--offscreen-camera-lens-check`，用 `Experiments/FixedCameraDepth` 生成的夹具）：新增九个亮点的光斑对照。焦前亮点放在合焦的黑底上，每个光斑就是该处的光圈核；另一遍全部放在焦后。六叶片加 0.4 弧度叶片角度：中央六边形按六重角向测得转 0.410 弧度，边缘和角落的光斑与中央完全相同。六叶片加 60° 焦外旋转：中央光斑与无旋转时完全相同，质心偏移 0；边缘光斑的交叉矩由 0 变为 −0.131（焦前）和 +0.130（焦后），方向相反。没有 `swirlRadians` 的旧镜头设置文件经产品入口读入：圆形 60° 读成焦外旋转 60°、叶片角度 0，改成六叶片后仍是焦外旋转；六叶片 0.4 弧度仍是叶片角度；新文件两个角度往返不变。舞台场景新增五叶片加焦外旋转；照片路径的镜头加了焦外旋转，存档重开后设置和画面逐像素一致。18 次虚化 GPU 对 CPU 没有超过 2/255 的像素，最大 1/255。
  - 与改前构建逐像素比较（改前源码副本另建诊断版，临时加入同样的光斑对照）：改前圆形 60°「旋转」与改后圆形 60° 焦外旋转的画面（CPU 与 GPU）、六叶片 0.4 弧度光斑（口径蚀为 0，改后不再按像场分核）、圆形 60° 光斑，以及其余未改控制项的画面全部相同。`--offscreen-photo-gpu-check`（Round P、Alicia 0.51、iPhone 人像）写实 20 帧通过，三通道 p99 都是 0，超过 8/255 的像素不到 0.002%。含六叶片转角光圈的镜头场景，轻量三档、写实三档和 3024×4032 导出，CPU 与 GPU 画面都与改前构建逐像素相同。
  - 未验：面板未上屏，「叶片角度」的显隐、键盘操作和 VoiceOver 朗读只经编译，沿用相邻滑块的同一写法。
- 前台复测（2026-12-05 下午，用户空出屏幕；`b7d606c` 的 release 诊断版，M1 Pro 120 Hz）：
  - `--onscreen-ui-check` 十项全部通过，此时场景层级已在悬浮面板里（BX-48）：双击与右键「重命名」就地改名、Return 确认、Esc 取消；照片画布与深度画布键盘取点等于单击；未开全键盘控制时点选灯光行按 ⌫ 只删添加的灯；遮挡蒙版一笔后 ⌘Z 撤回；物体导出提示按 Esc 关闭；摄影面板 HDR 开时 drawable 最大 2.67、关时压到 1.0。这次屏幕报告的当前 EDR 余量最高 2.62（以前一直是 1.00–1.20）。之前两次因 QQ 占着前台、窗口不能成为主窗口而未跑。
  - `--onscreen-frame-rate`（视口已铺满整窗 1600×1000 pt，3200×2000 px；BX-48 之前为 1215×948 pt）：空闲、拖动、环绕、物理接触 119.5–120 FPS，无超过 33 ms 的帧。
  - `--onscreen-frame-rate --round-open`（含 BB-D39、BB-D44、BB-D45）：Round、Donut、Treble 充气、放开、旁有自由方块充气、顶上固定方块充气四段都是 117.7–119.8 FPS；超过 33 ms 的帧全程一帧（Treble 旁有自由方块充气时 33.8 ms）。
  - 仍需人眼：玻璃效果与按钮条、红绿灯的对齐，面板边缘拖宽的手感等（见上条 BX-48「需上屏核对」）。
- BX-48 整窗渲染区与悬浮面板（2026-12-05，取舍见 B 区 BB-D42）：
  - 改动：窗口改为隐藏标题栏（`.windowStyle(.hiddenTitleBar)`），去掉工具栏，3D 视口铺满整个窗口，红绿灯保留。`WorkspacePanelController` 由 `NSSplitViewController` 改为自排版的控制器：视口占满，场景层级和检查器是 `NSGlassEffectView` 玻璃面板，离窗口边 10 pt、顶边 52 pt。面板高度取内容高度（场景：标题行加列表内容；检查器：表单内容；未选择对象时 150 pt），超过窗口可用高度后在面板内滚动；选中物体改变检查器高度时只动面板，视口不动。宽度沿用原记忆和上下限（155–640、230–760 pt），拖动面板内侧边缘调整，整次拖动记一条「调整面板宽度」历史；窄窗口时两侧按超出最小宽度的部分等比收窄，保证中间 420 pt。显示状态、预设、「恢复标准布局」和撤回重做沿用原 `WorkspacePanelActions`。旧版 NSSplitView 存下的宽度在没有启动布局时读作初始布局。
  - 原工具栏按钮全部移到窗口顶部的悬浮玻璃按钮组：左组（红绿灯右侧，按实际按钮位置对齐）是「场景层级」；右组依次是操作历史、「场景文件」、相机视图、「摄影」、暂停／继续物理（及重新关联物理原件）、「工作区布局」、「检查器」；长导入的进度和「取消导入」在右组左侧另成一组。标题、`.help`、停用条件和无障碍名称不变。「添加对象」菜单（全部添加和导入项）移到「场景」面板标题右侧（＋）。按钮组的空白处拖动可移动窗口，双击按系统「双击窗口标题栏」设置缩放或最小化。「工作区」菜单新增「显示或隐藏场景层级」（⌥⌘S，原系统侧栏键）和「显示或隐藏检查器」（⌥⌘I）。
  - 视口叠层：左下角工具条只在场景面板向下伸到底部 64 pt 内时右移避开；顶部状态提示从 52 pt 起并避开两侧面板；底部提示、拖入 USDZ 的选择和物体导出进度排在两侧面板之间。摄影预览（照片和控制栏）排在两侧面板之间、按钮条以下；「3D物体编辑」双栏时上方 3D 视口照样铺满宽度。场景列表空时显示一行提示。面板拦下自身区域的点按、拖动和滚动，其他位置照常交给视口；视口 `WorkspaceARView` 不再被当作标题栏拖动窗口（`SceneViewport.swift` 只加了这一行和左下工具条的左内边距）。
  - 验证（debug 诊断版）：改写的 `--offscreen-layout-check` 通过（视口铺满、面板位置与标准宽度、内容高度与封顶、只在面板到底时让开左下工具条、两侧显示切换与宽度保持、两侧都隐藏、窄窗口等比收窄后恢复、项目布局恢复；原侧栏动作历史与命名布局两段照旧通过）。加参数时在隐藏窗口画出真实工作区，截图核对：场景面板 90 pt 高（标题加一行），检查器到窗口底部后滚动，按钮条在顶部两端，左下视口工具条未被遮挡。`--offscreen-check` 与 `--offscreen-fixed-photo-object-edit-check`（含摄影布局切换、删除、恢复标准布局与撤回重做）通过。发行版编译通过。
  - 需上屏核对：玻璃效果与按钮条和红绿灯的垂直对齐（离屏截图不画玻璃和 3D 画面）；按钮组空白处拖动窗口、双击缩放；全屏进出；面板边缘拖宽手感与光标；检查器换选中物体时的高度过渡；视口顶部 28 pt（标题栏下）点按与拖动仍是视口导航；VoiceOver 朗读面板分组名和边缘调宽；浅色和深色外观。
- BX-45 左键修饰拖动、BX-47 操控轴悬停高亮（2026-12-05，release 诊断版，BB-D40）：
  - 导航：Blender 预设加 Shift+左键拖动平移、Option+左键拖动缩放（取代原 Option+左键环绕）；Maya 与自定义不变。移动 3 点后才导航，Shift 单击仍选择；在把手、旋转环和标记上按下仍操作它们；从物体、布景上开始只动镜头；拖动中修饰键变化不改动作；一次拖动一行历史。设置页、视口提示与无障碍说明同步更新。
  - 高亮：指针停在移动轴或旋转环上，该轴变黄；判定与按下时一致（先纯投影，靠近把手才打一次射线核对遮挡与标记优先），拖动时保持，离开、隐藏、换工具、相机移动、窗口失焦时恢复。
  - 验证：`--offscreen-workspace-navigation-check` 新增 Shift+左键从另一物体开始平移、Option+左键向上拉近且中途按 Shift 不改动作、低于阈值的 Shift 单击选中物体且相机不动、Option／Shift+左键从 Y 轴开始仍移动物体、Control+左键与 Shift+Option 不导航、Maya 保持 Option+左键环绕；`--offscreen-check` 新增悬停 Y 箭头只亮该轴两段、Command 不亮、换到旋转工具与窗口失焦时取消、按下与拖动中保持、悬停 Y 环整环高亮、离开后三轴恢复原色、悬停不改场景与历史。两项均通过。
  - 未验：未上屏。高亮颜色的实际观感、真实触控板按下拖动与 Option 缩放的手感、跟踪区在窗口切换和全屏下的进出事件只经编译与离屏事件注入。
- BX-44 Round 统一颈部、去横纹和颈部鼓包（2026-12-05，release 诊断版，取舍见 B 区 BB-D43）：
  - 颈部：Round 四态的颈部换成 Donut、Treble 共用的颈部（两包四态的颈部逐微米相同，在其认可网格上按高度量出，`CommonNeck.swift`）。P、Normal 是中面半径 5.40 mm 的直管，到卷边外底上方 21.5 mm，Round 自己的身体整体上移到管顶才开始变宽（P +3.1 mm、Normal +15.6 mm）；MAX 从卷边起几乎平展，圆转进 55.35 mm 的粗管，到约 145 mm 处以 14 mm 宽的平滑最大值（曲率连续）接上 Round 自己的锥面；D 的颈部压成跑道形截面（外壁 8.42 × 0.94 mm，到 22 mm），其上 10 mm 内过渡到 Round 自己的圈。
  - 横纹：Round 原件身体上相邻圈最远相距 24–30 mm，按圈中心连成折线时每圈拐 3–12°，画出来就是一道道横纹。子午线改为过各圈中心的向心 Catmull–Rom 曲线（Yuksel 等 2011，疏密突变处不打结、不过冲），0.5 mm 重采样后再做 Taubin 平滑（λ 0.5、μ −0.53，30 轮），曲率由每圈一个尖峰变为连续；D 的各圈之间也沿每列按同样的曲线插值。
  - 颈部鼓包：P 到 Normal 之间膜几乎不受力，颈部被拉长到约 45 mm、底部压平，离两个认可形都远，原画法（物理加按体积混合的修正）在颈部鼓起。改为与 Donut、Treble 相同：P 到 Normal 按尺寸（体积立方根）逐点直线移动，膜仍给出表压。Normal 到 MAX 仍画物理加修正，但 MAX 粗管以内的颈部（其上 10 mm 静止长度内渐变）从 Normal 的形直线移到 MAX 的。先试过只在颈部直线移动、其余画物理：两段相接处出现平台和交叉，弃用。
  - 验证：`--offscreen-round-open-check` 通过。各态高度、宽度与新形相符（P 117.4、Normal 396.6、MAX 617.9 mm，原件 114.3、381.0、617.9 mm），修正前物理距认可形 Normal 17.0、MAX 20.0 mm 内，凹陷、接触与场景各段照常。检查新出 `round-open-neck.png`（下部放大四倍）：各气量的颈部都是一条连续曲线，没有鼓包、台阶，也不留气嘴旁的未充气段。离屏视口中 Normal、MAX 不见横纹。
  - 未验：未上屏；D 的扁颈只在侧视图和小图里看过。BX-44 中 Donut、Treble 的各条另做。
- BX-44 Normal 到 MAX 之间的颈部（2026-12-05，release 诊断版，取舍见 B 区 BB-D45）：
  - 检查新增颈部切面（`shell-open-neck.png`）和 Normal 到 MAX 之间两张视口截图（`round-open-viewport-4/5.png`，Round 检查同样多出两张），用来看 9–20 L 的颈部。
  - 原因：Normal 到 MAX 画的是物理加按尺寸混合的修正。颈部的物理在这一段仍接近 Normal 的细管，MAX 的修正却在气嘴旁加出穹底，混合后 Donut 在三分之一处成为圆头加收腰再接锥面，Treble 在气嘴上方多一个小鼓包，看起来是两段。
  - Donut、Treble：颈部按画出形自身的走向光顺。在绕气嘴轴的 36 个扇区里，按 MAX 上的「高度＋半径」把颈部顶点读成一条轮廓，沿颈部做约 20 mm 宽的平滑，气嘴端固定；每个顶点按所在轮廓的变化移动，到 MAX 粗管顶以下 40 mm 起渐出，在 Normal、MAX 两端为零。三分之一处 Donut 成为一条圆顺的颈部，收腰和圆头都没了；Treble 的小鼓包消失，锥面不变；三分之二处 Donut 去掉了一道细台阶。
  - Round：颈部（MAX 粗管以内及其上 10 mm 静止长度）不再逐点直线移动，而是在 Normal、MAX 两条颈部曲线之间按长度比例混合：每个节点在两端各取其在颈部全长上的比例，中间取两者的混合并落在两条曲线混合后的同一比例处。混合进度跟随其上身体的画出进度（渐变带节点从 Normal 位置向 MAX 位置走了多远），不再按体积。原来的逐点直线移动在两端的弯处叠出折角；新画法各气量都是一条连续曲线。
  - 试过而未用：Donut、Treble 也按长度比例混合两端颈部（Round 的做法）。Donut 三分之一处成为光滑锥面，好于原来，但在与身体相接处起折；按身体进度定步速后 Donut 更好，Treble 却更差：Treble 的身体不沿 Normal 到 MAX 的路径走（下部垂得低，临近 MAX 才升成粗管），按它定出的进度只有 0.08–0.29，颈部变细，在身体下形成一道领口，渐变带内仍差 10–16 mm。逐点直线插值（上一版的尝试）在中间形上折出台阶，也已弃用。
  - 验证：`--offscreen-shell-open-check`（Donut、Treble）和 `--offscreen-round-open-check` 通过；Normal 接缝仍在 0.002 mm 内；Normal 到 MAX 之间一次画出（含壁厚）中位 Donut 1.65 ms、Treble 0.85 ms（原 0.67 ms 左右）。
  - 未验：未上屏；BX-44 中 Treble 的眼部遮挡、接缝和 D 的尖角见下条。
- Treble 眼孔遮盖与 seam、D 尖角（2026-12-05，用户审阅「绿框处的孔洞被遮盖了……0.5L 到 25.34L 都存在」「treble deflated 绿框也有尖角」，诊断版，取舍见 B 区 BB-D44）：
  - 眼孔：物理在 Normal 把眼孔压成一道缝，配准从这个起点出发后，孔道后口一圈画出节点折进孔里，最近点落在孔道对侧或朝外的面上，拉不出来，画出来是一层盖住眼孔的皮，与孔壁相接处就是 seam；P 到 Normal、Normal 到 MAX 都按 Normal 的画出形混合，所以整个气量范围都有。改为先画 MAX（眼孔开着），Normal 配准后若有节点离认可面超过 0.4 mm，就把它们周围 8 圈的膜节点改从 MAX 画出形（按两态外壁范围逐轴缩到 Normal）出发、3 圈内渐变回原起点，重新配准；剩下离面的少数节点及其 4 圈再做 Laplacian 平滑加按朝向投影（`eyeStart`、`opened`、`settled`）。Normal 离面像素 458 → 1，P、P–N、Normal、MAX 的眼孔放大图都通透、无 seam。
  - D 尖角：D 由缩小的 P 取 D 上最近点得到，P 在 D 腰部凹口外侧，相邻点分别落到凹口两边，三角形跨过凹口成一扇细条，画出尖角和翻面。现把边长超过缩小 P 上 2 倍的三角形和相邻翻面三角形的角点及其 4 圈同样平滑投影（`bridgesSettled`），翻面三角形对 12,565 → 约 1,500；右腰和上部尖角消失。
  - D 左下腰部：认可 D 在中瓣下方有一道约 25 mm 深、3–4 mm 宽的窄槽，缩小 P 的下瓣高出 4–8 mm、凹口窄，下瓣顶部（边缘和两侧的片）的最近点落在槽的上壁，三角形跨槽，平滑后折成根部尖的细条（约 300 个节点离面，最深 2.4 mm）。片的法向只朝 ±y，分不出该落在槽哪一侧，只有朝上或朝下的边缘节点分得出。现在 `bridgesSettled` 后若有节点离 D 超过 1 mm，就在其 16 圈内找边缘节点：它在朝向一致（60° 内）的面上的最近点若离普通最近点超过 2 mm，即判为画到槽对侧；以它们为种子取 24 圈重画，边缘节点放到朝向一致的点，其余节点按邻点位移平均（调和插值，做法近于以边缘为边界的 Tutte 式嵌入），再投到朝向一致的最近面；仍跨缝处在 D 面上切向滑动（不跳到槽对侧），最后再平滑一次（`sidesRepaired`、`slid`）。最近点查询加了按三角形筛选的版本 `TriangleTree.closest(to:where:)`，原查询共用同一搜索，结果不变。没有这种折叠时（Donut、Treble 其他腰部）D 与改前逐点相同。同一拟合上比改前：离面节点 341 → 19（剩下的在右上腰部，最深 0.67 mm，改前即有），三角形中点离面 1,287 → 508，翻面三角形对 1,584 → 1,623；移动的节点只在左下腰部。
  - 凹陷：眼孔附近画出节点的旋转框架在物理与画出不一致处会相互扭转，凹陷时画出三角形翻过 120° 而放弃。`ShellDent` 对相邻框架相差超过 45° 处 6 圈内、相差超过 15° 的节点，用 3、6、9 圈逐次重拟合框架（Donut 无此类节点，不变）。
  - 缓存：画出内容变化，派生版本 9 → 10，D 槽修复后再到 11；已有版本 9、10 的缓存只按存下的拟合重画画出形（约 16 s），不重新拟合。`BBOX_SHELL_CACHE` 可设为绝对路径的缓存文件夹。检查新出 `shell-open-curl.png`（上部三分之一的放大图：D、P、P–N、Normal、N–MAX ¼ ½ ¾、MAX 画出形，下行为认可外壁）和画出膜、认可外壁的孔数。
  - 验证：Treble、Donut 的 `--offscreen-shell-open-check` 均通过；两者孔数为膜 1、认可外壁 1。Treble Normal 压入 2–10 mm 五步全部成形（凹陷 2.67–12.18 mm，改前 8 mm 起不再凹陷）；随充气顶住固定盒到 14.44 L（改前 13.94 L）。Donut 各项与改前一致（D 视口像素 26805 → 26811）。颈部 22 mm 以下不变；Normal 画出形相对改前中位移动 1.09 mm，超过 5 mm 的只在 134 mm 以上的眼孔一带。D 槽修复（派生 11）后两者检查再次通过：Treble 全新拟合（647 s），Donut 由版本 10 重画；检查新出 `shell-open-deflated.png`（D 画出形整体与左下腰部放大，上行画出、下行认可外壁）及 D 离面、翻面统计，Treble 两次全新拟合离面节点 14、16（最深 0.60、0.65 mm）、翻面 1,545、1,566 对，Donut 0 个、6 对。改前改后的左下腰部对照图在诊断目录（不入库）。另发现 Treble 全新拟合逐次不同：同一版本两次 Gent 极限 144.7、145.6（迭代 24、29 次），cdb8346 一次 144.9（25 次）；Normal 压入 10 mm 凹陷 11.21、11.36 mm 对 11.79 mm，随充气顶盒 14.32、14.78 L 对 14.65 L，上面「2.67–12.18 mm、14.44 L」也只是当时那次拟合的值。推测是并行稀疏分解的末位差异经 LM 停止条件放大，未查证。
  - 未验：未上屏。N–MAX ¼–¾ 眼孔右侧仍有几道浅褶痕；MAX 画出形有约 60 对翻面三角形（改前 15），放大图里看不出。D 槽口处中瓣下缘有几处小起伏；右上腰部仍有少数节点离面 0.4–0.6 mm（改前即有）。
- BX-46 单个物体调整尺寸（2026-12-05，诊断版与发行版编译，取舍见 B 区 BB-D41）：
  - 检查器「旋转（度）」下新增「尺寸」：方块填宽、高、深，球体填直径（毫米）；导入的 USDZ 道具填统一缩放（%），并只读显示缩放后的外形尺寸。每提交一个数值记一行「调整〈名称〉尺寸」。每轴 1 毫米–10 米、缩放 1%–10000%，越界夹到边界。气球（内置、静态、充放气）和 VRM 人物保持原尺寸，「尺寸」里显示外形尺寸和原因；双压具试验里的压具先移除试验才能改。
  - 实现：方块、球体改 `SceneObject.size`；导入道具用 `ImportedModel.scaled(to:)` 从原件生成新模型（尺寸、盒代理、刚性接触索引、视口实体、摄影网格一起缩放，`ImportedRigidContact.scaled(by:)` 只乘坐标）。质量随体积。视口在尺寸变化时重建实体、点选形状和穿入轮廓。项目文件为导入道具加可选键 `scale`，旧文件照原尺寸打开。未改 `ShellDent`、`RoundOpenDent` 等凹陷与接触文件，它们读到的道具尺寸和接触索引已是缩放后的。
  - 验证：`--offscreen-action-history-check ContactPads.usdz` 的新尺寸段（一行历史、夹限、撤回重做、保存重开、暂停改宽穿入自由方块两者高亮并拦继续、解除固定后按新半高落地、USDZ 200% 的接触索引与摄影网格加倍及重开）、`--offscreen-check`（新增方块改尺寸后视口实体重建）、`--offscreen-workspace-navigation-check` 均通过；发行版编译通过。
  - 未验：未上屏，检查器数值框排版只经编译；缩放道具压 Round、Donut、Treble 或试验膜只经代码路径核对。
- BX-46 补做 VRM 人物缩放（2026-12-05，取舍见 BB-D41 ⑥）：人物在「尺寸」里填统一缩放（%），夹限、历史行、撤回重做和存档同导入道具（`SceneDocument.Avatar.scale`）。姿势、发束、视线、锚点和四肢链留在原件尺寸的人物空间，只在场景边界绕人物中心乘缩放（`VRMPhotoSubject.scenePoint(fromPerson:)` 等），摄影与视口网格去中心后乘比例；发束检查点与姿势库不受缩放影响。
  - 验证：`--offscreen-vrm-limb-history-check`（Alicia 0.51、VRM 1.0 Twist）新增缩放段通过，200% 人物的视线、四肢关节、发束尾端、锚点、运行后的发束和摄影网格等于 100% 人物放大一倍（≤ 0.2 mm）；`--offscreen-vrm-spring-check`、`--offscreen-action-history-check ContactPads.usdz`、`--offscreen-workspace-navigation-check` 通过；发行版编译通过。
  - 未验：未上屏；缩放人物的视口点选、锚点与发束手柄的屏幕拖动只经代码路径核对；运行中移动缩放人物时发束惯性按原尺寸计（BB-D41 ⑥）。
- BX-51 Option＋左键按住充放气（2026-12-06，用户同意待决事项第 17 项的建议，照 BS 2D）：
  - 改动：只在 Blender 预设下，Option＋左键按在运行中的充放气气球上，按住期间以气球当前速率充向 MAX，Shift＋Option 放向排空；按住时按下或松开 Shift 换向，拖动指针不改；松开即把目标设为当时气量。整段一行历史，按起手方向记「充气」或「放气」。变换轴、标记仍优先；按在别处（含静态气球、普通物体）照旧是 Option 拖动缩放，从空处起手的缩放划过气球也不变；Shift＋Option 按在别处照旧不做事。Maya 与自定义预设不充气。⌘＋左键、右键拖动、Control＋左键不变。设置页与视口提示加上这条。
  - 意外与交叉：物理暂停或气球退出物理时不起手，按下仍是 Option 缩放（检查器在暂停时直接跳到目标气量，按住式若照搬会一按就到 MAX）；按住中暂停后换向，目标停在当时气量。撤回、其他操作接管历史、窗口失焦、换文稿、气球被删、相机换视角，都在当时气量停下并结束这一行；按住中再按下左键（丢失的松开）先结束上一次。按住中中键、右键不接管，滚轮与捏合会结束按住。
  - 验证：release 诊断版构建通过；`--offscreen-workspace-navigation-check` 加可选参数 `--open-balloon <Round v11 交接包>`，在独立场景里用真实 Round v11 OPEN 验证：Option 按住目标为 MAX、0.5 s 由 15.83 L 充到 16.33 L，按下 Shift 换向放到 15.50 L、相机不动，松开目标等于气量、一行「充气」、之后不再变，一次撤回回到按前；Shift＋Option 一行「放气」；按住中撤回、暂停时点按、空处起手划过气球的缩放、Maya 的 Option 环绕都不改气量。带与不带该参数都以退出码 0 结束；`--offscreen-action-history-check ContactPads.usdz` 通过。
  - 需上屏：真实鼠标与触控板按住充放气的手感（按下即开始、松开即停）；按住中按放 Shift 换向（离屏是直接送 `flagsChanged`）；按住时切到别的窗口后回来气球已停；视口提示与设置页文字排版。
- 前台复测（2026-12-06 09:49，`6a7cca6` 的 release 诊断版，负载 6–7，M1 Pro 120 Hz）：合入 BX-21 数值框与改名提交、BX-51 按住充放气、BX-56 之后重跑。
  - `--onscreen-ui-check`（iPhone 人像＋iOS 18 HDR 样张）十项全部通过：场景列表双击与右键改名、Return／Esc、照片与深度画布键盘取点、灯光列表 ⌫、深度蒙版笔画撤回、物体导出结果 Esc、照片面板 EDR（HDR 开最大 2.674、余量 2.62，关时不超过 1.0）。
  - `--onscreen-frame-rate --round-open`（Round v11）：充气、放开、旁有自由方块充气、顶上固定方块充气四段画面 119.4–119.8 FPS，超过 33 ms 的帧 0；顶着固定方块时凹陷每秒 5.2 次（BX-34 目标 30），作为 BB-D57 合入前的对照。
  - 两项检查都不操作 BX-21 新加的「保存前提交」与 BX-51 按住，这些仍需上屏（见各自条目）。
- 凹陷每次请求的耗时分布（BX-34，2026-12-06，`03eb3d4` 对 BB-D57 首个提交 `cf51661`，release 诊断版加 `-DDENT_PROFILE` 与未提交的分项计时，补丁和原始记录在项目外；负载 15–44，耗时差 20% 内视为噪声，次数不受负载影响）：
  - 三族每次请求约 190–230 ms（拖动、充气顶着、MAX 处凹住），即每秒约 4–5 次。BB-D57 让 Round 在 MAX 顶着固定方块时每次请求的迭代 17 → 2、数值分解 25 → 2，耗时 1115 → 228 ms；Donut 不变；Treble 充气中因每次请求新建一次接触稀疏结构反而变慢（151 → 199 ms，打气顶着 4.4 → 2.6 次/秒）；BB-D57 定稿 `179dd81` 已退回自接触只取对角块，不再随接触集重建稀疏结构，这项变慢不随定稿合入。Donut、Treble 在 MAX 处的 CCD 步长比例中位仍为 0.00–0.01（BB-D56 的卡住未变）。
  - Round 拖动（BB-D57 后 187 ms）的大头：求解前起点的 `admits` 与 `crossesItself` 约 66 ms（35%，每次请求 1–3 遍全膜检查）；自接触 CCD 每次迭代约 18 ms，合计约 56 ms；数值 LDLᵀ 每次约 11 ms、每请求 5 次（含被拒）约 44 ms；装配、回代和输出约 25 ms。充气顶着时另有接触稀疏结构重建约 30 ms／次、每请求约 1.9 次。牛顿线性代数之外的固定开销已约 70–100 ms，单靠减少迭代达不到 30 次/秒。
  - 可做的方向（按估计收益）：起点检查复用上次已接受状态、只查道具附近；自接触候选集按皮层缓存并以位移上界跳过窄相 CCD；接触稀疏结构用带滞后的超集或复用排序免做 METIS；每请求复用一次分解；只解接触片加缓冲环（收益最大但所解结果会变）。前四项不改所解结果，排在前面；待 BB-D57 合入后接着做。
- 自接触检查提速（BX-34，2026-12-06，BB-D64，`3d51d20`、`08c5f19`，结果逐位不变）：
  - 杠杆 1：自接触邻居表由每次求解的上下文移到每个 Base 的 `DentCache`（`DentContext.selfCandidates` 取 `base.cache.selfCandidates`）；`SelfCandidates` 对最近约 8 个墙（按位逐位比较，−0 与 +0 视为不同，只会漏命中）记住三件事：`selfPairs` 是否判为无接触、最近一对的距离、`crossesItself` 的结果。`admits` 先查记忆再算；`selfPairs` 与 `crossesItself` 自己写入记忆，故 `run` 的装配与 `solve.checked` 记下的末态墙，下次同 Base 请求的起点若逐位相同就直接命中。`run`、`solveOnce` 未动。
  - 杠杆 2a：`selfSafeFraction` 开头，若 `0.8 × 最近一对距离 ≥ （两个最大节点位移之和）× bound × (1+1e-9)`，直接返回 `bound`（IPC 的位移上界；不在 `selfPairs` 结果里的对距离不小于触及范围，故不小于该最近距离；`closing` 不超过两个最大位移之和）。该提前返回不再调用 `SelfCandidates.keep`，邻居表只影响速度，不影响结果。
  - 前提复核（对 BB-D61 后的 `1073edd`）：四条事实仍然成立。BB-D61 加的 `Dent.reached` 与 `run` 的接续驱动不碰 `admits`、`selfPairs`、`selfSafeFraction`；`solveOnce` 对 `start.reached` 为假的起点不再预测，只是少一次 `admits`。`backed` 上下文也取同一 Base 的缓存，没有跨 Base。
  - 影子核对（诊断副本，项目外，不提交）：同一进程内新旧并算，按位计失配。杠杆 1：`selfPairs` 共享表对现建表的个数、顺序、距离、梯度；`admits` 记忆对现算；`crossesItself` 记忆对现算。Round 900 次 `selfPairs`、`admits` 命中 86、`crossesItself` 命中 110，失配 0；Donut 1215、118、118，失配 0；Treble 912、99、102，失配 0。杠杆 2a（含杠杆 1 的核对）：`selfSafeFraction` 新对旧体按位比较，Round 188 次、Donut 711 次、Treble 322 次，失配 0；`selfPairs`、记忆最近距离、`admits`、`crossesItself` 同样 0 失配。提前返回触发：Round 88/188，Donut 80/711，Treble 0/322。影子版每次多建表多算，检查里限时项会因此失败（Round 两次、Treble 一次，Donut 通过），不作结论，正式构建的检查结果见下。
  - 正式构建检查（16:48–17:38，负载 48–270 波动，基线为 `1073edd` 的同配置构建，逐族交替跑；时限项受负载影响）：Donut、Treble 基线与新版都通过；Round 基线两次、杠杆 1 一次、新版三次都有「固定道具拖入墙」或「自由方块在斜面」类时限项失败（基线同样失败）。另有一项只在带杠杆 2a 的构建上出现：新版 Round 三次中两次「自由方块在墙内充到 Normal（重做之后）／放到 P／充一半」方块跑出墙外（箱离原位约 355–396 mm，inside NO，另有 13 帧显示墙穿过方块），基线三次、杠杆 1 一次都没有；新版第三次没有；带共享表与现建表对照的诊断副本（最终树，无旧体对照，`selfPairs` 1135 次失配 0）跑一次也出现了同样的跑出，所以不是偶发一次。影子核对说明每次 `selfSafeFraction` 与 `selfPairs` 的结果逐位不变，故这不是解变了，更像求解变快后时限、帧与显示墙的时序不同暴露 BX-50 一侧的问题；尚未证实，也未排除 2a 的某个未被影子覆盖的副作用（它跳过了 `SelfCandidates.keep`，唯一的副作用）。2a 单独一个提交，需要时可单独撤回。`--offscreen-action-history-check`：其前的 `Project action history passed real USDZ import, undo and redo` 基线与新版都通过；末尾的「无法读取此图片」是交代任务时把输出目录当作第二个参数（该位置应是深度照片）所致，不是程序问题，同日全量回归按正确参数跑通过。
  - 耗时：负载 34–270，未取得可用的前后对比，不下速度结论；需要低负载时的交替复测。
  - 合入主分支后（`6c23945`，接在 BX-50 合入与其 `ShellDent` 网格披覆之上；17:44–17:58，负载 58→10）：Round 两次，腔内方块各段都在腔内、穿墙帧 0，上面「方块跑出」没有再现（BX-50 合入的不凹墙发布规则正针对这类穿墙）；Normal 下拖动凹陷每秒 5.4、6.3 次（每次中位 205、129 ms），该项通过。仍未过的只有「落在顶上的自由方块」：连同方块一起的求解每次约 1.1 s（低负载下也是），2 s 内只有两次，方块仍在下沉，既未停稳也未翻落；属凹陷求解速度的边界（BX-34）。Donut、Treble 整套通过。
  - 余下：杠杆 2b（以邻居表为 CCD 宽相、按同样的 256 分块与顺序做窄相）未做。边界：邻居表覆盖整步时才可用，即 `2×自建表起的位移 + l1 + l2 + 触及范围 ≤ 半径`；`SelfCandidates.Pair` 需增加边索引使边分块一致；`advance` 在 60 子步用尽后依赖次序与 limit，窄相的次序和分块必须与现有逐块一致；不满足则退回现路径。提前返回触发率（Round 约 47%、Donut 约 11%、Treble 0）说明大头仍在窄相，2b 值得在低负载下先用探针测宽相占比再做。
  - 宽相占比实测（2026-12-07 11:08–11:17，子任务；`91b00f3` 加 `-DDENT_PROFILE` 与只加计时的补丁，不提交，补丁存项目外 `prof-out/patch.diff`；每族开跑时 1 分钟负载 3.4–4.9、结束时 6.4–9.9，其间有别的构建，毫秒数偏高，占比受影响较小）：`selfSafeFraction` 提前返回之后分宽相（建盒与格网，到 `edgeGrid` 为止）与窄相两段计时。拖动／打气两项：Round 宽相 36／254 ms、窄相 66／555 ms，占 CCD 33%／28%；Donut 111／458 与 82／386 ms，占 57%／53%；Treble 121／422 与 118／392 ms，占 50%／51%。按「次数 × 每次求解中位」估的总求解时间（约 ±15%），宽相只占 Round 约 4%、Donut 与 Treble 12–14%；同表里数值分解占 25–38%。结论：2b 即使把宽相全省掉，Donut、Treble 也只省约一成多，邻居表本身仍要建或刷新，实得更少；Round 可以忽略。暂不做，排在分解之后。复查条件：分解与窄相都已压下后宽相成为大头，或邻居表能几乎零成本复用时。
- 带自由道具的凹陷求解为何每次约 1.1 s（BX-34，2026-12-06 晚，只测量，代码未改）：
  - 方法：项目外诊断副本（`-DDENT_PROFILE`，每次牛顿迭代、每次求解各记一行，不提交），跑 `--offscreen-round-open-check` 与 Treble 的 `--offscreen-shell-open-check`（19:15–19:37，负载 2–11）。
  - 落在 Normal 顶上的自由方块：每次请求都用满 1 s 时限而不收敛。第一次求解约 6 次迭代后方块位移已稳定在约 10.1 mm、每步不到 0.1 mm，残差由 3.5 降到约 0.18 后在 0.03–0.1 之间来回，每次只降约 5%（目标 1.9e-5），到时限共 34–51 次迭代；后两次先受每步 5 mm 的上限（方块每次迭代下沉约 1 mm），之后同样停滞。方块的时间步最多 8 帧，不是原因。
  - 整体：Round 检查每次 254–311 次求解，收敛 3–44 次（随运行波动），其余多在 0.1 s 或 1 s 时限处结束；Treble 约 196 次中 11 次收敛。
  - 试过两种成熟做法（只在诊断副本里）：① IPC 的步长终止（牛顿方向使任何点移动不超过 10 或 50 µm 即止）：全套检查只省 5%（10 µm）到 14%（50 µm）的求解时间，带自由道具的求解一次也没有触发（方块每次迭代仍动 0.01–15 mm）。② 信赖域特征值过滤（Chen et al. 2024：二次模型预测准时改回不过滤的 Hessian）：199 次改回中 157 次又被拒回过滤，Round 收敛次数由 44 降到 3，自由道具的求解不变，Round 另多出三项、Treble 多出一项 BX-50 失败。两者都放弃。
  - 推测与下一步：停滞不在过滤，也不在时间步；更可能在接触障碍只取 Gauss–Newton 部分（方块在曲面上的转动刚度来自被略去的距离二阶导项）与摩擦滞后。下一步可试：只对物体的 6 个未知量加上完整的障碍 Hessian，或墙与物体交替求解。（其后查明原因不在此，见下一条。）
- 带自由道具的凹陷求解：自身接触整对组装、IPC 步长终止（BX-34，2026-12-06 晚，取舍见 B 区 BB-D66；子任务做，合入为 `c111cb6`）：
  - 自查：项目外诊断副本（不提交），Round 检查只跑「落在顶上的自由方块」一项。带物体的求解逐次迭代记残差，分方块 6 行、接触节点、其余节点三组；在若干迭代处以中心差分求 J·s，与所用矩阵的 H·s 比较，拆出弹性滤波、自身接触非对角块与其余部分（负载 7–20）。
  - 原因：方块正落在顶上，全程不转；方块 6 行的模型与差分一致到 1e-9，几次迭代残差即到 1e-13。停住的残差在颈部压到自身的节点（164–528 个，1080–9573 对）。这些节点的模型误差 98% 是自身接触 Gauss–Newton 项的非对角块：BB-D54 起只取对角块，两层膜一起移动时，各自被当作顶着一面固定墙。弹性滤波只占约 1e-5。物体障碍只取 Gauss–Newton、摩擦滞后都不是原因（方块不转；第一次求解没有上一步的接触）。
  - 整对后同一起点（时限 10 s 比较）：其余节点残差 7 次迭代 0.754 → 0.0013（只取对角块时 7 次 0.11、40 次后 0.0052）。之后在约 5e-4 处缓降（容差 1.9e-5），牛顿步已不到 1 µm；余下的模型误差 7.4e-4 中滤波只占 3.7e-7，来源未追。加 IPC 步长终止后（负载 26–30），第一次求解 12 次迭代、559 ms 收敛。第二次方块随颈部折叠下沉 44 mm，每次迭代受 5 mm 上限，自身接触对增到约 2.3 万，11 次迭代用满 1 s。2 s 内仍是两次求解带着方块，但下沉超过 50 mm，按「落开」通过。
  - 代价：沿用网格的排序时，接触集变化只重做符号分析（10–30 ms，负载约 30）。但折叠使因子填充由 18.1 M 增到 33–40 M，分解至多慢一倍。重新排序得 18.7–22.6 M（沿用上次排序 22–29 M），每次 40–70 ms（负载约 60）。所以沿用上次排序，填充超过上次新排序的 1.2 倍时重排。
  - 检查：
    - 改前（`36715fe`，负载 12–15）Round 未过自由方块与 BX-50 四项（时限项）。
    - 改后前两步（负载 20→35）：自由方块通过（底面离地 440 mm，2 次求解中位 1127 ms，0 帧穿墙），只余同样四项 BX-50。Normal 按 2 mm 由 46 次迭代降到 9 次（1171 → 480 ms），4–10 mm 不变。拖动每秒 4.9 → 5.1 次。到 MAX 仍在颈部倒开（407.7 mm、7.6 N、−61 Pa；改前 581.3 mm、0.7 N、+5 Pa；两者均为时限）。深压各级均为时限，凹深与改前不同。
    - 加上重排序后（负载 55→121）：BX-50 通过，自由方块未过。
    - 同一诊断版开关、同负载对照（64–84）：求解 177 次中 5 次收敛（改前 237 次中 2 次）；10 s 对照新解平均 25 次迭代，3 次中 2 次收敛（改前 100 次、0 次）。但每次迭代约慢 1.5 倍，改后拖动项未过。Donut 同负载对照（46–104）两者都过，MAX 都倒开（0.5 N、+21 Pa），每次迭代约慢 1.15 倍。
    - Donut、Treble 在负载 32→129 与 126→230 都通过。只跑自由方块时，负载 26–65 三次通过，64–84 与 55–121 未过。
  - 未做与边界：没有负载 20 以下的检查；第二次求解受每步 5 mm 上限；残差平台的来源未追；重排序的净效果未在低负载核对。整对使颈部折叠时每次迭代变贵，高负载下时限项（拖动、MAX 倒开、落在顶上的方块）更容易不过。合入时本机负载 200 以上，用户要求只跑必要的测试：合并树（与 `f51483e` 的刚性步改动所改文件不重叠）只确认能构建，三族整套检查未在合并树上复跑。
  - 低负载复测（2026-12-07 09:17–09:39，主线程，负载 3.8–7.3，正式诊断构建）：工作分支尖端（`1e4defc` 构建，源码与 `9929a13` 相同）对照同一尖端只把 `ShellDent.swift` 换回 BB-D66 前（`1aec25c` 版），按 前、后、后、前 交替：Round 各两次，Donut、Treble 各一次。
    - 落在 Normal 顶上的自由方块：改前两次都未过（底面停在离地 450、451 mm，两次求解中位 1083、1085 ms），改后两次都通过（442 mm；1051、1071 ms）。差别只在「下沉过 50 mm」的阈值附近，连同方块的求解仍约 1.05 s，不算解决。
    - Normal 顶按 2 mm 一级压入固定方块，第一级：改前 62、60 次迭代（1154、1157 ms），改后 9 次（411、415 ms）；4–10 mm 各级相近。
    - 代价：Normal 下拖动方块，改前每秒 6.7、6.1 次凹陷（每次中位 127、133 ms），改后 6.0、5.5 次（142、149 ms），约慢一成；充向固定方块每秒 4.9、4.8 对 4.8、4.6 次。MAX 两者都在颈部倒开（约 581–582 mm、0.7 N），不变。
    - BX-50：Round 第二轮改前改后都有同样四项方块离开腔（第一轮都过），Donut 两者都过。Treble 改后一次「外面压着方块时腔内方块被挤出」未过（墙追上外面方块用了 340 帧，改前同项 142 帧且通过）。方块离开腔改前也有，按 BX-50 既有问题追（见「BX-50 方块离开腔：低负载再现与追踪」）；改后墙追得更慢是否让它更易出现，待原因查明后再看。
    - 结论：保留 BB-D66 的三个提交。重排序的单独对照、带方块第二次求解的迭代数、残差平台的来源未做。
- 腔内自由网格道具贴墙时刚性步提速（工作线③，BX-50 的余项，2026-12-06 晚；墙不动时每遍所得接触逐位不变）：
  - 起点：采样（Round 带环面一整次检查，主线程）里 `insideContacts` 几乎占满网格一段的 `advance`。其中每遍都重做的墙顶点一段（`vertexIndices` 的集合与排序、逐点射线奇偶）约占 38%，边越墙的线段求交约 28%，每子步重列时的字典与排序约 11%。
  - 改法（`PropRigidDynamics.insideContacts`、`ImportedRigidContact.vertexIndices`）：
    ①墙顶点：每子步第一遍把道具可及范围加 0.5 mm 内的墙顶点列一次，记下各点是否在网格内，不在时离网格表面多远（0.5 mm 内）。之后各遍只复查当时在内的点，以及离表面不超过它在道具坐标系里位移上界（平移加转角乘可及半径）的点。上界超过 0.5 mm 时退回逐点整查。
    ②边越墙：判据由「较近一端离墙不超过半边长」收紧为「两端离墙之和不超过边长」。离墙距离沿边的变化不超过走过的长度，越墙的边必须满足后者；超出搜索半径的端点按其下界（半边长加 0.5 mm）计。
    ③重列时用数组代替字典，顶点仍按序号、边仍按两端序号排列。
    ④`vertexIndices` 用标记数组代替集合加排序，结果相同，所有调用方受益。
    ⑤缓存另记墙的位姿，墙动了就重列。未固定的开口气球可能在同一遍里被别的道具推动，原先的子步缓存也默认墙不动，这是唯一可能改变所得的地方，只在墙动时起作用。
  - 核对（影子副本，项目外，不提交）：同一进程里新旧两条路都算，按位比较。旧路是原来的边判据、每遍整查墙顶点、原来的 `vertexIndices`，重列时另跑字典版对照。带环面跑三族 open 检查（20:47–20:56，负载 90–110）：每遍所得接触 Round 6000 次、Donut 3500 次、Treble 3500 次都是 0 失配；重列的顶点次序、边表与半边长，以及 `vertexIndices` 的新旧结果，也都是 0 失配。同进程计时（新对旧）：边与墙顶点一段 Round 16.1 s 对 34.5 s、Donut 2.5 s 对 4.8 s、Treble 4.7 s 对 8.6 s；新加的墙顶点列表 6.7 s、0.4 s、1.1 s；重列里不含测距的部分 1.5 s 对 8.8 s、0.9 s 对 3.9 s、1.1 s 对 6.5 s。合计，所改各段在 Round 少约 44%，Donut、Treble 少约 55%；各点测距与叶的下行两边相同，不在其内。另 `--offscreen-prop-rigid-interaction-check`（Round）与 `--offscreen-membrane-check`（ContactPads）新旧输出相同。
  - 计时（诊断版，新旧同时并跑，三族带环面，21:00–21:18，负载 27–83；主线程每帧均值，新对旧）：Round 自由环面落到 Normal 墙上 29.2 对 41.2 ms，放到 D 36.2 对 48.3 ms，充回 Normal 18.7 对 22.1 ms；Donut 13.3 对 17.5、12.4 对 18.2、4.8 对 7.1 ms；Treble 15.3 对 21.4、16.3 对 20.9、5.5 对 5.7 ms。环面最终位置新旧相差在 4 mm 内（凹陷与披覆限时，随时序变化）。检查结论新旧相同：Round 两版都只有已知的「落在顶上的自由方块」未过（BX-34）；Donut 两版都通过；Treble 两版都有同样四项 BX-50 方块项未过（负载约 80）。同晚负载 9–34 的第一轮（只带①的版本对旧版）里，这四项在 Round 只有新版未过，在 Treble 只有旧版未过；方块一段不经所改代码，属已知的时序敏感项。
  - 余下：负载下每帧仍在 13–36 ms，远超 120 Hz 一帧的 8.3 ms；剩下的主要是每子步重列时的叶下行与逐点测距、每遍的近墙点复测与边求交，这些属于方法本身，再减要改结构（例如墙不变时跨子步保留列表），未做。低负载下的计时未取。
  - 其后（`f51483e`）：网格朝 26 个方向的支撑点只取决于网格本身，原先每遍重查（约占 `insideContacts` 的 7%），现在随子步列表保存，结果相同。这一版的 Donut 带环面检查在负载 220–253 下两次都有 BX-50 方块项未过（拖入包住的墙内、存档重开等），这些场景里没有网格道具，不经所改代码；同晚负载约 80 时不带此改动的版本整套通过，按时序敏感项处理，资源紧张未再对照。这一版整次 Round 检查带环面的采样（21:24–21:33，负载约 60）里，`meshInside` 余下：边越墙的线段求交约 30%，重列时叶的下行约 20%，墙顶点列表的射线奇偶约 10%，逐点测距约 8%。边求交已交给一个子任务（不改所得接触）。
  - 其后（子任务做，`332d67a`，合入为 `826457b`）：边越墙求交。原先每条近墙的边每遍都从墙的层次结构根部往下找（节点包围盒的线段测试占大半，每次另分配一次栈）。
    - 改法：一条边在本子步里第一次过边判据时，收集包围盒与「这条边的包围盒向外扩 0.5 mm 加当时的位移上界，再加 0.1 µm 级舍入余量」相交的墙面，存进子步缓存。此后各遍（含这一遍）只对这些面做原来逐面的包围盒线段测试与三角形求交，排序与合并沿用原来的。
    - 为何结果不变：墙不动（动了就重列），每个端点离列出时的位置不超过 0.5 mm（超出即重列），所以本子步内这条边可能穿过的面都在其中。节点的包围盒是其下各面包围盒的并，线段测试对盒子单调，原来逐层下行能测到的面与这里测到的相同，所以交点逐位相同。
    - 核对（影子副本，项目外）：同一进程先跑新的边循环、再跑原来的，按位比较所得接触，模拟沿用旧路的接触。Round 带环面 open 检查（22:21–22:34，负载 305→221）共 6500 遍，其中重列 3312 遍，0 失配。同进程计时，边一段新 12.3 s 对旧 24.7 s（新的先跑、缓存较冷，偏向旧路），少约 50%。
    - 覆盖的边界：这次两条路的边一段都没有产生接触（墙没有折到让一条边两次相交），所以逐位相同只覆盖「两边都不出接触」。有接触时的逐交点比较没有取得，这部分靠上面的包含与单调论证；主线程读代码复核了论证，逐面测试与原来相同。
    - 其他检查：影子副本的 Round 检查 FAIL（已知 BX-50 方块项与时限项，外加拖入、存档重开、撤回重做等项，负载约 300、每帧 72–94 ms）。模拟用的是旧路接触，且每遍与新路逐位相同，所以与所改代码无关，未重跑。`--offscreen-prop-rigid-interaction-check`（Round）新旧输出除计时外相同。按用户限资源的要求，Treble、Donut 未跑。
    - 余下：重列时的叶下行（约 20%）与墙顶点射线奇偶（约 10%）未动；有接触时的逐交点比较、低负载计时未取。
- BX-50 方块偶发离开腔：读代码得到的一个候选（2026-12-06 晚，未验证，未改代码）。腔内外每帧开始时按道具中心的射线奇偶判一次（BB-D48 ②），不随帧保留。放空或刚开始充回时墙皱在方块周围，若某处自接触没完全分开，墙片自身重叠，射线穿过重叠处会多数一次。这时读作偶数，这一帧方块被当作外侧道具，按外侧接触沿最近面外法线推出，一帧内整个推到墙外，所以可以没有穿墙帧。这与 Treble 那次「0 帧穿墙、离放置处 294 mm」相符，两次也都在「撤回重做后充回 Normal」。核对办法：诊断副本里对已在腔内的道具每帧记录判定，记下由内变外的帧和那时射线的交点数。若属实，改法可借鉴连续碰撞里「侧别随时间延续」的做法：上一帧在内的道具，除非中心这一帧确实穿过墙（对中心的位移线段与墙求交），否则仍判在内。
- VRM 法线贴图（BX-07，2026-12-06 晚，写实摄影的 CPU 与 GPU 光追；子任务做，`bceddc3`，合入为 `5333160`）：
  - 读取：VRM 1.0 读 glTF `normalTexture`（`index`、`texCoord`、`scale`）。0.x MToon 先读 `_BumpMap` 与 `_BumpScale`（主纹理坐标），没有时读导出器同写的 glTF `normalTexture`。引用坏了只丢法线贴图，材质照常载入。
  - 切线：有 glTF `TANGENT` 就用。静态 glTF 随节点矩阵转，镜像节点翻转手性；蒙皮人物随关节的线性部分蒙皮，保留 w。没有时由 UV 逐三角累加，再对法线做 Gram–Schmidt，手性按 glTF（副切线指向图像上方）记在 w。
  - 着色：MToon 用着色法线的各处（明暗分界、边缘光、MatCap）和普通受光材质，都改用法线贴图扰动后的法线（OpenGL 约定，+Y 向上）。背面按 glTF 把整组切线框取反；描边外壳仍用自己的法线。GPU 经 `rgba8Unorm` 视图按数据取样，与 CPU 的 `sampleData` 一致，为此 VRM 纹理加了 `.pixelFormatView` 用途。没有法线贴图时两条路径的算式与之前相同。
  - 核对（负载 320–335，`nice -n 10`）：
    - `--offscreen-vrm-photo-check`（`regr-in/vrm/photo`，0.x 与 1.0 的 MToon 夹具，都没有法线贴图）通过，6 张人物帧与 16:59 改前输出逐字节相同。两张静态手臂帧因改前那次带深度照片、尺寸不同，不能比。
    - 法线贴图夹具：脚本生成（项目外），0.8 m 的 MToon 面板，256 px 法线贴图上有四个球面凸起，不带 `TANGENT`，走推导切线。`--offscreen-photo-gpu-check --vrm bump.vrm --only vrm-bump --previews-only`（960×640）三档 CPU 与 GPU 的 p99 差都是 0，最大差 5/255、1/255、2/255，超过 8/255 的像素 0%，深度失配 0%。画面是四个凸起，左上受光、右下背光，与光向相符。
    - 与同样但不带法线贴图的平板对照（standard 档）：差超过 8/255 的 1,685 个像素都在四个凸起的背光一侧；凸起之间的平面与背景不变。GPU 结果与 CPU 相同。
  - 未做与边界：
    - 带 `TANGENT` 的变体（2026-12-07 已渲染，与推导切线逐字节相同，见「轻量预览的 VRM 法线贴图」）、0.x `_BumpMap` 变体和 Seed-san（5 个带法线贴图的材质）没有渲染；姿势下的蒙皮切线也未核对。
    - （2026-12-07 已做，见「轻量预览的 VRM 法线贴图」一条。）轻量预览的 CPU 光栅（`PhotoProjection.rasterizeMaterial`）与 GPU 预览（`PhotoGPUPreviewShader`）仍不用法线贴图，两者要一起改，才能保持 CPU 与 GPU 一致。CPU 那条在左手视空间里着色，副切线的符号要留意。3D 工作区的 RealityKit 材质也不用法线贴图。
    - 明暗偏移贴图（`shadingShiftTexture`、`_ShadingGradeTexture`）、UV 动画、间接光均衡、`KHR_texture_transform` 仍未做。（2026-12-07：1.0 明暗偏移贴图与 `KHR_texture_transform` 已做，见下方「MToon 明暗偏移贴图」「VRM 贴图变换」。）
    - 夹具、脚本与输出在项目外的临时目录。
- VoiceOver 补缺（2026-12-06 晚；子任务做，`25b23a4`）：
  - 改动：景深编辑画布上的三处装饰图标（采样十字、渐变方向箭头、渐变编号标记）对 VoiceOver 隐藏。可见文字、布局和行为都没变。
  - 审计范围有误：子任务的工作树起于 `c023d25`（12-02），审计是在旧源码上做的。它另报的「姿势库已选行的对勾隐藏、补 `.isSelected`」，在 12-03 的 `1e28ec1` 起就已在现行代码里，摘取时没有改动。它说的「仅图标控件都已带标签」不能当作现行代码的结论，要在现行代码上重做审计，见 [应用交接指南](Handoff-Guide-App.md) 3.9 节。
  - 核对：没有跑 `--offscreen-layout-check`，也没有在实机上用 VoiceOver 复核。
  - 2026-12-07 已在现行源码上重做审计（`551a473`，子任务从 `500779a` 起）：
    - 改动：「目标气量」滑块原按 0–3 的刻度序号读成百分比，现读目标气量的升数，与旁边读数相同；浮动面板边缘分隔条的值描述带「点」。
    - 核对后无需改的：仅图标按钮（`labelStyle(.iconOnly)` 或带标题的 `Button`）、行徽标、装饰图标隐藏、灯光／姿势／历史已选行的 `.isSelected`、滑块与坐标框的单位。
    - 未改：浮动栏「场景层级」「检查器」按钮不播报面板显示与否，状态在 AppKit 侧（`WorkspacePanelActions`），要接状态，记入待决 6；「吸收强度」滑块值无单位，标签已写「每毫米」。
    - 核对：诊断版构建（负载 20–22）；`--offscreen-layout-check` 与 `--offscreen-workspace-navigation-check` 通过。这两项检查不读 VoiceOver，两处改动没有断言。实机朗读仍待用户（待决 6）。
- 今晚物理改动的代码审查与两处修正（2026-12-06 晚；审查子任务只读，覆盖 `ea2f7e7..8e429a5` 的 `Sources/`）：
  - 审查认为以下几项无误：BB-D66 的整对组装（槽位映射、链接集合、held 节点、正半定）、`SparseOrderUser` 用法、加锁，BB-D65 的旋转删除，以及 `insideContacts` 的漂移上界、边判据、数组重列与支撑点缓存。
  - 修正（`ShellDent.swift`，主线程）：
    - ① IPC 步长终止只在用了整对耦合分解时触发。耦合模式的符号分析失败时，会退回只含各节点自身块的网格分解；这条退化路径步长偏短，可能把未收敛的解标成 `converged`，让 `dentRounds` 的续解提前停下。分析失败只在内存不足一类情况下出现，所以概率低。
    - ② 自身接触项要有至少两个自由节点才计入 `selfTerms`。只有一个自由节点的项只贡献对角块，这部分已直接加进网格 Hessian，耦合不用它。原先全为 −1 或只有一个自由节点的项，可能建出一个与网格模式相同、没有链接的耦合，多做一次分析、多占一份数值分解的内存。所得结果不变。
  - 留下未改（低）：
    - 两个求解共用同一 `Topology` 且自身接触集互不相交时，耦合会来回重建。现在一个气球同时只有一个凹陷请求，只有离线并发时才会出现。
    - 新耦合沿用上一个的排序与链接，同一状态经不同路径到达时，分解次序不同，舍入级差异可能在阈值附近改变迭代次数。这影响离屏检查的可重复性。
    - `DENT_PROFILE` 下耦合构建时间重复计入。
    - `vertexIndices` 的标记数组每次分配整面墙大小，每次数十微秒。
    - `insideContacts` 的边判据在边垂直穿过平墙时取等号，舍入可能漏掉中段接触；越过墙的那一端仍会单独算到，原判据也有同样的等号。
- 压深时画出的壁低于地面（BB-D49 的余项，2026-12-06 晚；子任务做，在分支 `claude/floor-keep-wip`，`12222f4`；2026-12-07 已核对并合入，见本条末「合入」）：
  - 读数：已有日志里，Round 在 Normal 下按深 200 mm 时最低画出点为 −0.2 到 −0.0 mm，更浅各级离地 33–98.6 mm。检查只打印这个数，不判失败。
  - 推测的原因（读代码，未在运行中确认）：
    - 求解用障碍把各节点保持在地面上约 0.1 mm。`RoundOpenInflation.dentedMesh` 再用 Catmull–Rom 把节点位移插到画出网格（经线方向节点间一环，绕向节点间三列），在壁从地面翘起处会越过节点下探：环约为下一节点抬起量的 1/16，列至多约 1/14。抬起 3–5 mm 时正好下探 0.2–0.3 mm。画出顶点插值后只避开道具，不避开地面。
    - 内壁沿用未凹时的偏移，倒伏到地面后可能比外壁低一个壁厚（Normal 约 0.03–0.07 mm）。
    - 已排除：0.2 s 落地过渡是逐顶点直线混合，不会把两张都在地面上的网格混到地面下，检查读的也是 `dent.mesh`；节点处画出顶点与求解节点相同。
  - 改法（分支上）：
    - `dentedMesh` 增加可选的 `floor`。移动过的顶点在避开道具之后，内外壁都只在未凹时离地超过 `reach` 处（与求解里由地面托住哪些节点同一规则）抬起：高度 d 映射为 0.01 mm + s·exp((d − 0.05 mm)/s)，s = 0.04 mm。离地 0.05 mm 以上不变，从不下压，高低次序不变。
    - 只有按地面求解的凹陷传入 `floor`；悬垂（`wrapped`）与重开的壁不经地面求解，抬起可能超过插值下探的量，所以不变。
    - 离屏检查在任一深压步画出壁低于地面时判失败。
    - 这把「画出顶点插值后避开道具」的规则延到地面，不是新取舍，所以没有新的 BB-D 行。
  - 核对：带临时诊断的构建（负载 180–348）只跑到 60 mm（离地 98.6 mm，与改前相同）；80 mm 起因高负载下每次求解只有 3–4 次迭代，报「墙没有凹陷」，没到 200 mm，所以改法未验证。去掉诊断后的分支代码没有单独编译过。
  - 合入（2026-12-07 00:13，`81d9973`）：分支合到 `efc6b27` 上构建诊断版（release），跑 `--offscreen-round-open-check`，结果 pass，没有失败项。Normal 下按深 200 mm 一级最低画出点离地 0.0 mm（改前 −0.2 到 −0.0 mm），更浅各级离地 28.6–98.0 mm。运行时负载 18–20，各级求解都到时限（12–22 次迭代），不是低负载读数。抬起只动离地 0.05 mm 以内的顶点、幅度为百分之几毫米、从不下压，属修正而非观感取舍，所以直接合入，没做开关。合入后的源码与核对用的构建相同（其间只改了文档）。
  - 原下一步（已做）：低负载下用分支构建跑 `--offscreen-round-open-check`。200 mm 一级读数 ≥ 0.0 mm、且没有新失败项时再合入。Donut、Treble 走 `ShellOpenDisplay.mesh` 的插值细分，原理相同，但它们压深 200 mm 时仍离地 61.3、83.4 mm，未改。（2026-12-07 清理：这句原在本条，插入下一条时被挤到「深度导出的相机标定」末尾，移回。）
- 停在构建之前的三项（2026-12-06 22:40；用户要求子任务尽早收口、额度留给指引与合并推送，三个子任务都在等构建，主线程停下它们，未完成的改动存为 WIP 分支并已推送到 origin；都没编译过、没跑过，未合入）：
  - BX-50 侧别延续，`claude/side-carry-wip`（`f534015`，基于 `8e429a5`；`PropRigidDynamics`、`SceneState`、`PropRigidInteractionCheck`）。就是上面「读代码得到的一个候选」的改法。
    - 刚性步按（道具，墙）记下道具上一步所在的一侧和当时的物质点。侧别只在该点自己的路径穿过墙时才变：用现在的墙，分别判旧点与新点，两次判读不同即为穿过。所以墙自身重叠或披覆盖过该点，不会单独把道具判到另一侧。
    - 输入位姿、撤回、重做、重开时丢弃记录。
    - 下一步：先构建；再跑三族 open 检查，每族多次，只看 `BX-50:` 行；最后跑 `--offscreen-prop-rigid-interaction-check`（BB-D48 的数字应不变）。合入前按 BX-21 想清楚：被真正挤出墙外的道具会不会被错留在腔内。
  - BX-41 呈现转换提速，`claude/present-bands-wip`（`0f50284`，基于 `8e429a5`；`PhotoFrameImage`、`PhotoPresentCheck`）。成片像素拷进共享 Metal 缓冲时按行带并发，各带同时量自己那几行采样点的内容余量，整帧取最大，与串行量得的值相同。下一步：构建后跑 `--offscreen-photo-present-check`，核对余量与像素逐位相同，再在低负载下计时。
  - BX-16 深度导出的相机标定，`claude/depth-calibration-wip`（`5389e57`，子任务已提交，基于 `8e429a5`；`PhotoDepthHEIC`、`PhotoOutput`）。HEIC 或 JPEG 视差的 Apple depthData XMP 里写入成片相机的内参矩阵与参考尺寸、单位外参、全画幅等效像素尺寸和零畸变，导出回读同时核对标定。
    - 主线程读代码时的疑点：标定写入失败会抛错，使整次导出失败；原来没有标定也能导出。合入前考虑改为写不进就不带标定，并在回读核对里相应放宽。
    - 下一步：构建后跑 `--offscreen-photo-export-check`；在 iPhone 上看景深锁屏，仍是待核对项。
- 前台复测（2026-12-06 14:24–14:25，BB-D57 合入后 `502a7ce` 的 release 诊断版，负载 6–8，M1 Pro 120 Hz）：
  - `--onscreen-ui-check`（iPhone 人像＋iOS 18 HDR 样张）十项全部通过，与 09:49 相同。
  - `--onscreen-frame-rate --round-open`（Round v11）：第一次运行中「旁有自由方块充气」一段应用失去前台（127 个输入事件被忽略），重跑一次：充气、放开、旁有自由方块充气、顶上固定方块充气四段画面 119.1–119.6 FPS，超过 33 ms 的帧 0；顶着固定方块时凹陷每秒 4.7 次（两次相同），合入前 5.2 次，差别在负载噪声内，与离屏分解一致（BB-D57 对 Round 顶着方块的每次请求耗时影响不大，见上条）。
- Round 越过 Normal 时颈部一帧跳变（BX-59，2026-12-06，取舍见 B 区 BB-D62）：用户看一次前台运行时发现「颈部在1帧内突然从normal范围膨胀到MAX范围」。
  - 自查方法：诊断版的临时副本（项目外，不提交）按真实充气逐帧走：从 D 以 5 L/s、每秒 120 步充到 MAX，再放回 D，每帧记下正面与侧面轮廓、与上一帧相比墙上任一点的最大位移，并按气量立方根取约 36 个阶段拼成侧面轮廓图。
  - 结果：三族中只有 Round 在 Normal（15.84 L 充、15.82 L 放）有跳变，单帧最大位移 30.2 mm（前后各帧 <1 mm），颈部一帧走到去 MAX 的 27%；Donut、Treble 各段都是逐帧连续变化，颈部逐渐长成 MAX 的粗管。
  - 修正后同一检查：Normal 附近单帧最大位移 0.54 mm（放气 0.36 mm），MAX 附近 0.29 mm；侧面轮廓上颈部由 Normal 的短「V」经轻微收腰逐渐变成 MAX 的直管，放气反过来同样连续。
  - 余下的较大单帧位移只在排空附近：D 到 P 只差 0.04 L，5 L/s 一帧走完（约 16 mm），之后几帧小球快速长大（5–7 mm/帧）。这是气量本身变化快，形状对气量仍连续，未改。
  - 修后 Round 检查「斜面上的自由方块」三次都不动、从第一帧起穿墙（修前每次滑开约 566 mm）。诊断副本在摆放那一刻核对：气量正是 Normal、没有凹陷、墙与摆放所用的墙包围盒一致，方块仍穿墙。原因在检查本身：它选的 35° 面在 z 向倾斜 0.065，方块却只绕 z 轴转，0.7 m 的方块底面一侧比所留的 1 mm 间隙多进墙约 23 mm；修后 Normal 画成批准形，恰好选中这样的面。检查改为按方块底面自身的法向找墙的最远处、离开 1 mm。重跑（负载 86→132）：方块 0.25／0.5／1／2 s 移动 115／495／546／546 mm、转 17／58／57／57°，没有穿墙。同一次未过的两项（Normal 下拖动的凹陷刷新率、落在顶上的自由方块 2 s 内未停稳也未翻落）在未修版本同负载下同样未过，属时限项。
  - 顶着上方物体充气时的外形（BX-60：轮廓塌陷、环带、颈部印章状隆起）见下一条。
- Round、Donut 顶着上方物体充气的外形（BX-60，兼 BX-59 的凹陷落地跳变，2026-12-06，取舍见 B 区 BB-D63）：
  - 自查方法：诊断版的临时副本（项目外，不提交）按真实场景逐帧走：Round 立在地面，固定方块底面在 Normal 顶上方 20 mm，5 L/s、每秒 120 步充到 MAX，再静置约 7 s；每帧记相邻帧墙上最大位移、模拟视口过渡后的逐帧显示位移、环带量（凹后外墙沿经线的二阶差减去同气量未凹形的二阶差，取最大与均方根）、离卷边 60 mm 内墙的最宽半径；每 6 帧存整面外墙，拼侧面着色图与过轴剖面图。
  - 改前（`1073edd` 的物理与凹陷映射，负载 44–50）：环带量 18 L 0.10 mm、20 L 2.0 mm、28 L 3.0 mm、33 L 5.2 mm、38 L 6.9 mm（均方根 1.08 mm）；颈部最宽半径由 23 mm 涨到 73 mm：颈部压成贴地扁盘，上面一圈收腰，侧面看是印章柄，身子中下部一道环带。凹陷每约 10 帧落地一次，每次整墙挪 3–4 mm，最多 8.5 mm（25 L）。
  - 原因：见 BB-D63 ①。只把凹陷位移的每节点旋转换成单位阵（同一物理、同一画法），扁盘、收腰和环带都消失。改物理膜都不消失（追踪版，负载 40–170）：颈部 3 或 5 倍厚（与拟合解耦）颈宽 60–69 mm；分段硬度加平滑与向均匀收拢、Normal 处气压对齐原值，颈宽 67–95 mm（越均匀越宽），MAX 表压 3.2–7.9 kPa；颈部 5 或 10 倍厚延到 30–60 mm，拟合坏掉（Gent 极限 63–65，MAX 表压 2.3–3.3 MPa）；加大弯倒扰动（30 mm、60 mm 渐入）环带 8.8 mm、扁盘照旧。这些都已撤回。
  - 改后（`b0ad304`，负载 56–84）：充到 MAX 的全程外廓圆润，顶面贴方块压平，颈部缩进身子、身子下部圆滑地包住它（剖面上卷边两侧各一圆弧）；环带量至多 2.0 mm（均方根至多 0.23 mm），颈宽至多 33 mm。原始落地每次至多 7.2 mm，视口过渡后逐帧显示至多 1.08 mm。到 MAX 停泵后，求解有了整段时限，气球绕卷边倒向一侧，约 5 s 内倒约 45°（读数上的凹深由 202 mm 增到 575 mm），顶面一直贴着方块，之后停住；倒开中原始落地至多 15 mm，显示逐帧至多 1.6 mm，是连续移动。方块与墙的间隙全程不为负。
  - 图（项目外临时目录，不提交）：改前改后上下两行的侧面着色图与过轴剖面图各一张（充气 16 L 到 MAX 各 8 个阶段），另一张是改后 MAX 处倒开的侧面与正面各 8 个阶段。
  - `--offscreen-round-open-check`（改后与改前各一次，改前 15:46 负载 86–125，改后 17:22 负载 56–245）：两次都只有同样两项自由道具不过（落在顶上的自由方块从脊上倒下、斜面上的自由方块 2 s 不动且穿墙 240 帧），与本改无关。充到 MAX 顶着方块：619 帧到 40.037 L，凹 201.36 mm，充气与 1200 帧静置都 0 帧穿墙，暂停无穿模，抬走后放开；方块受力 258.5 N（改前 2952.9 N，远超该气压乘接触面所能给的），表压 3739 Pa（改前 3543 Pa）；剖面图为顶面压平的圆胖气球，身子下缘圆滑地落到卷边。Normal 下按深（BB-D49）：20、40 mm 不变（20.6、40.3 mm）；60 mm 起气球在颈部倒开（改前一直对称压扁成饼、颈部翻起）：60 mm 凹 137.9 mm、80 mm 起标为弯倒，200 mm 时身子倒在地上（地面受 0.8 N），最低画出点 −0.2 mm（画出网格在地面下 0.2 mm）；弯倒时颈部在折弯处密集叠折，像折住的软管。10 mm 浅压、10 mm/s 拖入与改前同级。
  - Round 改后、Donut 改前的同一构建跑 Donut、Treble（两族代码路径当时未变）：`--offscreen-shell-open-check` Donut 通过（17:25，负载 146–239；改前 15:52 负载 40–101 也通过），顶着方块到 MAX 0 帧穿墙；MAX 处盒受力与表压在两次间差很大（882 N、30.5 kPa 对 641726 N、43.3 kPa），仍是 BB-D61 记下的自身接触处卡住、未收敛，读数随负载变。Treble 改后第一次（负载 163–239）两项 BX-50（墙内自由方块充回 Normal、放到 P）不过，改前版本同时重跑（17:29，两者同负载 129–21）：改后通过，改前四项 BX-50 不过，属负载下的时限波动，与本改无关。`--offscreen-action-history-check ContactPads.usdz` 用提交后的树构建通过（负载 23–94）。
  - Donut 同一问题与同一改法（`fc873fa`）：同一逐帧自查（追踪版带开关，同时跑两种，17:47 负载 9–19）：带旋转时 Donut 顶着方块从约 13 L 起颈部摊成贴在下方的扁帽檐、身子扭皱，到 MAX 卡住（表压 32 kPa、不收敛）；不旋转时全程是圆胖的甜甜圈、顶面压平、颈管成管，到 MAX 停泵后在颈部倒开、约 2 s 停住（表压 20.4 kPa），视口过渡后逐帧显示至多 2.7 mm（倒开时的连续移动；原始落地至多 15 mm）。提交后的树构建（17:53，负载 9–16）：`--offscreen-shell-open-check` Donut 通过，充到 MAX 顶着方块 0 帧穿墙、在颈部倒开后静置收敛（盒受力 0.5 N，比未凹高 21 Pa）；按深 20 mm 起倒开（改前 20 mm 时也已倒开）；Treble 通过（代码路径未变，MAX 处照旧卡住：1.9 MN、高 31.5 kPa）；`--offscreen-action-history-check ContactPads.usdz` 通过。图（项目外）：Donut 带旋转与不旋转上下两行的侧面着色图、正面着色图各一张（各 16 个阶段）。
  - 未做与边界：Treble 仍用旋转（眼缝需要），顶着方块的外形没有改，MAX 前卡在自身接触折处（BB-D61）（其后已改，见下一条 BB-D65）。同一逐帧自查（17:57，负载 7–9）只看了外形：卷曲顶在方块上卡住，身子中部横着一道折痕带，眼缝一带起皱，颈部压成矮领，仍是异常形态，待自身接触卡住解决后再处理。视口的落地过渡三族共用（`RoundOpenViewportMesh` 画所有充放气气球）。到 MAX 后倒开的快慢由求解时限决定，未上屏看；倒开的姿态、身子包住颈部的下缘、深压弯倒时颈部的叠折请用户看前台或视频确认。深压 200 mm 时画出网格在地面下 0.2 mm（求解节点在地面上，细分后的画出面略低），未处理。
- Treble 顶着上方物体充气的外形（BX-60、BX-49 的余项，2026-12-06 里程碑后，取舍见 B 区 BB-D65）：
  - 自查：与上一条同一逐帧自查（项目外的追踪版，Treble，固定方块底面在 Normal 顶上方 20 mm，5 L/s 充到 MAX 再静置），同一构建按开关跑四种（18:39–18:55，负载 4–9）：全旋转（原样）、只在眼一带旋转并向外 6 圈或 12 圈渐变到不转、完全不转。侧面与正面着色图各 16 个阶段。
  - 全旋转：约 16 L 起身子中部一道横向折痕带、颈部压成矮领、下部鼓出一圈，到 MAX 卡住，表压升到 31.5 kPa 不收敛。只在眼一带旋转（帧断处外 6 圈，4183 个节点中 923 个，交界处帧角 53–59°）：到约 21 L 都是圆胖的三段形，折痕与矮领消失，不再卡住（静置后 6.9 kPa；渐变 12 圈 7.2 kPa）；约 22 L 起气球在颈部倒开，旋转区把倒开的上身做成疙瘩状，仍不收敛。完全不转：全程圆胖、保持三段形，眼孔一直张开；约 22 L 起在颈部倒开、顶着方块躺下，第 477 帧收敛（4.4 kPa，读数凹深 415 mm）。完全不转时原始落地每次至多 25 mm（第 367 帧，倒开中），视口过渡后逐帧至多 5.7 mm（四种都在第 4 帧，压凹之前，与本改无关）。
  - 做法（BB-D65）：三族都不转，逐节点旋转从凹陷求解中删去（`ShellDent.swift` 约 120 行，`OpenBalloon.dentBase` 两处调用）。
  - 检查（与本次提交代码相同的工作树构建，19:03–19:09）：`--offscreen-shell-open-check` Donut 通过（负载 4→16）。Treble 第一次（三族同时，负载 4→16）只有「落在顶上的自由方块」一项不过：方块从脊上翻落到地面（240 帧转 91°，底面离地 2 mm），途中有 1 帧穿过所显示的墙；单独重跑（负载 9→4）全部通过，该项 240 帧转 9°、离地 460 mm、0 帧穿墙。顶着方块充到 MAX：在颈部倒开，方块受力 0.0 N，表压 4366 Pa，只比未凹高 2 Pa（改前 1885235.8 N、34851 Pa、高 30487 Pa），1200 帧静置 0 帧穿墙，抬走后放开。Normal 下按 2 mm 即在颈部倒开、方块离开墙（凹 11.0 mm，改前 60.5 mm），按深 20、40 mm 凹 59.6、75.4 mm（改前 57.7、65.0 mm）。`--offscreen-round-open-check` 只有已知一项「落在顶上的自由方块」不过（见里程碑一节）。
  - 边界：翻落到地面途中的 1 帧穿墙只在负载下见过一次，未查原因。倒开的姿态与眼请用户看前台或视频确认。

- 轻量预览的 VRM 法线贴图（BX-07，2026-12-07 00:20–00:35，主线程，`cf35955`，合入为 `acc9e1c`）：
  - 改动：轻量预览的 CPU 光栅与 GPU 预览都用法线贴图，与写实一致：平滑法线定正反面，法线贴图再扰动，背面把整组切线框取反（同 `materialSample`）。切线转到预览法线所在的视空间；相机基可能是左手系，w 乘以相机基行列式的符号（CPU 在 `rasterizePhotoObjects`，GPU 在 `previewViewTangent`）。GPU 预览随几何上传网格空间切线（只在材质有法线贴图且网格有法线时），按数据视图取样；共享着色器拆出 `mappedNormalAlong`，写实调用不变。
  - 夹具：`Experiments/VRMProbe/make_normal_map_fixtures.py <目录>`，写 `bump.vrm`（由 UV 推导切线）与 `bump-tangent.vrm`（带 `TANGENT`），0.8 m 普通受光面板，256 px 法线贴图上四个球面凸起。
  - 核对（诊断版，负载 18–22，只比像素与退出码）：
    - 无法线贴图时不变：`--offscreen-vrm-photo-check`（`regr-in/vrm/photo`）8 张 PNG 与改前构建（`efc6b27` 加地面修正）逐字节相同。
    - CPU 与 GPU 一致：`--offscreen-photo-gpu-check <out> round.usdz --vrm bump.vrm --lightweight --only preview-vrm-bump --previews-only`，三档都是 p99 0、超过 8/255 的像素 0.0005%，没有退回 CPU。
    - 推导切线与 `TANGENT` 两版的预览，CPU、GPU 都逐字节相同。
    - 看图：凸起左上亮、右下暗，与光向一致，与同场景写实渲染的明暗方向相同。
  - 未做：3D 工作区（RealityKit）的法线贴图（应用交接指南 3.2）；MToon 分段明暗下的观感、0.x `_BumpMap` 与真实模型（Seed-san 等）未渲染。

- MToon 明暗偏移贴图（BX-07，2026-12-07，取舍见 B 区 BB-D67；子任务做，`fdd52af`，合入为 `7840348`；主线程补材质记录布局核对）：
  - 改动：VRM 1.0 `shadingShiftTexture` 此前被忽略，只读常数 `shadingShiftFactor`。现在写实 CPU、写实 GPU、轻量 CPU、轻量 GPU 都按规范把贴图红通道（按数据取样）乘 `scale` 加进明暗。解析在 `VRMDocument.swift`；`PhotoMaterial.Toon` 加 `shiftTexture`、`shiftScale`；GPU 的 `GPUMaterialRecord` 与着色器 `MaterialRecord` 同序各加 `shiftTextures`、`shiftScale`，取样复用法线贴图的数据视图，写实与预览共用 `shiftTextureTerm`。主线程另加 `GPUMaterialRecord.checkLayout()`（记录 256 字节、`shiftScale` 偏移 240），两处准备材质前调用。
  - 夹具：`Experiments/VRMProbe/make_shading_shift_fixtures.py <目录>` 写 `shift.vrm`（scale −2）与 `shift-none.vrm`，不加 `-I` 运行（导入同目录脚本）。
  - 核对（子任务，负载 3.6–15，诊断版）：无此贴图时 `--offscreen-vrm-photo-check`（`regr-in/vrm/photo`）8 张 PNG 与改前构建逐字节相同；`shift.vrm` 写实三档 CPU 对 GPU p99 0、超过 8/255 0.0000%，轻量 p99 0、0.0005%（与改前构建同夹具相同，为边缘像素）；看图：明暗交界按贴图成两道波带，改前是一块纯色。Seed-san（VRM 1.0，10 个 MToon 材质中 1 个带此贴图）写实 p99 0、≤0.0003%，轻量 p99 0、0.0036%（同类边缘像素，未取改前基线）。布局核对在合并后的构建上核对，见「BX-50 方块离开腔：低负载再现与追踪」一条的「合并后工作分支核对」。
  - 未做：0.x `_ShadingGradeTexture`（BB-D67 ②）；没有 0.x 夹具；没有与 UniVRM 的观感对照。

- BX-50 侧别延续分支的核对（2026-12-07 00:24–00:38，主线程；分支 `claude/side-carry-wip` 合到 `500779a` 上构建诊断版，未合入）：
  - 结果（负载 12–47，与改前同一环境）：
    - `--offscreen-prop-rigid-interaction-check`（带 Round 交接包）通过。
    - Round `--offscreen-round-open-check`：`BX-50` 各项都过；整体 FAIL 只因自由方块凹陷一项（时序项，运行中负载升到 46）。
    - Treble `--offscreen-shell-open-check`：通过。
    - Donut `--offscreen-shell-open-check`：`BX-50` 三项不过——撤回重做后充回 Normal、再放到 P 时，自由方块离放置处 183 mm、判在腔外，全程穿墙帧 0；其后「充到一半」与「外压方块」两项随之不过。
  - 对照：改前构建（`efc6b27` 加地面修正，无侧别延续）同一命令，负载 9–17，同样三项不过，方块离放置处 199 mm、在腔外、穿墙帧 0。所以这条分支既不是起因，也没修好。
  - 新进展：这是「方块偶发离开腔」第一次有稳定再现的一例。命令：诊断版 `BBOX_SHELL_CACHE=<缓存> BalloonBox --offscreen-shell-open-check Docs/BalloonBox-Donut-D20-v5-OPEN-Physics-Supplement-20261204.zip <out>`，看 `inside, free, let out to P` 一行；约 2–3 分钟。放到 P 时「the shown wall wraps it no」，即方块在披覆开始前、从 Normal 放气的途中就已离开。
  - 分支本身还有一个问题（读代码）：被墙的求解带着走或被披覆托住的方块不进刚性步（`isMovableProp` 为假），记录停在被托住前的位置；`SceneState` 判腔内时拿这个旧位置与当前位置对照当前的墙，墙已向里收过旧位置，两次读数不同，会把方块翻成腔外。更稳的规则：侧别只由道具在一次刚性步里自身的移动、对照该步的墙来改；墙自己的移动与求解的托运都不改侧别；无记录时才现读。
  - 下一步：先在上面的再现例里查方块在 Normal → P 途中哪一帧被判到腔外、当时是哪一处的判定（`SceneState` 给腔内道具分 `.inside`／`.wrapped` 时调用的 `PropRigidDynamics.isInside`、刚性步开头的 `inside` 集合，或 `propsPressing` 的侧别），再决定是否按上面的规则改分支。改前改后都用这一例对照，再跑三族。
  - 工作树与构建在项目外，已清理工作树；分支保持未合入。

- BX-50 方块离开腔：低负载再现与追踪（2026-12-07 09:10–10:40，主线程；取舍见 B 区 BB-D68；`e2c1a2a`，合入为 `6d4751e`）：
  - 再现：BB-D66 低负载复测（负载 4–7）里，Round 第二轮改前改后都有四项 BX-50 方块项不过：撤回重做后充回 Normal 时，气量 2400 帧停在 10.1 L（目标 15.8 L），方块离放置处 385 mm、判在腔外，穿墙帧 0。未改的构建上 Round 共 9 次检查中 3 次出现；Donut 的那一例（00:24 记录）这次 3 次未再现。
  - 追踪（项目外诊断副本，环境变量开关，不提交）：每 10 帧记方块位置、在腔内与否、包裹与披覆；刚性步开头的腔内集合翻转时记一行；`propsPressing` 的分类变化时记一行。失败的一次（负载约 10）：D（0.045 L）上披覆包着方块；充回的第一次求解在 0.062 L 没有凹陷，场景按该气量的未凹陷墙显示，同一帧把方块抬高正好 30 mm（`ShellDent.settleReach`，`.failed`／`.clear` 一支的抬高序列），方块此后判在腔外，按外侧受力，0.06 s 内落下 200 mm，停在气球旁的地上。刚性步自身没有把方块推出：它的腔内集合直到墙换掉前都判在内。
  - 原因：`SceneState.placesInside` 给腔内道具挑位置只要求不穿墙。近乎排空的未凹陷墙比方块小，整个在墙外的位置也不穿墙。`ShellDent.keepsSides` 有同类缺口：抬高后只看是否穿墙，不看侧别。早先猜的「`propsPressing` 按离地高度把方块漏掉」被排除：失败时方块底面离地约 190 mm。
  - 修改：见 BB-D68。挑位置时另按刚性步的射线奇偶判在墙内（新加 `PropRigidDynamics.isInside(_:at:wall:of:frame:)`，与刚性步、`propsPressing` 同一判据）；`keepsSides` 抬高后也判侧别。
  - 核对：
    - 修后诊断副本（带追踪）11 次 Round、1 次 Donut、1 次 Treble（负载 3–29，多个并跑）：BX-50 各项全部通过，判在腔外的帧 0。Round 只剩已知的自由方块时限项（负载 17 以上）。但两处新判据在这 13 次里都没有触发，即失败情形没有自然出现，单凭这些次数不足为证。
    - 强制再现（同一诊断副本，环境变量开关）：把充回途中第一次近乎排空的凹陷换成「没有凹陷」。有新判据：拒绝了墙外的位置，方块留在腔内，充回 Normal 用 1076 帧，整套通过。关掉新判据：方块离放置处 391 mm、判在腔外、穿墙帧 0，气量停在 7.3 L，与原来的失败一致。
    - `--offscreen-prop-rigid-interaction-check`（Round）通过。合并后工作分支的三族检查见下一条。
  - 合并后工作分支核对（2026-12-07 10:44–10:48，`6d4751e` 加上 MToon 材质记录布局核对，正式诊断构建；三族并跑，负载 11–17）：Round、Donut、Treble open 检查都通过；`--offscreen-prop-rigid-interaction-check`（Round）通过；`--offscreen-vrm-photo-check` 8 张 PNG 与 `1e4defc` 构建逐字节相同（两者都有同样两行「records per-ray evidence」的 CPU 记录）；`shift.vrm` 写实三档 CPU 对 GPU p99 0、超过 8/255 0.0000%，轻量 p99 0、0.0005%，均未退回 CPU，即布局核对通过。
  - 余下：Treble 一次「外面压着方块」项不过的两种情形（复测里外面方块落墙后腔内方块判在腔外、凹陷 2 个道具；追踪里结束时凹陷 0 个道具、起压点高于开头所记顶部 0.4 mm），都没有追到原因。修后 Treble 共 6 次（带追踪 5 次，其中 4 次另记压下一段每 10 帧的状态；合并后 1 次；负载 9–25）都通过，新判据一次也没有触发，其中一次墙追上外面方块用了 314 帧（接近失败时的 340 帧）仍通过；所以修后不再出现不能归功于这次修改，原因仍未查明。下次再现时按同一套追踪看压下一段。`claude/side-carry-wip` 的侧别延续不再需要，分支保留不合入。
  - 第二种情形查明是检查一侧的误判（2026-12-07 11:20，主线程读日志，`2b91df9`）：那次（`bx50t-out/a4-treble`）其余条件都好（两只方块都离墙、腔内方块在内、穿墙帧 0、暂停不标、抬起后仍在内），只因「凹陷含 2 个道具」不过。追踪里腔内方块只压墙约 12 帧（底面离地 208 → 220 → 211 mm），此后不再压；场景按未凹陷的墙显示（`.clear`，两只都不碰），外面方块停在首次碰墙处下 10 mm，碰不到落回的墙。检查原只处理碰墙之前墙落下（注释原文「may let go of it and drop on the way, so the box goes on down until it meets the wall」），没处理碰墙之后。现改为：外面方块停住后既不穿墙、也不在所显示的凹陷里，就是墙已离开它，继续往下直到再碰到墙（至多三次）；通过条件由「凹陷含 2 个道具」改为「凹陷含这只压下的方块」（凹陷里的自由道具带刚体或载荷，固定方块两者都没有），腔内方块的各项条件不变。改后尖端构建三族各一次（负载 6–14）都通过，三族这一项都是一次碰到、凹陷含 2 个道具，新分支没有触发。第一种情形（腔内方块判在腔外）仍未查明。

- BX-41 呈现交接按行带并发（2026-12-07；子任务做，`claude/present-bands-wip` 的 `0f50284` 原样合入 `claude/photo-wip-verify`（`795762b`），再合入工作分支为 `1e4defc`）：
  - 做法：显示帧（`PhotoFrameImage.display`，含 32 位镜头输出一路）把像素拷进共享 Metal 缓冲时按行带并发（拖动帧 720×960 分 10 带，至多 32 带），各带同时量自己那几行采样点的内容余量，整帧取最大。采样点读源像素，各带互不依赖；取最大与次序无关，所以余量与串行量得的值逐位相同。
  - 核对（release 诊断版，iPhone 人像，`--offscreen-photo-present-check`）：同进程每帧另按改前做法交接一次、先后交替，44 帧像素 `memcmp` 相同、余量位型相同（检查新增的失败项）。与改前构建比：15 张输出 PNG 逐字节相同，各项余量、母版标记、SDR 误差统计与 32 位镜头输入的结果全部相同。
  - 计时（渲染线程交接一段，40 帧中位数，负载 7.0–7.6，M1 Pro）：按带 0.62、0.68 ms，改前做法 0.79、0.84 ms；改前构建同段 0.78 ms。每拖动帧省约 0.15 ms，在渲染线程；主线程呈现不变（约 0.5 ms）。
  - 边界：原尺寸帧的交接只核对像素，未单独计时；剩下约 0.6 ms 未再拆分；缓冲复用（三缓冲环，应用交接指南 3.7）未做。
- BX-16 导出视差带相机标定（2026-12-07；子任务做，`claude/depth-calibration-wip` 的 `5389e57` 合入（`9e8459e`）并修改（`45f9227`），合入工作分支为 `1e4defc`）：
  - 做法：HEIC（10 位 HDR、自适应）与 JPEG 导出的视差，在 Apple depthData XMP 里写入成片相机的内参矩阵（按存储的彩色像素，左上原点）、参考尺寸、单位外参、像素尺寸（36×24 mm 对角线与画面像素对角线之比）、零畸变与畸变中心。键名与 iPhone 人像照片的 depthData XMP 一致。视差数值与格式不变。
  - 修改一：标定只是元数据。任一标签写不进，或 AVDepthData 读出与写入不符时，不带标定导出，与 BX-16 前相同，不再让整次导出失败；每次尝试都重新生成元数据，写了一半的标定不会进文件。
  - 修改二（交叉影响）：重新打开 BalloonBox 成片时，内参原本优先取视差标定；带上标定后会丢掉成片投影记录里的画面方向，相机来源标签也会变。现在带投影记录的成片解码视差时去掉标定（`ScreenDepth.uncalibrated`），打开行为与 BX-16 前相同；外来照片不受影响。若要让标定优先，回退 `FixedCameraPhoto.swift` 那一处与检查里对应的断言。
  - 核对（release 诊断版，生成的 HDR 深度夹具，负载 52–55，均非时限项）：`--offscreen-photo-exif-check` 通过，含新断言：三种导出的视差读回的标定与成片投影相符（216×288：f 199.69 px，c 108/144，像素尺寸 0.1202 mm，即 24 mm 等效）；不带投影导出成功、不带标定、视差逐位相同；重开后相机按投影记录定。`--offscreen-photo-hdr-read` 与改前相同。与改前构建比视差逐位相同、PNG 逐字节相同。`--offscreen-photo-export-check` 通过（只导出 PNG）。
  - 边界：写不进时的退路只读代码核对，现有输入下写入都成功；iPhone 景深锁屏仍待用户实机看（待决 6），没有证据表明标定是锁屏识别景深的必要条件；其他程序读带标定文件未看；镜像画面方向时内参不表达镜像。
  - 合入后的工作分支尖端（`1e4defc`）另构建过一次，只确认能编译；两支改的文件与此前工作分支上的改动不重叠。

- VRM 贴图变换 `KHR_texture_transform`（BX-07，2026-12-07，取舍见 B 区 BB-D69；子任务做，`1ffaf6d`，合入为 `d8094db`；主线程核对旋转方向）：
  - 改动：贴图引用（基础色、自发光、法线、MToon 阴影、明暗偏移、描边宽度、边缘光遮罩）读扩展的 `offset`、`rotation`、`scale`、`texCoord`。CPU：`PhotoTexture.transform`（`PhotoTextureTransform`，2×3）在 `sample` 与 `sampleData` 开头变换 UV，按 UV 取的贴图都经这两处。GPU：着色器 `TextureEntry` 加两行变换，唯一的取样入口 `sampleTexture` 应用；`GPUTextureEntry.checkLayout()` 核对 48 字节布局。由 UV 推导的法线贴图切线按变换后的 UV 推导。
  - 旋转方向（主线程）：子任务按 three.js 的写法实现。扩展规范正文的 GLSL 若按列主序读，符号相反，所以另读 Khronos glTF Sample Renderer 源码（`material.js`，gl-matrix 列主序，旋转列 (c, −s)、(s, c)，T·R·S），与实现逐项相同；MToon 1.0 规范也说旋转方向与此扩展相同。保留。
  - 夹具：`Experiments/VRMProbe/make_texture_transform_fixtures.py <目录>` 写 `transform.vrm`（棋盘，左上角一格红色，scale 2、rotation 90°）与 `transform-none.vrm`。
  - 核对（诊断版）：无扩展的 `--offscreen-vrm-photo-check`（`regr-in/vrm/photo`）8 张 PNG 与改前构建逐字节相同。`transform.vrm` 写实三档 CPU 对 GPU p99 0、超过 8/255 0.0000%；轻量 p99 0、0.0020%（改前构建同夹具 0.0010%，都是边缘像素），都未退回 CPU。看图（主线程）：改前一张 8×8 棋盘、红格在左上；改后 2×2 重复、每块红格在右上，与 u′ = 2v、v′ = −2u 一致。棋盘本身转 ±90° 看不出差别，方向只凭红格判断。
  - 3D 工作区（子任务做，`25541d4`，合入为 `3ee1cc9`）：RealityKit 材质只有整材质一份坐标变换、约定未写明，所以不用它。`VRMWorkspaceEntity.prepare` 给基础色与自发光贴图里每个不同的（texCoord，变换）取一个空闲的原生 UV 槽（0–7 里网格没有的、也不是 `uvRemap` 的目标），在 glTF 空间变换源 UV 后照旧翻转 V 写入；`makeMaterial` 让这张贴图的 `uvIndex` 指向该槽。仿射变换逐顶点烘入与逐像素变换相同。不带扩展时不占槽、`uvIndex` 与改前相同。八个槽都占满时这张贴图不变换（不记日志）。
    - 核对：子任务临时加打印（未提交）：`transform.vrm` 取槽 1，每个顶点写入的 UV 都等于变换后再翻转的值；`transform-none.vrm` 不走烘入。合并后工作分支尖端（`3ee1cc9`，诊断版，负载 6–14）：三族 open 检查都通过；`--offscreen-vrm-photo-check` 通过。`--offscreen-vrm-limb-history-check`（Seed-san）在尖端构建与 `a1e1a50` 参考构建上都同样不过于「the box drag moves it in one history row」（11:27，负载约 10，两次），子任务 11:14 在负载 6–10 时两者都通过；与本改动无关，原因未查（盒子拖动这段不经材质）。
    - 未验：没有离屏检查能画出工作区里的人物，GPU 是否按槽 1 取样未看（待决 6 已加一行请用户看）。
  - 未做：0.x `_MainTex_ST`；带 `TANGENT` 与派生切线两支未渲染（其后已核对，见下一条）。

- VRM 法线贴图补核对（应用交接指南 3.6，2026-12-07 11:30–11:45；子任务做，`032c93f`、`4f51431`，合入为 `53063e7`）：
  - 夹具（`make_normal_map_fixtures.py`）：加 `bump-mtoon`、`bump-legacy`（0.x `_BumpMap`）、`bump-transform`（scale 2、90°）、`pose-tilt-x`／`pose-tilt-y`（动的手臂上恒定倾斜的法线贴图）。
  - 结果（负载 3–10）：五种平板变体写实与轻量 CPU 对 GPU 都是 p99 0（轻量 >8/255 0.0005%，边缘像素），无退回 CPU。推导切线与带 `TANGENT` 的 PNG 逐字节相同；1.0 MToon 与 0.x `_BumpMap` 至多差 1；带变换的圆凸仍从同一侧受光，即推导切线跟着变换后的 UV。抬手后 tilt-x 手臂的均色与静止 tilt-y 相同（72.7 对 72.7），蒙皮切线跟着转。Seed-san 写实三档 p99 0。
  - 修正：`VRMAvatar.meshParts` 把无贴图、非卡通、不透明、双面的材质当纯色画（`material = nil`），会丢掉法线贴图；现在带法线贴图的不走这条捷径。不带法线贴图的输出逐字节不变。
  - 未完（额度收尾时停下）：同一捷径也丢自发光。改法与发光夹具已写好，在分支 `claude/normal-map-checks` 的 `c3cb306`（WIP，未构建、未核对、未合入）；下一步构建后跑 `--offscreen-vrm-photo-check <夹具>/pose-emissive`，与改前构建比，并确认无发光夹具逐字节不变。
  - 同时停下的：凹陷请求未计时部分的剖析（子任务，构建已完成、三族未跑完，无结果）；补丁存项目外 `prof2-out/patch.diff`，下次可直接套用再跑。

- 2026-12-08（`claude/audit-and-dev` 至 `2326dfc`，Milestone 1 四条线收尾及回归）：
  - **VRM 纯色自发光收尾与过期分支清理（`1febd35`、`8751246`，BX-07）**：
    - 合入 `claude/normal-map-checks`（`c3cb306`，`VRMAvatar.swift` 自发光跳过纯色捷径），并补齐 `VRMDocument.swift` 使 VRM 0.x/1.0 内普通 glTF PBR 材质读取 `emissiveFactor` 与 `emissiveTexture`；`Experiments/VRMProbe/make_normal_map_fixtures.py` 的 `emissive_pose_fixture` 改为 SDR 范围 `[0.5, 0.2, 0.0]` 并新增 `plain-emissive.vrm`。删除已合并/过时本地与远端分支（`claude/normal-map-checks`、`claude/floor-keep-wip`、`claude/present-bands-wip`、`claude/depth-calibration-wip`、`claude/side-carry-wip`）。
    - 实测核对（`2326dfc` 诊断构建再复验，`${TMPDIR}/bb-verify.CXpxfie2`）：`--offscreen-vrm-photo-check`（`photo-fx` 与 `nm-fx/pose-emissive`）两处 110 target pixels 遮挡通过；`--offscreen-photo-gpu-check` 测 `nm-fx/plain-emissive.vrm` 写实四档（CPU 181–976 ms vs GPU 28–78 ms，p99 `[0, 0, 0]`，>8/255 `0.0000%`）及 `--lightweight --previews-only` 三档（CPU 17–35 ms vs GPU 5–6 ms，p99 `[0, 0, 0]`，>8/255 `0.0005%`）均通过。
  - **VRM 0.x `_MainTex_ST` 与 3D 工作区法线贴图（`31efa73`，合入 `59c9a26`，BX-07 × BB-D69）**：
    - `VRMDocument.swift` 增加 `legacyTextureTransform`（`offset = (st[2], 1 - st[3] - st[1])`, `scale = (st[0], st[1])`, `rotation = 0`）用于 MToon 0.x UV 贴图（`_MainTex`、`_ShadeTexture`、`_EmissionMap`、`_BumpMap`/回退、`_OutlineWidthTexture`、`_RimTexture`，不套用于 `_SphereAdd`）；`Experiments/VRMProbe/make_texture_transform_fixtures.py` 新增 `transform-legacy-st.vrm`。
    - `VRMWorkspaceEntity.swift` 给顶点与 `LowLevelMesh` 加入 `.tangent`/`.bitangent`、`tangentFrame` 及 `normalImage(from:scale:)`，接上 `material.normal = .init(texture:)`。
    - 实测核对：`31efa73` 上 `--offscreen-vrm-limb-history-check`（Alicia 0.51 与 Twist 1.0）通过；`2326dfc` 诊断构建上 `--offscreen-photo-gpu-check` 测 `tt-fx/transform-legacy-st.vrm` 写实四档（CPU 189–963 ms vs GPU 27–74 ms，p99 `[0, 0, 0]`，>8/255 `0.0000%`）及 `--lightweight --previews-only` 三档（CPU 36–49 ms vs GPU 6–8 ms，p99 `[0, 0, 0]`，>8/255 `0.0011%`）均通过。3D 工作区法线贴图视觉效果待用户上屏看（记入待决 #22）。
  - **凹陷自接触与耦合模式预填充提速（`fd62a02`、`5300b3d`，合入 `0f03c25`，BX-34）**：
    - `ShellDent.swift` 用扁平 AABB `SelfCandidates.BVH`（叶阈值 8、128 项栈缓冲）替代均匀栅格，加入 `rest` AABB 早退、可复用 `SelfCandidates.cachedList()`，以及 `Topology.coupling(for:hint:)` 未命中时以 `2.0 * ShellDent.reach` 预填邻对（限 `extras.count <= 2 * needed.count + 256`）。同时验证并舍弃了 `Dent.filtered` 热启动方案（实测 Round 充气退化 153→162 ms、自由方块 1058→1165 ms 且失败）。
    - `2326dfc` 前置合入后（`0f03c25` 阶段低负载约 4.0–4.7 实测）：Round 拖动 145 ms（6.4 Hz）、充顶 142 ms（6.1 Hz）通过；Donut 拖动 121 ms（7.8 Hz）、充顶 125 ms（7.2 Hz）、自由方块 942 ms 通过；Treble 拖动 113 ms（8.1 Hz）、充顶 120 ms（6.2 Hz）通过。
  - **腔内网格刚性步提速（`aa1f6b0`，合入 `4c39d0d`，BX-50）**：
    - `ImportedRigidContact.swift` 与 `PropRigidDynamics.swift` 引入 `cacheToken`、确定性 `(squared, face)` 平手判定、`hintFace` 启动的 `nearest`/`nearestFace`/`hasFace`、可复用 `RayScratch`/`vertexIndices`/`crossings`、`insideMeshCacheStore` 跨子步缓存与已知体外球 `wallOutsideBound`/`wallOutsideStamp` 快速跳过奇偶射线检测。
    - 核对（`2326dfc`，低负载 4.46–5.85）：Round `--offscreen-round-open-check` + `torus.usdz` 通过，腔内自由网格 `pumped back to Normal` 主线程帧均 4.29 ms（8.64 ms 95%，49.18 ms worst）；Donut 两轮 `--offscreen-shell-open-check` + `torus.usdz` 均通过，腔内自由网格 `pumped back to Normal` 主线程帧均 1.67–2.82 ms（95% 3.18–7.97 ms）。
  - **BX-50 腔内被包自由道具再充气放开修正（`2326dfc`）**：
    - 现象：Donut 在 `inside, free` 放空＋横拖 20 mm＋重开后，由于盒体侧贴环面弯曲壁，仅沿 `-load`（`+Y`）或 `box ± 0.03` 总法向无法判清/退回内腔，致充回 Normal（`8.890 L`）时仍留披覆（`draped yes`）。
    - 做法：`ShellDent.swift` 新增 `unwrapShifts`（用穿透三角形加权内法向及最近点三角内法向，无向下兜底方向，含安全裕量，扩展至 `unwrapReach = 0.05` m）；`OpenBalloon.solveDent` 在上升期 `dentModel.solve(start: around)` 不可解时对全自由道具返回 `.clear(..., shifts:)` 并由 `SceneState.placesInside` 沿膜→物→场景坐标优先尝试移回内腔；同时清理 `OpenBalloon.swift` 的 `let wrap` 编译警告。
    - `2326dfc` 完整低负载回归（release 诊断版，负载 3.27–10.11）：Treble 两轮（结束负载 4.73 / 5.60）、Donut + `torus.usdz` 两轮（结束负载 4.46 / 5.85）、Round + `torus.usdz`（负载 5.70→4.50）全部 `Result: pass`；`--offscreen-prop-rigid-interaction-check`（Round）、`--offscreen-action-history-check`（`torus.usdz` + `depth.heic`）、`--offscreen-check`、`--offscreen-layout-check`（负载 3.27→3.44）及 VRM 摄影/GPU 检查全数通过。
- 2026-12-08（`claude/audit-and-dev` 至 `d490f51`，Milestone 2 三条线收尾及回归）：
  - **BX-41 呈现三缓冲环与零编译警告（`62338ce`，合入 `cd4b9c5`，取舍见 B 区 BB-D74）**：
    - `PhotoFramePresenter.swift`、`PhotoFrameImage.swift` 新增 `PhotoFrameBufferRing`（容量 3 对应 `CAMetalLayer.maximumDrawableCount`，上限 384 MiB，`Mutex` 护持 `cpuHeld`/`gpuInFlight`，在 `PhotoFrameBufferRing.Lease.deinit` 释放 CPU 持有、在 `commands.addCompletedHandler` 归还 GPU 飞行计数；保留不可见时不排队/不呈现语义）。
    - 消除目标最后两处 Swift 编译警告：`PhotoPSD.swift` 改用 `Task.checkCancellation()`/`Task.isCancelled` 替代在 `@Sendable` 闭包捕获 `UnsafeCurrentTask?`；`SceneDocument.swift` 给 `occlusionBlur.map({ ... })` 加括号。合并后 `BBOX_OFFSCREEN=1` 与发行版构建 `BalloonBox-product` 均实现 **0 条 Swift 编译警告**。
    - `62338ce` 实测：`--offscreen-photo-present-check` 720×960 分带交接中位 `0.24 ms`（对比串行 `0.82 ms`、旧路径 `6.57 ms`），EXIF 标定与 10 位 HDR 回读均通过。
  - **BX-07 × BX-05 VRM MToon 间接光均衡与 0.x 光色衰减（`64d8ede`，合入 `6d43684`，`subagent-MToon-GI-Engineer-self-e9bc7684`，取舍见 B 区 BB-D73）**：
    - 解码（`VRMDocument.swift`、`PhotoMaterial.swift`）：VRM 1.0 读取 `VRMC_materials_mtoon.giEqualizationFactor`（缺省 `0.9`，限 `[0, 1]`）；VRM 0.x 读取 `_IndirectLightIntensity`（缺省 `0.1`，按 `clamp(1 - _IndirectLightIntensity, 0, 1)` 映射到 `giEqualization`）与 `_LightColorAttenuation`（缺省 `0.0`，限 `[0, 1]`）。
    - 着色（`PhotoLighting.swift`、`PhotoTransmission.swift`、`PhotoProjection.swift`、`PhotoGPUShader.swift`、`PhotoGPUPreviewShader.swift`）：`lighting == nil` 时保持原样；`lighting != nil` 时，四条路径统一按 `sampled * direct + baseRGB * indirect` 计算 MToon 受光（`rawGi(n) = fill * (1 + 0.85 * dot(n, giAxis))`、`uniformedGi = fill`、按 `giEqualization` 混合，光色按 `_LightColorAttenuation` 向 Rec. 709 亮度去饱和），并同步传入边缘光 `rimRadiance`/`mtoonRim`。`GPUMaterialRecord.params.zw` 承载两系数，`GPUMaterialRecord.make` 共用于写实与预览，`checkLayout()` 校验 `stride == 256`、`offset(of: \.params) == 64`、`offset(of: \.shiftScale) == 240`。
    - 夹具与核对（`Experiments/VRMProbe/make_mtoon_gi_fixtures.py` 写出 `gi-0/1`、`gi-legacy-0/1`、`atten-0/1`，release 诊断构建）：
      - `--self-check` 通过；`--offscreen-vrm-photo-check`（`photo-fx`、`nm-fx/pose-emissive`、含 `depth.heic`）全部通过，可见像素与遮挡同基线（110 / 144 target pixels）。
      - `--offscreen-photo-gpu-check`（写实 `--only vrm- --previews-only` 与轻量 `--lightweight --only preview-vrm- --previews-only`，加 `BBOX_PHOTO_GPU_LOG=1`）对 6 个新夹具及 `tt-fx/transform-legacy-st.vrm`、`nm-fx/plain-emissive.vrm`、`nm-fx/bump-mtoon.vrm`、`nm-fx/bump-legacy.vrm` 共 20 轮 60 帧：全部三档 `p99 = [0, 0, 0]`、`depthMismatch = 0.0000%`、写实 `>8/255 = 0.0000%`（max ≤5）、轻量 `>8/255 = 0.0000%`（四位小数；边缘像素 0.0005% 同基线），0 次 GPU→CPU 回退。
      - 图像对比（16 位 PNG `standard-gpu`）：`gi-0` vs `gi-legacy-0`、`gi-1` vs `gi-legacy-1` 写实与轻量均 0 像素差；`gi-0` vs `gi-1` 变 57,600（写实）/ 55,176（轻量）像素（max ~16–18）；`atten-0` vs `atten-1` 变 45,280（写实，均色度 12.28→3.94）/ 43,131（轻量，均色度 9.03→0.14）像素。
      - 合并树 `d490f51` 复验：`gi-0.vrm`、`gi-1.vrm`、`atten-1.vrm`、`transform-legacy-st.vrm` 全部通过，0 次 GPU→CPU 退回；`Docs/BalloonBox-Test-VRM-Handoff/` 不在磁盘，故未复跑 Alicia / Twist 动作历史（`--offscreen-vrm-limb-history-check`）。
  - **BX-34 凹陷求解逐结果保持热路径提速（`ce8f549`，合入 `d490f51`，取舍见 B 区 BB-D74）**：
    - `ShellDent.swift` 加入牛顿/线搜索复用缓存 `DentContext.RunScratch` 与 `SelfCandidates.copy(_:into:)` 环形槽、增量式 `Pattern.init(base:links:)` 与 `hasMissingLink`、`Coupling.writeValues` 原地写入、`Factorizer` 零分配 `solveInto`、`pairsInto`/`hasCrossing` 排序去重替代 `Set`、惰性 `Base.fromMouth` 与 `RestBoxes` 缓存、并行三角形+边 BVH 构建。严格保持能量、梯度、Hessian 与收敛判据不变。
  - **合并树 `d490f51` 低负载全量核对（`BBOX_OFFSCREEN=1` release 诊断构建，255.48 s，0 条 Swift 警告）**：
    - 快速批（`task-753`，负载 10.87→7.96）：`--self-check`、`--offscreen-check`、`--offscreen-layout-check`、`--offscreen-workspace-navigation-check`（含 Round `--open-balloon` 实测 Option+左键充放气）、`--offscreen-action-history-check`、`--offscreen-photo-present-check`、`--offscreen-photo-export-check`、`--offscreen-vrm-photo-check`（含深度 HEIC）、`--offscreen-photo-gpu-check`（`gi-0`/`gi-1`/`atten-1`/`transform-legacy-st` 全 `p99 [0, 0, 0]`、0 退回 CPU）、`--offscreen-membrane-check`、`--offscreen-prop-rigid-interaction-check` 全通过。
    - Round `--offscreen-round-open-check` + `torus.usdz`：首轮始载 7.40 时 1 s 自由方块限项踩线未过（`bottom 457 mm`）；低负载重跑（`3.01→3.84`）`Result: pass`，拖动 `7.4 Hz`（`135 ms` 中位 / `131 ms` 求解）、充顶 `144 ms`、`free box` `1023 ms`、`inside, mesh` `4.27 ms` 均帧。
    - Donut `--offscreen-shell-open-check` + `torus.usdz`（负载 `3.64→4.54`）：`Result: pass`，拖动 `8.3 Hz`（`116 ms` 中位，8 轮迭代）、充顶 `121 ms`（9 轮迭代）、`free box` `847 ms`（较基线 `973 ms` 降 12.9%）、`inside, mesh` `1.43 ms` 均帧。
    - Treble `--offscreen-shell-open-check`（始载 `4.52`）：`Result: pass`，拖动 `8.5 Hz`（`112 ms` 中位，8 轮迭代）、充顶 `118 ms`（9 轮迭代）、`free box` `1020 ms`。
    - `--offscreen-shell-check`（Round 3D 膜与轴对称核对）：`Result: pass`（导数梯度/Hessian 误差 1.3e-8–2.3e-7，99% MAX 偏离 0.48 mm，102% 偏离 0.51 mm）。

## 接手前的记录（GPT 时期，2026-12-02 之前）

（2026-12-07 清理：加这个标题。以下各节都写于 2026-12-02 接手之前；前两节原在「当前接续」标题之下，容易被当成接手后的记录。）

### 窗口拖放导入

- 项目先经共享容器读取并确认，再在同一操作历史里替换当前项目。可先保存当前项目为新副本，原图附件及压缩选项沿用项目保存入口。姿势须确认目标人物及替换操作。旧姿势没有来源时明确选人，无可用人物时提示先导入或重新关联。VRM 拖入会追加到多人场景。新导出的姿势记录模型指纹，带发束的 v2 从附件读取同一身份。多个同源副本需要选人，可按位置和当前选中状态分辨。拖放与人物设置共用姿势应用及撤回事务。
- USDZ 以已核对的气球文件指纹或当前场景里相同资源的明确用途识别。用途不明时，在窗口底部选择作为 3D 物体或气球。一次拖入多文件时先处理项目，再添加资源，最后应用人物姿势。
- 命令行从 macOS 文件 URL 提供器读取实际项目、旧新姿势、普通 USDZ、气球 USDZ 和 VRM 路径，复查旧姿势读取、来源匹配和重复模型歧义，并核对新副本写入会拒绝占用的目的地。用真实 Alicia、Twist 和同源副本，离屏核对了独立追加、姿势目标及其撤回，并验证撤回多人项目替换会恢复替换前各角色和选择。Finder 实窗拖入和确认、取消仍待产品包验证。

- Finder 的三种专用文稿类型以「打开方式」候选登记。AppKit 收件可早于窗口，工作区准备好后沿用同一导入队列。无窗口调用 AppKit delegate 的文件打开回调时，验证三种专用文稿按批次保留和取出，旧 JSON、USDZ 等继续走其原入口。Finder 冷启动分发和实窗确认待新签包验证。

- 多个项目随同一批次到达时逐份确认。取消或打不开其中一份后，后续项目仍可打开，本批姿势和资源随之跳过。等 BalloonBox 的工作区成为当前接收窗口且无其他提示，再处理系统送来的下一批文件。离屏复现用真实 D84 gzip 项目、Alicia 与 Twist 项目及人物姿势，验证取消首个项目后仍会提议打开第二个，随后独立送来的姿势保持其原队列顺序。

- AppKit 文件项提供者的 NSURL、NSData 和字符串文件 URL 都送入同一文件识别。字符串传来的真实 v2 姿势在改动前无法读取，改动后与同类文件使用相同入口。无法识别或读取的文件在现有窗口底部状态中说明，场景仍可继续编辑。

### 2026-11-26｜双压具持压保存和重开

开放Donut双压具试验项目使用版本9保存。签名应用无窗口跨进程重开，两种顺序均逐位恢复两具固定位姿及930个形变顶点与法线，续半步与连续对照一致。先撤一侧后另一侧持续接触，中央孔畅通。确切V8封闭旧例的恢复和原步也与原签回执一致。[复跑与结果](../Experiments/FiniteTriangleContact/JointOpenSupport/README.md#持压保存与独立重开)

## 2026-11-25 · 原生0.1

SwiftUI窗口包含场景层级、RealityKit视口和检查器。用户可选中气球、球体或方块，直接拖动，使用X/Y/Z轴和旋转环，或在检查器中编辑数值。新增气球默认固定在模型包围盒中心。全局物理默认运行，可独立暂停，暂停期间仍可添加、移动、旋转和固定对象。

AppKit视口在按下手柄时立即接管目标，拖动期间连续更新，松开或窗口失焦时释放。其他物体遮住手柄时，前景物体接收点击。气球检查器标明预览材质和几何代理。物理代理覆盖自由气球在重力下与地面、球体和旋转方块接触。

RealityKit视口只提交普通物体、把手和摆位高亮的变化。无窗回放Heart P3和已有4毫米USDZ圆杆时，三次有效拖动的属性写入从33次降至6次，重复坐标和同姿态松手各从11次降至0次。移动、旋转、前景遮住手柄时的点选及D84标准合成深度均通过对照。[原生拖动复跑](../Experiments/FixedCameraDepth/Live-Editing.md#原生视口跳过等值写入)

### 2026-11-26｜道具固定与释放

球体、方块及有可读碰撞面的USDZ道具可逐件固定、释放和撤回。签名应用实测，固定方块横移时将自由方块推开0.180米，释放的两个方块仍可叠放。原4毫米圆头杆水平落台后3秒横漂和角速度均为0，倾斜撞击时仍会转动。版本7项目可带着线速度、角速度和未走完的物理步恢复，在道具缺件时另存并重新关联也可续算。[道具签名复跑](../Experiments/FiniteTriangleContact/README.md#道具固定与释放的离屏复跑) · [存档格式](Scene-Document.md)

- 位置和旋转的检查器保留精确值；未编辑就离开字段不会把三位小数的显示值写回对象。输入精确坐标仅在提交时修改一次。定向复现中的显示舍入原会额外移动约 0.479 毫米；当前生产字段的辅助类型及全项目源码类型检查已通过，尚未实测可见窗口和旧压具碰撞场景。

### 暂停摆位与物理循环·2026-11-29

- 暂停拖动时，未变化的气球-道具配对沿用上次判定，键为壳位姿、所测顶点、道具位姿；松手时不沿用再判一次。V20持压项目的-O离屏对照中，暂停拖球每事件由2.41毫秒降到0.08毫秒；Donut、双部件夹具和WidePad的160个事件及V20的240个事件里，沿用结果与全量重判一致。
- 物理循环按16.667毫秒截止时间调度，超过一帧的长步后留8毫秒给输入和绘制。同项目240个tick由50.1赫兹升到59.4赫兹；每tick物理中位约1毫秒。前台窗口帧率未实测。
- 运行中拖WidePad压Round时，压垫旧位姿沿用上一事件的运行态判定，每事件由约10毫秒降到约7.3毫秒；其余主要是细化压力和运行态Round校验。
- 细化基底尚未备好时，同一推压走粗投影；粗投影解不出的配对记为未知，不标记、不暂停。基底就绪后用它解当前压垫位姿再判定；准备失败或超过10秒则按粗投影判定。重做、历史跳转和打开项目恢复的粗投影推压按同一口径：基底已备好时先用它解再判定，仍在准备时记为未知；撤回与重做保留压垫、Round、足迹和锚点都未变的基底。这条口径只用于压垫仍停在运行中推压到达的位姿（含旋转，容差1微米）；暂停中把压垫推深、移开或旋转，按暂停摆位判定：真穿膜立即高亮、不可继续，撤回重做、历史跳转和保存重开后不变；暂停中移回该位姿，按那次推压处理。-O冷开V20后立即推压20次，暂停由20次降为0次，基底在0.55到4.1秒内就绪。粗投影的极限是在2毫米持压上再推入约0.8毫米；基底就绪后Debug推入4毫米仍不暂停。
- 运行中平移道具压进无局部膜的USDZ气球仍不截停也不标记，暂停后才标出。精确直线扫掠的提交8acfeea已在集成分支历史里，其后的6d93b45、cacbfad、ac1ada6把它回滚，现行代码不含A05。Donut加WidePad每事件中位约4到6毫秒，未达工程线；前台帧率实测后由用户决定是否采用。采用时还原这三个回滚提交，合并`codex/bb-contact-state-audit-b-a05`是空操作。
- 解除USDZ气球固定或关闭局部试验膜时，已设的局部施力改为停放：不作用，检查器标明，重新固定且膜可用时恢复。停放随历史和项目文件保存（可选字段，旧文件没有，旧版应用忽略）。移除对象、建立双压具、封闭气室仍丢弃。

### 场景文件保存与缺件人物·2026-11-29

- `⌘S`「保存项目」在已有当前文件时原地覆盖，不开面板。以下情况改开保存面板，默认放在当前文件的文件夹并沿用其名字：从未保存；当前文件已被移走、改名、删除、换成别的文件或不可写；所在文件夹不可写；要写的格式或扩展名与当前文件不同（例如旧`.balloonbox.json`）；原内嵌照片现在无法内嵌。每个窗口各记各的当前文件。
- `⇧⌘S`「另存项目…」总开面板，存完后当前文件改为新文件。覆盖保存保留原文件的权限、Finder标签和创建日期；新文件按`0o666`减umask创建。保存不加历史行。
- 两名以上缺件人物同名时，场景层级的缺件行和「重新关联」菜单在文件名后加保存时的位置（「X Y Z 米」，两位小数）；位置也相同时再加「#1」「#2」。单个缺件人物只显示文件名。
- 重新关联一名人物时，同时恢复记录了相同SHA-256的其他缺件人物，只记一条「重新关联VRM人物」，一次撤回全部回到缺件。同名但内容不同的仍缺件。
- 离屏探针按生产保存、打开和重联方法复跑了覆盖保存、只读文件夹与文件、改名、移动、删除、同路径换文件、旧格式、连按两次、保存中拖动、写入失败和两窗各存各的。真实按键、菜单路由、保存面板和Finder操作待前台验收。

### 工作区操作历史

物体与相机手势、摄影与人物编辑、导入和多步跳转共用一份操作历史。撤回按原有物理步继续；真穿模时自动暂停并标识涉及物体，修正摆位后可继续。[操作边界](Action-History.md) · [50步实测及复跑](../Experiments/HistorySnapshots/README.md)

- 实拍D84签名离屏复跑确认，导入照片和按EXIF匹配相机各占一步。第一次撤回相机时原照片及深度逐位保留，第二次才移除照片，重做依次恢复两步。[D84贯通复跑](../Experiments/HistorySnapshots/PhotoExifHistory.md)

### 工作区布局记忆

- 3D视口默认中键环绕，Shift+中键平移。可从「导航设置」切换Maya、自定义鼠标绑定或恢复默认，Mouse 4随中键映射。「视图导航」菜单和双指操作支持无中键的Mac。签名离屏复跑了单步手势、左键手柄、文本焦点，以及从85毫米3D视口返回D84固定背景后的同像素投影和合成深度。[操作与复跑](Action-History.md#视角和快捷键)
- 自定义导航出现重复绑定时，设置页显示冲突组合与当前生效操作。切换Blender、Maya和自定义后仍使用此前已应用的自定义绑定。[导航设置](Action-History.md#视角和快捷键)
- 正在编辑数字时，映射的鼠标导航保留文字焦点。离屏AppKit组件复跑了Mouse 4轻按与拖动、Maya及自定义绑定，以及文字和工作区各自的撤回路径。[文字焦点](Action-History.md#视角和快捷键)
- BX-04要求面板可配置、可记忆。当前实现用AppKit分隔栏容纳原有SwiftUI场景层级、视口和检查器。两侧可独立显示或隐藏，宽度和显示状态存入本机应用偏好。
- 「工作区布局」可保存、更新、重命名及删除预设，并可直接恢复标准分栏。删除已应用的预设后，当前分栏和下次打开时的布局保持原样。窄窗口临时压缩布局，窗口加宽后恢复保存的宽度。布局历史只恢复面板。无窗口组件核对了删除、恢复标准、偏好重读及撤回重做。完整应用的菜单和重启路径待实机复验。[使用与历史](Action-History.md#操作边界)
- 2026-11-27隔离修复跨项目的分栏记忆。无窗口AppKit与历史组件核对，打开第二个项目只记一条历史，逐项重做和直接跳转恢复同一套项目分栏及机位，并保留相同的启动偏好。打开旧项目时，旧版AppKit启动分栏也保留。原生文件面板返回后的检查器焦点待窗口验收。[布局操作边界](Action-History.md#操作边界)
- 已构建并签名arm64应用，原场景与网格自检通过。锁屏时，在无窗口控制器上实测两个分隔栏和两侧独立显示状态。用独立签名测试包的两个进程复验，恢复了场景列折叠状态和224、331点的测试宽度。该宽度为实测值。复跑入口见[README](../README.md)。

- 签名应用用实拍D84在无窗口条件下验证真实三轴编辑。松手每轴提交一次新姿态，固定机位的最终摄影与直接重算一致。同一场景切换摄影布局、删除已应用预设并恢复标准，撤回和重做保留所选物体及最新摄影帧。[三轴与布局回执](../Experiments/FixedCameraDepth/Live-Editing.md#固定照片中的3d物体编辑)

### BX-14整项目存档·2026-11-26

- 版本5项目可同档保存D84深度修正、镜头、HDR显示开关及Twist动作和手动姿势。主线签名复跑在13.33秒同时应用左手剪刀手、右手握拳。重开后，两种摄影的HDR、SDR与可见深度逐值一致，36,470个三角面的姿势哈希一致。逐侧恢复手指时，另一侧手势及手腕、表情和动作时点保持。[同档复跑](../Experiments/VRMProbe/README.md#随项目保存与重开)
- 同一Twist摄影帧可连续拖动手腕、脚踝和膝盖。签名复跑在13.33秒先将左腕移动52.06毫米，再编辑双腿。重开后腕部与双腿的测量位置完全一致，双手手势、动作时点和机位保留。[腕腿联验](../Experiments/VRMProbe/LegPosing.md#签名应用无窗口复跑)
- iPhone 15实拍HEIC的版本2项目已在独立签名进程重开。原照片书签、相对深度参考点及比例、竖幅焦距和两套机位均恢复，两种摄影PNG及另存的项目文件逐字节一致。[实拍整项目与选点](Scene-Document.md#实拍heic整项目)
- 工具栏「场景文件」可保存和打开整项目。文件记录工作区和摄影配置、自由气球速度、物理步余量、试验膜顶点及接触延续、VRM发束历史与暂停画面。保存期间暂停推进，完成或取消后沿用原运行状态。打开时保持暂停，固定开关独立。仍可打开旧场景布置文件。[保存范围与签名应用复跑](Scene-Document.md#从物理检查点继续)
- 48,446字节存档在独立签名进程恢复第37步。继续到第38步时，自由气球、162个膜求解顶点、膜显示网格和6个发束蒙皮顶点均与原进程完全一致。面板宽度、折叠和纯场景摄影配置已离屏复验。同名USDZ校验失败会提示资源不可用，另存保留原引用和检查点。
- 缺失参与存档求解的USDZ时，保持物理暂停，场景仍可编辑。签名进程用标为摄影布景的ContactPads验证了同名错件被拒绝、暂停期间状态保留、按原指纹重新关联后第一步与不中断的原进程一致。照片缺失只影响摄影。[缺件恢复复跑](Scene-Document.md#从物理检查点继续)

### 版本1场景布置文件·2026-11-26

- 工具栏提供原生打开和保存面板。版本1记录对象身份、摆位、固定、暂停和工作区机位，外部USDZ使用本机书签。签名应用用实际Heart Normal #2保存四对象场景，另一进程重开后预览逐像素一致并可继续编辑。Heart副本暂不可读时其余三件照常打开，重存保留原引用，恢复读取后四件重新出现。[实现范围和复跑](Scene-Document.md)
- 缺资源对象在场景层级原行可重新关联本机USDZ。签名应用拒绝了与Heart Normal #2同名的不同USDZ，并从新路径恢复原ID、顺序、摆位、固定和选择。重存后的独立进程重开预览与原构图逐字节一致，另一USDZ引用保持原样。旧场景没有内容指纹时，确认关联后可保存新引用。[重新关联验收](Scene-Document.md#重新关联本机usdz)
- 场景文件可恢复已导入照片的书签、独立固定机位与相对深度参考点和比例。现有EXIF 6深度HEIF在独立签名进程重开后，128×192的轻量预览和写实静帧均逐字节一致，近区遮住4,635个像素、远区保留1,558个像素。照片暂不可读时场景仍打开，重存保留原引用。[机位和深度复跑](Scene-Document.md#恢复照片固定机位和深度对齐)
- 场景文件可恢复VRM原件引用、人物ID、布置、手姿、表情和视线。官方Twist在独立签名进程重开后，36,470个三角面的姿势哈希和两种摄影PNG均一致。随后继续移动人物和修改姿势，原USDZ与HEIF引用完整保留。发束从当前姿势重新初始化。[VRM恢复与继续编辑验收](Scene-Document.md#恢复vrm人物与姿势)
- 场景文件保存手调主光、补光、估光开关和局部接收面，重开核对原照片的SHA-256。独立签名进程恢复241×241写实PNG和88条阴影射线。同路径同名换图时，场景对象仍可编辑，另存逐字节保留原引用及校准。[摄影光照与局部接收面复跑](Scene-Document.md#恢复主光与局部接收面)

### USDZ导入与代理接触

- 「添加对象」菜单可导入本地USDZ的静态可见网格，保持原始尺寸，按视觉包围盒中心布置并选中新物体。刚性接触从原网格构建空间索引，包围盒只用于粗筛。导入气球和USDZ道具依两侧实际三角面接触。[刚性接触范围与复跑](../Experiments/FiniteTriangleContact/README.md#导入usdz的刚性接触)
- 签名应用以Donut P r866和原4毫米圆头杆复跑。两条起点的首步额外位移为0，居中121个采样与无障碍对照一致，偏置在第42个采样发生接触，与独立三角面求交一致。互换气球和道具角色也通过。旋转ContactPads保留高台支撑与间隙，默认气球和试验膜气球均通过缺口斜坡。
- 起点分离时，运行中的固定中心刚体旋转会在首次真实网格接触前停止。合流签名版用原Donut和圆头杆复验，净空路径完整转过90°，受阻路径停在106.373°，反向10°退出。暂停时可完整布置旋转。[刚体旋转复跑](../Experiments/FiniteTriangleContact/README.md#固定中心刚体旋转)
- 起点已经处在经原网格核实的切点时，主线签名版向内转动为0°，向外转动可完成0.5°。继续沿较长路径旋转时会在下一处实际接触前停止。[起点接触复跑](../Experiments/FiniteTriangleContact/README.md#固定中心刚体旋转)
- 组合刚体接触使用同一进度推进平移和转动。签名离屏复跑36毫米加90°，净空路径完整通过，受阻路径在41.2891%停住，停姿的原三角面保持净空。纯旋转沿用已有切点路径。[组合动作复跑](../Experiments/FiniteTriangleContact/README.md#组合平移与旋转)
- 组合平移与旋转可从真实贴合处起步。主线签名复跑中，原Donut和4毫米圆头杆在贴合处完整接受后退0.15毫米并转动0.5°，反向压入保持原姿态，退开后反向走两倍行程在50%处再次接触。[贴合起步复跑](../Experiments/FiniteTriangleContact/README.md#从真实贴合处起步)
- 暂停摆位中，真实USDZ穿模以场景标记和视口轮廓提示，清除前停用「继续物理」。按钮悬停说明和视口上方的非模态提示给出原因：穿模、参与物理的原件缺失，或双压具试验步未能求解。前两种移开或重新关联后自动解除；第三种可再次继续以重试。主线签名复跑核对原Donut与4毫米圆头杆的相切、开闭气室、贯通孔、跨膜、重开和移清。固定压具从干净贴合继续后仍可施压变形。[暂停摆位与复跑](../Experiments/FiniteTriangleContact/README.md#暂停摆位与继续物理)
- 同一导入网格的各个闭合部件分别检查包埋。签名复跑用原Donut和双部件USDZ验证，一个部件完全埋入膜材时，两个物体都被标记并保持暂停，移到气室或贯通孔后可继续。[双部件包埋复跑](../Experiments/FiniteTriangleContact/README.md#同一网格的闭合部件包埋)
- Apple M5上的默认构建、arm64签名、自检和原有Heart P3视口回归均通过，应用版本为0.1.0。隐藏窗口从应用包外加载[双平台样例](../Tests/Fixtures/ContactPads.usda)生成的1,762字节USDZ，验证按源尺寸导入、点选、暂停时X轴移动和Y轴旋转、不支持的扩展名保持场景，以及无网格文件拒绝。
- 恢复后，气球落在随物体旋转后的高平台组件代理上，中心高度为0.98米。从两平台间隙上方释放时落到地面，中心高度为0.42米。1748×1280的隐藏视口截图SHA-256为`02815b0534b080ca454ceecca55855160e6d02eee790852cf2f255b6568d469c`。构建、样例打包与检查命令见[README](../README.md)。

### Heart P3 几何预览

应用随包提供216,750字节的几何预览，共6,031个顶点和11,999个三角形。源自BalloonSpace的`data/investigations/heart-D-P-fullsource-lift-v1/inputs/approved/heart-D-based-P-v1/inputs/P-visual-only-reduced.npz`，SHA-256为`54fb59c51916cf45d23837907bd08b1491120e3ae06aecfe02cb02565ddd1f35`。原P3获审阅的范围为形体。预览保留开口，使用包围盒中心及Y轴向上的坐标。

按[派生脚本](../Scripts/derive_preview_mesh.py)从核对过的源文件重建，输出SHA-256为`fccb263a53cb523da4ffd62b7d0578c7594d196f9a35b3b49515c201e05f1696`，与仓库资源逐字节一致。

### SceneState试验膜·2026-11-26

- 「试验膜碰撞」可逐个气球开启。共享场景持有试验膜顶点和弹性状态，USDZ有限面来自实际导入网格。膜位移映射至现有Heart P3预览轮廓，3D视口、轻量摄影和写实静帧共同读取形变网格。固定中心时膜仍可形变。全局暂停保留布置能力，恢复后从当前摆位开始。[产品范围与复跑](../Experiments/FiniteTriangleContact/README.md#scenestate试验膜)
- 同一签名应用无窗口复验了ContactPads固定中心压放。在601×401固定机位中，两种摄影各有1,581处气球轮廓变化。暂停保持顶点和像素一致，松开后左缘回到原位置。关闭试验膜后两种摄影逐像素恢复默认Heart P3。[共享形变验收与复跑](../Experiments/FiniteTriangleContact/README.md#共享heart-p3形变摄影)
- 带缺口斜坡的16个导入三角面拆为两个闭合凸面组件。13厘米的同轨迹拖动在斜面测得19.13毫米试验膜位移均方根，缺口为0。自由气球从缺口落到地面，斜面方向释放时中心沿坡偏移。[斜坡验收与复跑](../Experiments/FiniteTriangleContact/README.md#导入带缺口斜坡)
- 已核验的Donut P r866可在固定中心时启用「局部试验膜」。签名离屏运行中，原圆杆居中121个采样保持原形，偏置压住时2,272个原顶点移动，两层同时形变，气球单独成像改变435个像素。撤杆后顶点和PNG精确恢复。版本3存档重开的首个卸载步一致。[Donut试验膜范围和复跑](../Experiments/FiniteTriangleContact/README.md#donut-局部试验膜)
- 局部试验膜使用当前变形外膜的接触，内膜跟随同一个局部位移。签名应用沿原轨迹压移时锚点移动3.21毫米，第44个采样命中原两阶段见证中旧范围外的外膜400810号面。居中保持净空，继续压移的存档首步一致，撤杆后原网格和PNG完全恢复。[连续压移复跑](../Experiments/FiniteTriangleContact/README.md#donut-局部试验膜)
- 原Donut P r866与100度开放双压具已通过签名产品入口验收。两种加载顺序均逐步通过160步持压穿模检查，持压原位暂停后可继续，两种独立撤压后剩余侧分别保有736和738个变形顶点，双撤后均归零。[产品回执与复跑入口](../Experiments/FiniteTriangleContact/JointOpenSupport/README.md#2026-11-26签名产品验收)
- Donut双压具试验通过两组签名离屏检查。相向封闭夹具的V8回弹存档重开后，首步与原气室及膜面回执一致。100度开放夹具的两种撤压顺序均能独立卸载，实际提交的膜区未共享顶点。[试验范围与复跑](../Experiments/FiniteTriangleContact/Sealed-Opposed.md)
- Donut「试验气室」默认开放，可显式封闭当前气量。24毫米压具在同一轨迹、同一局部位移下，开放态容积44.942毫升。封闭态45.258毫升、相对气压+0.708千帕，远区外移1.740毫米，轮廓向外移动11像素。独立重积分核对了运行时的实际顶点。固定中心、暂停布置及BX-14版本4重开续算均通过签名无窗口验收。[宽压具复跑](../Experiments/FiniteTriangleContact/README.md#donut-试验气室)
- 宽压具贴住已变形外膜时，按实际有限面的承托继续保持形状。签名无窗口验收中，约2.43秒压持的最后216步，两态局部位移均保持2.279923毫米。封闭表压稳定在704.473帕附近，部分撤离后降到611.494帕，完全撤离后回到0。开放版本3及封闭版本4重开续算一致。[持续压持复跑](../Experiments/FiniteTriangleContact/README.md#宽压具持续压持)

### 固定机位摄影背景

- 2026-11-27的独立签名候选`04600ad`在同一份D84实拍项目验证魔方白顶细边和蓝面遮挡。两处分别取样修正，白边以一个深度样点的宽度柔化。撤回蓝面时仍保留白边。隐藏编辑器通过对照绑定切换原始与修正后的遮挡。版本5项目在独立进程重开后修正图和可见深度逐位一致，720×960的10位HDR HEIC回读核对了白边、相邻灰墙和蓝边的可见深度，并保留iPhone 15拍摄信息。[操作与细边复跑](../Experiments/FixedCameraDepth/Depth-Editing.md#按照片边缘柔化深度)
- 摄影编辑提供标准、均衡和流畅三档。实拍D84轻量摄影同为720×960，三档机位、控点与遮挡深度一致。均衡简化景深，流畅保留清晰构图。保存沿用点击时锁定的场景，并用完整光学与采样出图。[同画幅复跑](../Experiments/FixedCameraDepth/README.md#同画幅编辑预览)
- 写实均衡和流畅档按几何投影与照片接收面覆盖的范围追踪相机光线。D84无窗拖动物体时摄影保持完成帧，松手刷新一次。带圆盘主光、右缘落影、照片深度遮挡和Round P透膜的720×960预览，两档各减少52.4%的相机主光线，HDR、SDR、可见深度及标准档HEIC与全画幅对照一致。[拖动和区域取样复跑](../Experiments/FixedCameraDepth/Live-Editing.md#写实编辑预览的区域取样)
- 写实摄影的自动预览复用同几何与摆位的空间树，移动其他物体时复用仍吻合的静态子树。D84改圆盘主光时直接复用97,805个节点，平移和旋转方块各复用未移动Round P的48,831个节点。HDR、SDR、落影和可见深度与重建路径一致。[空间树复用复跑](../Experiments/FixedCameraDepth/Live-Editing.md#写实编辑预览复用空间树)
- 轻量摄影的均衡档会显示光圈叶片和焦外旋转。D84离屏核对了中心亮点的三角轮廓随叶片转向、中央圆斑保持对称，以及边缘圆斑随旋转方向反向倾斜。[实拍小亮点对照](../Experiments/FixedCameraDepth/README.md#均衡预览的光圈形状和焦外旋转)
- 「扣除选区」可从现有外选区圈掉需保护的区域。D84同一笔划的签名离屏对照保住435个桌面样点，并修正蓝面。两张10位HDR HEIC的颜色和可见深度已回读、目检。扣除和涂写分别撤回、重做，深度逐位恢复。[选区扣除与实拍复跑](../Experiments/FixedCameraDepth/Depth-Editing.md#从选区扣除区域)
- 3D工作区和摄影支持手设35mm等效焦距或垂直视角。照片导入默认匹配可靠EXIF，可在打开面板取消，之后也可只撤回或重做本次相机调整。实拍D84沿用原标定，普通72毫米等效照片的预览方块在单独撤回前后由94×104变为68×76像素。手调至44毫米的成品在HEIC、PNG两种格式及背景EXIF开关两档中均按44毫米回导。[取景、历史与成品回导验收](../Experiments/FixedCameraDepth/Lens.md#实拍取景及撤回验收)
- D84实拍的连续套索在两种画面尺寸下生成同一选区，10位HDR HEIC回读保留了选区旁的桌面遮挡关系。按照片边缘柔化深度修正虚焦墙桌交界，并保留魔方蓝面硬边。全局撤回和重做逐位恢复修正的深度和选区。[连续套索](../Experiments/FixedCameraDepth/Depth-Editing.md#连续套索) · [深度柔化](../Experiments/FixedCameraDepth/Depth-Editing.md#按照片边缘柔化深度)

- 多边形选区与两点渐变可在同一个D84项目连续修正蓝面和桌面，分别改动1,407和9,767个样点，选区外没有改动。撤销渐变保留上一笔修正，版本5项目重开后写实HDR颜色和可见深度一致。同一张10位HEIC回读通过两处修正、两处方块和一处选区外桌面的深度抽样。[联合复跑](../Experiments/FixedCameraDepth/Depth-Editing.md#同项目使用选区与渐变)
- 先修正深度再对齐时，按当前有效样点换算场景距离。EXIF 7镜像夹具的2米参考点实际为2米，旧取法会落在0.875米。签名离屏复验了局部还原及重新对齐、HDR和镜头设置交叉、版本5及6重开、原件不可读或同名替换后的另存及恢复。[操作次序与证据](../Experiments/FixedCameraDepth/Depth-Editing.md#对齐次序与项目恢复)
- 从主线实拍D84已修正项目另选桌面参考点，按2场景米重新对齐。版本6重开保留修正样点和原场景，帧内为2.0000场景米，同点10位HDR HEIC回读2.0010场景米。[实拍复跑](../Experiments/FixedCameraDepth/Depth-Editing.md#对齐次序与项目恢复)
- BX-18「两点渐变」可重建选区内的深度过渡，支持向内柔化和一次撤销。D84实拍桌面的人为平坦错误修正了9,767个样点，选区外逐位一致。三张实际HEIC回读核对近侧桌面遮挡、远侧方块可见及选区外的原深度。[两点渐变用法和验收](../Experiments/FixedCameraDepth/Depth-Editing.md#两点渐变)
- BX-18新增多边形选区、向内柔化及保留深度起伏。在D84实拍魔方左边缘使用同一跨边笔画，选区外深度改动由940个样点降至0，蓝面抽查的自然深度差保持一致。四张实际HEIC回读验证蓝面遮挡恢复、另一侧方块仍可见。[选区与边缘实拍验收](../Experiments/FixedCameraDepth/Depth-Editing.md#选区与笔刷边缘)
- 主线合流的D84联合签名验收复跑393个深度修正样点，轻量和写实各恢复231个遮挡像素。目标HEIC点从1.20117回读到1.00986场景米，同帧另一处虚拟方块仍为1.20117。镜头高光增益使写实线性峰值升到1.4743，10位HEIC回读为1.4844。EXIF两档的颜色和深度一致，版本5重开还原两种渲染以及镜头和HDR显示开关。[真实同帧复跑](../Experiments/FixedCameraDepth/Depth-Editing.md#主线同帧验收)
- BX-19/20「镜头」可调光圈、焦距、传感器、近远清晰范围及七项散景。签名应用同f/1.2扩大清晰区时，两侧标靶各225个差异像素降为0，范围外仍可见前后虚化。固定HEIF构图、PNG快照和重开像素通过核对。HDR高光在独立签名构建中用实拍iPhone画面和10位HEIC回读验证。[镜头、图片和复跑](../Experiments/FixedCameraDepth/Lens.md)
- 单张HDR HEIC可同时携带最终可见表面的深度，保存面板可关闭背景EXIF并跨次记忆。实拍加方块与纯3D双物体均由独立进程回读，轻量与写实帧的抽查轮廓误差均为0像素。3024×4032锁屏样片上半幅的气球深度为0.869个场景米，原片同点为1.603；实际iPhone锁屏的时间遮挡待真机验收。[两类构图、EXIF和锁屏样片复验](../Experiments/FixedCameraDepth/README.md#单文件hdr与深度)
- 新增1080×1920纯3D锁屏对照，两份HEIC的12个主图编码图块与所有主图像素一致。仅辅助视差及其关联元数据不同，前景抽样由1.4504变为2.5006场景米。系统编码的轮廓外差异限于3像素内，最大1.37场景厘米。两份文件可用于同机核对iPhone景深效果。[辅助深度对照与复跑](../Experiments/FixedCameraDepth/README.md#仅辅助深度不同的锁屏对照)

- iPhone HDR已接入照片导入、轻量预览、写实静帧、手调光照、项目重开和导出。HDR默认打开。D84原片关着HDR编辑并保存后，两种模式重新打开HDR均逐像素恢复。签名应用用重开的项目写出3024×4032的10位HDR HEIC，独立系统回读测得高于SDR白的亮度和超出sRGB的颜色。[实拍高光、深度遮挡与复跑命令](../Experiments/FixedCameraDepth/README.md#iphone-hdr摄影)

- BX-18首段已支持近远深度叠加、取样笔刷、撤销、局部恢复和实际遮挡预览。D84实拍HEIC上人工植入错误并修正393个深度样点，两种摄影各恢复231处前景遮挡。签名应用独立进程重开后，修正深度及两种摄影逐字节一致。[实拍结果与导出接口](../Experiments/FixedCameraDepth/Depth-Editing.md)
- iPhone 15实拍HEIC已用原生接口读入576×768相对视差。竖幅照片沿用横幅标定时交换焦距轴，并以画幅中心作为投影主点。签名应用在同一固定机位复验轻量预览与写实静帧，实拍魔方各遮住1,435个方块像素，灰墙前各保留1,225个方块像素。[实拍来源、校准范围和复跑](../Experiments/FixedCameraDepth/README.md#iphone-15实拍照片)
- 「摄影」已接入普通图片背景和含辅助深度或视差的HEIF。按文件实际能力分路，定向后保留完整画幅，固定导入时的编辑机位。相对深度用照片上的一个已知深度点换算场景尺度，配准前仍可作平面背景。
- 摄影预览复用原Heart P3网格和照片合成代码，使用CPU几何投影，覆盖气球、球体、方块及静态USDZ导入网格。导入对象首次参与摄影时读取RealityKit已加载的三角面，保留节点、实例和场景变换。预览输出尺寸按算量调整并保留源图画幅。
- 锁屏时，签名应用的无窗口入口复验了PNG、普通HEIF、深度HEIF与视差HEIF。正向与镜像的HEIF均保留远区的实际Heart P3投影，并用近区挡住相应像素。场景、网格及工作区布局自检通过。[试验与复跑命令](../Experiments/FixedCameraDepth/README.md)
- 同一入口从实际USDZ读取Round P的279,112个三角面和双平台的两个网格，验证完整画幅下的HEIF遮挡、双平台间隙及移动旋转后的预览。初版的三张摄影对照输出逐字节一致。[导入网格复跑命令](../Experiments/FixedCameraDepth/README.md#导入网格)
- 「写实静帧」沿用同一摄影机位和场景，按原图画幅用双精度光线求交。签名应用在锁屏时用实际Round P验证了穿过四个界面命中膜后近物、穿过两个界面命中腔内近物，以及膜前近物的直接遮挡。折射选项标为「透明膜测试材质」。三张原有轻量预览逐字节一致。[静帧与无窗口复跑](../Experiments/FixedCameraDepth/README.md#透明膜测试材质)
- 「透明膜测试材质」按Fresnel系数查询同场景的反射和透射。签名应用用原Round P实测133条首次反射命中相机后方道具且膜后透射不变，加入更近方块后12条反射改为命中方块。原折射、全内反射和轻量预览已复验。[反射验收与复跑](../Experiments/FixedCameraDepth/README.md#同场景fresnel反射)
- 「Round P柔亮粉色」在写实静帧中独立计算受光的粉色表层、实际膜内吸收和反射。签名应用用原Round P无窗口拍得柔亮粉色，后方条纹很弱。两种材质有1,537条光线同样经过四界面命中后方条纹件，画外道具改变粉色反射，膜前道具和轻量预览对照一致。[历史参考、同景回放与复跑](../Experiments/FixedCameraDepth/README.md#round-p柔亮粉色)
- 写实静帧可从导入照片初估主亮区的相对位置、主光色调和柔和补光，可编辑、还原或关闭。无窗口实测中，左右交换亮区改变球体的受光侧，冷暖交换改变球体色调。手动移光时相机、几何和照片背景一致，照片深度遮挡仍生效。[估光验收与复跑](../Experiments/FixedCameraDepth/README.md#照片估光)
- 摄影通过macOS原生保存面板将当前完成的轻量预览或写实静帧保存为PNG。保存时锁定画面，继续模拟和切换模式不会改变已选帧。签名应用无窗口导出默认摄影棚与已有深度HEIC的两种帧，四张PNG重读后尺寸、RGBA像素和ICC色彩描述均与所选帧一致。[PNG验收与复跑](../Experiments/FixedCameraDepth/README.md#保存摄影png)
- 写实静帧用同场虚拟几何查询主光遮挡。签名应用无窗口验证了挡块在接收面形成投影，估计或手动左右换光都能让投影换侧，阴影内仍保留补光。HEIF深度遮住虚拟几何后，相应像素保留原图颜色。[主光投影与复跑](../Experiments/FixedCameraDepth/README.md#主光投影)
- 主树签名包复跑了Round P透明膜阴影。清膜、粉膜各有3,821个有效阴影采样，8张PNG与独立工作树逐字节一致。估光面板使用主树已有的照片身份。[透明膜阴影复跑](../Experiments/FixedCameraDepth/README.md#透明膜的直射阴影)
- 面积光合入主树，沿用原照片指纹和透光入口。主树签名复跑Round P的两种光源直径，半影采样分别为1,556和3,953，粉膜保留RGB衰减，6,048条相机膜光路记录一致。[面积光复跑](../Experiments/FixedCameraDepth/README.md#主光面积与柔影)
- 面积光直径和距离可随原照片保存。主树签名包保存与独立进程重开后的PNG逐字节一致，保留3,953个半影采样。[面积光存档](Scene-Document.md#恢复主光面积)
- 主线签名版用同机位、主灯镜像的两张合成JPEG核对地面落影校正。虚拟方块同一触地点为215.0像素，校正后投影中心为281.1和145.8像素。原JPEG指纹、手调仰角与色调保留，清除后逐像素恢复手调结果。[落影校正复跑](../Experiments/FixedCameraDepth/README.md#用地面投影校正主光)

### 摄影分图层 PSD · 2026-11-28

- 摄影保存支持 32 位浮点、嵌入线性 Display P3 ICC 的分层 PSD。对象和人物沿用生产相机与遮挡数据，每层写入单独的可编辑蒙版。物体范围外的无像素区域保留透明。画外物体以空蒙版保留身份。背景、完整兼容预览和默认隐藏的相机深度层随文件保存。
- 本机离屏以 D84 iPhone 15 实拍和两个 VRM 输入分别组合前后普通物体。独立读取 126×168 像素 PSD 通过层名、图层位置、深度、透明边缘、EXIF 开关及 HDR 核对。写实重组与合并预览的最大线性 RGB 差约为 0.000244，镜头成片一致。关闭 HDR 显示后写实导出的颜色和深度一致。EXIF 回读的尺寸为导出画幅，源焦距保留为 5.96 毫米。
- 深度灰度按最近有效相机 Z 除以每个样本的相机 Z 编码，黑色表示缺测。PSD 的摄影 XMP 保存参考尺度和相对精度标记。未对齐照片和虚拟物体同时出现时，保留虚拟深度，照片区域留空。反射、折射和跨物体投影记录在受光表面。已用 psd-tools 和 ImageMagick 回读，Photoshop 实窗验收待做。
- 写实静帧导出可补齐普通网格和带半透明材质网格的遮后源像素。沿用相同的相机采样、射线场景与材质，仅在单个物体的投影内补采图层覆盖不足的位置。D84 实拍样张中，球体有 2,684 个、半透明 VRM 有 886 个完全被遮住的像素，禁用真实 PSD 蒙版后与各自独立渲染一致。启用蒙版时重组及兼容预览与此前一致。光学透明膜沿用冻结的效果。
- 轻量预览与场景列表 PSD 也保留可揭回的源像素，沿用拍摄时的投影、材质和相机像素坐标，在各物体投影内补采缺少覆盖的像素。D84 样张回读核对了原生球体、半透明 VRM 和完全被遮住的方块。整幅保留遮后源，紧裁仍沿用所选物体的可见范围，整幅和紧裁的透明 PNG 与此前逐字节一致。

### 3D摄影布景·2026-11-26

- 检查器可把导入的USDZ切为「摄影布景」。拖动布景表面用于环绕相机，层级、手柄和检查器可继续整体布置。布景和其他对象共用工作区相机、摄影几何及物理代理。无照片时可直接打开场景摄影。有照片时继续使用导入时的固定机位。[布景验收与复跑](../Experiments/FixedCameraDepth/README.md#3d摄影布景)
- 「聚焦选中物体」按尺寸、旋转和视口取景，滚轮或捏合可接着靠近。签名应用用同一相机逻辑将Donut P r866从聚焦后的173.3毫米推进到125.2毫米，孔后显示30个参照物像素，环身后全部遮住。米级目标连续缩放，已对齐HEIF固定机位的画面逐像素一致。[近摄实测与复跑](../Experiments/FixedCameraDepth/README.md#工作区近摄)
- 右键点按表面可选「以此处为观察中心」。Round P气嘴离屏验收命中距物体中心41.1毫米的原网格点，设置时摄影PNG逐字节一致，绕行时该点留在原像素，模型摆位和选择保持原样。[表面观察中心复跑](../Experiments/FixedCameraDepth/README.md#表面观察中心)

### Round P静态USDZ候选

同源派生件已通过本机系统USD回读和无窗口的应用导入链路。暂停场景可导入并选中，米制尺寸、局部中心与独立嘴锚保留。派生件只留临时目录。[资产来源、证据与复跑入口](Round-P-Static-USDZ.md)

Round Normal中性载体也已用签名应用无窗口导入，比对源尺寸并回读792,576个摄影三角面和独立嘴锚。[Round Normal查验](Round-Normal-Static-USDZ.md)

### Heart Normal #2原网格气球

- 「添加对象」下可从本机导入静态USDZ气球，默认固定中心，场景保持物理运行。暂停可布置和解除固定，恢复后可随重力下落。视口和摄影读取同一原网格与编辑姿态。经核验的Donut P r866可在固定中心时使用单个局部试验膜。[Heart Normal #2来源、回执与复跑](Heart-Normal-2-Static-USDZ.md)

### 摄影VRM·2026-11-26

- 人物锚点候选在隔离的 `9340910` 后续分支实现。选中人物后右键点受同一弹簧骨刚性控制的表面，在「人物设置」移动或停用锚点。真实 Alicia Solid 裙摆辅助骨及 Twist 发束离屏核对了三角面整体平移、启停、撤回与重做、人物独立暂停、改摆位后应用姿势和版本19项目回读。距目标最大误差分别为约0.084与0.169微米。受表情形变的表面不提供锚点入口。

- 混合权重锚点候选通过工作区实际射线选中 Twist 原发束的第331号三角面，涉及两根源骨。混合权重来自同一条弹簧骨支链时，先解算原骨链，再平移该支链，使三角面的实际蒙皮取点到达目标。真实双人物对照中，所有弹簧检查点一致，脸、身体及同一发网格的12,532个顶点逐值不变，固定点误差约0.015微米。跨支链、表情形变和有重叠启用锚点的位置不作为硬约束。平移发生在原弹簧碰撞求解之后。
- 人物锚点穿入候选用作者分组的球／胶囊检查实际固定三角面。拖入时原目标和姿势保留，人物高亮并提示，可继续移动或停用锚点；场景继续时只有该人物的弹簧骨暂缓。原件 Twist 的发束进入头部球及上胸胶囊，Alicia 裙摆进入旧格式球。两人轮流独立暂缓，撤回、相切、释放和版本19项目重新打开均通过。验收范围为被选中的锚点三角面及所属弹簧链的作者碰撞组。
- VRM局部施力候选提供每人物一处持续施力。右键选取或移动实际发束／配饰施力点，「人物设置」编辑人物坐标方向及以m/s²计的力度。Twist原发束实际射线点选后最大位移约33.7毫米，Alicia检查点、Twist面部和衣物逐值一致。换处、反向、撤回、局部暂停、锚点穿入及版本20项目重开的首步均通过。独立姿势只带可选的发束状态及锚点，施力设置由项目持有。
- VRM局部施力的选点、方向和力度先预览为草稿，点「应用施力」一次提交；停用保留参数，移除可撤回。原生视口使用已呈现的蒙皮网格和可见对象做深度选取，箭头跟随选中人物的实际表面。Twist、Alicia与前方方块同场，无窗口核对了隐藏人物、遮挡、换选对象、方向箭头、整组撤回与停用状态按V20回读。
- 人物弹簧骨单独暂停后，可在视口右键选取实际发束／配饰，从「暂停摆姿」拖动偏转及俯仰。真实 Twist 与 Alicia 同场，Twist 发束姿势改变约30.2毫米，骨长变化约0.05微米，已启用锚点仍固定，Alicia继续推进。一次拖动可撤回，含发束状态的姿势及原版本项目均恢复同一网格，重开后续步一致。
- 暂停人物弹簧骨并右键选中发束后，可直接拖动视口中的青色末端控点，仍可用「暂停摆姿」滑条。Twist 与 Alicia 同场的 RealityKit 隐藏窗口通过原生鼠标事件，核对了偏心抓取无跳动、遮挡与隐藏人物不可抓取、拖动约6.42毫米、骨长变化约0.026微米、锚点误差约0.12微米。Escape 恢复 Twist 而 Alicia 保留已推进的物理步。松手只记一次操作。撤回、重做、版本19项目重开和重新应用 `.bbpose` 均恢复相应末端，恢复计算后的首步与重开副本一致。复跑入口为 `--offscreen-vrm-tail-drag-check <双人物项目> <输出目录>`（2026-12-03 已随钉定指纹的探针退役，`77130dd`，现无此命令）。
- 人物功能已在 `b6806c7` 的独立文稿候选接入，沿用 Quick Look 和项目容器。真实 Twist 和 Alicia 的 V20 普通与 gzip 项目读回相同的场景、外部书签和指纹、人物锚点、局部暂停及施力。离屏检查还读取了旧 V17 项目，分别应用已有 v1 手调姿势和 v2 Alicia 姿势，并在两份 V20 项目中核对了在选中 Alicia 时仍按来源应用 Twist 姿势、一次撤回和重做。复跑入口为 `--offscreen-vrm-project-container-check <双人摆姿项目> <旧项目> <v1姿势> <v2姿势> <空输出目录>`（2026-12-03 已退役，`77130dd`，现无此命令）。这次验证使用容器与路由源码和已有角色对象，合并后的整包签名和 Finder 验证待做。
- 拖入的 v2 姿势找不到同源人物时，工作区要求明确选择；有兼容人物时可只应用骨骼和表情。若项目保留了缺失的同源 VRM，提示给出原件名。用真实 Twist/Alicia gzip 项目离屏验证了空场景、保留缺失人物、手动选择后仅应用骨骼和表情、拒绝错原件及同指纹重关联。随后重新应用完整姿势，只停住 Twist 的弹簧骨，Alicia 和自由气球继续推进。
- 多人物候选基于 `e2886f55`。再次导入保留场景中已经布置的人物。Alicia Solid（UniVRM 0.51导出）与官方Twist 1.0同场离屏实测，分别点选、摆姿、移除与撤回成功，两种摄影在项目重开后逐像素一致。同一Twist重复导入具有独立的场景ID和相同的模型指纹。存档逐件引用原件，旧单人物档可打开。[同场复跑](../Experiments/VRMProbe/README.md#3d工作区构图)

- 静止VRM的弹簧继续推进时，隔离分支复用相同姿态。固定机位的7次摄影取样从7帧降为1帧，96×64画面的SDR、HDR和可见深度逐字节一致。[离屏对照](../Experiments/FixedCameraDepth/Live-Editing.md#物理继续时的静止画面)
- 基于`316f6ff`的隔离分支已接入VRM摆姿实时反馈。拖动镜头或灯光滑条时，模拟产生的摄影预览合并到松手后的最新姿态。[连续编辑的单项检查](../Experiments/FixedCameraDepth/Live-Editing.md)
- 「摄影」可导入本地VRM。固定机位预览可修改人物位置、朝向、局部骨骼旋转和表情强度。原生Swift读取模型并在CPU上更新实际三角面，与Heart P3共用机位和逐像素深度。0.x和1.0的同几何自制样本均已在签名应用中验证表情、手动姿势、暂停时布置及人物与气球双向遮挡。[版本、样本和复跑入口](../Experiments/VRMProbe/README.md)
- 写实静帧复用预览的VRM姿态三角面。锁屏时，同一签名应用通过VRM摄影和Round P透射两个无窗口入口。写实静帧对照中，仅旋转VRM 0.x夹具的左上臂后，144个像素的中心光线从命中同场方块改为先命中人物，输出颜色随之改变。[姿态遮挡复跑](../Experiments/VRMProbe/README.md#写实静帧遮挡)
- 「人物设置」可令VRM视线对准场景坐标。0.x和1.0的眼骨及表情视线均通过头部和投影检查。合流后的签名应用通过现有无窗口摄影检查，姿势与表情回归图逐字节一致。[视线与复跑](../Experiments/VRMProbe/README.md#人物视线)
- VRM 1.0发束接入摄影和全局暂停。程序按文件指定分组选择球形和胶囊碰撞器，把发束结果交给原蒙皮和两种摄影模式。签名应用用同几何夹具无窗口核对了球面和胶囊轴段接触，未绑定发束的网格逐点一致。暂停并转动头部时保留发束和碰撞器的相对位置，零时间恢复也保持同一帧。[碰撞、暂停与签名应用复跑](../Experiments/VRMProbe/SpringBone.md)
- BX-07的0.x发束和配饰已接入旧格式骨链及分组球形碰撞器。Alicia Solid原件通过命令行碰撞、签名应用的工作区导入、摆姿撤回和弹簧步进。签名应用离屏摄影中，暂停帧相对空棚有10,893个角色像素，第12步改变1,471个像素，两张SDR PNG已回读核对。[原件与签名应用回执](../Experiments/VRMProbe/SpringBone.md#alicia-solid签名应用)
- VRM人物可从「添加对象」直接进入3D工作区，与气球共用层级、变换手柄和机位。签名应用无窗口读取官方Twist的36,470个实际RealityKit三角面，逐顶点比对摄影快照并用实际射线选中两种对象。手动姿势、视线、表情和发束复用同一网格资源，暂停仍可布置。[工作区验收与复跑](../Experiments/VRMProbe/README.md#3d工作区构图)
- Twist的13组原件底色纹理已用于工作区和两种摄影模式。摄影读MToon基础明暗参数，工作区用RealityKit基础PBR。签名应用无窗口核对真实角色和气球同框，并用一个内嵌纹理夹具核对三种透明模式及摄影顶点色。[真实角色材质与离屏复跑](../Experiments/VRMProbe/README.md#真实角色基础材质)
- 「人物设置」可保存和应用独立姿势文件，记录骨骼局部旋转和手调表情。官方Twist的独立签名验收中，应用姿势后24,951个顶点及摄影PNG回到同摆位对照，暂停期间发束步数为0。[姿势文件与复跑](../Experiments/VRMProbe/README.md#保存和应用人物姿势)
- 本机姿势列表支持保存、复制、改名和应用。摄影可让人物看向实际使用的镜头。签名版用Twist和VRMA复验，应用姿势与切换视线跟随各记录一步，撤回和重做保留动作时点；固定照片的视线跟随随项目重开。[姿势列表](../Experiments/VRMProbe/PoseLibrary.md) · [摄影镜头视线](../Experiments/VRMProbe/README.md#人物视线)
- 「人物设置」可导入VRMA并选取摄影时点。终版签名应用用Twist原件复跑，3.87秒和13.33秒的静帧有14,543个差异像素，手调改变357像素，暂停保持与清除恢复均逐像素一致。[VRMA复跑](../Experiments/VRMProbe/README.md)

### 本机验收回执

- 构建环境为Apple M5、macOS 26.5.2、Xcode 26.6和Swift 6.3.3。默认打包命令通过，产物为arm64可执行文件，`Info.plist`及严格签名验证通过。将应用复制到独立临时目录后，其自检和视口验收再次通过。复跑命令见[README](../README.md)。
- `--self-check`覆盖默认运行和固定、暂停期间布置、继续后下落、重新固定、地面／球体／旋转方块接触，以及随包资源读取。
- `--offscreen-check`使用产品的RealityKit视口和AppKit指针处理方法，在隐藏窗口验证Heart P3的UUID点选、按住期间连续拖动、三个轴的移动、三个旋转环依次转过210°、遮挡时的点击归属、窗口失焦释放和背景环绕。生成1748×1280视口截图，SHA-256为`b9ceb388fe65e40e18a10c895b4fec0508a35f3b7ace67206ae992268709c5e1`。
- 冻结交接清单共13个文件，清单SHA-256为`6cfe2b58f2d6f09f0e945b6e9b701fb0b126aa1b490cbe2e9b2fece5e4c34ecd`。导入逐项校验，随后在本仓库修正了指针交互并加入可复跑的隐藏窗口入口。构建物和截图保留在系统临时目录。

## 后续工作

（2026-12-07 清理：现行状态以文件开头「版本内有边界」「待核对」与 [待决事项](Pending-Decisions.md) 为准。第 1、2 项即待决第 16、22 项里的 BX-48、BX-51；第 5 项见开头 BX-05、BX-07 两条。第 3、4 项别处没有跟踪，保留在这里。）

- 完整SwiftUI窗口、悬浮按钮条与悬浮面板（BX-48）的现场操作和视觉验收。
- BX-51 Option＋左键按住充放气的上屏核对：真实鼠标与触控板按住、按放 Shift 换向、按住时切走窗口（见当前接续 BX-51 条）。
- 膜碰撞后续核对形变量的子步敏感性，以及切触、共面和多次接触下的响应。形态与材质标定、自由气球的膜反力和中心运动耦合待验证。[独立几何对照](../Experiments/FiniteTriangleContact/README.md#单步内共边进入和离开)
- 固定机位后续用有实测距离的照片核对深度尺度与镜头几何。[固定机位试验与复跑入口](../Experiments/FixedCameraDepth/README.md)
- 摄影后续核对实拍照片下的估光效果、写实材质和复杂3D场景。VRM后续以作者原件扩展0.x及1.0发束验收。扩展碰撞器、MToon边缘光与1.0 MatCap已接入，前者只用自制夹具核对，待作者原件。材质尚缺法线贴图、明暗偏移贴图、UV动画和间接光均衡（法线贴图 2026-12-06 起已在写实摄影里用，见当前接续「VRM 法线贴图」一条）。[VRM离屏验收与公开样本](../Experiments/VRMProbe/README.md)
