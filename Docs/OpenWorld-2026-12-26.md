# 三族OPEN物理重构

## 12月26日17:27

继续[原会话交接](Continuation-2026-12-26.md)。用户要求以原始需求为准，禁止给自己或其他agent擅加限制。优先处理实际使用中能看到的形变、穿越、跳变、响应速度和恢复问题。工程上选择让乳胶、气量和道具在一个常驻三维世界里连续推进，应用从同一帧更新墙面和道具。参考[BalloonSpace读取记录](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/inputs/bs-reference.md)所列build177，按3D气室和三角面处理接触。

本机资料根目录为`/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox`。本轮计算记录在其下`2026-12-26/world/bench/`。三族原包来自`originals/`，导出器和版本见上次[交接说明](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/NATIVE-HANDOFF-1721.md)。

- 17:25离屏导出完成，`export/candidates/worldexport01/inputs2/`下的`result.json`退出码为0，`log.txt`记录资产指纹。Round、Donut、Treble的物理中面分别为6145、4159、4183个顶点，12224、8288、8351个三角面。首次`inputs`因资源监控无法调用ps，在导出前退出。
- 核心与独立驱动在`/tmp/bbx26/world`，应用候选在`/tmp/bbx26/integrated`。正式可用版本仍见[本机发行与人工验收](Manual-Acceptance.md)。

## 12月26日17:35

独立运行由`bench/bench.py`冻结Swift源码后以优化配置编译。以下路径相对`2026-12-26/world/bench/trials/`。每批`src`记录该次使用的源码，分情景子目录内的`history.jsonl`逐帧记录，`positions`按气量间隔和异常帧另存几何。所列时间为本机离屏求解耗时。

- `wave01/round1`的腔内自由方块刚开始下落，卷口相邻节点就发生10.50米位移。卷边采样间距小于壁厚，局部把同一层相邻网格当成需要分开的两层，接近固定端的微小可动权重放大了校正。
- `wave02/first`改了相邻面接触和固定端校正后，Round首帧最大位移降到3.65毫米。三族初态各6帧均未检出方块或挡板穿过中面。`wave02/core/round`继续放气后，第159帧最大位移96.74毫米。极点附近少数小三角被拉长后承担了大部分气体位移，伴随局部翻面和穿越。
- `wave03/inside/round`按当前面积分配腔内空气惯性。第158-160帧最大位移降至0.71毫米以内，局部翻面仍需处理。共439帧，首帧后438帧放气，降到1.23升时用完本次试跑时间。方块与中面相交4帧，放气求解中位耗时70.4毫秒，低气量阶段性能和压力仍有问题。
- 工程调整包括三族按原始四态对应点及气压连续求自然外形、Round最大态卷口重合环重新分配、Treble排空态按松弛态前后层顺序和排空气量展开。参考几何静态抽样用于筛掉输入自交，运动中的防穿另看实际帧。Round后续试验将另用较均匀的计算网格，保留显示细节。

## 12月26日17:41

用户要求实际体验中不能出现阻断操作的「暂停」「拒绝」。本轮按以下方式落实BX-23、BX-25和BX-55的最新补充。

- 保留用户主动暂停、暂停摆位时的穿入高亮、存档按原有方式暂停打开。暂停中不擅自调整摆位。
- 取消因穿入而阻止继续、自动停下整场模拟的旧处理。继续时由接触求解逐步解除重叠；冲突涉及固定物体时仍允许移动和其他物体继续计算。操作历史按用户的运行或暂停状态恢复。后续核对按钮、快捷键、拖动、重开和运行中编辑。
- 首个应用候选`acceptance/candidates/integrated02/scene`已使用三族原件分别做12帧顶板充气、暂停、退出物理、撤回重做、保存重开、反向放气及解除固定。三族重开均为版本24，物理帧相同，显示网格位置最大差0。该实测早于本次取消阻断改动。

## 12月26日17:46

三族自然外形继续用原版四态。Round把母线和圆周上的材料节点按弧长与周长重排，实际求解1401点、2784面，显示再展开到原网格。Donut、Treble保留4159和4183点。参考几何见`world/reduced/check.log`，静态、动态及最终产品显示分别核对。

- `reduced01/free`无道具，正常到排空、回充至最大、再回排空，Round、Donut、Treble各完成2994、1777、1915帧。Treble排空后仍有微抖和耗时偏高。
- `reduced02/inside/round`使用边长约97毫米的腔内自由方块，1288帧中未检出方块穿过物理中面。按实际接触间隙分配气体作用并消除重复的速度修正后，排空静置末帧净腔由0.210升降至0.0458升，对应实际气量0.0453升，单帧最大位移从23.91毫米降至0.26毫米。放气、回充的单帧中位求解耗时分别3.98和4.07毫秒。回充后仍有局部振动。物理帧示意见[Round侧视](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/bench/trials/reduced02/inside/views/round-xy-00.png)。
- `reduced01/plate`中Donut在宽板下充到最大时出现明显堆叠，持压单帧求解中位237.48毫秒。改为沿受压方向缩短、横向扩展的整体保体积变形后，`reducedBroad01/plate`同段降至2.77毫秒，环孔保持可见。Donut撤板首帧回弹194毫米，需改进。Treble受压时从有限板右侧绕出。侧视见[Donut](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/bench/trials/reducedBroad01/plate/views/donut-xy-00.png)和[Treble](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/bench/trials/reducedBroad01/plate/views/treble-xy-00.png)。

## 12月26日17:59

`integratedReducedBroad03`的应用接线、三族资源、动力学和渲染已同步到项目，独立导出器、试跑和诊断命令留在项目外。应用证据在`2026-12-26/world/acceptance/candidates/integratedReducedBroad03/`。其中`group/log.txt`覆盖三族同场充气，两个固定方块重叠、移除其中一个时三只气球仍在推进。逐族检查覆盖挡板接触、快速反向、退出物理、撤回重做、缩放、摄影取样和解除固定，另有以下结果。

- 三族暂停后把固定板下移17毫米穿入膜面，保持用户指定板位继续24帧，逐帧气量增加，全程未自动暂停。场景和预览资源自检见`basic/log.txt`。
- 版本24重开后三族已发布状态相同，显示位置最大差0。撤板回弹期间另存并重开，续算第一帧与连续运行的最大位置差低于1e-12米。实际四次刷新对气量的作用一致，松手不补算过期请求。
- `reducedBroad03/cycle`、`reducedBroad04/cycles`分别用于无道具和有挡板充放气侧视比较。三族均按每秒2升、每秒60步，从正常降至排空，再到最大、回排空、静置。各轮Round 2994帧、Donut 1777帧、Treble 1915帧。前一批同时包含有板和无板共13372帧，后一批复验有板6686帧。两批均未检出板与物理中面相交。根据当前转姿和实际厚度判别恢复后可复用的自由形态，Donut有板回排空的最慢一帧由564毫秒降至约14毫秒。Treble有板末尾静置单帧中位约3毫秒。
- `reducedBroad02/release`改为让整体压缩按乳胶与同动空气的惯性回弹，Donut撤板最大单帧位移由194.25毫米降到27.16毫米。`reducedBroad04/loads`的Donut、Treble分别在约0.02牛持续力下运行2100帧，再卸载360帧，均能弯倒和回弹。求解时间仅包含离屏物理。

## 12月26日18:05

提交`588971f6051ca34d3c3a8ebe9fb3c4c897a1596c`已重新从Git导出并构建离屏应用。运行[实测日志](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGit588971f6051ca34d3c3a8ebe9fb3c4c897a1596c/check/log.txt)中三族同场、20帧充气、24帧重叠恢复、暂停、换向、历史、缩放、释放、摄影采样、回弹途中存档与续算均通过。Round直径50毫米的球形道具同一次按住共66次位置更新，产生66份不同的物理帧，离屏耗时0.463秒，最深显示顶点进入道具0.220毫米。正在检查显示插值。

- 三族完整充放气已抽看6组各15帧物理中面侧视，比较排空、各气量段、最大和回放气。图在`bench/trials/reducedBroad03/side`（无道具）及`reducedBroad04/side`（宽板）。Donut孔洞保持可见。Treble顶板充气时上部从板的有限边界绕出，局部仍有快速回弹。`reducedBroad05/edge`第720-805帧追踪显示不同顶点先后离开板棱，峰值20.08毫米，集中在单个顶点从板底向上脱离。额外差速阻尼和沿板展开两种试验未降低峰值，未采用。
- 工具、候选依据和复算方法见[588971f接续说明](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/handoff-588971f/README.md)。`9d77f35`的本机签名版继续保留。两个实验版本的版本24存档仅用于各自布局的离屏恢复，正式产品选用1401点Round。

## 12月26日18:11

产品源`fe0e849bbb677d0a55ae05b04412c1ad9a6ecc11`修正球体、方块附近的显示插值。细分面按局部几何和半壁厚避开道具，保留物理中面自身尚在解除的重叠。局部接触几何随已发布帧存档并参与恢复。只改显示面重建，物理中面的运动仍由上述三维世界求解。

- [最终离屏实测](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGit588971f6051ca34d3c3a8ebe9fb3c4c897a1596c_surface01/check/log.txt)用相同66次输入交付66份不同的Round物理帧，总耗时0.480秒。与直径50毫米球形道具相比，最大显示顶点穿入从0.220毫米降到0.0000094毫米以内。该数值按显示顶点衡量。板与Round重叠继续24帧后，板底和显示面最高点都是0.48165387米。
- 三族在同一次复测中通过20帧充气、暂停和快速换向、退出和重新参与、撤回重做、重开、摄影帧、回弹续算、缩放、移除板和时钟合并检查。重开显示面位置差0。三族同场时，两个固定方块完全重叠，运行到第12步移除其中一个，25步结束时三族各增加约0.417升。无自动暂停。
- [源核对结果](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/handoff-fe0e849/equivalence.json)逐项核对离屏版225个输入，和产品源的差异只有离屏命令分发及独立的WorldSceneCheck。离屏结果不含真实屏幕呈现帧率。操作入口见[人工验收](Manual-Acceptance.md)。

## 12月26日18:15本机发行及停工

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-181109.4ntPrs/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-181109.4ntPrs/BalloonBox-0.1.0-macOS-arm64-20261226-181109.4ntPrs.zip>)、[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-181109.4ntPrs/build-receipt.txt>)。产品提交`fe0e849bbb677d0a55ae05b04412c1ad9a6ecc11`。发行包SHA-256为`881bb4e23549115feb622435b3dee3b58aa2cb2eb9aa76a12bb1618e703cfbf6`。本机临时签名。独立发行构建、应用和Quick Look扩展严格验签、ZIP严格回读、持久目录副本逐文件比对及再次验签均通过。正式App未启动，运行测试使用离屏诊断版。

构建进程组最后一次采样为空，RSS为0，`native.lock`可独占获取。已完成本轮停工。两个对照版本和原始交接包均保留。后续从[开发进展](Progress.md)和[人工验收](Manual-Acceptance.md)进入。

## 12月26日18:17恢复后的板边复查

以`fe0e849`为基线，保持原签名版。新对照按三族中实际遇到的有限挡板接触来判断。独立计算取每帧物理中面位移，应用检查直接取视口和摄影使用的细分显示网格，分别比较。试验工具在`/tmp/bbx26/world/follow`。实测仍按前文的持久目录留档。

- `incidentB/edge`逐子步跟踪第2423号物理节点。节点还贴在板底时，材料给出的目标已高过板底约31毫米。板边反力每次把它推回，脱开时它在一帧内向上移动约20毫米。单改扫掠分离判断、接触冲量分配和空气惯量均未改善整段表现。
- `directA`直接保留绕卷口计算的受压姿态，解决了Treble板边跳动，但使正面受压的Round和Donut出现新的突跳。按当前压入量或接触力臂调整时，初始轻微倾斜可能被放大。均未合入。
- `offsetA`按同一气量下自由膜的质量分布，计算质心偏离卷口轴对转动惯量的贡献，用于受压姿态和自由拟合间的连续分配。此比例随形态变化，旋转或平移整个气球不改变比例。对照覆盖Treble绕边、Donut正压及撤板、Round整段顶板充放气。精简计算后的候选为`balanced`。

## 12月26日18:34有限挡板修正与复查

提交`f43bd17dd7af75a773e8325079aa53f0da6bef09`改动`Dynamics/Material.swift`。在固定卷口或握住气球时，根据自由形态的质心偏移对绕卷口轴转动惯量的贡献，决定保留多少受压姿态。没有改变气量、步长或道具位置，也没有按气球名称分支。三族使用相同算法。

[前后轮廓与逐帧位移](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/treble-review/Treble对比.html)使用应用实际发布的显示网格。固定板宽700毫米、厚20毫米，初始下表面比正常气量时的顶端高2毫米。每秒2升、60步，先放到排空再充到最大。对[原版](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGitfe0e849bbb677d0a55ae05b04412c1ad9a6ecc11_edgeBase/real/log.txt)和[新版](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGitfe0e849bbb677d0a55ae05b04412c1ad9a6ecc11_balanced/real/log.txt)逐帧比较同一版本中相邻两帧的同编号顶点。两次离屏应用的唯一源码差异是材料文件。表中取各段所有显示顶点的单帧最大位移。

| 充气阶段 | 帧数 | 原版 | 新版 |
| --- | ---: | ---: | ---: |
| Treble绕板重点段，15至18升 | 90 | 15.40毫米 | 1.05毫米 |
| 1升至最大，含上述重点段 | 732 | 15.40毫米 | 2.41毫米 |
| 排空至1升，初始小气量段 | 29 | 10.79毫米 | 10.79毫米 |

- `bench/trials/balanced/edge`中Round、Donut、Treble顶板充放气各2994、1777、1915帧，未检出物理中面穿板。Treble另做1088帧持压与撤板检查，撤板段单帧最大位移1.32毫米。`balanced120/edge`将挡板左移35毫米并改为每秒120步，3708帧无中面穿板，1升以上充气单帧最大位移1.21毫米。
- [应用交互回归](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGitfe0e849bbb677d0a55ae05b04412c1ad9a6ecc11_balanced/group/log.txt)覆盖三族同场、重叠直接继续、暂停换向、退出重入、撤回重做、摄影、缩放、删除压具、回弹存档续算与刷新计时。Round同一次按住66次输入均更新，最深显示顶点进入球形道具小于0.00001毫米。
- [签名回执](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-183008.ZTtlO0/build-receipt.txt)和[源文件核对](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/treble-review/equivalence.json)对应产品版及诊断版。ZIP摘要为`05b352e0b7a4a0a9dc0859fd0f7ce0ef275af19d58da8fd8bea3af37a2814cc3`。应用和Quick Look严格验签、ZIP解包回读及持久目录复核通过。诊断版另含命令分发和独立检查文件。

## 12月26日18:38窗口实测与收尾

旧诊断统计旧版凹陷记录，新物理的网格直接发布到视口。诊断版已改为观察视口实际接收的网格版本。使用产品源`f43bd17`、独立诊断程序、Round v11原包及隔离的工作区和缓存运行[可见窗口检查](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGitf43bd17dd7af75a773e8325079aa53f0da6bef09_passive/passive/frames/onscreen-frame-rate.md)。内建60Hz显示器，视口1800×1184像素，充放气速率每秒5升，各段采样5秒。下表分开记录渲染回调和视口内容更新。渲染回调没有逐张验证显示器最终呈现。

| 场景 | 渲染帧/秒 | 视口网格更新/秒 | 运行中自动暂停 |
| --- | ---: | ---: | --- |
| 充气 | 59.7 | 59.6 | 无 |
| 放气 | 60.2 | 59.3 | 无 |
| 旁放自由方块充气 | 59.1 | 59.8 | 无 |
| 顶着固定方块充气 | 60.1 | 30.6 | 无 |

- 固定方块段从15.828升增至40.037升，153次视口网格更新，147次观察到气量改变。每秒更新次数由首末次更新间隔计算。四段气量跟随抽样的中位差均为0次刷新。
- 临时测量窗口去掉显式激活调用并开启鼠标穿透，运行记录中`appActive`与`windowKey`仍为真，四段忽略的输入事件计数均为0。后续安排此类测试应按会占用前台处理。测量窗口已关闭。未启动正式发行App。
- 新版产品使用上节的签名版。后续仓库调整只涉及诊断逻辑和文档。构建与运行任务均已退出，资源监控最后采样进程为空，共享计算锁已释放。

## 12月27日01:09多球同时充放气时改速、停止和换向

[修复前](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGite62d102ba696d476555335201e879bcfa16d6db6_clock41/dual/log.txt>)、[修复后](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGite62d102ba696d476555335201e879bcfa16d6db6_restart42/>)及[气量对比](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/clock41/气量对比.csv>)。以每次1/120秒的显示更新，在同一轮物理计算结束前连续操作。旧版改一只气球的速率会清空所有气球等待计算的时间，并丢弃已提交的物理步。

|操作|Round原版到新版，毫升|Donut原版到新版，毫升|
|---|---:|---:|
|Round未在充气，只改其速率|0到0|0到-66.67|
|Round连续两次变速|8.33到83.33|-16.67到-66.67|
|Round停止|0到0|0到-66.67|
|Round换向，旧指令尚未显示|0到0|0到-16.67|

连续变速一行中，Round四次更新的速率分别为每秒2、2、5、1升，Donut每秒放出2升。停止与换向的旧版采集曾把两球都停止记作预期。对照表按只改变被操作气球重新计算这两行的期望，实测值原样保留。

- `58d947d`继续使用同一套物理计算，按各自的速率和经过时间累计气量。停止或换向只取消该物体旧方向的进度。若旧结果会冲过目标，按最后已显示的共同状态重新计算其他仍然有效的充放气量。一次只能有一个物理步在执行，保留原有的显示时钟合并范围。
- Round和Donut、Treble和Round各12组。检查改速、停止、反向、再次按下、目标缩短、隐藏与恢复。24组实测与分段期望值一致，绝对误差小于0.0001毫升。三族同场、两个固定方块重叠，运行中移除一个后继续推进。分别增加0.417升，保持运行。
- Donut隐藏前、隐藏后和回读时气量均为9.15672升。重新显示后到9.19006升。到达两个不同气量目标后，各保留一份最新恢复记录，状态回读相同。手动暂停后隐藏再显示仍保持用户选择。[产品源核对](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/clock41/source.txt>)。

## 12月27日01:31单球保持与项目重开

- 原有7份诊断样例在[另一份构建](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGit58d947db23bf97d6a54c9ba14ae1bea90a05fb09_models47/sample/log.txt>)中打开时，macOS解析模型书签返回259，项目中18个对象均缺件。用独立取得的本机原件[核对指纹](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGit58d947db23bf97d6a54c9ba14ae1bea90a05fb09_pack48/sample/log.txt>)，按项目支持的普通本机文件引用生成[新版副本](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/>)。保留原档、材质、模型指纹、内嵌照片和已有预览。模型仍需原件可读。项目加载时继续核对授权和内容指纹。
- [独立构建重开日志](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGit58d947db23bf97d6a54c9ba14ae1bea90a05fb09_check49/sample/log.txt>)与[样例清单](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/SHA256.txt>)。从交付目录加载7份，18个对象ID、顺序及充放气参数与项目相同，4份内嵌背景可读。3个环形道具场景和三球同场均可继续物理。
- [检查器离屏截图](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGit58d947db23bf97d6a54c9ba14ae1bea90a05fb09_check49/sample/output/>)。230、264和340点宽度下显示目标气量与单球保持。物理计算中点「保持当前气量」，Round当前气量和目标同时为15.927824升，Donut继续放气33.333336毫升。撤回恢复目标40.03714升，重做回到15.927824升，场景全程运行。重开Treble自由环，等压折算气量3.194421升，实际气体体积3.104449升，环占用0.118977升，相对气压2.936568千帕。

## 12月27日01:45实时施力与多球充放气

三球同场，用[同一份离屏操作](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/force54/Probe.swiftpart>)轮流选中Round、Donut、Treble。每次连续提交4个1/120秒间隔，在完成第一步前添加0.02牛顿的力、改为0.04牛顿、清除、施力并保持气量、清除并设新目标。前3次按每只气球的原速率和方向核对4个间隔，后2次选中球保持已显示的气量，其他球继续计时。各操作通过项目历史的局部施力入口提交。

- [原版](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGitf28520b6fbd97d8f43590ad9c805edb9b362e6c9_press53/sample/log.txt>)在力变化后丢弃正在计算的整步，15组皆有气量偏差。每秒2升的少充约16.67毫升，每秒1升的少放约8.33毫升。
- [修复版](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGitf28520b6fbd97d8f43590ad9c805edb9b362e6c9_flow54/sample/log.txt>)沿用多球换向时已实现的共同重算逻辑。对旧施力姿态作废的这一步，保留每个仍有效的充放气指令已经经过的时间。[15组45个气量差值](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/force54/三球施力气量误差.csv>)绝对值最大0.00000187毫升，场景全程运行，力参数与编辑结果一致。

## 12月27日02:09环孔、气腔与保持气量

产品源`a26f4bc`，Donut原包及环形USDZ道具。[逐帧记录](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/occupancy/气量及占积.csv>)共295行。[离屏检查代码及取数脚本](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/occupancy/>)。每步等待物理结果发布，在同一帧核对目标、气量、气体体积、腔内占用、表压和物体所在一侧。保留三角网格和位置，单独把占用置零重算腔体容积，核对两体积之差。表压按101325帕乘以（气量除以气体体积减1）复算。

[静止对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGita26f4bc8460ac8420685a8a00d1e210a5e3f60e7_hole68/sample/log.txt>)。各自建立场景后直接摆位，不让道具穿过膜。每秒充入1升，第4帧保持，以下均取这一帧。体积与气量以毫升计，表压以帕计。

|道具位置|气量|气腔容积|气体体积|道具占用|表压|
|---|---:|---:|---:|---:|---:|
|小环在环孔中央|8956.72247|8623.89374|8623.89374|0|3910.516|
|同尺寸小环在腔内|8956.72247|8624.67337|8623.89363|0.77975|3910.517|
|原测试尺寸的环在腔内|8956.72247|8650.18481|8623.88993|26.29488|3910.562|

正视时以环孔内道具中心为原点，投影全部内外壁三角面。第4帧及第18帧最近投影距离均为22.262毫米，道具包围盒半对角线13毫米，仍留9.26毫米以上间隙。气腔内两件道具的扣减量分别与其闭合网格体积一致。气球会随道具调整外形，扣减比较取同一帧同一份几何。

- [自由环充气后保持](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGita26f4bc8460ac8420685a8a00d1e210a5e3f60e7_hold69/sample/log.txt>)。从本机验收项目重开，充气第4帧至第75帧保持3452.86262毫升。
- [自由环放气后保持](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGita26f4bc8460ac8420685a8a00d1e210a5e3f60e7_low70/sample/log.txt>)。正常态按每秒5升放气，第106帧点击「保持当前气量」。之后60帧与点击时气量均为56.72201毫升。第106帧气体体积56.27829毫升、表压798.89帕，第166帧55.94960毫升、1398.84帕。含点击帧的1秒内表压范围780.89至1556.91帕，占用始终26.29488毫升。
- 以上各场景均未发生自动暂停、道具穿膜或换侧。固定的是气量，压力与气体体积仍随形变而变。

## 12月27日02:18局部施力与撤力

`8f4580f`为每个正在施力的气球按网格索引建立顶点与面的对应表。计算从选中的膜片出发，只沿相连且与施力区域有交集的面扩展。每帧按现有形变重新裁切并积分，包含面积、朝向和载荷。面索引或网格规模变化时重建，重建物理世界时一并清空。三族使用相同计算。

[原版采集](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGita26f4bc8460ac8420685a8a00d1e210a5e3f60e7_load71/>)、[新版采集](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGita26f4bc8460ac8420685a8a00d1e210a5e3f60e7_brush72/>)和[比较脚本与逐帧数据](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/forceTopology/>)。三种气球各124帧。每只前4帧无加载，接下来圆形区域施加0.02牛顿40帧，旋转矩形区域施加220帕40帧，其中后20帧同时充气，最后撤力40帧。下表为三球240个施力帧合计耗时，单位为毫秒。包括首次建立对应表。整步从工作区提交物理计算起，至发布该帧止，含诊断采集，不含屏幕绘制。

|顺序|旧版受力分配|新版受力分配|旧版整步|新版整步|
|---|---:|---:|---:|---:|
|先旧后新|389.40|65.36|3835.58|3477.21|
|先新后旧|365.43|66.23|3801.51|3485.62|

两轮分别比较施力面积、参与顶点数和传入求解器的全部节点权重，均相同。首轮施力点位移与气量相同，最大体积差4.17e-17立方米，表压差4.37e-10帕。第二轮仅在诊断进程设置Swift确定性哈希，固定字典遍历顺序，372帧的节点位置及速度指纹、位移、体积、气量、压力均相同。

[固定卷口撤力过程](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/forceTopology/固定卷口撤力.csv>)与[离屏日志](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/acceptance/candidates/integratedGita26f4bc8460ac8420685a8a00d1e210a5e3f60e7_restore73/sample/log.txt>)。另取正常气量，先运行30帧，在正面沿初始向内方向持续施加0.02牛顿1秒，再撤力5秒。按物理节点质量拟合相对起始位置的平移和旋转，以变换后的施力点沿起始法线的位移计局部形变。下表中位移单位为毫米，转角单位为度。撤力后局部形变先恢复，球身还在回摆。

|气球|施力1秒后向内位移|撤力1秒后向内位移|施力1秒后转角|撤力5秒后转角|
|---|---:|---:|---:|---:|
|Round|0.14425|0.00094|41.93|10.12|
|Donut|0.09649|0.00049|47.25|1.81|
|Treble|0.17180|-0.00002|41.36|7.76|
