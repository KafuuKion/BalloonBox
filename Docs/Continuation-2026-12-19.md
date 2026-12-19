# 2026-12-19接续状态

## 20:04物理重构暂停

用户最新指示：为其他项目留额度，暂停物理重构，等待明确恢复。Git生产基线`4a98e77`，文档基线`a53118b`，本轮试验未合入，旧发行保留。候选原件及校验清单位于[暂停资料](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/physics/paused-2004/>)，各线入口：[Round](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/physics/paused-2004/bbx20/round/README.md>)、[Donut和Treble内膜](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/physics/paused-2004/bbx20/shell/HANDOFF.md>)、[Treble压板](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/physics/paused-2004/bbx20/join/HANDOFF.md>)、[独立去恒力试验](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/physics/equilibrium/README.md>)。

- Round Gamma零穿壁和脱腔，但D实际粗腔11.246L，静置后9.686L，未充分包裹；Normal后粗腔16.328L、物理气体15.441L，尚未实现气压抬升。`shared`联立求解源码及探针尚未编译；恢复后先按Round交接修探针并做最小验证。
- Donut和Treble卷口接缝调整后识别到内膜相交，活动内膜0.02N试验14秒仍未收敛，`candidate-inner-live.log.summary.txt`退出码1反映两族未收敛；拾点、重开和卸载单项通过。卷口与活动内膜为不同部分。恢复后先按内膜交接复核归档、长时观察和精确接触。
- Treble组合压板试验32秒未达MAX即超时撤板，未完成持压验收，撤板后求解器返回crossing，不能视为已发布穿墙，并出现跳变；先修触发并查原因。独立去恒力试验两族达到MAX并持压4秒，求解仍未收敛，撤板墙面单次大幅更新；其结论与组合试验分别记录。

持久根中`bbx20/`对应`/tmp/bbx20`，`bbx19-support/`保存`/tmp/bbx19`的必要脚本和入口，各自有`SHA256SUMS`。恢复时如`/tmp`已清除，从`4a98e77`以`git archive`干净重建隔离树，覆盖持久资料中的候选源码和诊断，勿复用不存在的旧对象；有效拟合缓存在[fit-cache](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/fit-cache>)，三族原件在[originals](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/originals>)。恢复后单次单项、2核低优先级、4-6GiB限载；诊断不编入产品。


更新时间：2026-12-19。产品源码本地提交`4a98e778938229b6bef9e73e4e6735db036e4756`，上次远端基点`d676b993c05d5c6911d2b7bb540b17c8903aafa1`。

## 本轮接续

统一构建和新版发行已完成，发行入口见下方。

- Round腔内自由方块：稳态承载及原位暂停恢复已修复。第四轮离屏重链观测：回充第943帧最大单帧位移29.384mm；Normal后600帧最大1.363mm，原位恢复120帧最大0.0103mm。暂停时挪动后恢复，第85帧首次承载上移32.387mm，第102帧再次失去支撑，120帧观察结束时尚未重新建立。以上均无穿越和腔外。膜和方块一起按细时间步运动的实验尚未接入产品，实时耗时仍是限制。见[承载和暂停记录](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/inside-fix/continuation/live/receding/README.md>)、[共同推进实验](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/inside-fix/continuation/live/README.md>)。
- Donut细膜：产品端点搜索在旧候选中自动发现真实新穿越；两条归档运动的12个闭区间获得证明。四组28盒的候选配对和未证输出与既有回执一致。发现真实新穿越后拒绝该候选，更短步未证时保留前墙；使用前一次形状作为起点的普通求解仍可能未能证明安全，并继续粗膜求解。这些检查不涵盖应用完整轨迹。见[运行核验](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/donut-next/runtime/README.md>)、[细膜判断](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/donut-next/runtime-proof/README.md>)。
- OPEN三族局部施力：生产射线拾取、编辑命令、撤回重做、保存重开和清力回基线的离屏路径通过。Donut和Treble处于同一气量和同一施力条件时，若检测到新的穿越而缩短步长也未能证明安全，保留当前形状并停止重复求解；改变力、充气或拖动后会继续求解。长测中两者显示网格停止变化，均未达到平衡，实际操作体验待验。见[施力回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/open-force/final-assessment.md>)及[静置回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/open-force/stationary/stationary-long.log>)。
- 无压充放气侧视图：[Round](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/cycle-contact/round-side.png>)每步采样；[Donut](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/cycle-contact/donut-side.png>)和[Treble](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/cycle-contact/treble-side.png>)每12步采样，不能据此判断逐步跳变。见[结果说明](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/cycle-contact/结果说明.md>)。
- 宽板带地面分段实测：Donut和Treble从Normal分24段至MAX，随后持压、移板及回Normal。Donut第二次持压收敛；Treble持压仍未收敛，两者移板后回Normal恢复初始位置。该局部求解使用每段2秒预算，未复现连续操作，亦未覆盖三角面穿越。见[带地面结果](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/cycle-contact/floor/结果说明.md>)。
- 清理核对保留三批恢复和审计材料，根目录`.DS_Store`移入回收站。见[清理记录](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/cleanup/README.md>)。

## 本机发行

[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/release/20261219-192615.BRfq1U/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/release/20261219-192615.BRfq1U/BalloonBox-0.1.0-macOS-arm64-20261219-192615.BRfq1U.zip>)、[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/release/20261219-192615.BRfq1U/build-receipt.txt>)。Apple silicon、macOS 26及以上，本机ad hoc签名，包含自由内物稳态修复。215项输入中Quick Look构建脚本仅增加编译线程限制，其余源码与冻结版本一致，App和Quick Look严格验签及ZIP回读通过。ZIP SHA-256：`c1de8810aab915e6b1eb82cdf8e1ddc10c67e108c486bc1905598b9a0550cf40`。人工及设备验收见[人工验收](Manual-Acceptance.md)。

正式包复制后使用独立Bundle ID和签名，并隔离当前用户恢复目录进行启动检查：应用成功启动并正常退出。启动配置`hides=true`，返回`hidden=false`，启动隐藏未通过；应用内⌘W和⌘H的隐藏恢复另有实测。见[启动检查回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/release/20261219-192615.BRfq1U/hidden-smoke/receipt.txt>)。

## 实现与材料

- `SceneState`恢复暖墙时会按对象核对显示墙的revision，避免同姿势、同气量下旧缓存误挡；恢复和复核均通过离屏检查。`ShellDent`已修复求解预算前置耗尽及取消时机。
- 12月15日临时目录已失效。三族原件位于持续目录[/原始气球交接包目录](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/originals>)，`/tmp/bbx12-verify/originals`只是临时软链，已全量校验：Round SHA-256 `d4964d3c507c7f9a9ed36f3e9b36def2d088348cff69bc34f5fbab9fc04642a1`，Donut `21b1adc9cf6199be81af5ac1cace729574971c051111b9fdec0f4158b5fc9aaf`，Treble `3c60a969ac1eca77fc9233c86acae955d604d8dbee6742e0ecba95f569f9de84`。

## 已核实

- V20实测JSON为422319字节，压缩重存后内容精确一致。错件被拒绝，同字节重关联副本通过；范围仅为文档编解码和glTF资源身份，不代表完整项目打开流程。合成V22样例通过回读，历史V22原件缺失。
- 原生首步预算100ms，首轮准备后的实测时点为125ms，未取消时接受1次，移动70.634µm，尚未收敛；组装和CCD两处取消均零接受。
- Round v11 #11真实Mac窗口渲染：281帧、59.99 FPS，最长帧16.667 ms；3次膜更新后收敛，非零反力持续受载4.684秒；求解请求在途总计0.450秒，两者起止时间并非严格一致。暂停/撤回通过SceneState路径检查，持续拖动另经真实窗口测试。
- D84原始iPhone照片读回3024×4032、10-bit HDR与辅助深度；PSD已生成四层。原判定使用跨焦内焦外区域全框RGB相同，因而不成立。186个RGB变化中146个失焦、40个合焦；3600点σ复算一致，2338个合焦点覆盖差异为0，见[逐点结果](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/acceptance/matte/joined.json>)。iPhone与Photoshop实机验收仍待完成。

- SwiftUI主窗已修复AppKit末窗自动退出导致⌘W/⌘H结束进程，改为保留隐藏窗口；文件、编辑和工作区操作按实际key窗口及忙碌、附属面板状态转发。
- 诊断程序真实前台通过本进程AppKit事件核验：⌘W与⌘H后视口和时钟均按1→0→1恢复，选择与对象保留；普通及隐藏状态⌘Q、红色关闭按钮仍退出。文件菜单、⌘Z、⌘⇧Z、原生输入撤回和F6通过；⌘N取消、不保存，以及进入保存后取消均保留预期状态。
- 系统保存面板测试直接调用NSSavePanel.ok触发NSGenericException，真实点击待人工核验。测试仅注入选取URL的返回值，其余生产保存落盘188383字节，新建后经真实打开入口复原对象、位置和选择通过。各修复阶段的诊断版[窗口回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/window/README.md>)已持久保存。
- 三族无压具下以真实生产advance逐步执行D→P→N→MAX→D，均达到目标且气量方向一致，首尾排空最大顶点差为0m；预设经项目读回，切色后状态撤回和重做读回一致。四态图显示D/P偏不透、N/MAX透色，MAX时Treble上孔变窄；材质和卷口细节仍需人工验收。实测范围不含复杂带压具全行程及每一中间帧的视觉稳定。回执：[Round](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/cycle/output/cycle-0.txt>)、[Donut](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/cycle/output/cycle-1.txt>)、[Treble](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/cycle/output/cycle-2.txt>)。
- 偏轴固定工况已通过。连续运动时实时求解及复杂带压具的全行程尚未获得全面结论。

## 后续原始资料复核

- 此前Round配对实测使用源码`11f8bdff453055b3ed67c71a3a11394970140e58`，修复显示网格与版本分读，5项实网格回归通过。两次Mac窗口复核分别有264和263帧配对，首个实际对应项为drawable ID 221（获取序号79），反力7.86135888mN；每次各41个过渡帧不报读数，移球后的4帧旧网格均无读数，撤回及隐藏恢复检查通过。GPU读回同一网格缓冲的附加标记。关闭诊断标记后5秒实际呈现301次，59.9997 FPS。云端第5批历史结果未消费，本机为新回执，原用户界面不增加读数。此项与上面的59.99 FPS测量分开，见[原始Round资料](https://drive.google.com/file/d/1I7sWtQGDEDTB_m7k_KYlOFs5wIKQotUt/view)及[本机复核目录](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/round>)。
- Donut旧#1是历史候选终态，报告两套坐标各新增310对穿越，总数减少20对；本机独立核实其中一对新增穿越，旧#1不可采纳。同历史气量下，将历史D7偏移映射到本机基底后，显示基底4159点不同，最大1.978735mm；物理基底4127点不同，最大0.040467mm。共同起点余力为66.674728mN，#682、#869、#726及#682＋#869的余力变化分别为-0.416581、+0.020101、+0.068384、-0.396354mN，#682单点在本机的余力下降优于双点。历史双点候选有细网格连续碰撞证据，余力从50.681降至50.156mN。本机映射四组均通过组装准入及粗网格连续碰撞检查，属于敏感性对照，这四组的细网格路径尚未重新验证，也无平衡收敛结果。见[复核记录](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/donut/README.md>)、[同气量结果](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/donut-force/README.md>)、[旧#1原件](https://drive.google.com/file/d/15eN4s_FSfAZkF-yRA-SaBhNLzZ9-1abr/view)和[双点候选](https://drive.google.com/file/d/1tB7vP9dwtQ_ABPs04JUc3RXSPw5HzzTh/view)。
- Donut两段在同一历史气量下的残差如下，均未收敛。本机采用映射后的基底和独立诊断App进行只读对照。历史原始回执与本机结果分别见[首份父包](https://drive.google.com/file/d/1lHeasCwgVmUWB8r5RSK2UPulU0ObRiDH/view)、[第二段原件](https://drive.google.com/file/d/1JKrk-Nq-f4QuiAifXK8cNrTYgmP9iSQb/view)和[本机对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/donut-next/chain/README.md>)。
- Donut共享轴路径：此前4个盒子的原证明仅在各自盒内复用；每次按当前顶点运动范围重新验证分离轴，缓存只提供尝试方向。Python/NumPy在同一路径的两种坐标间共享索引，本轮按当前输入重新求证。本机928,817次面片对、90,340次受影响面复核，云端为928,790次面片对；索引和求证合计1.785秒，不含映射、读取及额外核查。旧#1两坐标指定配对经GMP回退和精确检查，确认为已知穿越。原件：[共享建议轴包](https://drive.google.com/file/d/1x9VHILchtKYIwBqT6am6b92YAlg9arMg/view)、[Swift原件包](https://drive.google.com/file/d/11TKOuPu3DT-Q7ZFAh8iLzG5lA9zmG-VY/view)；[共享索引回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/donut-next/axes/bench/README.md>)、[Swift原件复核](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/donut-next/axes/swift-review/README.md>)。Swift原件34项测试通过。
- 独立纯Swift实验版在相同输入、运动范围及证明任务下，按两条路径、两种坐标分别建4个索引，自行寻找面片对并选轴；28项结果与共享轴路径逐键相同。旧轴796,373次尝试中1,100次失效并重新选轴。索引0.199秒、求证0.548秒，合计0.747秒，不含读写和运动范围构造，不能推算App帧率。记录见[本机Swift索引复跑记录](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/donut-next/axes/native/README.md>)及[纯Swift验证器](../Experiments/FiniteTriangleContact/StrictWitness/README.md)。本轮实验不改变App；保守轨迹输入、完整精确回退及求解收敛仍待补齐。

  | 状态 | 历史Swift回执mN | 本机映射mN |
  | --- | ---: | ---: |
  | 真实前驱 | 50.127908 | 66.256813 |
  | 第一段 | 44.999453 | 62.570772 |
  | 第二段 | 39.863777 | 59.107987 |

  本机细膜检查覆盖两段及两种坐标的24个连续区间和4个终点，全网格与局部记录一致，受影响面无退化或未核项。累计928817次面片对检查含跨查询重复。局部及全网格检查器累计耗时12.855秒和18.357秒，仅为检查器调用，未含准备及索引构建，无GUI，不能推算App帧率；云端回执使用不同坐标基底。见[本机CCD回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/donut-next/ccd/summary.json>)。两段影响范围分别为1481点、3175面及1529点、3255面；第二段新增481点中native实际变化398点、fixture变化362点。保护区位置和法线无变化；位置掩码外法线分别变化104和97点，法线不可套用位置掩码。见[影响范围](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/donut-next/scope/README.md>)。

  修正后的隔离索引原型完成4个本机真实已认证区间的复用测试，仅限各自证盒内；单ULP外扩、跨坐标或跨段新增影响范围均转冷检查。证明须绑定拓扑、坐标空间、影响范围和检查规则。原包28项为历史回执读取，见[缓存复核及回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/donut-next/index-review/README.md>)和[索引原件](https://drive.google.com/file/d/1EGZNTy5IjtUYlf6zIwgo4rb0n8UG6wEK/view)。
- Round第929帧恢复后的十段延拓在第4段出现集中跳动。进一步细分时，从低处解增加0.0025L仍上移23.162mm；在同一14.976136L、相同载荷与横向姿态下，两条路径得到的承载形相差23.137mm方块高度和26.414mm膜顶点位置。这是竖直可动的静力接触解，跳前横向反力仍为自重的8.70%，且未保存膜与方块瞬时速度；应先查14.978636L附近原承载解是否仍存在且稳定，不能将两份静力解直接作运动插值。见[动力学前提](../../../../.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/inside-fix/continuation/motion/README.md)。上述旧版静力分支的实际动态和稳定性待验证。见[细分与保存状态](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/inside-fix/continuation/refine/README.md>)、[反向对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/inside-fix/continuation/reverse/README.md>)及[十段结果](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/inside-fix/continuation/segments/README.md>)。
- 旧Linux `.bbstage`深度修正提取器已用本地自建样本验证读取和拒绝条件；真实历史项目尚缺。Linux整线继续暂缓。见[本地记录](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/legacy/README.zh-CN.md>)和[原始资料](https://drive.google.com/file/d/1U-wPWkU_IMNSka05NBN2iAi-q6acfXQ7/view)。

- 旧版`43a493d`中，Round气球内自由方块在放空包裹、回充后曾反复弹跳，旧复核记录充气单帧39.494mm跳动及Normal后约33mm的重复修正。正式接触延续修复的离屏重链检查中，571帧放空包裹、950帧回充释放及后续240帧均无穿墙或腔外；最后120帧最大单帧位移0.034mm。抬离内壁后墙恢复，松手落回后获内壁支撑。充气首次29.59mm跳变和Normal后首次32.42mm跳变仍存在，前台观感待验。见[修复及验证记录](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/inside-fix/README.md>)。

首选[同场成片](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/light/key3fill1_3/crystal-three-families.png>)及[带预览示例项目](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/light/key3fill1_3/crystal-three-families-with-preview.bbprojgz>)使用主光相对强度3、补光强度倍率1.3，补光配比不变；[光照对照页](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/light/compare.html>)可并排比较；用户可调整或还原初估。原背景附件未修改，SDR导出映射有变化，全局默认未改变。

## 依据与复跑入口

- Drive资料：[BalloonBox资料索引](https://drive.google.com/file/d/1_NOGZlExjMJgYZB2LjWqJw59CKgV-Q3Y/view)。三族OPEN原始交接包分别为[Round v11](https://drive.google.com/file/d/1SghVKyBfgP9KMDch819uvJaW0OBiwWqV/view)、[Donut D20 v5](https://drive.google.com/file/d/1pyuEQ7o5wd5s7WU2shpGm__9Z_n0qDMp/view)、[Treble](https://drive.google.com/file/d/1XPnlr6Blp_MDOx9xugaz1xFCEocc_VKw/view)。另有[D84 iPhone 15实拍原片](https://drive.google.com/file/d/1Cl88pPRD9AFHJroI4n-NiQhILKXuk844/view)、[V20项目](https://drive.google.com/file/d/1aEa6hizSzR_oml2tPz0Tjoobh5M3eiB4/view)、[Round物理证明](https://drive.google.com/file/d/1h4aYmc6izZx-PNmpFdM6bhtkoi0sYrCI/view)及[兼容性包](https://drive.google.com/file/d/1aIocc_qdr9KXt5dPt6mSb9ENEAcLdHWk/view)。
- Round偏轴真接触交接见`/tmp/bbx19/contact/HANDOFF.md`与`MAC-VERIFY.md`。现有诊断复跑入口和边界以HANDOFF为准。
- 持续证据目录：[2026-12-19](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/>)，其中acceptance、evidence、inputs各有SHA清单。
- 真窗口AppKit发送侧向鼠标拖动、暂停、退净及撤回复核：两次移入54.53/59.24 FPS，退净59.73/59.90 FPS；首次主线程485ms、尾声0.46秒无新呈现，复测最长帧间66.67ms。
- 已修复手势过期，并将同一结果只读取一次后再进行内物和投影验证。
- 原生两次启动使用同一独立目录，第二次保留第一次的球体和位置，且仅有一份Current.json。
- [同场预览项目](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/preview/crystal-three-families.bbprojgz>)保留同场景和内嵌照片的原字节，增加实际产品预览编码的960×640快照；[报告](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/preview/report.txt>)记录有无预览两种回复均构造成功。系统`qlmanage -p -o`在ExtensionFoundation异常退出，Finder待实查。
- Openize人像首次重开帧有差异，后续同配置三组逐像素一致，首次问题保留。

## 待验

人工及设备检查见[人工验收](Manual-Acceptance.md)；连续运动求解和复杂带压具的全行程仍需核验。
