# 气球物理交接指南

基点：`claude/audit-and-dev` 的 `a1a1079`（2026-12-06 22:2x）。本指南只整理代码与 [开发进展](Progress.md)、[现行需求](BalloonBox-Requirements.md)、[待决事项](Pending-Decisions.md)、[测试指引](Testing-Guide.md)、README 已有的内容，不新增结论。两者不一致时以 Progress「当前接续」一节的最新条目为准；Progress 开头「2026-12-06 里程碑版本」一节是 18:31 的快照，之后的变化只记在「当前接续」里（见第 8 节）。

标「进行中，以 Progress 最新条目为准」的三项，在 `a1a1079` 之后仍有 agent 在做：`insideContacts` 的边越墙求交、Round 深压 200 mm 时画出网格低于地面 0.2 mm、BX-50 腔内外判定的侧别延续。截至 `826457b`（22:40 前后）：
- 边越墙求交已合入（`332d67a`），见 3.2 节。
- 深压低于地面的改法（分支 `claude/floor-keep-wip`）2026-12-07 已核对并合入（`81d9973`），见 5 节末。
- BB-D66 的 1 µm 步长终止改为只在用了整对耦合分解时触发（`af744cc`），见 2.4 节。
- 侧别延续停在构建之前，存为分支 `claude/side-carry-wip`（`f534015`，没编译过），见 5 节④。

**未合入的分支（已推送到 origin，开工前先看）**：2026-12-06 晚收口时留下四个分支，都未经验证、未合入；其中 `claude/floor-keep-wip` 已于 2026-12-07 核对并合入。完整说明见 Progress「接续方式」。
- 物理相关的两个：
  - ~~`claude/floor-keep-wip`（深压画出壁不低于地面）~~：已合入（`81d9973`），见 5 节末。
  - `claude/side-carry-wip`（BX-50 侧别延续）：2026-12-07 核对未修好，不合入；同日原因另查到并修好（BB-D68），这条分支不再需要，见 ④。
- 应用相关的两个：`claude/present-bands-wip`、`claude/depth-calibration-wip`，2026-12-07 都已核对合入（`1e4defc`）。
- 合入方式：合到当前工作分支，构建，跑该项的最小核对。观感或手感要实测才知好坏的，用 `BBOX_*` 环境变量或设置项做开关合入，默认取证据支持的一边，并在待决事项里请用户验收；不要因为不确定就删掉。

开工前按 AGENTS.md 先读 README、Progress、现行需求；每条工作线先读对应的 BB-D 行与 Progress 条目。

## 1. 名词与验证层

- 充放气气球：Round v11、Donut D20 v5、Treble 的解开态（BX-42、BX-43）。四个端点 D（排空）、P（puffed）、Normal、MAX。
- 墙：凹陷求解所用的那层膜节点（Round 6145 个，Donut、Treble 约 4000 个代理节点，BB-D33、BB-D38）。画出网格由墙经插值或细分模板得到。
- 凹陷：墙相对未凹画出形的位移 `d`。
- 验证层（Progress 里程碑一节）：「离屏」= 诊断版隐藏窗口；「前台」= `--onscreen-*` 可见窗口；「实机」= 用户本人看过。没有前台或实机证据的不写成「已验收」。

## 2. 凹陷求解（`ShellDent.swift`、`RoundOpenDent.swift`、`OpenBalloon.swift`）

### 2.1 一次凹陷的路径

1. `SceneState.stepDentedInflation`：每帧为每只充放气气球收集压着它的道具（`dentKey`、`dentObstacles`），先取上一次请求的结果，再发下一次请求。
2. `OpenBalloon.requestDent(air:obstacles:floor:key:budget:)`：同一 key 不重发；新 key 到来时，正在算的求解经 `stop`（`superseded`）在下一步停下，走到的墙留作下次起点，结果丢弃（BB-D55）。求解在 `Task.detached` 里跑，不占主线程。
3. `OpenBalloon.solveDent` → `dentBase(air:pose:)` 取该气量的 `ShellDent.Base`（物理膜位置、画出位置、气体量）→ `ShellDent.solve(base:obstacles:floor:start:budget:driving:tolerance:leaning:stop:)` → `solveOnce` → `DentContext.run`（牛顿循环）。
4. 求不出或墙包着道具而求解跟不上时，改用披覆 `ShellDent.wrap`（经 `OpenBalloon.wrapped`，BB-D47）；松弛（P 以下）没有平衡可凹，`slackOutcome` 同样从上次显示的墙披覆。
5. 结果为 `OpenBalloon.DentOutcome`，场景下一帧经 `dentOutcome(for:)` 取到后发布：发布的气量一律取结果对应的气量（`DentOutcome.air`，BB-D61）；托着走的自由道具按结果搬动（`carry`、`placesInside`，BB-D39、BB-D52）；`OpenBalloon.show` 换上新墙。
6. 视口 `RoundOpenViewportMesh.update(_:air:easing:)`（三族共用）：凹陷换代时从当前显示的墙线性过渡到新墙，`easeTime = 0.2` s（BB-D63 ③）；不顶着道具的气量变化当帧显示。接触面、刚体步与暂停穿模判定仍用求得的墙，不用过渡中的墙。

### 2.2 时限与预算

| 常量 | 值 | 用途 | 来源 |
| --- | --- | --- | --- |
| `OpenBalloon.dentBudget` | 1.0 s | 有自由道具（作刚体进求解）时每次求解；也是推入道具的 `driving` 上限 | BB-D36、BB-D55 |
| `OpenBalloon.motionBudget` | 0.1 s | 道具全为固定或拖住、或只有气体在变时（`SceneState` 里 `pressing.allSatisfy { $0.mode == .held }`） | BB-D55 |
| 静止续解 | 0.1 s 一轮，至多 100 轮 | 时限截断后接着解 | BB-D55（原 BB-D49 为 1 s、12 轮） |
| `OpenBalloon.driveWait` | 6.0 s | 推入未到位时累计这么久仍未到位，才显示推到处的结果 | BB-D61 |
| 自由道具的时间步 | 至多 8 帧 | 一次请求所走的场景时间 | BB-D39、BB-D46 |
| `DentContext.run` 迭代上限 | 100 次 | 与时限、`stop` 先到者为准 | 代码 |

### 2.3 所解的能量（`DentContext.assemble`）

- 膜：三维 Gent 膜（`ShellDent.elastic`），越过 Gent 极限按 `GentTail` 的二阶泰勒延伸（q < 0.004，张力倍数起点 250，与 BS 2D 对齐；BB-D53，BX-54）。三处共用：`InflationMembrane`、`InflationShell`、`ShellDent`。
- 气体：等温，表压 `atmosphere × (air / volume − 1)`；墙内有道具时气体体积扣去道具体积（`insideVolume`，BB-D47）。
- 插值表态的剩余力作常量载荷（`prepared.balance`）：没有道具在作用距离内时凹陷严格为零（BB-D36）。
- 道具：IPC 截断对数障碍（`ShellDent.reach` = 0.5 mm，`barrier`），刚度 `kappa = max(|表压|, 1000 Pa) / (4.3 × reach)`（BB-D36）。固定道具用 10⁷ N/m 弹簧（`DentContext.spring`）从上次位置拉到新位置；是否到位记在 `Dent.reached`（BB-D61）。
- 自由道具：作为 6 个未知量的刚体进入求解（惯性隐式欧拉、重量、墙推力、库仑摩擦 `ShellDent.friction` 0.55、粘滞速度 `ShellDent.stickSpeed` 5×10⁻⁵ m/s，静止判据 `ShellDent.rest` 10 µm，按上一步接触滞后；BB-D39）。腔内的自由道具单列一类，只以重量压墙（BB-D52 ②）。
- 地面：平面–点 IPC 障碍（`ShellDent.Floor`，场景 y = 0 换到膜坐标；BB-D49）。
- 膜自身接触：点–三角形、边–边 IPC 障碍，与道具同一作用距离与刚度（BB-D54）；自 BB-D66 起按整对组装 Gauss–Newton Hessian（每对除对角块外的节点间块），稀疏模式沿用上次排序，填充超过上次新排序的 1.2 倍时重排（`Topology.coupling`、`Coupling`）。共用节点、相隔一条边、以及未凹的墙在同一气量下已在作用距离内的对不计。
- 只握卷边：自由节点为卷边一圈以外的全部节点（BB-D54，BX-53）。BB-D36 的「离气嘴 0.1 m 内固定」与 BB-D49 的 2 cm 握点都已取消。
- 不做逐节点旋转：凹陷位移原样显示物理的移动，三族相同（BB-D63、BB-D65；`ShellDent.base(physics:drawn:freeAir:)` 已无 `turned` 参数）。

### 2.4 牛顿循环（`DentContext.run`）

- 收敛判据：残差范数 ≤ `tolerance × (|表压| + 1000) × |体积梯度|`（`tolerance` 默认 1e-6）；或无阻尼牛顿步使任一点移动不到 `ShellDent.settle` = 1 µm（`ShellDent.rest` 的十分之一，BB-D66 的 IPC 步长终止）。后者只在这一步用了整对耦合分解（`Topology.coupling(for:)` 不为 nil）或没有自身接触项时成立（`af744cc`）。耦合的符号分析失败时会退回只含各节点自身块的网格分解，这条路步长偏短，不能据此判收敛。
- 每步：节点至多 5 mm（`cap`）；道具对的加性 CCD 至多闭合五分之四（`safeFraction`）；自身接触 CCD（`selfSafeFraction`）每对至多 60 个子步，用尽时把余段按四点共面的三次式求根精确检查，相碰则走到碰前一半（BB-D56）；线搜索把步长减到首个放行值的 1/64 为止。
- 阻尼：第一步按 BB-D50 的「先跳后二分」找最低被接受的一级，接受后减半；结果与逐级上爬相同。
- 分解被拒时：先把受压三角形弹性 Hessian 的负主值取绝对值（只在被拒后，BB-D57），从无阻尼再试，该次求解余下迭代都用滤波后的；仍被拒才走阻尼阶梯。不被拒的求解与原来相同。
- `ShellDent.solve` 的外层：凹陷远超伸入深度（`giveRatio` 1.5 × 伸入 + `giveSlack` 3 mm）时从偏离卷边 5 mm（`lean`，`leanFade` 3 cm 内渐入）的起点再解一次（`DentContext.leaning`，BB-D54）；求得的墙穿过自身（`crossesItself`）时抛 `givesWay`，再从未凹的墙重解一次；墙包着道具（`enclosed`）时不从未凹的墙重解（BB-D47）。
- 起点：`state(from:)`、`state(predicting:)`、`state(holding:)`；起点检查 `admits`（不穿道具、自身不交）。`SelfCandidates`（邻居表，余量 `skin` 4 mm）按 Base 存在 `DentCache` 里，并对最近 8 个墙按位记住 `selfPairs` 是否无接触、最近一对距离、`crossesItself` 结果（BB-D64，结果逐位不变）。

### 2.5 已知边界（截至 `a1a1079`）

- 凹陷更新频率：三族每次请求约 190–230 ms，即每秒约 4–6 次（Progress「凹陷每次请求的耗时分布」、里程碑一节）。用户的 BX-34 是「接触中画面呈现 30 FPS」，前台实测 117.7–120 FPS，已达到；「凹陷每秒 30 次」是工程自设目标（B 区），未达到。不要把两者混写。
- 落在 Normal 顶上的自由方块：连同方块的求解每次约 1.1 s。BB-D66 之后只跑这一项时，负载 26–65 三次通过，55–121 与 64–84 未过；2026-12-07 低负载（3.8–7）整套复测改前两次不过、改后两次通过，但只在「下沉过 50 mm」阈值附近（442 对 450 mm），求解仍约 1.05 s（Progress「带自由道具的凹陷求解：自身接触整对组装、IPC 步长终止」）。第二次求解受每步 5 mm 上限，方块随颈部折叠下沉 44 mm，用满 1 s。
- 残差平台：整对 Hessian 后，其余节点残差 7 次迭代降到约 0.0013，之后在约 5e-4 处缓降（容差 1.9e-5），牛顿步已不到 1 µm；余下模型误差 7.4e-4 中滤波只占 3.7e-7，来源未追。
- 杠杆 2b（以共享邻居表作自接触 CCD 的宽相）未做，边界见 4.2 节。
- BB-D66 代价与复查条件：颈部折叠时每次迭代慢约 1.15–1.5 倍（同负载对照），高负载下拖动、MAX 倒开、自由方块等时限项更易不过；2026-12-07 低负载复测（三族，前后交替）后保留：Normal 压入第一级 60 次迭代降到 9 次，自由方块一项转为通过，拖动约慢一成（每秒 6.1–6.7 → 5.5–6.0 次）。仍未做：重排序的单独对照、带方块第二次求解的迭代数、整对后残差平台的来源。三个提交各自可单独撤回。
- 拖动中墙落后于道具（BX-49 允许），这时暂停会标出穿插（BX-23）。
- 暂停中改目标气量：气量立即到目标，不凹的墙按 BX-23 标出穿模，撤回可恢复（BB-D52 未做）。
- 顶着方块充到 MAX：Round、Donut 在颈部倒开并收敛（BB-D63：Donut 盒受力 0.5 N、比未凹高 21 Pa）；Treble 在 BB-D65 之后同样在颈部倒开、收敛（0.0 N、比未凹高 2 Pa）。里程碑一节「Treble 卡在自接触折叠」的描述已过时。
- Treble 从脊上翻落到地面途中有 1 帧穿过显示的墙，只在负载下见过一次，未查（BB-D65 一条）。

## 3. 刚性步与气球内的道具（`PropRigidDynamics.swift`、`ImportedRigidContact.swift`、`MeshProximity.swift`）

### 3.1 规则

- BB-D33：充放气气球的接触墙是粗化后的刚性网格（`ImportedRigidContact`，三角形 BVH），刚体道具当它不动（逆质量 0）；有自由道具或固定道具进 MAX 外框外扩 2 cm 时，气量锁步发布（下一份墙建好才发布）。气量停住的做法已由 BB-D46 取代（BX-49：充气不停）。
- BB-D39：只靠一面会凹的墙托住的自由道具进凹陷求解作刚体；求解期间刚性步让它停在原处；一步内任一点移动不超过 0.01 mm 视为静止。表面速度超过 0.1 m/s（被托着时 0.2 m/s）、球体、同时靠着别的东西的道具仍由刚性步移动。
- BB-D48：腔内判定 `PropRigidDynamics.isInside`：从道具判定点朝背离口沿的方向（加固定小倾斜）发射线，与墙交奇数次即在腔内（`crossesOddly`）。判定点 `materialPoint`：包围盒中心；网格不包住中心时（环），取沿轴射线穿过的第一段网格的中点（`MeshProximity.interior`）。每帧开始判一次，不随帧保留。
- 腔内接触 `insideContacts`：方块取 8 角、棱越过墙的段中点、落进方块的墙顶点；球取够得着的面；导入网格取本子步够得着墙的叶的顶点、其边越过墙的段、墙在网格内的顶点，外加 26 个方向的支撑点。`resolveInside`：先一轮只有法向冲量，再 32 轮法向与摩擦（μ 0.55）顺序冲量，超过 0.45 m/s 按 0.22 回弹，最后逐点投影回墙前（至多 32 轮）。
- BB-D52：墙侧与刚体侧共用 `isInside`；发布凹陷或披覆前用暂停时的严格穿模判定查腔内自由道具，不穿留原处，穿了依次试请求位置与上提 2、5、10、20、30 mm（`ShellDent.settleReach` 0.03 m），都不行则不发布；⑤兜底：刚性步把腔内自由道具带到与显示的墙相穿（帧开始时不穿）就退回帧开始位姿并静止；⑥撤回重做恢复显示的墙（`OpenBalloon.ShownWall`、`restore`），存档写可选 `openWalls`（`Docs/Scene-Document.md`）。

### 3.2 `insideContacts` 的缓存与等价证明

- `InsideMeshCache`（`PropRigidDynamics.swift`）：每子步第一遍列出道具可及范围加 0.5 mm（`margin`）内的墙顶点及其内外、离网格表面距离；之后各遍只复查当时在内的点与离表面不超过道具位移上界的点；上界超过 0.5 mm 时整查。记下墙位姿，墙动了就重列。网格 26 个支撑点随列表保存（`supports`，`f51483e`）。
- 边越墙判据收紧为「两端离墙之和不超过边长」；重列用数组代替字典；`ImportedRigidContact.vertexIndices` 用标记数组代替集合加排序。
- 证明（Progress「腔内自由网格道具贴墙时刚性步提速」）：项目外影子副本同进程新旧并算、按位比较，带环面跑三族，每遍所得接触 Round 6000 次、Donut 3500 次、Treble 3500 次 0 失配；重列的顶点次序、边表与半边长、`vertexIndices` 新旧结果 0 失配。唯一可能改变所得的地方是「墙动了就重列」（原缓存默认墙不动），只在墙动时起作用。
- 剩余开销：负载下每帧主线程 13–36 ms（120 Hz 一帧 8.3 ms）。`f51483e` 后 Round 带环面采样里 `meshInside` 余下：边越墙的线段求交约 30%，重列时叶的下行约 20%，墙顶点列表的射线奇偶约 10%，逐点测距约 8%。低负载计时未取。
- 边越墙求交（`332d67a`，合入 `826457b`）：一条边在子步里第一次过边判据时，收集包围盒与「边的包围盒外扩 margin + 当时 `moved` + 舍入余量」相交的墙面（`ImportedRigidContact.appendFaces`，存在 `InsideMeshCache.edgeFaces`）。此后各遍只对这些面做原来的逐面测试（`crossings(from:to:among:)`）。Round 影子核对 6500 遍 0 失配，边一段少约 50%。但那次两条路都没有产生边接触，有接触时的逐交点比较未取，靠包含与单调论证。
- 下一段的具体做法：
  - 叶下行（约 20%）：重列时每个道具节点从根找最近面（`nearestFace`）。可先试「上一子步该节点的最近面所在叶为起点、以该距离为上界剪枝」，结果仍取全局最近，所以不改结果。距离相等时，取哪个面要与原来逐层下行的次序一致，否则先把平局规则写成「距离、再面序号」，并在新旧两边都用它。用影子核对比每节点的 (面, 距离) 按位相同。
  - 射线奇偶（约 10%）：列表里每个墙顶点按射线判一次内外。可复用上一子步已知在外且离道具表面远于位移上界的点，原理同墙顶点复查。
  - 两者都要按本节同法做影子核对。只在 Round 上 0 失配、而 Treble/Donut 未跑时，记清覆盖范围，不写「逐位相同」。

## 4. 充放气膜与画出形

### 4.1 物理膜与拟合

- Round：轴对称 Gent 膜 `InflationMembrane`（`BandMatrix` 求解）；凹陷用的三维膜由 `RoundOpenInflation.dentShell`（`RoundOpenDent.swift` 里的扩展）绕轴转出（64 段，6145 节点，12224 三角形，第 0 圈固定；BB-D38），各气量物理形取轴对称平衡转一周。`--offscreen-shell-check` 对照这份三维膜与轴对称模型。
- Donut、Treble：三维膜 `InflationShell`（`equilibrium`），拟合在 `ShellOpenFit`，缓存 `ShellOpenCache`（`derivation = 12`；改了拟合、表或画法要升推导号，只改画法的旧版本列为可重画）。`BBOX_SHELL_CACHE=off` 每次重拟合（1.5–3 分钟），绝对路径则读写该文件夹；跨进程对照时两边用同一设置。同一版本两次全新拟合结果可不同（BB-D44：Gent 极限 144.7、145.6），不要拿两次全新拟合的差当作代码改动的效果。

### 4.2 画出形（不受压时）

- Round：`CommonNeck`（颈部统一到 Donut、Treble 的认可形，BB-D43）；P→Normal、Normal→MAX 都是画出节点按体积立方根直线移动（`RoundOpenInflation.displayedNodes`，BB-D62），颈部按长度比例混合（BB-D45 ②）。凹陷画法 `RoundOpenInflation.dentedMesh`（同在 `RoundOpenDent.swift`）：节点位移按 Catmull–Rom 插到画出网格，留在盒、球内的画出顶点推到面外 0.01 mm。
- Donut、Treble：`ShellOpenDisplay`（BB-D44 的 `eyeStart`、`opened`、`settled`、`bridgesSettled`、`sidesRepaired`、`slid`；BB-D51 的基形加细节路径与 `untangled`），颈部光顺 `ShellOpenNeck`（BB-D45 ①）。
- 不受压时颈部按 BX-44 认可形画出，长期改由物理决定（BX-53、待决 18）。

### 4.3 用户的外形原则（A 区原文摘录）

- BX-60 补充：「要求是每个阶段都符合项目整体的观感原则，不出现异常形态。」「我没有对任何一个部位的厚度或硬度有明确限制……你可以自由修改。」并要求「在横向视角自查充气全过程」。
- BX-52：道具比接触面小、边角落在膜上时膜可紧贴成尖角；「when a balloon is pressed against a wall that is larger than itself, 边缘还是平滑过渡的，而且过渡非常圆润，主要受气体支撑。」未收敛时推出盒外的贴盒平面只是「临时兜底方案」，长期要深压收敛。
- BX-53：「气嘴除非是卷口和打结部分，否则在任何情况下都不应有固定形状或独立限制的气量」；「现实中的气球被压时也会大幅倒开，不抗弯」；「膜自身接触是必要的」；倒伏「只到道具推到的程度、停下时仍贴着该道具」符合预期，不加膜的重量。
- BX-59：「这类跳变不可接受。」任何一帧都不突跳。
- BX-44：颈部在 D、P、Normal、MAX 跨族相同，无异常凸起、横纹、方形过渡。

### 4.4 外形自查工具

- 检查自带的图（写到输出目录）：`round-open-neck.png`（下部放大侧视）、`shell-open-neck.png`（过气嘴轴切面）、`shell-open-eye.png`、`shell-open-deflated.png`、`dent-section.png`、`dent-rising-section.png`、`dent/` 与 `round-open-viewport-*.png` 视口截图。
- 逐帧侧视追踪：不在仓库里，是项目外的诊断副本（不提交），做法记在 Progress「Round 越过 Normal 时颈部一帧跳变」「Round、Donut 顶着上方物体充气的外形」「Treble 顶着上方物体充气的外形（BB-D65）」：从 D 以 5 L/s、每秒 120 步充到 MAX 再放回（或顶着固定方块充到 MAX 再静置约 7 s）；每帧记相邻帧墙上最大位移、视口过渡后的逐帧显示位移、环带量（凹后外墙沿经线二阶差减同气量未凹形的）、离卷边 60 mm 内最宽半径；按气量立方根取阶段拼侧面、正面着色图与过轴剖面图。同一构建用开关并排跑新旧做法再比较。
- 判读：看图找异常形态（印章、扁盘、收腰、环带、矮领、折痕带、跳变），数字只作辅助；拿不准时出图或视频请用户看（BX-53 原话「可以给我视频」），不要自己宣布「观感已验收」。

## 5. 工作线

Progress「接续方式」列的顺序：①Treble 顶着方块的外形（已做，BB-D65）；②凹陷求解提速（BX-34）；③腔内自由网格道具刚性步（BX-50 余项）；④BX-50 方块偶发离开腔；⑤BX-57 Treble 画出形（低优先级）。另附「版本内有边界」里的物理项。

### ① Treble 顶着方块的外形（BB-D65，已做）

- 状态：三族不再逐节点旋转；Treble 顶着方块全程圆胖、眼孔张开、约 22 L 起在颈部倒开并收敛。
- 余下：倒开姿态与眼请用户看前台或视频（待决 22）；翻落途中 1 帧穿墙未查（见 2.5）。不要为「更像原来的画出形」把旋转加回来：BB-D65 记录了全旋转与局部旋转的后果。

### ② 凹陷求解提速（BX-34 工程目标）

- 目标：凹陷每秒更新接近 30 次（B 区自设）；用户的硬要求是画面 30 FPS，已达到。
- 入口：`DentContext.run`、`selfSafeFraction`、`buildSelfCandidates`、`SelfCandidates`、`admits`、`Topology.coupling`、`Factorizer`；请求侧 `SceneState.stepDentedInflation`、`OpenBalloon.requestDent`。
- 下一步（按 Progress 记录的顺序与边界）：
  1. ~~在负载 20 以下复测 BB-D66~~：2026-12-07 已做，保留（2.5 节）。余下的重排序对照与带方块第二次求解的迭代数，只在要再动这几处时做。
  2. ~~杠杆 2b~~：2026-12-07 已测宽相占比，暂不做（Progress「自接触检查提速」的「宽相占比实测」：宽相只占总求解 Round 约 4%、Donut 与 Treble 12–14%，数值分解占 25–38%）。原文：先用 `-DDENT_PROFILE` 诊断副本在低负载下测宽相占比再做。边界（Progress「自接触检查提速」）：邻居表覆盖整步时才可用，即 `2×自建表起的位移 + l1 + l2 + 触及范围 ≤ 半径`；`SelfCandidates.Pair` 需加边索引使边分块一致；`advance` 在 60 子步用尽后依赖次序与 limit，窄相的次序与 256 分块必须与现有一致；不满足就退回现路径。提前返回触发率 Round 约 47%、Donut 约 11%、Treble 0。
  3. Progress「凹陷每次请求的耗时分布」列的不改结果方向：起点检查复用上次已接受状态、只查道具附近；接触稀疏结构复用排序；每请求复用一次分解。只解接触片加缓冲环收益最大但会改结果（BB-D37 评估过、未采用：颈部让开与整只摆动要整面膜）。
  4. 残差平台来源（2.5）。
- 验证：不改结果的改动用影子核对（第 6.3 节），记「比较次数 / 失配 0」；速度只在低负载下取，或同进程新旧计时比例。检查结论用正式构建逐族交替跑。
- 前人试过、已放弃（不要重试，除非条件变了）：信赖域特征值过滤（Chen 等 2024）——Round 收敛次数 44 → 3，多出 BX-50 失败；处处置零或处处取绝对值的滤波（BB-D57）；自适应障碍刚度（BB-D57）；按残差停住气量（BB-D61 ④，慢 7–30 倍且照样卡住）；牛顿步投影掉使自身接触靠近的分量（BB-D61，更差）；起点外推、第一步阻尼直接取 10⁻⁴、每步先试无阻尼（BB-D37、BB-D50，都改变所解结果）；阻尼除以十（BB-D50）。IPC 步长终止单独加只省 5–14%（Progress「为何每次约 1.1 s」），整对 Hessian 后才有用。
- 何时停：要改所解结果来换速度（只解局部、改起点、改阻尼策略），或要让泵等墙（涉及 BX-49「不要阻碍充气」）时，先在待决事项写候选与理由；按 BX-12 可先选方案推进，但必须在 Progress 写明结果变了、变在哪。

### ③ 腔内自由网格道具贴墙时的刚性步（BX-50 余项）

进行中，以 Progress 最新条目为准。截至 `a1a1079`：所改各段已减 44–55%（3.2 节），每帧仍 13–36 ms；边越墙的线段求交当时交给子任务（要求不改所得接触），其后已合入（`332d67a`，合入 `826457b`，见 3.2 节）。

- 目标：贴墙时每帧主线程接近 8.3 ms（120 Hz）；所得接触逐位不变。
- 入口：`PropRigidDynamics.insideContacts` 内的 `meshInside`、`measure`、`InsideMeshCache`；`ImportedRigidContact.vertexIndices`、`visitSourceFaces`；`MeshProximity`。
- 下一步：边求交已合入，按 Progress 剩余占比（叶下行约 20%、射线奇偶约 10%、测距约 8%）选下一段，做法见 3.2 节末；Progress 提到的结构改动（墙不变时跨子步保留列表）未做，会动缓存失效条件，要按 3.2 节同法做影子核对。
- 验证：带环面跑 `--offscreen-round-open-check`、`--offscreen-shell-open-check`（Donut、Treble 两包），影子副本记每遍接触失配数；另跑 `--offscreen-prop-rigid-interaction-check <Round 交接包>`，腔内方块与球的数字应与 BB-D48 相同（方块落下 71.6 mm、离内壁 0.0076 mm、穿墙 0）。每帧毫秒用同进程新旧并跑比例。
- 坑：BX-50 方块各项不经网格代码，但会因时序在不同版本上随机失败（Progress 记录：同晚只带①的版本在 Round 只有新版未过、在 Treble 只有旧版未过）；不要据此判定改动有害或无害。

### ④ BX-50 方块偶发离开腔

**2026-12-07 已追到并修好**（Progress「BX-50 方块离开腔：低负载再现与追踪」，B 区 BB-D68，`e2c1a2a` 合入为 `6d4751e`）：Round 撤回重做后从 D 充回，第一次求解没有凹陷，场景显示近乎排空的未凹陷墙并把方块抬到墙外。现在给腔内道具挑位置时也按射线奇偶判在墙内，否则不显示这面墙。修后 13 次检查与强制再现都留在腔内。下面「候选」一段的射线多数一次的猜测没有被追踪证实，侧别延续不需要。余项：Treble「外面压着方块」一项的两种失败（Progress 该条「余下」）。其中「凹陷含 0 个道具」一种已查明是检查误判并改了检查（`2b91df9`：墙在碰到之后落回时，外面方块继续往下；通过条件改为凹陷含这只方块）；剩「腔内方块判在腔外」一种，先按同一套追踪（腔内集合翻转、分类变化、每 10 帧状态）在那一段查。下面是此前的记录。

**2026-12-07 更新**（Progress「BX-50 侧别延续分支的核对」）：`claude/side-carry-wip` 已构建核对，没有修好，不合入。Donut 的 `--offscreen-shell-open-check` 里「撤回重做后充回 Normal、再放到 P」一段，改前改后都稳定再现方块离开腔（穿墙帧 0）。先在这一例里查哪一帧、哪处判定把方块判到腔外，再改；分支在被托住的道具上还有一个读代码发现的问题，见该条。下面「下一步」第 1 步的追踪就用这一例，不必再重复撤回重做那一段碰运气。

进行中，以 Progress 最新条目为准。截至 `a1a1079`：原因未查明，只有读代码得到的一个候选，未验证；工作分支未改代码（其后写好的改法在未合入分支，见下一步 2）。

- 目标（BX-50 原话）：物体在气球内部时完全放气，气球「包裹住物体，然后也需要能正常再次充气或局部充气，过程中也需要能正常进行物理交互」。验收：三族检查 `BX-50:` 各项通过，腔内道具每帧都在腔内、穿墙帧 0，含撤回、重做、存档重开、暂停中拖动。
- 已见现象：Round（原代码，9 帧穿墙）、Treble（0 帧穿墙、离放置处 294 mm）各一次，都在「撤回重做后充回 Normal」；带追踪的诊断版这一段重复 14 次未再现。另有 BB-D64 杠杆 2a 构建上 Round 三次中两次方块跑出（离原位 355–396 mm），合入 BX-50 发布规则后未再现。
- 候选（Progress「BX-50 方块偶发离开腔：读代码得到的一个候选」）：`isInside` 每帧按射线奇偶重新判定，不保留上一帧；放空或刚充回时墙皱在方块周围，若某处自接触没完全分开，墙片自身重叠，射线多数一次，读作外侧，这一帧方块按外侧接触沿外法线一帧推出墙外，因而可以没有穿墙帧。
- 下一步：
  1. 核对：诊断副本里对已在腔内的道具每帧记录判定，记下由内变外的帧与当时射线的交点数。重复跑撤回重做那一段，直到再现或给出次数。
  2. 这一步的改法已写好，在分支 `claude/side-carry-wip`（`f534015`，没编译过）。下面的 `WallSides` 等名字只在该分支上，工作分支里搜不到：`PropRigidDynamics.WallSides` 按（道具，墙）记侧别与物质点，`isInside(_:inflatable:after:)` 只在该点自己的路径穿墙时改侧别，`SceneState` 在输入位姿、撤回、重做、重开时丢弃记录。先合到工作分支并构建，不要重写。若属实，借鉴连续碰撞里「侧别随时间延续」：上一帧在内的道具，除非中心这一帧确实穿过墙（中心位移线段与墙求交），否则仍判在内。凹陷求解一侧（`ShellDent.enclosed` 的缠绕数，BB-D47 ②）与刚体侧须仍共用同一结论（BB-D52 ②）。
  3. 交叉操作（BX-21）：撤回、重做、跳转历史、存档重开、缺件重新关联、暂停中拖动、导入新道具、道具解除固定时，「上一帧侧别」从哪里来要明确（不能从历史快照外带来过期状态）。
- 验证：三族检查各跑多次、记每次负载；只看 `BX-50:` 行与「穿墙帧」「在腔内」的数字。一次通过不算修好（14 次未再现的前例）。
- 何时停：若延续侧别会让真正被挤出墙外的道具被错误留在「腔内」，属行为取舍，写进待决事项。

### ⑤ BX-57 Treble 画出形（低优先级）

- 用户原话：「目前观感已有显著提升，可作为保底方案，但仍然不够好，能否继续优化？」低优先级，排在其他事项之后。
- 余项（BB-D51、待决 19）：¼–½ 眼孔右侧浅褶、¾ 一道短沟、MAX 缝口约 55 对翻面三角形、D 槽口下缘小起伏与右上腰部 0.4–0.6 mm 离面。
- 入口：`ShellOpenDisplay`、`ShellOpenCache`（改画法要升 `derivation`，并决定旧版本是否可重画）。
- 验证：`--offscreen-shell-open-check <Treble 交接包>` 的 `shell-open-eye.png`、`shell-open-deflated.png` 与背对、弯过 30°、离面统计；Donut 同检查应逐项不变。重画不可逐次复现（MAX 背对逐次差约 ±10）。
- 坑：BB-D44、BB-D51 列了大量试过未用的做法（整区滑动、Laplacian 拉平后投回、扩大平滑区、整体从缩放 MAX 出发配准等），开工前先读完这两行。

### 版本内有边界的其他物理项

- Round 深压 200 mm 时画出网格低于地面 0.2 mm：进行中，以 Progress 最新条目为准。截至 `a1a1079` 未处理。Progress 记录的原因：求解节点在地面上，细分后的画出面略低（Round 的画出由 `RoundOpenInflation.dentedMesh` 用 Catmull–Rom 插值；该函数只把留在盒、球内的顶点推出 0.01 mm，不看地面）。来源：`--offscreen-round-open-check` 的 Normal 下按深一段，报告每级一行 `… lowest drawn point %.1f mm above the floor …`（`RoundOpenInflationCheck.swift`），200 mm 一级读数为 −0.2；该检查目前不把它判为失败（Progress 记为「未处理」）。修改画出时注意 BX-59（不跳变）、视口 0.2 s 过渡、以及接触面仍取求得的墙。
  - 2026-12-07 更新：下面的改法已核对并合入（`81d9973`）。负载 18–20 下 `--offscreen-round-open-check` 通过，200 mm 一级离地 0.0 mm，各级 12–22 次迭代。检查现在把画出壁低于地面判为失败。Donut、Treble（`ShellOpenDisplay.mesh`）同类问题未改，压深 200 mm 时它们仍离地 61–83 mm，目前不出现。
  - 22:40 更新：分支 `claude/floor-keep-wip`（`12222f4`，基于 `f51483e`）有一版未验证的改法。
    - 原因推测：Catmull–Rom 在壁从地面翘起处越过节点下探，约为相邻节点抬起量的 1/14–1/16；内壁沿用未凹偏移，倒伏后也可能低于外壁。
    - 改法：`dentedMesh(…, floor:)` 在避开道具后，把离地 0.05 mm 以下的移动顶点平滑抬进 0.01–0.05 mm 带内，只用于按地面求解的凹陷。检查在任一深压步画出壁低于地面时判失败。
    - 下一步：低负载（< 50）下在合并后的树上 `git merge claude/floor-keep-wip`，构建后跑一次 `--offscreen-round-open-check`，只看 200 mm 一级的 `lowest drawn point` 是否 ≥ 0.0，以及有无新失败项。高负载下按深 80 mm 起求解只有 3–4 次迭代，到不了 200 mm，不要在高负载下据此下结论。
    - 停下的信号：抬起带的参数改到第三次；或要把同一抬起加到悬垂（`wrapped`）和重开的墙上。此时停下，改为在求解侧加更细的地面障碍，或记入待决。
- 自由方块落在顶上、拖动刷新率：见 ②。
- Donut、Treble 首次导入要拟合 1.5–3 分钟（有当前推导号的缓存时不到 1 秒；只有旧推导号的缓存时只重画，约十几秒），已有进度提示。

## 6. 验证

### 6.1 构建与命令

```sh
BBOX_OFFSCREEN=1 BBOX_CONFIGURATION=release bash Scripts/build_app.sh
app="${TMPDIR:-/tmp}/BalloonBox-build/BalloonBox-Offscreen.app/Contents/MacOS/BalloonBox"
out="$(mktemp -d)"
"$app" --offscreen-round-open-check <Round交接包.zip> "$out" [腔内网格道具.usdz]
"$app" --offscreen-shell-open-check <Donut或Treble交接包.zip> "$out" [腔内网格道具.usdz]
"$app" --offscreen-prop-rigid-interaction-check <Round交接包.zip>
"$app" --offscreen-shell-check <Round交接包.zip> "$out"
"$app" --offscreen-action-history-check ContactPads.usdz depth.heic
```

- 交接包是用户提供的 `Docs/BalloonBox-Round-v11-OPEN-Physics-Handoff-20261204.zip`、`Docs/BalloonBox-Donut-D20-v5-OPEN-Physics-Supplement-20261204.zip`、`Docs/BalloonBox-Treble-OPEN-Physics-Supplement-20261204.zip`，不入 Git。腔内网格道具 Progress 用的是闭合环面（3584 三角形）；它的生成方式没有记录，参数、本机副本位置和代用办法见 Testing-Guide「测试素材」表的 torus 一行。素材与输出放项目外。
- 结果：`round-open-check.md`、`shell-open-check.md`、`shell-check.md` 末行为 `Result: pass` 或 `Result: FAIL — <各项>`。`--offscreen-prop-rigid-interaction-check` 在终端打印「Inside the Round's Normal wall, a free … fell … mm … frames crossing the wall 0.」等行。
- 参数全表见 Testing-Guide「命令参数一览」。

### 6.2 时限项（高负载下会偶发不过）

Testing-Guide「带时限、高负载下可能不过的检查」列的三类：`a free prop neither rests in its dent nor falls clear`、`a fixed prop dragged into the wall does not dent it`、以 `BX-50:` 开头的腔内方块各项。做法：先原样重跑一次；记录里写两次的负载与「第一次未过」；所改代码不经该段时按时序敏感处理。凹深、体积、表压、穿墙帧数、失配数不随负载变，适合作对照。

### 6.3 「结果不变」的证明：影子核对

Testing-Guide「优化前后对照」：在项目外复制源码作诊断副本（不提交、不并进诊断版），旧路径保留、新路径并列，每次调用两路都算并按位比较（−0 与 +0 视为不同），在所经各族的检查里完整跑一遍，记「比较次数 / 失配 0」。影子版多算一遍，其检查结论不可用；结论另用正式构建逐族交替跑。同进程新旧计时得到的比例不受整体负载涨落影响。

### 6.4 计时

只在低负载下取绝对值，前后各记 `uptime`；负载高时只报同进程比例与计数；跨提交对照用同配置两个构建、同一输入、按 before、after、after、before 交替。分项计时用 `-DDENT_PROFILE` 编译的诊断副本（`countProfiled`、`takeDentProfile` 在 `ShellDent.swift`），不提交。

### 6.5 前台

`--onscreen-ui-check`、`--onscreen-frame-rate … --round-open <交接包>` 会占用屏幕。README 写明「只在获准占用屏幕时运行」；子 agent 不要自行运行，由主会话按当时许可安排。

## 7. 何时停下问用户

- 需要用户看外形或手感：倒开姿态、Treble 眼、深压弯倒时颈部叠折、身子包住颈部的下缘（待决 22）。出图或视频，不自行验收。
- 动到用户要求的行为：泵是否等墙（BX-49）、腔内侧别的取舍（BX-50）、颈部由物理决定（待决 18、BX-53 长期项）、暂停中改气量是否也包住道具（BB-D52 复查条件）。
- 乳胶实测内压（待决 21，可选，只改压力大小不改形状）。
- 其余工程取舍按 BX-12 先选方案推进，在待决事项与 B 区写候选和理由。

## 8. 常见错误

- 把改变物理结果的改动说成优化。凡声称「结果不变」，必须有影子核对的失配 0；做不到就写明结果变了、变在哪、检查数字怎么变。BB-D37、BB-D50 记录了多次「看似只提速、实际改了所解结果」的方案。
- 在负载下下速度结论。看 `uptime`；高负载下只报比例与计数，时限项不过先重跑。
- 改 BalloonSpace。它是本机并行开发的另一个项目，用户允许读它的相关文件（BX-53、BX-54、BX-56 指向 BS 文件），要求避免互相干扰。是否严格只读待用户定（待决 23 b）；未定前不改它的文件、不动它的进程，不要依赖它未固定的工作树。
- 提交资产或构建物：交接包、USDZ、拟合缓存、诊断副本、截图、追踪日志都放项目外；退役文件放 `__deprecated/`，不入 Git。
- 子 agent 自己运行 `--onscreen-*`。
- 只测正常路径，忘了交叉操作（AGENTS.md、BX-21）：撤回、重做、历史跳转、保存后重开、缺件重新关联、暂停、暂停中拖动或改气量、固定与解除固定、尺寸改变（BB-D41）、多只气球与多个道具同时。
- 把 B 区决定写进 A 区。A 区只放用户原话与明确约束并注明来源；工程取值、阈值、做法进 B 区（新 BB-D 行）或 Progress。「凹陷每秒 30 次」是工程目标，不是用户要求。
- 以为里程碑一节是现状：它是 18:31 的快照，之后的变化在「当前接续」里（如 Treble MAX 卡住、Treble 仍用旋转都已过时）。2026-12-07 清理时在该节相关行末补了里程碑后变化的提示，细节仍以「当前接续」为准。
- 用历史描述当代码现状：BB-D36 的颈部固定、逐节点旋转，BB-D49 的握点、让开与折痕拒绝都已取消，见各行末尾的取代说明与 BB-D54、BB-D65。
- 把一次通过当成修好：BX-50 的离开腔 14 次未再现；只跑一次的检查不足以说明时序敏感项已解决。
