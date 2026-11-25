# 本机场景布置文件

2026-11-26，按本机文件与大资产分开存放的原则实现了第一版。工具栏「场景文件」打开原生选择面板，保存或打开`.balloonbox.json`。

## 版本1范围

- 保存内置气球、球体、方块、外部USDZ道具和USDZ气球。记录对象身份、标签、位置、旋转、固定、摄影布景标记、选中对象、暂停和工作区机位。
- 场景文件是版本化JSON。每个外部USDZ使用导入时取得的macOS文件书签。带安全范围的引用在实际读取时持有只读授权，普通引用仍须通过本机文件权限。
- 打开时按文件恢复当前窗口的场景布置。无法读取的资源按名称提示，其他对象可以编辑。再次保存会保留暂不可用的对象记录和原引用，资源恢复可读后可重开。
- 版本1覆盖几何布置和基础工作区机位。VRM姿态、照片背景、专用材质和瞬时动力学状态属于后续切片。

## 签名应用复跑

用已有确切Heart Normal #2生成一份测试专用副本，所有产物放到临时目录。下面每次调用都启动独立进程，资源权限对照只作用于测试副本。

```sh
app="/path/to/BalloonBox.app"
exe="$app/Contents/MacOS/BalloonBox"
run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-scene-reopen.XXXXXXXX")"
asset="$run/Heart_Normal_2_Open_Static.usdz"
cp -c "/path/to/Heart_Normal_2_Open_Static.usdz" "$asset"
document="$run/Heart-workspace.balloonbox.json"
"$exe" --offscreen-scene-document-save "$asset" "$document" "$run/output"
"$exe" --offscreen-scene-document-reopen "$document" "$run/output"
cmp "$run/output/scene-before.png" "$run/output/scene-reopened.png"
chmod 000 "$asset"
trap 'chmod 644 "$asset"' EXIT
"$exe" --offscreen-scene-document-reopen "$document" "$run/output" --expect-missing
cmp "$document" "$run/output/scene-resource-retained.balloonbox.json"
chmod 644 "$asset"
"$exe" --offscreen-scene-document-reopen "$run/output/scene-resource-retained.balloonbox.json" "$run/output"
```

本机四对象样例的场景文件为2,915字节，Heart原件为46,875,134字节。独立进程恢复四件的身份、姿态、选择、固定、暂停和机位，241×161摄影PNG逐字节一致。重开后在暂停时移动Heart，恢复后未固定气球下落，Heart保持编辑后的固定位置。

测试副本暂不可读时，重开的三对象摄影与从四对象中单独移开Heart的对照逐像素一致。保存后的场景文件与原四对象文件逐字节一致。恢复原文件读取后，第三次重开再次恢复四件和原构图。`scene-save.json`、`scene-reopened.json`及`scene-resource-missing.json`记录进程及图像哈希。
