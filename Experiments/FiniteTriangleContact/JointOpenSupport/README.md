# 开放膜双压具共同支撑试验

在原Donut P r866上导入两件原矩形压具。两具分别保持0°和100°朝向，留出至少0.300毫米的连续刚体净空。选定轨迹沿各自进给轴进入原外壁20.5和95微米。先放哪一侧、先撤哪一侧均在轨迹中记录。

两处局部压区从同一张当前膜面取接触见证。共享顶点对两条实际膜面法向的位移要求各写一个不等式，求同时满足它们的最短位移，再写回一次。单侧足以满足两项要求时采用该侧解，两项同时起作用时求双约束解。源法线使用该分支的局部变形梯度更新。开放试验覆盖法向相容且局部变形梯度行列式为正的情形。

## 轻量复跑

在具备Xcode、Python 3.11或以上及NumPy的Mac上，传入原始GLB、原始矩形压具USDZ和临时输出目录。脚本验证两个原件的SHA-256，读取原Donut的455,618个顶点和911,240个三角面，并使用原压具六个四边面的三角化数据。只编译四份生产求解源码及局部回放入口。

```sh
bash Experiments/FiniteTriangleContact/JointOpenSupport/run.sh /path/to/P_r866_approved.glb /path/to/WidePad_r866.usdz /tmp/bb-joint-open-replay
```

输出目录的`receipt.json`记录两种加载顺序、持压和独立回弹。每步核查共享顶点的位移约束及原中央孔边界，各阶段末检查受影响三角面朝向。最后在两具净空、膜仍回弹时，通过真实网格穿模检查，冻结求解状态并对照恢复后的第一步。复跑输入见[位移序列](route.json)。

原始静态资料来自[100°非同轴双具回放包](https://drive.google.com/file/d/13xS8ZT276L-jEX8jtD9-e4zGKo7OOIcO/view)。应用侧的试验入口为`--offscreen-donut-joint-support-check`，参数依次为原Donut USDZ、矩形压具USDZ、ObliquePoses.json、输出目录和本目录的route.json。

## 隔离接入及持压残余

在`a376584`上接入`8333b8b`的独立增量。共同支撑由开放试验入口显式启用，普通场景及封闭试验走既有求解，摆位、暂停和恢复共用原穿模门禁及容差。试验启用标志留在运行态。存档重开不在本候选的验证范围内。

原始实测的两种进给顺序均连续双侧持压160步。持压末态各有541个共享顶点、930个变形顶点，两种撤开顺序均保留仍在持压的一侧。双具移清时才完成了冻结与续算首步对照，膜当时仍有回弹位移。持压末态的两侧见证深度分别约0.08451与0.07717微米，两侧均被现有门禁拦截。

用原Donut的Float顶点、原压具的三角面及留存的持压参数重建末态。两种顺序的重建均与回执的变形计数一致。下表的面号是原网格的零基索引，交线取两个有限三角面的共同区间。

| 压具 | Donut面与压具面 | 有限交线 |
| --- | --- | --- |
| 0° | 648081与0 | 0.22434微米 |
| 100° | 401502与11 | 185.47556微米 |

两对有限三角面均实际跨面。0°侧见到膜顶点252238进入压具，距最近有限面约0.09197微米。100°侧的Donut面401502中心也在压具体内，距最近面约0.07957微米。约0.08微米是接触见证在膜面内向法线上的投影深度。共享顶点位移的不等式余差单独记录，压具净空按有限面几何判定。

本夹具的现行门禁容差为0.02980微米。[两组末帧几何见证](hold-geometry-witnesses.json)记录原网格和状态文件指纹、有限交线中点、双向有符号距离与边界余量。[原回执](original-replay-receipt.json)记录两侧门禁结果，几何复核单独找到了穿越的有限面。

### 静态几何复核

以原GLB及原压具USDZ导出坐标，读取已留存的末帧锚点、法向和位移。脚本只重建两帧几何。在仓库根目录运行。

```sh
fixture=Experiments/FiniteTriangleContact/JointOpenSupport
geometry_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-hold-geometry.XXXXXXXX")"
python3 "$fixture/prepare.py" "$donut_glb" "$pad_usdz" "$geometry_run"
python3 "$fixture/reconstruct_hold_geometry.py" \
  --points "$geometry_run/points.bin" --faces "$geometry_run/faces.bin" \
  --state "$fixture/held-state.json" --receipt "$fixture/original-replay-receipt.json" \
  --route "$fixture/route.json" --pad "$fixture/pad-mesh.json" \
  > "$geometry_run/hold-geometry-witnesses.json"
```

隔离分支保留门禁拦截。后续需在保持同一全局门禁的条件下，使共同支撑停在真正有限面接触，再验证双侧持压中暂停和继续。
