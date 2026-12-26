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
