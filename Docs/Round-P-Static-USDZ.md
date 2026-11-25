# Round P静态USDZ本机查验

2026-11-25，本机临时下载的候选为`Round_P_Open_Static.usdz`，17,743,067字节，SHA-256为`2613a7c0cd087e09f5f7c85eeb18eb94c51bcb67e53bb79821312b8b54a3fc4e`。小回放的六项清单校验通过。原模型的点、法线与有向三角对应关系由云端回放记录提供。[派生件](https://drive.google.com/file/d/1heHZOtXclubQ-A9J0jPjk2GaQymFjQNd/view) · [小回放](https://drive.google.com/file/d/1mpeR2aDhJKFqTRHExtRCQdMs_3QjHQKZ/view)

## 本机静态回读

- 系统`usdcat`成功展开单一USDA层。实际和展开后的139,558个顶点、139,558个法线及279,112个有向三角的数组哈希均匹配回放。`usdchecker --strict`和`--strict --arkit`均返回成功。附带的USD Shade重复注册诊断在独立最小样例中也出现。
- 舞台为Y轴向上，1单位等于1米。模型在舞台内的包围盒中心为原点，尺寸为53.301334×87.370638×53.292044毫米。独立`MouthAnchor`位于原点下方41.934319毫米，记录的方向为`+Y`。嘴锚高度附近实际截面为两条512点闭环，内圈两个横向跨度约10.5294毫米，外圈约11.0706毫米。

## 应用导入

锁屏时，以同一份产品源编译无窗口探针。Apple M5可用，`SceneState.importModel`调用RealityKit，从原USDZ把模型插入暂停的场景并选中。实体尺寸与米制回读一致，包围盒中心位于模型局部原点，克隆的实体树保留`MouthAnchor`和`Geometry`。当前导入使用一个组件包围盒代理，嘴锚作为实体节点保留。此回执覆盖静态几何与导入，材质、气密、膜物理及可见窗口另行验收。

固定机位摄影预览已用同一份导入网格验证平面投影、HEIF遮挡和姿态刷新。实际三角面数量为279,112。[摄影复跑入口](../Experiments/FixedCameraDepth/README.md#导入网格)

## 复跑

将已校验的派生件放在临时目录，从仓库根目录执行。`usdcat`展开件和编译产物也留在临时目录。

```sh
usd_run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-round-p.XXXXXXXX")"
model="/path/to/Round_P_Open_Static.usdz"
/usr/bin/usdcat --flatten "$model" -o "$usd_run/flattened.usda"
/usr/bin/usdchecker --strict --arkit "$model"
swiftc -disable-sandbox -swift-version 6 -parse-as-library -module-cache-path "$usd_run/modules" \
  Sources/BalloonBox/SceneState.swift Sources/BalloonBox/ImportedModel.swift \
  Sources/BalloonBox/PhotoProjection.swift Sources/BalloonBox/FixedCameraPhoto.swift \
  Sources/BalloonBox/{VRMAvatar,VRMDocument,VRMLookAt,VRMSpringBone}.swift \
  Sources/BalloonBox/{ExperimentalMembrane,MembraneContact,MembraneDisplay,HeartPreviewMesh}.swift \
  Scripts/check_usdz_model.swift -o "$usd_run/check-usdz-model"
"$usd_run/check-usdz-model" "$model"
```
