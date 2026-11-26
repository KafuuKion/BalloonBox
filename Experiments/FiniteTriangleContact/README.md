# 有限三角面与气球膜接触

2026-11-25，本机独立数值试验。使用162个顶点、480条边、320个三角面的封闭单位球壳，固定背面23个顶点。边弹簧与跨相邻面的弹簧提供弹性，恢复体积的力提供回弹。包围盒筛选候选面，对候选膜三角形按有限刚性三角面的边界裁剪，再用重心权重修正接触位置。每种场景以1/180秒为步长运行1,395步。

## 复跑

在仓库根目录执行。需要Python和NumPy，应用构建无此依赖。

```sh
python3 -B Experiments/FiniteTriangleContact/finite_shell.py
```

Apple M5、Python 3.14和NumPy 2.5.1上复跑耗时3.50秒。脚本检查各对照并输出JSON，除时间外与独立执行的结果逐项一致。

## 结果

`R`为初始球半径。

- 远处静止三角面未产生接触或位移。侧移三角面的包围盒在209步出现候选，有限面接触和位移均为0。另一个相交面夹具在包围盒内没有任何膜顶点，面裁剪仍检出0.10R穿入并修正到0。
- 推压、保持和撤回合计120步发生接触。最大裁剪穿入量从修正前0.00310R降到修正后5.25×10⁻¹⁷R。结束保持时，接触区与赤道区的位移均方根分别为0.24065R和0.02367R，相差10.2倍。试验最大体积偏差为1.306%。
- 撤回后6秒，全膜位移均方根从0.07133R降至0.001986R，下降97.2%。移除跨面弹簧的对照，6秒残余位移为0.02222R。

范围为固定背面、无摩擦、沿单一方向运动的单个有限三角面。求解按离散步修正，弹性参数用于这组数值试验。导入网格相邻面见下文。

## USDZ相邻面、法向和快速穿越

2026-11-25。用系统`usdzip`打包[双平台样例](../../Tests/Fixtures/ContactPads.usda)，再用`usdcat`从归档回读高平台的顶点、面和米制变换。顶部法向为`+Y`，右侧面为`+X`，共享边的两个端点为`(-0.54, 0.56, -0.40)`和`(-0.54, 0.56, 0.40)`米。试验以该边为原点，球壳基准半径`R`取0.24米。

从仓库根目录执行。需要系统USD工具和NumPy，脚本把打包件、展开网格和完整结果保留在临时目录。

```sh
edge_run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-usdz-edge.XXXXXXXX")"
python3 -B Experiments/FiniteTriangleContact/usdz_edge_contact.py \
  --usd-source Tests/Fixtures/ContactPads.usda --output-dir "$edge_run" > "$edge_run/receipt.json"
```

本机复跑耗时2.36秒，几何、各轨迹和数值结果与独立运行逐项一致。样例源SHA-256为`c4d7215c58b01548a13d2260d2703522b719d264a5a09967f2f032c1ae60d75f`。本次生成的USDZ通过`usdchecker`。

- 共边附近的28条轨迹均选中预期法向，恰好穿过共边的轨迹保留两面。共面三角形对角线的两侧和线上均命中。有限面外的点与侧移整壳均零接触。
- 整壳单步移动4.35R，起点和终点都完全在障碍外。顶点扫掠检出162个顶点，最早在步内6.90%撞到右侧面。将整个壳的平移停在首次撞击时，体积保留且穿入量为0。逐顶点独立截停的对照几乎压扁整壳。
- 2,110步的可变形试验中，跨边阶段310步里有202步发生接触，其中191步同时接触两面。最大裁剪穿入量从0.00481R降到3.47×10⁻¹⁷R。跨边结束时，接触区和赤道区位移均方根分别为0.441R和0.0860R。撤回后8秒，全壳位移均方根从0.1845R降至0.03184R，下降82.7%。

本试验使用固定正交双面、无摩擦顶点扫掠和离散膜面裁剪。连续证据覆盖顶点与面，整壳截停覆盖这组极端的纯平移。两段保持阶段未记录活跃约束。

## 旋转共边的撞击后运动

2026-11-25。从同一USDZ回读高平台，在0.32秒内绕其包围盒中心的`+Z`轴从0°转到-75°，同时沿`+Z`平移0.22R。共边到基准球面的起点、最深处、终点有符号距离为`+0.319R`、`-0.206R`、`+0.503R`。两组从同一静止膜起步，使用相同的撞击检测，并在相同的总经过时间后开始撤回。

- 运动到20.446%时，共边先撞到膜三角面69，接触位置约为`(0.2774, -0.2729, -0.0909)R`。独立几何采样将首次共边接触夹在20.433%至20.450%，膜顶点首次入面在21.367%至21.383%。这组轨迹中，单靠膜顶点扫掠会错过首次撞击位置。
- 整壳截停在0.0654秒结束驱动，平台停在-15.33°，膜接近初始形状。有界子步从同一接触继续走完-75°，撞击后23步仍发生接触，最后一次在-53.02°。所跟踪的膜顶点从`(0.299, -0.157, -0.162)R`移动到`(0.733, -0.101, -0.135)R`。
- 有界子步驱动结束时，接触侧位移均方根为0.500R，赤道区为0.0567R。全膜位移均方根从保持结束的0.240R降至撤回后的0.192R，继续回弹4秒后为0.0143R。
- 仅将驱动段最大步长由1/180秒减半至1/360秒。首次撞击位置和最终转角一致。驱动结束的全膜位移均方根从0.224R增至0.249R，最大体积偏差从10.13%增至11.62%。这组试验支持接触和回弹行为的判断，形变量仍有步长敏感性。

`advance_motion`接收膜状态、有限接触面、起止姿态、时长和最大子步，返回更新后的状态、实际运行时长、首次接触和可选轨迹。试验使用移动坐标系中的顶点扫掠、子步端点夹逼共边撞击和面裁剪。子步内进入又离开的共边接触仍可能漏检。当前证据限于无摩擦双面、固定背面和试验弹簧参数。应用仍使用几何代理。

从仓库根目录复跑这组对照。完整轨迹和分阶段结果写入临时目录的`receipt.json`。

```sh
probe_dir="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-rotating-edge.XXXXXXXX")"
python3 -B Experiments/FiniteTriangleContact/rotating_remainder.py \
  --usd-source Tests/Fixtures/ContactPads.usda --output-dir "$probe_dir" > "$probe_dir/receipt.json"
```

## 单步内共边进入和离开

2026-11-26。从同一USDZ回读高平台顶面和右侧面的有限共边。单个`1/180`秒子步内，平台绕原枢轴由`-42.21827°`转到`-43.52036°`，同时沿`+Z`移动`0.00381944R`。球壳中心选在共边轨迹与膜投影近似相切的位置。起点、中点和终点均分离，最大擦入深度为`1.00×10⁻⁵R`。膜顶点的运动扫掠没有命中，独立几何采样和投影界限也确认这段路径中膜顶点与平台分离。

| 检测方式 | 同一轨迹的结果 |
| --- | --- |
| 仅扫膜顶点 | 0个命中 |
| 原端点检测和均匀子步 | 1、2子步漏检。4、8子步均命中，结束时全膜位移均方根分别为`9.39×10⁻⁶R`、`1.53×10⁻⁵R` |
| 连续有限共边搜索 | 约在子步11.7044%进入、44.2956%离开。正向和反向分别检查42、45个区间。球心侧移`0.001R`后，全区间可排除 |

连续搜索在各区间中点把有限共边和有限膜三角面投影到分隔轴上。用端点角速度、投影加速度余项及膜顶点的线性预测给出区间位移界，排除整个区间内必然分离的候选。命中须在实际姿态下通过有限求交，仍可能接触的窄区间单独记录。该几何回执覆盖本次有限边穿面，精确切触和共面区间仍需继续处理。

步内响应在25%的已见证姿态上提交同一条预测轨迹的前缀，将两个有限平台面的裁剪穿入量从`6.90×10⁻⁶R`修正到0。此时最大膜顶点位移为`1.47×10⁻⁵R`，平台随后走完剩余75%的运动。分离后平台继续远离至`-44.82244°`才结束运动，全膜位移均方根在0.25秒达到`1.10×10⁻⁴R`，到1.2秒回落至`2.10×10⁻⁵R`，期间没有重新接触。

`sweep_edge`接收真实共边、两端姿态及膜顶点预测，分别给出可能接触下界和实际见证。`advance_edge_step`将步内见证接入既有的有限面位置修正。当前响应随选取的修正时刻和子步变化，应用的球形代理也还没有膜顶点状态供接入。本轮继续保留独立试验。

```sh
edge_run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-transient-edge.XXXXXXXX")"
python3 -B Experiments/FiniteTriangleContact/continuous_edge.py \
  --usd-source Tests/Fixtures/ContactPads.usda --output-dir "$edge_run" > "$edge_run/receipt.json"
```

## 导入USDZ的刚性接触

USDZ导入后按居中的原网格构建一份空间索引，用于各步的接触查询。包围盒只排除无关面。导入气球与导入道具查询双方三角面，内置气球使用球形代理与道具三角面求接触。求解使用当前固定步的位姿，接触响应调整平移和速度。试验膜仍使用已验证的闭合凸面通路。

用正式Donut P r866静态USDZ、证据包内的`ContactRod_4mm.usdz`和`ExactTracks.json`复跑。签名应用按原局部轨迹相对重力对照推进真实物理步，另核对交换气球与道具角色，以及旋转普通ContactPads道具的支撑。

```sh
app="/path/to/BalloonBox.app"
run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-DonutRigidContact.XXXXXXXX")"
contact_input="/path/to/unpacked/contact-evidence"
cp Tests/Fixtures/ContactPads.usda "$run/ContactPads.usda"
(cd "$run" && /usr/bin/usdzip --arkitAsset ContactPads.usda ContactPads.usdz)
"$app/Contents/MacOS/BalloonBox" --offscreen-donut-rigid-contact-check \
  "/path/to/Donut_P_r866_Open_Static.usdz" "$contact_input/ContactRod_4mm.usdz" \
  "$contact_input/ExactTracks.json" "$run/ContactPads.usdz" "$run/output"
```

2026-11-26签名应用读取Donut的911,240个面及圆头杆的3,072个面。旧组件包围盒版本在居中、偏置的起点分别多推16.786和16.565毫米。新路径两条轨迹的首步都与自由重力对照完全一致，居中121个采样位置均无额外响应。偏置在第42个采样开始，以0.026毫米的位置修正响应原网格接触，与独立三角面计算的首次交叠采样一致。对调导入角色后，居中仍无响应，偏置同样能检测到接触。旋转的ContactPads仍在中心高0.98米处托住普通气球，从组件间隙释放时落到中心高0.42米的地面位置。`donut-rigid-contact.json`记录每步位姿。

## 固定中心刚体旋转

在物理运行中，旋转环沿当前几何中心的实际转动弧搜索导入网格的首次接触，起点分离时在接触前停下。已核实的起始切点允许向外离开，继续转动时仍搜索其后的接触。暂停后仍可完整编辑旋转。已启用局部试验膜的气球使用柔膜接触路径。

主线`90dfeed`用原Donut P r866、4毫米圆头杆和固定中心轨迹无窗口复验。净空路径从45°转到-45°。另一条路径两端均有净空，杆从135°转向45°时在106.373°停住。重复向内转仍停在接触边界，反向10°可以退出。固定中心、停止角度及原件指纹与独立签名回执一致。

主线`c987f1a`的签名复跑增加了原网格起点切触对照。由该接触继续向内请求得到0°，向外请求完成0.5°，长弧转动的下一处接触发生在请求弧长的81.807%。既有起点分离路径仍在106.373°停止。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-donut-rigid-rotation-check \
  "/path/to/Donut_P_r866_Open_Static.usdz" "$contact_input/ContactRod_4mm.usdz" \
  "/path/to/RotationExactTracks.json" "$run/rigid-rotation"
```

## 组合平移与旋转

按住Shift拖动旋转环，可让导入道具同时移动和转动。起始姿态分离时，两种动作沿同一进度推进，在原网格首次接触前共同停下。纯旋转仍走固定中心的切点路径，暂停时可继续摆放。

主线签名应用用原Donut P r866和4毫米圆头杆复跑36毫米平移叠加90°转动。净空路径完整通过，受阻路径在41.2891%停止。停姿经原三角面核对仍有净空，沿同一路径再前进0.0001的进度便出现0.6034微米交叠。除运行耗时外，回执与独立签名版完全一致。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-donut-combined-motion-check \
  "/path/to/Donut_P_r866_Open_Static.usdz" "$contact_input/ContactRod_4mm.usdz" "$run/combined"
```

### 从真实贴合处起步

组合操作从原三角面已经贴合的位置开始时，按平移与转动共同产生的运动判断开合。沿当前接触面退开时继续检测之后的接触，向内压入时保留起始位置和角度。

主线签名复跑使用同一对原件，Donut为911,240个三角面，圆头杆为3,072个。精确贴合和相邻的实际可保存姿态均完整接受后退0.15毫米并转动0.5°，反向压入均接受0。退开后反向走两倍行程，在50%处再次接触。回执`donut-combined-contact-start.json`记录两件原件的哈希、贴合姿态和每段实际结果。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-donut-combined-contact-start-check \
  "/path/to/Donut_P_r866_Open_Static.usdz" "$contact_input/ContactRod_4mm.usdz" "$run/combined-contact-start"
```

## Donut 局部试验膜

### 暂停摆位与继续物理

暂停时可继续摆位。导入USDZ气球与道具真实穿模时，场景层级标记相关物体，视口描出轮廓，「继续物理」停用。摆位保持原样，移动到无穿模的位置后自动解除标记。启用局部试验膜时，检查使用当下变形的膜面。

签名应用用原Donut P r866和4毫米圆头杆复跑。干净相切、开放或封闭气室的净空、贯通孔均可继续。两件保持固定，从外侧干净贴合恢复物理，再推进压具0.12毫米，第一步产生局部膜形变。真实穿模的项目重开及共用历史恢复入口都会保持原姿态并标记涉及物体。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-donut-placement-gate-check \
  "$donut" "$contact_input/ContactRod_4mm.usdz" "$run/placement-gate"
```

`donut-placement-gate.json`记录轮廓、清除、可继续状态及运行施压值。

#### 同一网格的闭合部件包埋

暂停摆位检查逐个判断导入网格中分开的闭合部件。签名应用导入原Donut P r866和一个双部件网格，较大部件始终在外，边长50微米的小部件完全埋入膜材时，两个物体会同时被标记，保持原姿态和暂停。将小部件移到气室或贯通孔，可继续物理。

从仓库根目录运行。使用签名实测的[双部件夹具](../../Tests/Fixtures/DisconnectedPressFixture.usdz)，几何见[USDA源文件](../../Tests/Fixtures/DisconnectedPressFixture.usda)。`donut-component-containment.json`记录两件资产的哈希及三个摆位的继续状态。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-donut-component-containment-check \
  "$donut" Tests/Fixtures/DisconnectedPressFixture.usdz "$run/component-containment"
```

### 局部外膜形变

将已核验的Donut P r866作为USDZ气球导入。在固定中心时开启检查器的「局部试验膜」，取消固定会退出局部试验膜并恢复常规刚体操作。每步复用原网格空间索引，在变形后的外膜上定位实际接触。压入量来自外膜采样到闭合道具真实表面的距离。由相连的外膜采样共同定位单个局部区域，内膜跟随外膜形变。原三角面连接、贯孔和锚点保留。撤去道具后形变回到原网格。视口复用原索引缓冲，只修改局部顶点与法线。

沿用刚性接触复跑的Donut、4毫米圆头杆和两条原轨迹。签名应用走居中原轨迹，再让杆沿偏置原轨迹压住并移动。以同一相机拍摄气球本身，核对保持、暂停、撤杆和回弹，并比较加载存档后继续压移的第一步。可传入独立两阶段见证包的`TwoStage-r866.json`核对原面的索引与坐标。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-donut-imported-membrane-check \
  "/path/to/Donut_P_r866_Open_Static.usdz" "$contact_input/ContactRod_4mm.usdz" \
  "$contact_input/ExactTracks.json" "$run/membrane" "/path/to/TwoStage-r866.json"
```

首版固定压点验收`d1bf264`沿原轨迹居中通过121个采样，原顶点及摄影PNG均保持一致。偏置在第42个采样开始形变，第45个采样压住时有2,272个原顶点移动，最大111.4微米。同机位气球单独成像有435个像素变化，911,240个三角面的连接保持一致。撤杆后顶点和PNG精确恢复，版本3项目重开后能从受压形状继续首个卸载步。

用独立包`BalloonBox-Donut-P-r866-Local-TwoWall-Patch-REPLAY.zip`的`LocalPatch-r866.json`核对签名运行保存的锚点和位移。核对了正式GLB与USDZ的位置、索引及居中平移，签名锚点落在原外膜接触面的三角边上。独立表中的66对内外点均随同一局部位移场移动，匹配配对的原始间距约220微米，受压时最大变化约1.34微米。该索引只用于几何验收。求解区域随实际触点和道具尺寸确定。

连续压移的签名验收中，固定中心的Donut在偏置第42至56个采样持续形变，锚点移动3.21毫米。第44个采样落在`TwoStage-r866.json`核对的原外膜400810号面。该面超出首版范围，实际取点位于已变形的三角面上。保持时最后12步的锚点距离末帧至多0.42微米。居中121个采样保持净空，暂停画面逐字节一致。重开仍使用版本3，保存的6.25毫秒余量合入恢复时长后，首个继续压移步与原运行一致。撤杆后顶点和PNG精确恢复。`donut-imported-membrane.json`记录压移路径、原三角面、保持和存档对照。

## Donut 试验气室

导入确切Donut P r866后，固定几何中心并开启「局部试验膜」。其下「试验气室」默认开放，沿用现有局部接触。选择封闭时，记录当前气室在环境压力下的容积及气量。每个固定物理步根据当前真实内壁容积计算等温气体的相对压力，再与一个远区弹性形变模式平衡。当前试验从Donut局部+X方向压住，气体带动对侧内外壁的实际顶点，压区及远区共用原网格的顶点与法线。远区模式、响应速度和弹性系数均为这项原型的工程选择。

数值气室从签名样本的原内壁三角面及嘴口边界计算。在嘴口平面切出512个边界点，临时定向封盖，由有向三角面求容积。环孔保持贯通，视口与摄影只读取原双壁及求解产生的顶点位移。原USDZ继续通过本机只读资源引用。基准包的微位移样本用于判断体积量级。宽压具实验独立施加真实接触。 [r866内壁来源和容积基准](https://drive.google.com/file/d/13JnKzkNt4-SmQEAV69THhcx4JDvj9hee/view)

24毫米立方压具和Donut以原尺寸导入。压具在气球局部坐标的Y=12.002505毫米、Z=0处，从X=45毫米经过20个物理步到X=39毫米，保持52步。以同一布置和机位导出开放及封闭形变，包含压具本身。检查点保存时可在暂停状态更改压具摆位，重开后仍暂停。

```sh
air_run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-donut-air.XXXXXXXX")"
cp Tests/Fixtures/DonutWidePress.usda "$air_run/"
(cd "$air_run" && /usr/bin/usdzip --arkitAsset DonutWidePress.usda DonutWidePress.usdz)
"$app/Contents/MacOS/BalloonBox" --offscreen-donut-air-chamber-check \
  "/path/to/Donut_P_r866_Open_Static.usdz" "$air_run/DonutWidePress.usdz" "$air_run/output"
```

2026-11-26签名无窗口复跑中，静置容积为45.573563毫升。同一压具压住时，两种状态的局部位移均为2.280毫米。

| 状态 | 受压容积 | 相对气压 | 对侧原外壁位移 |
| --- | ---: | ---: | ---: |
| 开放 | 44.942053毫升 | 0千帕 | 0毫米 |
| 封闭 | 45.257533毫升 | +0.708千帕 | 1.740毫米 |

封闭态向对侧分摊0.315480毫升，气体仍压缩0.316030毫升。独立脚本用原GLB重建426,238个内壁源面和嘴口，从签名应用保存的实际Float32位移逐面重积分，最大容积差小于0.003纳升，两个状态的嘴口边界均无位移。同机位960×640图像的对侧轮廓向外移动11像素，压具独占区域29,450个像素完全一致。原USDZ指纹复验一致。

在受压时封闭，初始相对气压为0，原受压形状保持一致。固定中心下，暂停可编辑压具位置。开放态存档为版本3，封闭态存档为版本4。文件重开还原暂停的气量、压力、形变和压具新位置，继续一步逐值一致。移开压具后容积回到45.573566毫升。`donut-air-chamber.json`和两张`*-held.png`记录签名结果，`*-held-positions.bin`为按源顶点索引排列的UInt32索引和三个Float32居中坐标，均为小端序。桌面交互帧率留待实机核对。

### 宽压具持续压持

当已受压的实际外膜恰好贴住压具表面时，使用有限面距离和表面朝向判断是否仍有承托。压具真实退开后，试验膜重新卸载。封闭模式在固定气量下继续计算压力。该判断从现有受压检查点和两份原网格重建。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-donut-wide-hold-check \
  "/path/to/Donut_P_r866_Open_Static.usdz" "$air_run/DonutWidePress.usdz" "$air_run/hold"
```

签名应用用同一24毫米压具保持292步，约2.43秒。最后216步中，开放及封闭的局部位移都保持2.279923毫米，记录值逐步一致。封闭态的气量基准保持一致，表压在后段收敛到704.473帕，最大变化0.078帕。暂停时将压具移开0.30毫米，继续后两态压入降到1.979921毫米，封闭表压降到611.494帕。压具完全撤离后局部位移和封闭表压均回到0。两个存档重开后，继续的首步与直接运行逐值一致。`donut-wide-hold.json`记录该夹具的实测值。

## SceneState试验膜

在气球检查器开启「试验膜碰撞」。共享场景按原`1/120`秒物理步推进一张162顶点的试验膜。固定中心时，膜的局部形变仍可推进。全局暂停时可以摆放气球和USDZ，恢复时以当前摆位为起点。

有限面取自已导入的USDZ顶点和索引。读入时沿实际三角面的共享边拆成闭合子网格，逐个验证凸性、闭合绕序与支持平面，共面的三角对角线不参与连续搜索。以平台真实起止位置和角度求刚体运动路径。连续区间搜索给出步内共边见证，膜按真实面的边界裁剪与修正，再继续剩余时间。搜索耗尽数值预算时，使用有限面的端点修正。

开启试验膜后，完整通过上述校验的导入物体也提供自由气球中心球形代理的近点接触。斜面、有限边和端点均参与查询。其他导入物体的中心运动走原网格刚性接触，试验膜可使用其中已验证的闭合凸面。试验膜的闭合凸面入口面向低复杂度组件，当前每个网格部分最多256个三角面，每个闭合子网格最多16个不同平面。

从仓库根目录执行。输入用原ContactPads夹具生成，签名应用实际执行导入、布置、暂停、固定、短暂接触、继续运动和回弹，输出只放在临时目录。

```sh
app="/path/to/BalloonBox.app"
scene_run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-membrane-scene.XXXXXXXX")"
cp Tests/Fixtures/ContactPads.usda "$scene_run/ContactPads.usda"
(cd "$scene_run" && /usr/bin/usdzip --arkitAsset ContactPads.usda ContactPads.usdz)
"$app/Contents/MacOS/BalloonBox" --offscreen-membrane-check "$scene_run/ContactPads.usdz" "$scene_run/output"
```

2026-11-26，签名应用锁屏实测。从原ContactPads读取两个组件，以相同高平台共边轨迹使用SceneState的一步`1/120`秒。实际导入几何的独立交点采样核对了步内进入和退出。起点、中点和终点均无接触，产品搜索在11.77%处见证首次进入，25%处用有限面修正擦入。穿入量从1.648微米降到0，接触侧位移均方根约3.05微米，后侧23个锚点保持原位。原生求解网格读回162顶点和320三角面，侧移对照无命中。

平台随后完成指令并继续远离。全膜位移均方根从撤回阶段峰值17.46微米回落到3.34微米。全局暂停时改变摆位、解除固定仍保持膜步数和顶点。恢复后解除固定的中心下落，重新固定后中心保持原位。

### 共享Heart P3形变摄影

试验膜的位移在各个球壳三角面与中心组成的四面体中插值，叠加到原Heart P3的6,031个顶点。保留原索引和开放嘴口，检查实际三角面的有向面积。位移梯度过大时平滑减小映射幅度，逐面检查仍有翻面风险时继续缩小显示位移。这项处理只影响显示网格。碰撞仍按试验膜，Heart P3外轮廓与代理接触位置可能有偏差。

3D视口、轻量摄影和写实静帧读取同一份场景形变网格。写实静帧使用请求时的快照。默认关闭试验膜时，摄影和视口继续使用原网格。用上面的同一份USDZ执行压放验收，输出原图、压住、暂停和撤回后的固定机位图与数值回执。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-membrane-photo-check "$scene_run/ContactPads.usdz" "$scene_run/photo"
```

2026-11-26用同一签名应用无窗口复验。保持气球中心和机位固定，把实际导入的ContactPads压面从`X=-0.30m`移至`X=-0.20m`并保持。601×401画幅中，单独比较气球轮廓，两种摄影分别有1,581个位置变化，压侧各腾出1,397个位置。保持压具与相机姿态，仅换回静止网格作全场对照，轻量预览和写实静帧分别有9,709和11,183个像素变化。RealityKit回读与摄影快照一致，共6,031个顶点和11,999个三角形。

暂停时保持第24步，试验膜顶点、显示顶点和两种摄影的像素均逐项一致。松开后两种摄影的左缘由`x=202`回到原先的`x=199`，试验膜顶点位移的均方根从24.94毫米降到3.71毫米。先前拍摄用的压住快照仍可复现同一画面。关闭开关后两种摄影均逐像素恢复默认Heart P3。`membrane-photo.json`记录各阶段数值，`pressed-scene-rest-surface-control.png`保留相同压具姿态下的静止网格对照。

### 导入带缺口斜坡

[NotchedRamp.usda](../../Tests/Fixtures/NotchedRamp.usda)在同一个网格里包含两段闭合凸斜坡，中间有1.30米缺口。沿相同轨迹抬起模型，分别让斜面和缺口经过固定的气球。自由拖放也从相同位置比较试验膜路径和默认组件包围盒。整体凸包的支撑高度按两侧实读斜面之间的连线计算。

```sh
app="/path/to/BalloonBox.app"
ramp_run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-notched-ramp.XXXXXXXX")"
cp Tests/Fixtures/NotchedRamp.usda "$ramp_run/NotchedRamp.usda"
(cd "$ramp_run" && /usr/bin/usdzip --arkitAsset NotchedRamp.usda NotchedRamp.usdz)
/usr/bin/usdchecker --strict --arkit "$ramp_run/NotchedRamp.usdz"
"$app/Contents/MacOS/BalloonBox" --offscreen-notched-ramp-check "$ramp_run/NotchedRamp.usdz" "$ramp_run/output"
```

2026-11-26，签名应用无窗口读取一个网格、16个三角面。把斜坡抬高13厘米并松开，固定气球在斜面一侧测得19.13毫米试验膜位移均方根，Heart P3有5,604个显示顶点移动。压具和机位都保持原姿态，只恢复未受压轮廓作对照，481×321写实静帧有812个像素变化。缺口侧的同轨迹对照保持零位移。暂停允许移动斜坡和切换固定，膜保持第24步，恢复的首步到第25步。撤开后，固定中心的膜位移均方根回落到11.49毫米。

自由气球从相同的2米高度释放。早期组件包围盒对照在中心高1.62米处托住气球，整体凸包的计算接触中心高为1.270米。当前签名路径以实际导入分面求接触，默认气球与启用试验膜的气球均穿过间隙，落到中心高0.42米的地面位置。把释放位置移到斜坡一侧，两个模式的首个侧向接触沿实际斜面响应。回执为`notched-ramp.json`和两张同机位对照图。

## 道具固定与释放的离屏复跑

在仓库根目录用系统工具将`Tests/Fixtures/DonutWidePress.usda`打包。原Donut和4毫米圆头杆沿用本页「导入USDZ的刚性接触」的两个原件。压具源文件的边长是0.024米。

```sh
run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-props.XXXXXXXX")"
cp Tests/Fixtures/DonutWidePress.usda "$run/"
(cd "$run" && /usr/bin/usdzip --arkitAsset DonutWidePress.usda DonutWidePress.usdz)
"$app/Contents/MacOS/BalloonBox" --offscreen-prop-rigid-interaction-check
"$app/Contents/MacOS/BalloonBox" --offscreen-prop-fixing-check "$donut" "$run/DonutWidePress.usdz" "$rod" "$run/verification"
```

内置球与方块使用球面和有向方盒。USDZ道具从与视口一致的模型坐标读取三角面。物理每秒按120个固定步推进，释放后施加9.81米/秒²的向下重力，接触时计算法向冲量、摩擦和转动。未提供材料参数时，质量由包围体积估算，惯量以几何中心为参考。启用试验膜的固定气球用原始形面支撑自由道具；实际压膜形变由既有膜求解计算。高速物体使用有限次步内细分，极薄障碍的连续碰撞仍有覆盖边界。
