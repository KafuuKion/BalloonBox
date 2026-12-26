# 2026-12-26本机接续（约17:00核对）

## 本机首发与验收边界

用户授权恢复本机工作，停工时限为北京时间2026-12-27 04:00。首发源提交`9d77f35cfaf473d98996f7d1b1f043bc2ce8a02f`，版本`0.1.0`、arm64、最低macOS 26、本机ad hoc签名。新版[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-162015.Nz7s2Q/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-162015.Nz7s2Q/BalloonBox-0.1.0-macOS-arm64-20261226-162015.Nz7s2Q.zip>)、[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-162015.Nz7s2Q/build-receipt.txt>)已持久留档。App树与候选逐项相同，ZIP摘要与回执一致；BalloonBox和Quick Look严格验签，ZIP严格回读通过。应用未启动。上一轮水晶与高光已验收；7个产品源码差异未改气球材质或摄影着色。12月19日旧版发行链接保留在历史接续文档。

## 当前物理结果与决策

- **round08cap：**临时简化接线，使用原生SceneState和恒定2L/s。1286帧，40.75秒实际运行推进21.43秒模拟时间；箱内方块无穿越、无脱腔，回充最大上跳0.275mm，暂停抬起42mm后恢复差0mm。Normal侧视仍有颈部双峰副鼓包，已看侧视，不合入。
- **m10pairs：**Donut 0.02N残差1.7641e-5N，低于目标1.9307e-5N，达标；Treble残差1.295N，高于目标1.7179e-5N，未收敛。Donut与Treble板压虽到MAX并执行持压、撤板时序，残差分别157.07N和1,056,137.23N，均未通过恢复验收。Treble远邻双层存在穿越，局部证明未通过。m10pairs不合入。
- **当前方向：**继续整体弹性恢复与双层远邻防穿；不合入round08cap或m10pairs的临时候选。上屏成像与物理验收仍待。

## 离屏交互结果

drag03的Round v11同次按住接触换向覆盖66次输入，几何偏差中位数从0.298mm降至0.030mm。数据来自CPU侧离屏网格，实际屏幕呈现仍待。全量说明和复算见`R/2026-12-26/build/candidates/drag03/drag-summary.md`。Manual-Acceptance保留真实上屏的同次按住换向，以及主光、补光行按住Delete检查。

## BalloonSpace参考与依据

用户只建议参考BalloonSpace版本；版本由项目固定并只读归档。当前参考为v2.0.1 build177，提交`815efb917f0dfa2b4bfa7a6d153df0e64ff01331`，固定导出`/tmp/bbx26/bsref177`。旧v2.0.0 build176提交`6162bdfceced0da8692d777fa72ff194d0325f4e`已不在对象库；旧版本同源代码提交为`422ec2322d8722de28c2c0fa825faedffaf2c126`。读取范围和差异见`R/2026-12-26/inputs/bs-reference.md`。这里只参考结构，按BalloonBox的3D物理量核验，不直接套2D参数。

依据入口：`R/2026-12-26/build/candidates/round08cap/scene/round/progress.txt`、`R/2026-12-26/build/candidates/m10pairs/membrane/README.md`和`R/2026-12-26/inputs/bs-reference.md`。不在当前入口重复历史日志；安全停工前保全输入、候选、日志和退出回执。
