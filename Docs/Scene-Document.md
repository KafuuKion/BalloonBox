# 本机项目存档

工具栏「场景文件」通过原生文件面板保存或打开`.bbproj`。勾选「使用 gzip 压缩项目」时保存为`.bbprojgz`。两种文件均携带原有的场景 JSON，保存时可另选「内嵌背景原图」。已有`.balloonbox.json`及JSON版`.bbproj`仍可打开。版本2保存工作区和物理状态，版本3保存Donut局部试验膜，版本4保存封闭试验气室，版本5保存照片深度修正。对齐时所用样点深度与原图不同的项目使用版本6。独立分支的版本4照片修正及版本1的场景布置文件仍可打开。

内嵌时按原文件完整复制 HEIC、JPEG 或其他已导入的背景，写入时核对已保存的 SHA-256。重开先使用内嵌文件，外部原图移走也能恢复。未内嵌或内嵌图无法读取时，按原有书签及指纹查找外部原件，必要时可重新关联。书签由 macOS 解析，场景 JSON 另存文件名和指纹。Finder 快照独立存放，读取快照时只需要容器头和快照数据。

容器头为八个字节 `BBPROJ1\n`，其后是三个小端 `UInt64`，分别记录预览、场景 JSON 和背景原图的字节数。三段按同一顺序连续存放，附件的长度为零时省略。`.bbprojgz` 是同一字节序列的标准 gzip 流。背景原图按块复制，提交时以同卷原子替换发布成品。

### D84 原图附件复验

以 711,976 字节的既有摄影场景 JSON 和 399,772 字节的[D84 iPhone 15 原片](../Experiments/FixedCameraDepth/README.md#iphone-15实拍照片)复跑。配合同一份 522,603 字节预览附件，未压缩项目为 1,634,383 字节，gzip 项目为 969,508 字节。仅引用原图的未压缩项目为 1,234,611 字节。系统 gzip 解压后与未压缩项目逐字节一致。

移走本次测试用的外部照片后，在另一进程分别提取两种项目中的原文件，并沿用摄影的原生解码。两者的原图 SHA-256、3024×4032 的线性 Display P3 像素、576×768 的浮点视差及 iPhone 15 的拍摄参数均与原片一致。搬动已打开的压缩项目后，仍可从它另存背景原图。截掉 gzip 尾部时完整附件校验失败，单独读取只保留前 600,000 字节的压缩文件仍能取得同一快照。尝试内嵌不同内容的文件时，既有目标项目保持逐字节一致。该复验采用命令行容器与照片解码入口。

## 保存和恢复范围

- 隔离的同片内外双壁试验使用版本17。两件固定压具的真实位置与原件引用照常保存，并记录试验绑定姿态、最后一次合法求解姿态和实际变形顶点、积分位移与速度。重开先暂停，继续时从保存的物理步余量恢复，不用静止外观代替求解状态。任一原件缺失时保留完整试验，不推进；核对相同 SHA-256 重新关联后恢复，再手动继续。未启用此试验的项目不升级，旧版不能把 V17 静默当作 V9/10 打开。

- BX-33局部持续力隔离候选：只有项目含显式施力或撤力后的未完成回弹时，才保存版本11。文件同时记录Donut原件和导入网格指纹、原三角面及重心坐标、本地方向、大小及单位、面积和形状，以及生效足迹和稀疏顶点位移/速度。暂停中改设置或清除时，重开仍显示保存时的形变；继续才按新设置或撤力推进。缺原件或实际网格不匹配时，保留原状态并阻止推进，不将力贴到其他表面。无力时不升级旧项目。版本10留给独立的封闭双压具候选。
- 开放Donut双压具试验使用版本9。项目保存两件固定压具各自的局部膜状态、接触的三角面、有限面修正后的顶点和未走完的物理步。重开先恢复受压膜并检查摆位，点击「继续物理」后可单独撤开一件。封闭双压具项目仍使用版本8。[双压具跨进程重开验证](../Experiments/FiniteTriangleContact/JointOpenSupport/README.md#持压保存与独立重开)
- 有自由道具时，项目使用版本7，记录其固定状态、线速度、世界坐标系下的角速度及未走完的物理步。打开后先暂停，继续时从保存的姿态和速度演算。原有合法版本1至6项目里的道具均保持固定。自由USDZ道具缺件时可以继续编辑与保存场景，重新关联原件后可继续物理。
- 工作区和固定摄影机位可保存35mm等效焦距。原照片经过指纹核对后，整项目可恢复最近一次EXIF相机调整的撤回或重做，以及后来手调的镜头参数。旧文件缺少这些字段时沿用原有取景和镜头设置。[照片导入与相机视角](../Experiments/FixedCameraDepth/Lens.md#照片导入与相机视角)

- 保存内置气球、球体、方块、外部USDZ道具和USDZ气球。记录对象身份、标签、位置、旋转、固定、摄影布景标记、选中对象、暂停和工作区机位。
- 保存工作区面板的显示和宽度、摄影的视图和材质。无照片背景的场景摄影也保存所选机位、模式及已设置的摄影棚灯光。导出时是否携带背景拍摄信息保存在应用偏好中。
- 已应用的镜头设置随摄影配置保存，包含光圈、传感器、焦距、对焦位置、近远清晰范围与散景控制。旧项目沿用默认关闭的景深设置。照片和深度继续从其原资源读取。[镜头设置与复跑](../Experiments/FixedCameraDepth/Lens.md)
- 保存自由气球速度、下一固定步的时间余量、试验膜的求解顶点及速度和接触延续状态，以及VRM发束尾节点历史与求解余量。显示网格和碰撞几何由应用和原件重建。
- Donut局部试验膜保存锚点、方向、位移、速度和参与求解的原USDZ道具引用。打开后从原网格重建内外膜形变，可从暂停画面继续原步进。
- 封闭试验气室保存封存时的气量基准体积、远区形变幅度和速度。重开时由确切Donut原件重建内壁和数值封盖，即时算出容积与相对气压。只有封闭状态使用版本4，开放的单压具局部试验膜继续使用版本3。[宽压具存档复跑](../Experiments/FiniteTriangleContact/README.md#donut-试验气室)
- 保存期间暂停推进，完成或取消后维持保存前的运行或暂停状态。打开后保持暂停，点击「继续物理」后从恢复的状态计算下一步。固定开关可单独调整。
- 存档所需的自由USDZ气球或碰撞道具缺失时，物理保持暂停，场景仍可编辑。在场景层级重新关联全部所需原件后，可手动继续。参与碰撞的摄影布景也按此处理。照片背景缺失只影响摄影。
- 外部USDZ、VRM人物及未内嵌的背景照片使用macOS文件书签引用，重开核对已记录的SHA-256。带安全范围的引用在实际读取时持有只读授权，普通引用仍须通过本机文件权限。
- 打开时按文件恢复当前窗口的场景布置。无法读取的资源按名称提示，其他对象可以编辑。再次保存会保留暂不可用的对象记录和原引用，资源恢复可读后可重开。
- 「资源未找到」留在场景层级的原对象行。通过「重新关联…」选择本机USDZ后，更新该对象的书签，保留对象ID、顺序、位置、旋转和固定状态。
- 「场景文件 → 从文件夹恢复原件…」一次核对工作区中有内容指纹的 USDZ。查找所选目录及其中与旧原件目录同名的子目录，只采用同名、同指纹的唯一候选。仍可读取的确切原件沿用当前书签，已加载的模型保留当前网格与摆位。整批可一次撤回，保存项目后记住新的路径。
- 新导入有可读取的内容时会记录可选SHA-256。手动重新关联已记录指纹的对象时核对整个文件，因此可以选择另一路径下通过原配方重建的逐字节副本。旧场景缺少指纹时，选择面板说明无法核对身份，由用户点「确认关联」来采用所选文件。
- 背景照片的固定机位独立于工作区机位保存。相对深度记录定向后照片上的归一化参考点和对齐比例，重开重新读取辅助深度并恢复比例。照片查看状态、写实和HDR开关一并恢复。旧项目缺少HDR字段时默认开启。关闭HDR期间仍引用同一原照片，保存后重开会重新读取原件的颜色、高光和深度。没有摄影字段的旧文档仍可打开。
- 照片深度修正随原照片指纹、已定向辅助图尺寸及改动样点保存。重开先核对照片，再把修正叠加到实际辅助深度上。原件或辅助深度暂不可用时，项目保留摄影记录及修正。局部恢复使用原照片的辅助深度。[照片深度编辑](../Experiments/FixedCameraDepth/Depth-Editing.md)
- 对齐使用点下「对齐深度」时的有效样点。与原图不同的样点深度随项目保存，以便重开恢复当时输入的场景距离。笔刷、渐变、局部恢复及撤销保留当前全图比例。显式重新对齐时再读取该点的有效深度。
- VRM人物保存原件指纹、人物ID、位置、旋转、骨骼姿势、表情权重、视线目标及「拖动摆姿」选中的部位。重开时，如果人物支持该手腕或腿，恢复对应控点。导入VRMA时一并记录动作原件指纹和所选时点，重开时与手动姿势叠加。动作文件不可用时，人物保留手动姿势。在「人物设置 → 动作时点」选择「重新关联动作…」，可从同一指纹的原件恢复存档时点及仍适用的发束检查点。重新关联可撤回。版本1的发束从恢复的姿势初始化。[VRMA持久化与复跑](../Experiments/VRMProbe/README.md#随项目保存与重开)
- 已应用的主光方向、地面投影校正方向、主光相对强度、主光及补光色调、补光比例、主光直径与距离、估光开关和局部接收面随照片固定机位保存。主光距离以照片对准点为起点，单位为米。关闭估光时也保留已手调的值。旧文件未记录主光尺寸时沿用直径0的方向光。接收面参数记录已应用的画幅范围和世界高度，移除接收面后保存为关闭。
- 照片、USDZ、人物或动作暂不可读或内容指纹不匹配时，工作区显示原文件名。已恢复的场景可继续编辑，缺失资源的引用及设置随项目保存。资源恢复后可导出照片。[资源移位与历史恢复](Action-History.md#资源移位与缺件)

### 局部持续施力的隔离界面

选中固定的确切 Donut，开启「局部试验膜」并保持「试验气室」开放。在视口右键点按此气球的可见表面，选择「在此选取局部施力点」，再从右侧检查器填写本地方向、大小、投影面积和形状。选点与填写不改变形变，「应用施力」一次提交整组设置，「清除施力」撤去力；两者均可撤回。力和摆位分别编辑，普通拖动和观察中心菜单沿用原入口。若刚性压具占住同一表面，先撤开压具再选点。

这里是持续施力原型，不是直接手工雕刻膜或经物理标定的材质；检查器候选尚未经可见窗口验证。

### 直接局部塑形（独立源码候选）

只包含外部 USDZ 直接塑形的项目继续使用版本12。模型层一次设置固定 Donut 或确切的正式 Round Normal USDZ 的单一局部位移或还原，可在全局暂停时编辑；不自动开启膜求解或施力，不改中心、速度或USDZ原件。文件只记录同一原件和实际网格的指纹、源面重心锚、足迹与所需位移，重开从真网格重建；原件不匹配时保留定义，不把它贴到其他面。持续力清除后仍保留塑形；两者可在开放状态于显示网格叠加。解除固定、刚性压具占住膜面或封闭气室时保留塑形记录但不把它当作碰撞形状。视口右键菜单与检查器都以「塑形」明确区分「施力」：选点后输入本地位移，再点「应用塑形」或「还原塑形」；设置可撤回。候选尚未做可见窗口验证，不是鼠标笔刷或物理校准。
Round Normal 只开放直接建模；持续施力、气室和局部压具接触仍按原来的 Donut 条件。Round Normal 重开核对实际导入的三角面序、法线和网格指纹；绝不改写 USDZ 或摄影材质选择。

固定内置 Heart P3 也可使用相同的「直接局部塑形」入口。只有项目中存在内置 Heart 塑形才写版本13，引用内置精确网格和其当时尺寸的指纹，不生成外部资源书签；旧项目和 Donut/Round Normal 的版本不变。右键选点以当前可见的 P3 为准，程序生成备选几何不提供此入口。开启原内置「试验膜碰撞」或解除固定会暂时隐藏已保存的塑形，关闭试验膜并固定后仍可还原原编辑。摄影保留原拍摄参数，试验膜、持续力和碰撞不因塑形而启用或改用新几何。

## 从物理检查点继续

在项目目录从签名应用运行以下命令。第一个进程用ContactPads和VRM发束夹具推进实际求解器，保存后记录原场景下一步。第二个进程打开存档，确认暂停后再继续，并对照同一个物理步。

```sh
app="/path/to/BalloonBox.app"
exe="$app/Contents/MacOS/BalloonBox"
run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-project-checkpoint.XXXXXXXX")"
document="$run/project.balloonbox.json"
cp Tests/Fixtures/ContactPads.usda "$run/ContactPads.usda"
(cd "$run" && /usr/bin/usdzip --arkitAsset ContactPads.usda ContactPads.usdz)
python3 Experiments/VRMProbe/make_spring_bone_fixture.py "$run/fixtures"
"$exe" --offscreen-project-checkpoint-save "$run/ContactPads.usdz" "$run/fixtures/spring-world.vrm" "$document" "$run/output"
"$exe" --offscreen-project-checkpoint-reopen "$document" "$run/output"
```

2026-11-26，两个签名进程核对了48,446字节项目文件。保存时，自由气球以0.802米/秒下落，固定气球的162个试验膜顶点处于回弹中，碰撞平台有7厘米位移等待下一步处理。重开保持第37步的暂停画面。档内6.25毫秒余量与继续时传入的4.17毫秒合并后，膜和VRM发束推进到第38步。自由气球的位置与速度、试验膜顶点与显示网格、6个发束蒙皮顶点均与原进程的下一步完全一致。

同一组验收复原摄影棚机位、写实开关、USDZ摄影材质和工作区面板。另启无窗口控制器实测左右面板224和331点的宽度及折叠状态。`project-checkpoint-save.json`与`project-checkpoint-reopened.json`记录写读进程、暂停状态及下一步对照。

要单独复跑缺少碰撞道具的路径，保存原件的逐字节副本，再用不同的USDZ覆盖临时目录中书签指向的文件。重开进程内尝试继续物理和关联同名错件，再从新路径关联原件并手动继续。运行该路径时可以省略上面的普通重开命令。

```sh
mkdir "$run/relink"
cp "$run/ContactPads.usdz" "$run/relink/ContactPads.usdz"
cat "/path/to/different.usdz" > "$run/ContactPads.usdz"
"$exe" --offscreen-project-checkpoint-reopen "$document" "$run/output" --relink-physical-usdz "$run/relink/ContactPads.usdz"
```

签名进程用标记为摄影布景的ContactPads验证了这条路径。同名错件被拒绝，尝试继续后，试验膜、VRM发束和各自约6.25毫秒的步进余量均保留。关联另一条路径下指纹一致的原件后仍保持暂停。手动继续的第38步与原进程完全一致。`project-checkpoint-relinked.json`记录指纹、暂停状态和第一步对照。

## 版本1场景布置复跑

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

## 恢复照片固定机位和深度对齐

用[固定机位夹具](../Experiments/FixedCameraDepth/README.md)生成的`depth.heic`，从签名应用保存后再启动独立进程重开。文件存放于临时目录，场景只记录背景引用与摄影参数。

```sh
app="/path/to/BalloonBox.app"
exe="$app/Contents/MacOS/BalloonBox"
run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-scene-photo.XXXXXXXX")"
photo="$run/depth.heic"
document="$run/heif-scene.balloonbox.json"
cp "/path/to/depth.heic" "$photo"
"$exe" --offscreen-scene-photo-save "$photo" "$document" "$run/output"
"$exe" --offscreen-scene-photo-reopen "$document" "$run/output"
cmp "$run/output/photo-scene-before-preview.png" "$run/output/photo-scene-reopened-preview.png"
cmp "$run/output/photo-scene-before-still.png" "$run/output/photo-scene-reopened-still.png"
```

2026-11-26无窗口使用现有2,427字节的EXIF 6深度HEIF夹具，SHA-256为`290ad5d98f2a1cd5c0e472b110765ebd0a2238402c84a6fd2d66268dc8dae18c`。从产品导入入口绑定照片机位，在`[0.5,0.24]`以1.25米对齐，再移动工作区机位。场景只保存书签、指纹和摄影参数。另一签名进程重开后，恢复独立的两个机位、气球位置、参考点与深度比例。128×192两张摄影PNG均逐字节一致，轻量预览中近区遮住4,635个气球投影像素，远区保留1,558个。

可将这份测试副本暂时设为不可读，再验证保存时保留该照片记录。权限改动仅作用于测试副本。

```sh
chmod 000 "$photo"
trap 'chmod 644 "$photo"' EXIT
"$exe" --offscreen-scene-photo-reopen "$document" "$run/output" --expect-missing
cmp "$document" "$run/output/photo-scene-missing.balloonbox.json"
chmod 644 "$photo"
```

`photo-scene-save.json`、`photo-scene-reopened.json`和`photo-scene-missing.json`记录进程、机位、遮挡和原文件引用的验收结果。

### 实拍HEIC整项目

2026-11-26在锁屏环境下使用[D84 iPhone 15原照片及同一遮挡摆位](../Experiments/FixedCameraDepth/README.md#iphone-15实拍照片)。使用产品的整项目读写流程生成2,666字节的版本2文件，由另一个签名进程通过保存的只读访问书签重新读取原HEIC。原文件SHA-256一致，场景文件记录书签、指纹和摄影参数。

重开后，照片与工作区两个机位保持独立。`(0.40, 0.72)`参考点、比例`3.0488286`、完整576×768相对深度和竖幅归一化焦距`(2.0388699, 1.5291524)`均一致。投影主点沿用画幅中心。432×576轻量预览与写实静帧各和保存前逐字节一致，重新生成的项目文件也逐字节一致。[前景与背景选点](../Experiments/FixedCameraDepth/README.md#前景与背景选点)

## 恢复主光与局部接收面

用[局部接收面验收夹具](../Experiments/FixedCameraDepth/README.md#照片局部接收面)的左右亮区照片。签名应用从产品摄影入口导入照片、手调主光位置及色调、应用局部接收面，随后在另一个进程重开。241×241写实PNG和接收面上的88条阴影射线结果完全一致。与初估画面相比，手调后的阴影中心横向移动43.3像素，移除接收面后有88个背景像素恢复原值。2,481字节的场景文件保存书签、照片SHA-256和设置。

沿用上述签名应用的`exe`。以下同名替换只操作临时测试副本，保留原路径和文件身份。

```sh
run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-scene-lighting.XXXXXXXX")"
photo="$run/receiver-source-left.png"
document="$run/lighting.balloonbox.json"
cp "/path/to/receiver-source-left.png" "$photo"
"$exe" --offscreen-scene-lighting-save "$photo" "$document" "$run/output"
"$exe" --offscreen-scene-lighting-reopen "$document" "$run/output"
cmp "$run/output/lighting-scene-before.png" "$run/output/lighting-scene-reopened.png"
cat "/path/to/receiver-source-right.png" > "$photo"
"$exe" --offscreen-scene-lighting-reopen "$document" "$run/output" --expect-wrong-photo
cmp "$document" "$run/output/lighting-scene-wrong-photo.balloonbox.json"
```

同名替换触发原照片不可恢复提示，场景对象仍可编辑，后台保留原照片引用和校准以供另存。`lighting-scene-save.json`、`lighting-scene-reopened.json`和`lighting-scene-wrong-photo.json`记录独立进程、照片指纹和画面比对。

### 恢复主光面积

2026-11-26签名应用以原Round P、已注册的照片水平面、85毫米主光直径和280毫米主光距离保存整项目。另一进程核对原照片内容后重开，写实PNG逐字节一致，同样保留3,953个半影采样。删去面积光字段模拟旧项目时，恢复直径0，结果与保存前的方向光对照逐字节一致。将临时照片副本换为同名同尺寸的另一张图后，原灯光配置保持待恢复状态，另存文件与原项目逐字节一致。关闭估光和使用零直径时，单独修改过的距离也可保存。

使用[面积光验收](../Experiments/FixedCameraDepth/README.md#主光面积与柔影)生成的`round-p-area-source.png`，将照片副本和项目文件留在同一临时目录。保存与重开使用两个进程。

```sh
area_project_run="$(mktemp -d "${TMPDIR:-/tmp}/BalloonBox-AreaProject.XXXXXXXX")"
cp "$area_run/round-p-area-source.png" "$area_project_run/photo.png"
"$app/Contents/MacOS/BalloonBox" --offscreen-scene-area-light-save "$model" "$area_project_run/photo.png" "$area_project_run/round-p.balloonbox.json" "$area_project_run/output"
"$app/Contents/MacOS/BalloonBox" --offscreen-scene-area-light-reopen "$area_project_run/round-p.balloonbox.json" "$area_project_run/output"
```

## 双壁与人物版本兼容

旧轴向双壁档的版本17继续按实际 `pairedWall` 字段使用单人物结构；多人档的版本17仍使用 `avatars`。旧斜压版本18以实际 `obliqueWall` 字段识别，人物独立暂停的版本18仍使用 `avatars`。人物表面锚点的版本19保持原结构。含气球局部锚点、Round 持压、人物局部弹簧力或受支持斜压状态的项目使用版本20。轴向双壁与新版人物数据也可在版本20同存。Round 记录活动的粗网格或细分支撑，重开前先核气球和压具原件，缺件时保留持压记录。直接读取和重写旧档沿用其原版本结构。未启用斜压的构建拒绝含斜压检查点的项目。

## 恢复VRM人物与姿势

两名或以上VRM人物的项目使用版本17。字段 `avatars` 逐件保存人物UUID、原件书签、SHA-256、摆位、编辑和支持的检查点，`activeAvatarID` 保存人物控件的当前对象。反复导入同一原件产生不同的场景UUID，共用相同的模型指纹。版本1–16现有的单件 `avatar` 字段仍可读取。多人物项目缺少原件时，从场景层级重新关联指定人物，其余可用人物仍可编辑和保存。

重开场景会从本机书签读取VRM原件并核对SHA-256。照片的固定机位和工作区机位分别恢复。原件暂不可读时，人物引用和姿势保留在文件中。

用[官方Twist夹具](../Experiments/VRMProbe/README.md#公开样本)、ContactPads与已有深度HEIF跑保存和重开。以下命令都用签名应用执行，每次调用启动一个独立进程。

```sh
app="/path/to/BalloonBox.app"
exe="$app/Contents/MacOS/BalloonBox"
run="$(mktemp -d "${TMPDIR:-/tmp}/balloonbox-vrm-scene.XXXXXXXX")"
vrm="$run/Twist.vrm"
cp -c "/path/to/Twist.vrm" "$vrm"
document="$run/twist-scene.balloonbox.json"
"$exe" --offscreen-scene-vrm-save "$vrm" "/path/to/ContactPads.usdz" "/path/to/depth.heic" "$document" "$run/output"
"$exe" --offscreen-scene-vrm-reopen "$document" "$run/output"
cmp "$run/output/vrm-scene-before-preview.png" "$run/output/vrm-scene-reopened-preview.png"
cmp "$run/output/vrm-scene-before-still.png" "$run/output/vrm-scene-reopened-still.png"
```

2026-11-26用官方Twist、ContactPads和已有深度HEIF复跑版本1。5,126字节场景引用三份本机原件。保存时Twist左上臂转24°、左手绕Y轴转-17°、开心表情权重为0.67，并看向固定机位附近的世界点。独立签名进程重开后，人物原ID、选中、位置、旋转、手姿、表情、视线及36,470个三角面的姿势哈希均一致。128×192轻量预览和写实静帧与保存前逐字节一致。

重开后可在暂停中移动同一人物、将左手改为13°、调整表情和视线。对应的摄影预览变化，RealityKit回读的世界坐标与摄影网格最大误差小于0.28微米。另存保留原USDZ和HEIF引用。人物测试副本暂不可读时，两件其他对象和照片仍可打开，重存与原场景文件逐字节一致。

```sh
chmod 000 "$vrm"
trap 'chmod 644 "$vrm"' EXIT
"$exe" --offscreen-scene-vrm-reopen "$document" "$run/output" --expect-missing
cmp "$document" "$run/output/vrm-scene-missing.balloonbox.json"
chmod 644 "$vrm"
```

`vrm-scene-save.json`、`vrm-scene-reopened.json`和`vrm-scene-missing.json`记录原件指纹、进程、姿势及画面哈希。继续编辑的样例为`vrm-scene-edited.balloonbox.json`。
