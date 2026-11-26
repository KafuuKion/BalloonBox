# 摄影手腕拖动摆姿

在摄影画面的「拖动摆姿」菜单选择左手腕或右手腕。拖动圆点时，画面显示肩、肘和腕的预览连线。松手后，人物按原来的两段臂长摆到目标，并重新合成照片。拖动沿开始时的拍摄深度进行，橙色连线表示手腕已停在可达范围的边缘。[脚踝与膝盖摆姿](LegPosing.md) · [VRoid摄影控制器参考](https://vroid.pixiv.help/hc/en-us/articles/21044295117721-How-to-use-the-posing-feature)

操作更新所选一侧的上臂和前臂，手腕与手指保留原有手调角度，当前动作时点继续保持。单独手调的姿势也能拖动。拖动后可用「人物设置」继续逐骨编辑，或通过原有项目文件保存。停止拖动模式后，可继续在照片上选取深度参考点。

## 签名应用无窗口复跑

使用[VRM探针文档](README.md)记录的官方Twist和固定版本`success-cheer.vrma`。测试使用实际渲染画面的相机投影，将屏幕位移送入拖动和骨骼编辑路径。

```sh
app="/path/to/BalloonBox.app"
twist="/path/to/Twist.vrm"
motion="/path/to/success-cheer.vrma"
run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-VRMArmPose.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-vrm-arm-pose-check "$twist" "$motion" "$run"
```

2026-11-26签名应用以官方Twist复验。模型初始姿势接近伸直时，向内、向下拖动后腕点误差约0.0032毫米。在公开动作13.33秒叠加左手剪刀手和右手握拳后，两侧分别拖动，腕点误差均小于0.001毫米，摄影分别改变1,295和1,309个像素。对侧肩、肘、腕坐标和手势角度保持一致。超过臂长的拖动目标停在434.54毫米的伸直边界，两段臂长保持一致。静止拖动保持原姿势，新表情编辑使旧拖动失效。

重新打开写入磁盘的项目后，两侧肩、肘、腕坐标、原手势和动作时点均与保存前一致。输出含三张静帧、项目文件和`vrm-arm-pose-check.json`。另以同一拖动计算验证了完全伸直、完全折叠、贴近肩部、偏心竖幅、空画幅和无效输入。
