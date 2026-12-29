# BalloonBox 3D 气球物理子系统重构进展（AVBD V2）

- **开始日期**：2026-12-27
- **基线标签**：`baseline-pre-avbd-20261227`（`main` @ `fbd0439`，产品验签源 `8f4580f`）
- **开发分支**：`refactor/avbd-3d-physics`
- **主架构规格**：`BalloonBox-Physics-Refactor-Spec-v1.md`（Coupled-Gas AVBD + `NegW = 0` Loop 极限上采样 + Van Oosterom–Strackee 广义绕数 + Tier-1 实时 / Tier-2 写实双档精修）
- **权威需求**：仅以 `Docs/BalloonBox-Requirements.md` A 区（BX-01–BX-65）及产品北极星为准；B 区暂定阈值与历史试验门槛一律作废。

---

## 一、最终架构方案与相对旧引擎的核心取舍

### 1.1 架构选型：Coupled-Gas AVBD + `NegW = 0` Loop 上采样 + 广义绕数

1. **统一单一变分能量泛函（取代多 Pass 补丁打架）**：
   - 将隐式 BDF1 惯性、不可压缩 Gent + $C^2$ 延伸尾超弹性膜（BX-54）、Discrete Shells 铰链弯曲、等温理想气体势能（含软负压下界与自由态封盖体积梯度）、局部施力与 $C^2$ 接触障壁 / AVBD 对偶乘子合并到同一个变分能量泛函中。
   - **彻底废除**：`OpenWorldReference` 世界空间顶点强拉、`BroadCompression` 宏观压扁、`SurfaceCreases` 与五层显示补丁、`AssetSurface` 的负权重 Catmull-Rom 样条。
2. **修正云端参考原型 `avbd_3d_spikes.py` 的 6 处已知缺陷**：
   - **真图着色顺序 Gauss-Seidel AVBD**：按预计算图着色批次串行、同色批内并行更新（取代原型的 `0.55` 松弛 Block-Jacobi），保证严格遍历顺序无关与高刚度收敛。
   - **消除接触-气压乒乓颤动**：禁止在迭代末尾对接触点做二次无约束全局气压位置推拉；将气压梯度与接触障壁 / AVBD 对偶乘子 $\lambda_c$ 联合纳入局部 $3\times 3$ 块更新，接触区自动关闭 Chebyshev 并叠加平滑接触阻尼，确保静止帧 `maxDisp < 0.05 mm/帧`。
   - **完整 PT + EE 空间哈希自碰撞 + AVBD 对偶乘子 + 双向刚体耦合与光滑摩擦**：在真实 1:1 尺度 Donut/Treble（2,200–3,200 顶点）与真实 `Docs/Refactor/Evidence/torus.usdz` 上先跑通完整放空包裹 → 35% 重开 → 横拖折返 → 30% → 回充轨迹。
   - **真实 1:1 尺度自由颈验证（30–50 L）**：仅固定卷边（`lipPinWeight = 1`），悬空与贴地双工况验证肩颈平滑同时拉长与撑宽、撤压同步变短与变细、无压扁/吞没/印章隆起/单帧跳变。
   - **自由态封盖体积梯度精确分摊**：`!attached` 时将卷口虚拟封盖的体积梯度与压力反力精确分摊到 `lipRing` 顶点，确保净外力/净力矩严格为零。
   - **`D → P → N → MAX` 内在参考度量光滑演化**：以标准化对数气量 $\tilde{a} = \ln(1 + V_{\text{air}}/V_P)$ 的单调保形 PCHIP 在内在度量空间演化 D/P 温和弯曲参考，P→N→MAX 保持颈部完全自由。
3. **严格非负上采样（`NegW = 0`）**：
   - 全族统一使用严格非负凸组合 Loop 极限/细分算子（含边界非负规则，同时消除 `AssetSurface` Catmull-Rom、旧 `RingGrid` 负 Hermite 与旧 `SubdivisionStencil` `-1/16` 4 点边界权重），保证显示顶点严格位于物理控制笼凸包内。
4. **应用层无损隔离与双档精修**：
   - 核心求解器独立为 SwiftPM 库目标 `BalloonAVBD`（位于 `Sources/BalloonBox/Dynamics/AVBD/`），`AVBDBench` 独立离屏基准工具不编入发布 `.app`。
   - `SceneShellState` 升级为 v25（向下无损兼容读取 v24），严禁破坏非物理模块（HDR/深度 HEIC/EXIF/PSD/Metal 摄影/VRM/Liquid Glass 工作区/50 步撤销重做/TextEdit 暂存/QuickLook/只读授权）。

---

## 二、阶段路线图与实时进展

| 阶段 | 核心交付 | 状态 | 关键证据与指标 |
|---|---|---|---|
| **Phase 0** | `ShellAssetV2.swift`, `LoopUpsampler.swift` (`NegW = 0`), `WindingNumber.swift`；真实 Round/Donut/Treble 资产 `NegW == 0` & 眼孔验证；真实 1:1 尺度 AVBD + PT/EE 空间哈希自碰 Spike + 3D 着色/线框多角度图与 60 fps MP4 | **已完成** | 三族 `NegW = 0`（`MinW ≥ 0.00020`, `MaxRowErr = 4.4e-16`, Skin `0.26–1.51 ms`）；Donut 绕数 `W(hole)=0.000000 / W(cavity)=1.000000`；自由封盖 `\|Σ∇V\|=1.7e-18`；Spike 5 脱穿 `clearFrame=4/90, finalPen=0.0000 mm, PT=0, EE=0, f89=0.061 mm/帧, med=7.18 ms`；Donut/Treble 包裹真实 `torus.usdz` 视觉零穿出（Treble 放空自交 `0`，中位 `20.6–20.9 ms`） |
| **Phase 1** | 零分配 SoA/`SIMD3<Double>` 完整内核（`GentMaterial`, `HingeBending`, `GasCavity`, `SpatialHashContact`, `AVBDSolver`, `WorldV2`）与 `AVBDBench` 全场景 60 fps 压测 | **已完成** | Round `5.67 ms`、Donut `9.10 ms`、Treble `20.21 ms`；BX-52 大墙圆润弧 vs 小棱角紧贴 + Tier-2 精修（50 iters `25.5 ms`）；两球相抵 `16.26 ms`；遍历顺序不变性 `0.0000 mm`；3D 渲染与 60 fps MP4 全部审片通过 |
| **Phase 2** | 应用层无损接线（`SceneDynamics`, `AssetShell`, `AssetSurface`, `SubdivisionStencil`, `SceneDocument` v25）+ 水晶乳胶四态壁厚联动 + Tier-2 静帧精修 + 50 步撤销重做 | **已完成** | `--self-check` / `--offscreen-layout-check` / `--offscreen-action-history-check` / `--offscreen-prop-rigid-interaction-check` / `--offscreen-photo-gpu-check`（28 份 CPU/GPU PSD `p99=0`, 水晶壁厚 `654→16.2→10.5 µm`）全绿；**Round / Donut / Treble 三族全套 `--offscreen-*-open-check`（含 MAX 顶板 + 全部 8 项 BX-50 方块 & `torus.usdz` 固定/自由放空回充）全部 `Result: pass`（0 穿模、0 异侧）**；RealityKit 渲染与 3.3× 眼孔特写审片通过 |
| **Phase 2.5** | 接入云端最新《BalloonSpace-3D 七族28态及物理成果统一交接包 20261227》，原生支持全部 7 族（Round / Donut / Treble / Notes / Bunny / Rabbit-cookie / Heart）新 GLB 四态交接包 | **已完成** | 统一走 `OpenBalloonPackage → ShellOpenSource → ShellOpenInflation → OpenBalloon → AssetShell → BalloonAVBD`（零分族特例）；7/7 族四态外壁容积单调通过；全部 7 族均完成实拍 12 帧实时无阻碍充放气目视审片（`Notes` 颈部过早鼓包已用通用初始颈部刚度护栏 one-shot 根治） |
| **Phase 3** | 实机/离屏 60/30 fps 提速验证 + 安全删旧（12 个退役求解器文件移入 `__deprecated/LegacyDynamics/`）+ 严格验签封版 + 更新 `Docs/Progress.md` 与 `Docs/Manual-Acceptance.md` | **已完成** | 8 核并行 `AssetSurface.mesh()` + 全局平衡延拓预测器将实时无阻碍步时从 `68.6 ms` 压至 `22.9–25.4 ms`（RealityKit GPU 实测 `101.8–106.3 fps`）；发布版 `BalloonBox.app` 与 `BalloonBoxProjectQuickLook.appex` `codesign --verify --deep --strict` 全过（零 `AVBDBench`/离屏符号编入） |

---

## 三、阶段工作日志

### 2026-12-27 · 启动与基线核验
- 核对 `main` 位于 `fbd0439`（产品验签提交 `8f4580f`），工作树干净。
- 已在 `main` 上创建只读标签 `baseline-pre-avbd-20261227`，切出开发分支 `refactor/avbd-3d-physics`。
- 已拉取云端 `BalloonBox-Physics-Refactor-Spec-v1.md`、`avbd_3d_spikes.py`、`spikes_verification_report.json` 及三族真实 12月4日 OPEN 交接包（Round v11 / Donut D20 v5 / Treble）至临时工作区（不入 Git）。
- 盘点现有管线发现：`AssetSurface.swift`（Catmull-Rom）、`RingGrid.swift`（三次 Hermite）与 `SubdivisionStencil.swift`（边界 4 点 `-1/16`）三处均存在负权重，Phase 0 的 `LoopUpsampler.swift` 将一并彻底清除，确保全族全边界 `NegW == 0`。

### 2026-12-27 · Phase 0 & Phase 1 完成与 3D 审片自检
- 完成零分配 Swift 6.2 `BalloonAVBD` 核心库（`WindingNumber.swift`, `LoopUpsampler.swift`, `ShellAssetV2.swift`, `GentMaterial.swift`, `HingeBending.swift`, `GasCavity.swift`, `SpatialHashContact.swift`, `AVBDSolver.swift`, `WorldV2.swift`）及独立离屏基准/3D 渲染工具 `Experiments/AVBDBench/`（不编入发布 `.app`）。
- 逐帧审片自检并自行打回修复的关键根因：
  1. 修正 `GentMaterial` 压缩区 `+2 J_reg^{-6} g_A g_A^T` 曲率 Hessian 项，消除压缩棋盘折皱。
  2. 修正 `HingeBending` 二面角梯度 `g2/g3` 符号取反缺陷（曾导致厚壁颈部在自由充气时反而向内收缩折皱），修正后 Spike 5 降至 `PT=0, EE=0, f89=0.061 mm/帧, med=7.18 ms/帧`，Treble 放空包裹自交降至 `0`。
  3. 修正 `ShellAssetV2` 测地排除 4 跳截断（改为 20 mm 完整最短路排除，覆盖 11 mm 细颈半周长），消除光滑颈部 4,333 对假自碰并提速 3×。
  4. 为 `StaticTriangleMeshBVH` 补全 O(1) Baerentzen–Aanaes 伪法线，并加入法向同向过滤与子步末内部道具防弦切抛光，Donut/Treble 包裹真实 `torus.usdz` 全程 120/120 帧在腔内、视觉零穿出、中位 `20.6–20.9 ms/帧`。
  5. 为 AVBD 自碰对偶乘子加入跨帧 warm-start 与 $C^1$ 光滑二次势垒，以及 3-DOF 整体平动粗网格加速（2-level Multigrid AVBD）。
- 全套 Phase 1 3D 渲染图与 60 fps MP4（三族全循环水晶四态、BX-52 大墙 vs 小棱角 + Tier-2 精修 50 iters `25.5 ms`、顶板自由颈、两球相抵 `16.26 ms`、遍历顺序不变性 `0.0000 mm`）审片通过，进入 Phase 2 应用层无损接线。

### 2026-12-27 · Phase 2 应用层无损接线与全套离屏验收全绿
- **无损接线**：
  - `SubdivisionStencil.swift`：替换 `-1/16` 边界 4 点权重为严格非负 Loop 中点 `(0.5, 0.5)`（`NegW == 0`）。
  - `AssetSurface.swift`：替换 Catmull-Rom 负权重样条为严格非负均匀三次 B-Spline（卷口线性缝合），彻底删除 5 层事后显示补丁（`fitSurface`/`fitMeshes`/`peerPlanes`/`meshPatch`/`SurfaceCreases.finish`），保留 Codable 兼容类型。
  - `AssetShell.swift` & `SceneDynamics.swift`：直接桥接 `OpenBalloon` 拟合的 SI 本构参数（`mu = stiffness * scale / restH`, `gentJm = max(shell.limit, 60)`）至 `BalloonAVBD.WorldV2`；实时回写物理壁厚 `thickness` 驱动水晶乳胶光学参数（BX-56/BX-61）；`SceneDocument.dynamicsVersion` 升至 `25`（无损兼容读取 v24）；接入 `PhotoPreviewDelivery.swift` / `SceneState.swift` 的 `.photorealistic` Tier-2 静帧精修通道。
  - `AVBDSolver.swift`：完善 `.box` / 解析 `.sphere` / `.mesh`（`torus.usdz`）腔内紧密包裹、非凸环孔防误拉、紧包围盒剔除（Treble 全套 BX-50 由 >8 分钟提速至 **1 分 39 秒**）及自由释放气球贴地静止（`0.00004 mm`）。
- **App 级全套离屏实测结果（`BalloonBox-Offscreen.app` Release）**：
  - `--self-check`：**PASS**
  - `--offscreen-layout-check`（悬浮面板、尺寸/锚点栏、Y 轴高亮、侧栏历史、命名布局）：**PASS**
  - `--offscreen-action-history-check`（多步撤销重做、分支、缩放、重开、暂停穿模恢复）：**PASS**
  - `--offscreen-prop-rigid-interaction-check Round-v11-OPEN.zip`（固定推盒、自由球撞击、97 mm 自由盒 360 帧 `0` 穿模、100 mm 自由球 360 帧 `0` 穿模、自由气球释放/撤销重做/v25 重开/贴地 `0.00004 mm`/重新固定）：**PASS**（58 s）
  - `--offscreen-round-open-check Round-v11-OPEN.zip ... torus.usdz`（MAX 顶固定盒 291 帧 `0/0` + 全部 8 项 BX-50 1,811 帧 **`0` 穿模、`0` 异侧**）：**`Result: pass`**
  - `--offscreen-shell-open-check Donut-D20-v5-OPEN.zip ... torus.usdz`（MAX 顶固定盒 172 帧 `0/0` + 全部 8 项 BX-50 1,028 帧 **`0` 穿模、`0` 异侧**）：**`Result: pass`**
  - `--offscreen-shell-open-check Treble-OPEN.zip ... torus.usdz`（MAX 顶固定盒 195 帧 `0/0` + 全部 8 项 BX-50 880 帧 **`0` 穿模、`0` 异侧**）：**`Result: pass`**（1m39s）
  - `--offscreen-photo-gpu-check ... --only open --layers --open-balloon Round-v11-OPEN.zip`（28 份 CPU/GPU PSD 与物体导出 `p99 diff = 0`，轮廓/卷口/双壁 `1.0000`，GPU PSD `193 ms`，水晶粉壁厚 `654 µm → 16.2 µm → 10.5 µm`）：**PASS**
  - 全部 RealityKit 渲染图（Round/Donut/Treble Normal & MAX、Donut/Treble 3.3× 眼孔特写、GPU 摄影成片）逐帧审片通过。

### 2026-12-27 · Phase 2.5 & Phase 3：全部 7 族 GLB 统一接入、实时观感打磨、清理删旧与严格验签封版
- **全部 7 族新 GLB 四态交接包原生支持（零分族特例）**：
  - 扩展 `OpenBalloonPackage.swift`、`ShellOpenSource.swift`、`ShellOpenCache.swift`、`ShellOpenInflation.swift` 与 `OpenBalloon.swift`，在 100% 兼容旧 2026-12-04 `.npz` 交接包的基础上，原生支持 2026-12-27 统一交接包的全部 7 族（`Round` / `Donut` / `Treble` / `Notes` / `Bunny` / `Rabbit-cookie` / `Heart`）四态 GLB（含 `MANIFEST.json` 识别、仅二进制重合点去重避免极薄双壁短接、`donut-d` 绑口单外壁放宽）。
  - Heart 与 Bunny 新 GLB 包均通过完整 BX-50（MAX 顶固定盒 + 8 项方块/`torus.usdz` 固定与自由工况）**0 穿模、0 异侧**实测。
- **全 7 族实时无阻碍充放气目视审片与观感/帧率修复**：
  - 在 `BalloonAVBD` 引入增量平衡延拓预测器（仅作用于非接触自由顶点，接触/局部施力/自由释放全量退回纯 Coupled-Gas AVBD，不冻结颈部、撤压靠纯弹性回缩）+ 无阻碍快通 + `AssetSurface.swift` 8 核并行无锁 CSR 精确法向计算，彻底消除 Round 的顶部极点凹陷、雪人屈曲与放空拉丝，并将实时全循环中位步时从 `68.59 ms` 降至 `22.87–25.41 ms`（RealityKit 上屏实测 `101.8–106.3 fps`）。
  - 在 `ShellOpenInflation.laplaceStiffness` 加入通用颈部初始刚度护栏（P 态 `z < 26 mm` 保持 `≥ 1.8×` 主体中位数），无需 Blender 一次性彻底根治 `Notes` 在 `D → Normal` 过程中的颈部过早鼓包（lump）；移除 `AssetShell` 重复 `2.8×` 鞍面加硬。
  - 完成全部 7 族（Round / Donut / Treble / Heart / Bunny / Notes / Rabbit-cookie）12 帧实时物理 RealityKit 接触表逐一审片，并复验 `--offscreen-prop-rigid-interaction-check`（0 穿模、自由贴地 `-0.0000056 mm`）全绿。
- **安全清理与正式版严格验签封版**：
  - 将 `Sources/BalloonBox/Dynamics/` 下 12 个已完全退役的旧求解器文件（`BroadCompression.swift`, `Contacts.swift`, `ContactsGeometry.swift`, `ContactsMesh.swift`, `Gas.swift`, `Material.swift`, `Mouth.swift`, `OpenWorldReference.swift`, `RingGrid.swift`, `SelfContact.swift`, `World.swift`, `WorldIntegration.swift`）移入 `__deprecated/LegacyDynamics/`（不入 Git）。
  - 构建发布版 `BalloonBox.app`（不含 `BALLOONBOX_OFFSCREEN` 与 `AVBDBench`，嵌入 `BalloonBoxProjectQuickLook.appex`），`codesign --verify --deep --strict --verbose=2`（App 与 Quick Look 扩展）及 `--self-check` 全部通过。

### 2026-12-27 · 主线对照审计加固、吸收 `7cdb1f3` 与合流 `main`
- 对照远端并行主线（`origin/main` @ `66a461f`）完成逐项源码审计并修复 7 处实检问题：
  1. **吸收 `origin/main` `7cdb1f3`**：`SceneState.swift` 保留同锚点同向连续调力已完成步，并分离单泵取消与场景待积分时间。
  2. **修复 v24 Round 存档迁移**：`AssetShell.migrateLegacyV24State` + `OpenBalloon.restoreDynamics` 自动将旧版 v24 `RingGrid` 缩减网格无损上采样至 v25 全节点网格（保留位置、速度、非负壁厚及 `inside` 道具列表）。 12月29日补记，读取入口另见[旧项目版本校验复核](../Scene-Document.md#充放气气球的连续物理存档)。
  3. **修复拖动释放连续性与固定道具残留速度**：`SceneDynamics.step` 采用两阶段释放（先完成最后一段扫掠再解除 `dragging` 与写入释放速度），`AVBDSolver` 清除固定道具扫掠后的残留速度。
  4. **根治 Round BX-50 放空自碰爆炸回归**：`equilibriumOracle` 严格限定于 `strictlyUnobstructed`，`SpatialHashContact` EE 通道补全法向锥剔除（`dot > 0.55`）与每点/每边/总量硬上限，Round 全套 BX-50 从 14.6 GB 内存飙升/49+ 分钟卡死降至 **2 分 20 秒**且 0 穿模 0 异侧。
  5. **消除并发数据竞争与静态精修隔离**：`solveColorSlice` 刚体冲量按 chunk 规约、自碰并行使用只读 `xColorRead` 快照；`refineForStill` 在隔离的临时 `WorldV2` 上执行，不污染实时状态；恢复历史帧时 `unobstructedSteps = 0`。
- 全套复验通过：`--self-check`、`--offscreen-layout-check`、`--offscreen-action-history-check`、`--offscreen-prop-rigid-interaction-check`（53.3 s）、`Round`（2m20s）/ `Donut`（1m27s）/ `Treble`（1m24s）全套 BX-50 + `torus.usdz`（0 穿模、0 异侧）、`Round` / `Notes` GLB 实时充放气审计（`25.44 ms` / `23.01 ms`）、`--offscreen-photo-gpu-check`（28 份 PSD `p99 = 0`）。正式版 Release `BalloonBox.app` 重新构建严格验签后合流至 `main` 并推送远端。
