# Heart Normal #2开口静态USDZ

2026-11-26核对了由正式开口GLB重放的`Heart_Normal_2_Open_Static.usdz`。GLB为`Heart_Normal_rebuilt_open_static_approved.glb`，SHA-256为`086a44bc6e317a04b238e2a186747d8c9671207a79f31b2a4eec85879bb61c50`。已获批准的是整模静态形体，USDZ使用中性技术预览材质。[正式源GLB](https://drive.google.com/file/d/1RoSPTV327a1A_l9cnKP86-O8SGX9tt60/view)

本机USDZ为46,875,134字节，SHA-256为`0630bc3eb36967ec4b4d719177d44dae5972a68db6ce1783ee39f1ca87647a91`。系统USD严格检查通过，展开后顶点、法线和有向三角的打包哈希与源回放一致。原网格共370,690个顶点、370,690个法线、741,376个有向三角，尺寸约349.935×340.676×232.853毫米。USD中`Geometry`和`MouthAnchor`是同级节点，嘴锚在模型编辑中心下约169.553毫米，局部+Y朝向内部。

## 产品接入

从「添加对象」选择「导入USDZ气球…」，在本机选择外部原文件。气球默认固定在原网格的包围盒中心，保留米制尺寸和独立嘴锚。暂停时可继续摆放、旋转和切换固定；取消固定后使用中心球形代理。视口和摄影读取同一份导入几何，导入气球当前使用静态形体。原文件由操作者保存在原位置。

## 本机验收

- Apple M5上的签名应用无窗口导入并选中这份原网格。RealityKit回读的顶点、法线和原顺序有向三角打包哈希均与同源清单一致。原生网格与摄影网格在同一枢轴坐标下逐点及逐法线一致，摄影保留原索引。原生克隆保留独立`MouthAnchor`，位置和+Y方向与源记录一致。
- 默认入场固定且物理运行。暂停解除固定后把中心移到`[0.57,1.31,-0.21]`米并改三轴旋转，推进时间时保持该姿态。恢复后中心Y从1.310降到1.296米，再固定后保持该位置。试验膜保持关闭，摆放继续使用原网格。
- 同机位的241×161轻量预览和写实静帧均显示实际导入气球。写实中心光线命中同一气球，命中点与按原生网格独立求交的差约2.3纳米。验收范围为静态形体、摆放、摄影和中心球形代理。

## 无窗口复跑

把诊断版、外部USDZ和同源回放收据`receipt.json`的路径传给检查入口。PNG与回执留在系统临时目录。发行版不含检查命令，诊断版由`BBOX_OFFSCREEN=1 bash Scripts/build_app.sh`生成（2026-12-07 清理：原写发行版`BalloonBox.app`，`77130dd`起检查只编进诊断版）。

```sh
app="/path/to/BalloonBox-Offscreen.app"
source_dir="/path/to/heart-replay"
out="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-heart-normal.XXXXXXXX")"
"$app/Contents/MacOS/BalloonBox" --offscreen-imported-balloon-check \
  "$source_dir/Heart_Normal_2_Open_Static.usdz" "$source_dir/receipt.json" "$out"
```

输出`imported-balloon.json`、`heart-normal-preview.png`和`heart-normal-still.png`。
