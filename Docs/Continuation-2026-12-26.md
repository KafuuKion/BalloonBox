# 2026-12-26本机接续

## 授权与基线

用户12月26日指示：「恢复，12月27日04:00前安全停工」。本机物理续研已恢复，须在北京时间2026-12-27 04:00前停下并保全输入、快照和回执。R=`/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox`，本轮归档在`R/2026-12-26/`。12月19日基线为`0edeb72`，产品源码基线为`4a98e778938229b6bef9e73e4e6735db036e4756`。native26于15:16完成460项与8项SHA-256校验，回执为`R/2026-12-26/build/bbx20.verify`和`bbx19-support.verify`。云端4a备份`base-c8521ae740c6.gz`内`BalloonBox-4a98e77/`共435个Git条目（含符号链接），已逐项核对与4a98e77相同。

## 代码与实测

- 已提交`18be90c`（工作区预览与帧诊断）、`fff0aca`（V17与hold-clear）、`b7790c9`（灯光列表按键重复事件）和`ba464f4`（按住拖动重采样）。
- round01已完成编译运行：实际求解5.48秒，53步只推进0.294秒模拟时间。气量15.240L时连续接触的下一步只证明到76%；末步未接受，该步也未计入53步，随后停止，未到D。m1已签名编译完成，m1和native01冻结快照已生成。
- `native02/sample/log.txt`六种保存副本场景均保持A并重开B。GPU晚到序列是模拟样本，不代表真实GPU呈现。
- `native02/clear/log.txt`自然清空到D和Normal通过。`native02/fault/log.txt`两次故障注入均拒绝；内侧拒绝保留旧墙与承托，并按中点发起续做工单；外侧故障也被拒绝。
- `native03/v17-write`、`v17-missing`、`v17-read`三个独立进程使用Donut P r866原夹具的同字节等效场景通过。write阶段只改名，未测离线；missing和read阶段分别核缺件与离线回读。Donut P r866原USDZ及原fixture已核对，未找到f53旧档。
- `native02/drag/round/progress.txt`与`drag02/drag/round/progress.txt`记录66次同一按住过程的方向换向，均为离屏回放：膜更新9→39，首膜等待298→136ms、换向299→69ms、松手后收敛143→51ms。未核真实上屏成像。
- `PhotoLightListControls.swift`已编译，未实测真实按键。

## 物理状态与未完成项

- 12月19日Round Gamma结果为零穿壁、零脱腔；D态粗腔11.246L、静置后9.686L，Normal后粗腔16.328L、物理气体15.441L，尚未实现气压抬升。round01当前也未到D。
- Donut与Treble内膜接缝调整后有相交；原0.02N试验14秒未收敛，`m1/live35`两族持续施力35秒仍未收敛。`m1/archive`旧局部坐标配对检查发现真实新穿越，另首段4/4、次段8/8归档区间获得证明。
- `m1/treble`和`m1/donut`板压各运行约100秒未到MAX，压板仍在，持压验收未完成。round02与m3等待接续。实际界面成像和完整物理验收仍待。

## 归档与下一步参考

云交接5份非空原件已逐字节存入`R/2026-12-26/cloud/`，SHA-256清单为`R/2026-12-26/cloud/SHA256SUMS`。native02、native03、m1和drag02回执位于`R/2026-12-26/build/candidates/`。

用户15:35建议只读固定导出`/tmp/bbx26/bsref`，参考BalloonSpace最终版`v2.0.0 build176`、提交`6162bdfceced0da8692d777fa72ff194d0325f4e`：比较位移子步、投影和推离速度分离，保留3D物理量。该导出只作参考，不改写BalloonSpace工程。
