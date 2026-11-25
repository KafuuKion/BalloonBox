# 本机场景布置文件

2026-11-26，按本机文件与大资产分开存放的原则实现了第一版。工具栏「场景文件」打开原生选择面板，保存或打开`.balloonbox.json`。

## 版本1范围

- 保存内置气球、球体、方块、外部USDZ道具和USDZ气球。记录对象身份、标签、位置、旋转、固定、摄影布景标记、选中对象、暂停和工作区机位。
- 场景文件是版本化JSON。每个外部USDZ使用导入时取得的macOS文件书签。带安全范围的引用在实际读取时持有只读授权，普通引用仍须通过本机文件权限。
- 打开时按文件恢复当前窗口的场景布置。无法读取的资源按名称提示，其他对象可以编辑。再次保存会保留暂不可用的对象记录和原引用，资源恢复可读后可重开。
- 「资源未找到」留在场景层级的原对象行。通过「重新关联…」选择本机USDZ后，更新该对象的书签，保留对象ID、顺序、位置、旋转和固定状态。
- 新导入有可读取的内容时会记录可选SHA-256。手动重新关联已记录指纹的对象时核对整个文件，因此可以选择另一路径下通过原配方重建的逐字节副本。旧场景缺少指纹时，选择面板说明无法核对身份，由用户点「确认关联」来采用所选文件。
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

既有四对象重开验收的场景文件为2,915字节，Heart原件为46,875,134字节。独立进程恢复四件的身份、姿态、选择、固定、暂停和机位，241×161摄影PNG逐字节一致。重开后在暂停时移动Heart，恢复后未固定气球下落，Heart保持编辑后的固定位置。

测试副本暂不可读时，重开的三对象摄影与从四对象中单独移开Heart的对照逐像素一致。保存后的场景文件与原四对象文件逐字节一致。恢复原文件读取后，第三次重开再次恢复四件和原构图。`scene-save.json`、`scene-reopened.json`及`scene-resource-missing.json`记录进程及图像哈希。

## 重新关联本机USDZ

2026-11-26使用签名应用验证Heart Normal #2。已保存的完整SHA-256为`0630bc3eb36967ec4b4d719177d44dae5972a68db6ce1783ee39f1ca87647a91`。先令原路径的测试副本不可读，选择故意同名的ContactPads时拒绝关联，场景记录和其他对象保持原样。随后选择新路径下的确切Heart，恢复原UUID、第二个对象位置、摆位、固定和选择。旧版缺指纹记录在明确确认后关联同一文件并写入指纹。

重存后，原测试副本仍不可读。第三个签名进程从新书签恢复该对象，与最初保存和关联后的241×161摄影PNG逐字节一致。另一个USDZ的书签和摆位逐项一致。`scene-relink.json`和`scene-relink-reopened.json`记录了三个进程、指纹、对象UUID和摄影哈希。

沿用上面的`run`、`asset`和`document`，把原件和不同USDZ置于独立的测试目录。权限改动仅用于测试副本。

```sh
mkdir "$run/new-path" "$run/wrong"
replacement="$run/new-path/Heart_Normal_2_Open_Static.usdz"
wrong="$run/wrong/Heart_Normal_2_Open_Static.usdz"
cp -c "/path/to/Heart_Normal_2_Open_Static.usdz" "$replacement"
cp "/path/to/ContactPads.usdz" "$wrong"
chmod 000 "$asset"
trap 'chmod 644 "$asset"' EXIT
"$exe" --offscreen-scene-resource-relink "$document" "$wrong" "$replacement" "$run/output"
"$exe" --offscreen-scene-resource-reopen "$run/output/scene-relinked.balloonbox.json" "$run/output"
cmp "$run/output/scene-before.png" "$run/output/scene-relink-reopened.png"
chmod 644 "$asset"
```
