# 摄影手势

在「摄影 → 人物设置 → 手势」分别选择左手或右手。选「张开手掌」「握拳」或「剪刀手」，设定力度并点「应用」。可继续用「姿势」里的骨骼选项微调手指和手腕。选「恢复手指」可撤下该侧手指的手动转角，回到当前动作时点的原手势或模型初始手势。[VRoid摄影手势参考](https://vroid.pixiv.help/hc/en-us/articles/21044295117721-How-to-use-the-posing-feature)

两个手势独立。快捷操作只写入该侧的手指旋转，手腕仍由手动骨骼控制。对动作帧应用手势时，以当前采样为基准计算手指转角，保留原动作时点。这些转角与逐骨编辑使用相同的姿势记录，可随已有姿势文件和项目文件保存。可用手势由模型声明的手腕和四根手指骨骼决定，模型有拇指骨骼时会一起摆放拇指。

## 签名应用无窗口复跑

使用[VRM探针文档](README.md)记录的官方Twist文件。从签名应用生成左右手的局部静帧、双手同框图和`vrm-hand-pose-check.json`。

```sh
app="/path/to/BalloonBox.app"
twist="/path/to/Twist.vrm"
run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-VRMHandPose.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-vrm-photo-check "$twist" "$run" --hand-poses
```

2026-11-26签名应用使用官方Twist生成576×384静帧。与张开手掌相比，右手握拳改变9,250个像素，左手剪刀手改变8,957个像素。每次只改变对应手部的723个网格顶点。分别应用和恢复时，另一只手、身体、手腕旋转及表情保持一致。两侧手势随姿势文件读回后，24,951个顶点和左手静帧完全一致。
