# 2026-12-15接续状态

更新时间：2026-12-15。当前分支基点`f6f9ad8d7f4b1110f0e4090b107d188fb43838a4`，工作树有未提交改动；接手时先保留现状，不覆盖他人编辑。

## 本机发行版

- [BalloonBox.app](</tmp/bbx15-lifecheck/output/20261215-135754-44752/BalloonBox.app>)
- [发行ZIP](</tmp/bbx15-lifecheck/output/20261215-135754-44752/BalloonBox-0.1.0-macOS-arm64-20261215-135754-44752.zip>)，版本0.1.0，arm64，最低macOS 26。该版包含BX-62至BX-65与水晶材质相关主树改动。
- 回执`/tmp/bbx15-lifecheck/logs/release-receipt-9aba287a037b.json`：ad hoc签名严格校验与ZIP回读通过；SHA-256为`daa27c4799aa60f237d5572b5800dbcc395cfd9197d932084be82a12bd6f732c`，源码输入指纹`9aba287a037b4790fdf134a3e2822f70935515d57a45a5f7c56c30e6d3184942`。回执注明产品App未启动。

## 当前优先与协作状态

- 用户要求持续推进，本机发行后继续物理；人工与设备验收留到最后，不等验收再继续。
- 窗口与恢复的定向检查、快捷键模拟焦点检查已有记录，范围与待验项见下方。真实App上屏拖动、原生新建确认弹窗和实际菜单操作仍集中留待验收。
- 12:51用户要求本机与Dot对齐；物理任务于12:53安全停在交接点，等待云端结果，当前本机未并跑物理。

## 窗口、恢复与快捷键核对

- `/tmp/bbx15-lifewitness/result-9aba287a037b.txt`：顶部拖动区域命中检查通过；⌘W／⌘H由工作区本进程监听，隐藏时停止渲染并卸载视口与模拟时钟，恢复时重新挂载；已检查附属sheet与父窗口关系保持。此为定向窗口证据，不是发行App上屏操作验收。
- `/tmp/bbx15-resumeproof/log/run-20261215-134133-37641/output.log`：具名与未命名项目在新进程恢复最新修改；两次恢复附件写入仅保留最新照片附件；具名恢复未改动源`.bbproj`。这是生产恢复流程的新进程检查，不是实际退出并重启发行App的验收。
- `/tmp/bbx15-keys/shortcut-report.txt`：注册快捷键保留、视口焦点、原生文字框和旧自定义绑定优先均已在独立模拟键窗口核对。窗口未呈现，键盘焦点由测试子类模拟；实际macOS前台按键分发、真实菜单和设备操作仍待验。

## 已核实

- **三族同场项目：**[同场成片](</tmp/bbx15-crystal-proof/showcase/revision2/output/crystal-three-families.png>)呈现Round透粉、Donut透蓝、Treble透黄，使用三款真实Normal OPEN网格，原尺寸与壁厚不变；[可重开的项目](</tmp/bbx15-crystal-proof/showcase/revision2/output/crystal-three-families.bbprojgz>)写入操作及背景内嵌后回读通过。记录见`/tmp/bbx15-crystal-proof/showcase/revision2/provenance.md`。
- **D84及旧项目：**`/tmp/bbx15-crystal-proof/revision3/`有Donut Normal透粉、透黄、透蓝、MAX透粉，Round Normal/MAX透粉及Treble Normal/MAX透黄图。Round旧项目同进程打开、已有对象原材质保留、Round新OPEN默认透粉等检查通过；完成标记为`legacy-project-check.done`。Donut N粉色在240×320同帧8位RGB CPU/Metal输出一致，平均及最大RGB差异均为0。证据与输入、输出哈希见`revision3/donut/`、`revision3/round/`、`revision3/treble/`及`revision3/log/`。
- 原实物图片、用户提供GLB归档、SHA-256及使用边界汇总见[材质参考记录](</tmp/bbx15-crystal-refs/README.md>)；人工验收中使用的三款OPEN源包见[本机原件目录](</tmp/bbx12-verify/originals>)。
- **内置心形工作区材质：**`/tmp/bbx15-viewproof/viewport3/out/`含RealityRenderer输出的透粉、透蓝、原外观、撤回和重做图及实体组件记录。修正后两层排序、材质状态和撤回重做均通过。该组由独立RealityRenderer捕获，不是BalloonBox App窗口截图；窗口内人眼观感仍按[人工验收](Manual-Acceptance.md)检查。
- **设备样例：**`/tmp/bbx15-photo/current/latex/`的HEIC和PSD是红色乳胶旧样例，用于HDR、景深锁屏和Photoshop验收，不作为水晶乳胶证明。HEIC、PSD离屏结构回读已有记录；HDR屏幕、iPhone锁屏及Photoshop编辑待用户实机查看。

## 物理待续

- 隔离v3诊断构建见`/tmp/bbx15-integration/logs/20261215-121948-23200/receipt.json`：签名严格校验与self-check通过。候选源和17个修改文件清单见`/tmp/bbx15-local-merge/upstream-merge/source-v3-HANDOFF.md`、`physics-v3-paths.txt`。17是修改文件数；这不是已合入主树的产品改动。
- 平行棱修正版Round 0.7米板到200mm后，`/tmp/bbx15-newton/receipts.RZm3xs/raw-slice-001.json`记录到达目标且求解收敛；末段无阻尼Newton位移小于1μm，归一残差为0.000981958。见该目录的`log-swift/`与准备记录。此结果不代表整体物理工作完成。
- 全网Swift绘制检查为0穿入、无翻面，检查回执在`/tmp/bbx15-newton/receipts.RZm3xs/log-swift-inspect/`。检查摘要同时报告`crossings=0`、`flippedOrDegenerate=0`。
- 0.02N局部力问题已定位：0.1秒时限在solver迭代前耗尽，实际迭代次数为0。两项修正已合入`/tmp/bbx15-integration/shell-dent-v4-source`，尚未验证、尚未合入主树；不能据此宣称局部力或物理完工。

## 下一步

1. 按12:53交接点继续物理协作；接收云端结果后对齐，不在本机并跑。局部力补丁验证及物理整体完成仍待处理。
2. 物理工作完成并更新发行版后，从[人工验收入口](Manual-Acceptance.md)一次完成真实App、菜单、设备及人眼验收。
