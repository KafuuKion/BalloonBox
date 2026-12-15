# 2026-12-12接续证据

## 12:26安全停工

12:21剩余额度23%，12:26升至100%。按用户本轮要求停止全部工作，不自动恢复。以下构建及待续描述以本节为准。

- 12:19:50源码快照`/tmp/bbx12-main/limited-product-source`包含连续碰撞修复和Round最近成功拟合复用。产品优化构建12:26:30中止，无新版包；日志`/tmp/bbx12-main/limited-product-logs/stop.log`，11:04签名版保留。
- 12:02诊断版`/tmp/bbx12-main/low-debug/BalloonBox-Offscreen.app`及同版对象、`low-source`通过签名自检，不含上述两项后续修复。
- 三族限算力缩放、普通与gzip联合重开通过，1944次采样峰值1.002核，已正常退出，见`/tmp/bbx12-scale/workspace-probe-limited.log`。公开VRMA导入、暂停、撤回、冻结、重开及`_MainTex`七帧等价通过，见`/tmp/bbx12-fixtures/latest-run/`。
- 0.7米粗膜190到200毫米已有前缀及CCD单步结果：旧报错，新版保留中间结果，到位仍待核对，见`/tmp/bbx12-motion/ccd-700mm/`和`continuation/`。旧Donut双压具未再次开启。
- 最新12:00备份`/tmp/bbx12-preserve/2026-12-12T12-00-19+0800/`不含之后两项修复，以主树及12:19快照为准。

## 构建与范围

- 工作树基点为`main`的`f6f9ad8`，保留未提交修改。11:02快照诊断debug位于`/tmp/bbx12-main/final-debug/BalloonBox-Offscreen.app`；11:04快照诊断release与产品版分别位于`/tmp/bbx12-main/final-release/BalloonBox-Offscreen.app`和`/tmp/bbx12-main/final-product/BalloonBox.app`。三者已构建并签名，最终产品及Quick Look签名核验通过，诊断release自检通过。日志在`/tmp/bbx12-main/logs/`。
- 11:04 release不包含之后的续算补丁，后续源码仍需类型检查与构建。11:16增量编译中止后，11:02的195个目标对象缺75个且模块已更新，不能直接替换8件混链；完整应用不受影响。`/tmp/bbx12-preserve/limited-typecheck-msid1a35/status.txt`记录4件定向类型检查因全机空闲降至0.49核自动停止。可复用11:02探针启动器与共用缓存；`BBOX_DIAGNOSTIC_WORKERS`需新构建才生效。该构建已中止，三族尺寸重开测试已通过，见顶部停工记录。
- 备份`/tmp/bbx12-preserve/2026-12-12T11-37-03+0800/`不含此后的文档更新。 后续备份位于`/tmp/bbx12-preserve/balloonbox-followup-10idjslc`。

## 11:04后的源码与本轮执行条件

- 固定压具失败状态改为临时记录；气量没有严格中间值时停止重复提交，重开时成对恢复障碍物与工具ID。源码静态复核及待实测交叉操作见`/tmp/bbx12-intent/retry-review.md`。
- 倾倒扰动只在合法且取得进展或已收敛时采用；宽板离板与再接触的记录仍属未收敛迭代，见`/tmp/bbx12-shape/wide-board-hold-audit.md`。0.7米板投影结果的粗墙与显示三角面仍需分别检查，见上述续算复核。
- 诊断并行限制已合入20处同步循环，独立小样检查1、2工作线程及嵌套与取消通过；记录见`/tmp/bbx12-solve/limited/check/recovery.log`和`merge-receipt.txt`。需新编译诊断版才能使用。
- 缩放探针的后台启动及采样保护见`/tmp/bbx12-scale/LAUNCH.md`。局部施力隔离候选的载荷、锚定检查及待验证范围见`/tmp/bbx12-local/STATIC-REVIEW.md`，尚未合入主树。
- 本轮用户要求后台优先、避免占满所有性能，并允许必要的计算适度激进执行。全机空闲启动门槛已取消，改限制任务自身用量；此前手动停止的必要探针可限算力启动，用户再次手动停止后不自动重启。本轮已恢复少量计算，额度检查间隔约5分钟。

## 原件与夹具

- Round v11、Donut D20 v5、Treble三份交接包在`/tmp/bbx12-verify/originals/`，四态与清单核对记录见`/tmp/bbx12-input/originals-inventory.md`。视觉端点验收范围见需求BX-42、BX-43。
  - Round：32,453,278字节，SHA-256 `d4964d3c507c7f9a9ed36f3e9b36def2d088348cff69bc34f5fbab9fc04642a1`。
  - Donut：90,987,619字节，SHA-256 `21b1adc9cf6199be81af5ac1cace729574971c051111b9fdec0f4158b5fc9aaf`。
  - Treble：56,558,052字节，SHA-256 `3c60a969ac1eca77fc9233c86acae955d604d8dbee6742e0ecba95f569f9de84`。
- Donut、Treble拟合缓存位于`/tmp/bbx12-common-fit/`，使用时按原件指纹和派生版本核对。深度照片、VRM原件、动作及合成夹具的来源和回读记录见`/tmp/bbx12-fixtures/README.md`。
- 腔内环面测试件`/tmp/bbx12-input/torus.usdz`由程序生成，系统USD检查及回读通过，说明见`/tmp/bbx12-input/torus-README.md`。旧Donut P r866 USDZ按正式GLB和原配方复现，指纹与历史目标及代码白名单一致；4毫米杆的指纹与原交付包清单一致，见`/tmp/bbx12-input/legacy-physics-assets.md`。

## 已有验证

- 导入与拟合独立检查覆盖三原包四态、解压目录、重包注释变化首次导入、旧项目按内容指纹拒绝变化以及错误包拟合前识别。Treble的4183节点进入初始求解后取消，工作线程退出3.52毫秒，等待释放0.72毫秒，见`/tmp/bbx12-fit/`。
- 10:38诊断快照的工作区检查包括50次操作、120次拖动、跨项目和检查点进程重开，见`/tmp/bbx12-workspace/merge-debug-2/`。人物拖动与预览切档见`/tmp/bbx12-preview/merge-debug-2/preview-flow.log`；遮挡蒙版、PSD和成片见`/tmp/bbx12-export/merged-debug/`。摄影与项目独立检查还覆盖8个合成像素的CPU与M5 Metal深度、HEIC视差和嵌入原图项目回读，见`/tmp/bbx12-export/README.md`。
- VRM局部验证、视口混合遮罩按顶点采样的范围见`/tmp/bbx12-vrm/STATUS.md`，Alicia及合成夹具检查见`/tmp/bbx12-fixtures/runs/`。
- Round解除固定、下落、重开与重新固定的检查，以及冻结地面重开、静态气球锚点随摆位保存的独立检查见`/tmp/bbx12-intent/README.md`和`probe.log`。缩放检查在Round重开前停止；静态Donut r866缩放2倍后容积及气量为8倍，重开通过，见`/tmp/bbx12-scale/`。
- 凹陷求解独立对照见`/tmp/bbx12-solve/Notes.md`，Treble眼部对照见`/tmp/bbx12-treble/guarded-comparison.png`及`merged-result.log`。2米贴地宽板下Round细步和大步压至250毫米的侧视与测量见`/tmp/bbx12-shape/evidence.md`。

## 待续

- 结合实际源码与新构建验证气球缩放、解除固定、变形和延迟；三族联合重开已通过，见顶部停工记录。双压具检查已中止，旧Donut与4毫米杆的应用内物理复跑留待接续。
- Round贴地0.7米板由150压至200毫米的大步未收敛，投影后三角面仍穿入约5毫米；Donut、Treble以0.25升步进仍出现倒开离板，MAX连续四次未收敛，未测到板载荷。证据见`/tmp/bbx12-shape/evidence.md`。
- 局部施力候选在`/tmp/bbx12-local/`隔离试验，尚未合入主树；无外压颈部候选保留在项目外，见`/tmp/bbx12-neck/checks.md`。整包性能与VRM完整导出、重开和撤回继续按对应版本核对。
