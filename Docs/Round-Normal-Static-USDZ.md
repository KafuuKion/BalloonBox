# Round Normal开口静态USDZ本机查验

本机验证的`Round_Normal_Open_Static.usdz`为50,250,384字节，SHA-256为`c66bedd4704309b4945ca3fb562dbf721a7301fb00c8a68aa6e8b7a441f77836`，与回放收据一致。回放输入是SHA-256为`f1136bac05f8bffc562c236f238e28acd723de248d08a587a8a5bb9ee1f2a755`的正式开口GLB。USDZ保留中性色和粗糙度作为技术预览材质。[正式开口GLB](https://drive.google.com/file/d/1YSDYEW_eBSe1uEF7idCzneW3PRTvbuZB/view) · [同源可编辑回放](https://drive.google.com/file/d/1kZhMVN_bx6bkvAJxo8LKiPRySDUJOxEm/view)

2026-11-26在Apple M5完成系统`usdchecker --strict --arkit`及`59ea7ac`签名应用的本机无窗口导入。检查使用产品的`SceneState.importModel`，在暂停场景成功导入并选中，可平移和旋转，同时自由气球保持静止。

- 米制导入尺寸约303.134×382.398×303.134毫米，与源回放一致。克隆局部包围盒中心为零，保留独立`MouthAnchor`，在局部Y轴约-191.118毫米处。
- 摄影读取完整的396,290个顶点、396,290个法线和792,576个三角面，三角索引均有效。当前场景生成一个组件包围盒代理。
- 验收覆盖静态导入与几何回读。正式光学材质、膜物理及可见桌面操作待单独验收。

验收JSON、临时检查源码及签名构建保留在`/tmp/BalloonBox-Round-Normal-59ea7ac.A4t0yla4`对应回执目录和应用临时目录。原USDZ仍在`bb-hour197.Eq5IFIG4/roundn`，可按哈希重新核对。（2026-12-07 清理注：以上是 2026-11-26 在 Apple M5 上的临时路径，本机（M1 Pro）没有，只作出处；SHA-256 与`RoundNormalH.carrierSHA256`一致。）

## 可选 H 卷边基色候选

原中性载体、侧车及 Apple USD 分面记录保留在原静态交付，不随应用源码重复归档。原载体保持中性默认。
