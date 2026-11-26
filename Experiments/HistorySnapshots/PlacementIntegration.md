# 历史导航接入摆位判定

恢复完整快照后直接调用`SceneState.revalidatePlacementAfterHistoryRestore()`。多步跳转、撤回和重做都先恢复资产、位姿、物理状态、摄影与面板，再运行门的原网格检测。若有穿模，保留恢复出来的坐标和物理步余量，停在暂停状态。非模态的物体轮廓和场景层级使用穿模门提供的对象ID。

历史控制与摆位判定使用以下共同的暂停和编辑状态。

- `SceneState`同时保留`placementValidationScheduled`和`documentOperationDepth`。文档冻结用可嵌套的深度计数，暂停时刷新穿模状态用单独的排队标记。
- `WorkspaceView`的继续按钮禁用条件为`editingBusy || (state.isPaused && !state.placementPenetrationIDs.isEmpty)`。工作区编辑控件继续使用`editingBusy`，通过移动道具可以解除穿模。

## 离屏复跑

传入合流后的项目源码、Donut P r866开放气球原件、4毫米圆头杆和项目外输出目录。脚本在系统临时目录复制源码、编译并调用命令行入口，原件按路径引用。

```bash
Experiments/HistorySnapshots/run-placement-integration.sh \
  "$merged_project" "$donut_usdz" "$rod_usdz" "$output_directory"
```

场景包含自由下落的普通气球、固定的原网格Donut和圆头杆。先让普通气球前进一步并留下部分步余量，然后在运行中记录三次摆位。杆分别跨越内外环壁、完整处于环形气室、位于中央贯孔。检查多步跳回、单步撤回、重做、向前跳转和手动修正后的实际继续。程序逐次比对对象、相机、选中项和物理检查点。穿模时拒绝继续且普通气球保持原位，可安全状态恢复原运行意图。

`history-placement-integration.json`记录两个资产的SHA-256、对象ID、每次动作的杆中心、暂停和高亮状态、物理步余量以及命令到就绪的时间（含穿模判定，毫秒）。可见窗口的绘制和刷新不计入该时间。
