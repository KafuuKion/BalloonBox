# 摄影脚踝与膝盖摆姿

在摄影画面的「拖动摆姿」菜单选左腿或右腿。拖动白色脚踝点可放置脚踝，拖动黄色膝盖点可转动屈膝方向。拖动期间显示髋、膝和脚踝连线，松手后重新合成照片。腿在完全伸直或折叠的位置时，先拖动脚踝让膝盖弯起来，再调整膝盖方向。

脚踝沿开始时的摄影深度移动，目标离髋部过近或过远时停在两段腿长允许的位置。调整膝盖时，髋点和脚踝点固定，膝盖绕两点之间的轴移动。两种操作都保留脚掌在场景里的朝向和原有脚趾角度。手势和动作时点继续保持，摆好的腿可以随项目文件保存。[VRoid摄影控制器参考](https://vroid.pixiv.help/hc/en-us/articles/21044295117721-How-to-use-the-posing-feature)

## 签名应用无窗口复跑

使用[VRM探针文档](README.md)记录的官方Twist和公开`success-cheer.vrma`。复跑用实际渲染画面的摄影投影，验收左右腿、脚踝限位、膝盖拖动、动作叠加和项目重开。

```sh
app="/path/to/BalloonBox.app"
twist="/path/to/Twist.vrm"
motion="/path/to/success-cheer.vrma"
run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-VRMLegPose.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-vrm-leg-pose-check "$twist" "$motion" "$run"
```

2026-11-26签名应用使用官方Twist复验。初始站姿抬起脚踝后，独立拖动让膝盖移动130.91毫米，脚踝留在原处。脚踝的近、远限位分别为距髋部62.51和768.48毫米。静止拖动保持原姿势，空画幅和无效输入被拒绝。另对完全伸直、折叠、朝髋踝轴拖动和世界脚掌旋转补偿做了同一求解器的独立核对。

公开动作停在13.33秒并叠加两种手势后，依次拖动左右脚踝和左膝，静帧分别改变3,099、3,119和3,551个像素。调膝后脚踝保持原位，脚掌朝向、脚趾转角、双手手势和动作时点保留。写入项目并用新场景重开后，双腿的髋、膝、脚踝坐标一致。输出含对比PNG、`Twist-leg-poses.balloonbox.json`及`vrm-leg-pose-check.json`。同一签名应用复跑原手腕验收也通过。
