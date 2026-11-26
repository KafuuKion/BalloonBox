# 照片导入与EXIF相机调整

照片和相机调整各占一项。第一次撤回仍显示同一张照片并还原原先的镜头，第二次撤回回到导入前。关闭「按照片EXIF调整相机」或原片没有可用EXIF，只记录导入。手动应用镜头、修改摄影棚取景，以及单独撤回和重做本次EXIF调整，均进入工作区历史。

## 当前签名验收

受测组合为主线`3569622`上的完整工作区历史与摄影正式提交`ce75f9d1642e59029cdd30bf3338eca809103448`。包通过严格签名校验，同一可执行文件的4个离屏入口均以0退出。[原始输出、数据及SHA-256回执](PhotoExifHistoryReceipt.json)

| 用户操作 | 实测结果 |
| --- | --- |
| 勾选后导入D84的iPhone 15照片，再撤回两次并跳到第2条 | 导入和应用EXIF共2条。第一次保留原照片身份，第二次移除照片，历史跳回恢复5.96毫米、f/1.6。 |
| 将光圈改为f/6.3，再点专属EXIF撤回、全局撤回与重做 | 手调光圈保留，原EXIF焦距可独立撤回并恢复。未勾选和没有EXIF的对照各只新增1项。 |
| 用D84深度标定摄影，保存重开，再将导出的成品导入 | 是否采用EXIF时，216×288的两种渲染均保留88×96像素的方块。另一组160×240成品在无原片拍摄EXIF时重新导入，PNG及HEIC都恢复58×64像素构图，撤回PNG成品取景后为46×52像素。 |
| 打开已修正的D84项目，用桌面修正样点对齐到2场景米，再存档重开 | V6重开后画面读回2.0场景米，HDR HEIC读回2.0009766场景米。 |
| 在隐藏工作区、数值输入框、摄影棚和深度编辑之间切换撤回 | 长按移动视角只记一次，原生输入框先撤回文字，摄影棚视角和深度笔画可从全局菜单恢复。 |

## 串行集成

以下命令在以`3569622`为基线、仅叠加本次历史改动的独立集成分支验证。用Git的ORT合并摄影提交，已核对的冲突先取历史侧。随后应用[EXIF历史衔接补丁](ConnectPhotoExifHistory.patch)。该补丁保留V6修正参考深度和成品再导入的投影设置，让VRM手腕、踝、膝的控件与摄影渲染使用同一套投影几何。

```sh
git merge --no-ff --no-commit -Xours ce75f9d1642e59029cdd30bf3338eca809103448
git apply --check Experiments/HistorySnapshots/ConnectPhotoExifHistory.patch
git apply Experiments/HistorySnapshots/ConnectPhotoExifHistory.patch
bash Experiments/HistorySnapshots/run-exif-integration.sh "$PWD" /path/to/D84_iPhone_15/IMG_1277.HEIC
```

共同提交为`31e91c89081b353d403395d134c6f99de0c01f9c`。摄影分支从共同提交起改动23个Swift文件，修正冲突和接线的补丁覆盖8个文件。补丁已在独立副本通过应用检查，应用后的23个摄影文件及新导入接点与受测组合逐字节一致。完整产品源含129份源码及包内资源，文件清单、补丁、测试包和D84原片的SHA-256见回执。

## 合流后的D84复跑

完整历史和摄影提交 `d188f3e` 同档运行。D84导入记录照片、相机各一项。第一次撤回逐位保留原照片深度，第二次移除照片。第一次重做恢复同一照片和深度，第二次恢复5.96毫米、f/1.6。单独撤回相机保留后调的f/6.3。关闭匹配或原片缺少EXIF时，各只记录照片导入。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-exif-history-integration \
  "$d84_heic" "$output_directory"
```
