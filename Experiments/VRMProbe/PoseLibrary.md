# 本机姿势列表

在「人物设置 → 姿势列表」点「保存当前姿势」，可把当前手调骨骼和表情存入本机列表。选中一项后可复制、就地改名，或按「应用」恢复。保存、复制和改名期间，摄影画面保持当前姿势。

腕、脚踝和膝盖拖动写入实际解出的骨骼角度，和手势、表情一起用现有`.balloonbox-pose.json`保存。列表和「姿势文件」应用走同一个动作。已有的动作原件与时点仍通过「保存项目」恢复。在相同动作时点应用列表姿势，能恢复叠加在该时点的骨骼与表情。

## 签名应用无窗口复跑

使用[VRM探针文档](README.md)记录的Twist和公开`success-cheer.vrma`，签名应用把测试列表写入临时目录。

```sh
app="/path/to/BalloonBox.app"
twist="/path/to/Twist.vrm"
motion="/path/to/success-cheer.vrma"
run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-VRMPoseLibrary.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-vrm-pose-library-check "$twist" "$motion" "$run"
```

2026-11-26签名应用无窗口读取Twist在13.33秒叠加的36个手调骨骼和表情。保存后复制并改名，原条目和副本均可从磁盘重新读取，复制与改名期间当前画面保持原姿势。试用另一组骨骼和表情后，从列表应用命名副本，腕、脚踝和膝盖坐标回到原值，24,951个顶点、表情和静帧完全一致。原条目与副本逐字节一致，均沿用版本1的`angles`和`expressions`。输出含`pose-library-saved.png`、`pose-library-reapplied.png`和`vrm-pose-library-check.json`。

主线合流的签名应用用同一入口验证全局历史。应用命名姿势和开启「看向摄影镜头」各出现一项。姿势撤回和重做保持动作时点；视线跟随撤回和重做保留原手动目标、姿势和动作时点。
