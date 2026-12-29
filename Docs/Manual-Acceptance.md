# 人工验收

从[七族GLB交接包及摘要](Refactor/Evidence.md#七族glb交接包)查找每族的四态ZIP。复核旧项目时按[12月4日三族原包与指纹](Refactor/Evidence.md#版本和可用资料)重联，保留项目原来使用的版本。

## AVBD V2 主线版验收补充（2026-12-27，`main` @ `0047505`，含审计加固 `aef935b`）

最新本机验签版本由 `bash Scripts/build_app.sh` 构建输出至 `${TMPDIR}/BalloonBox-build/BalloonBox.app`（含 `BalloonBoxProjectQuickLook.appex`，`codesign --verify --deep --strict` 通过，零 `AVBDBench`/离屏代码编入）。详细实测指标与剩余事项盘点见 [Progress.md](Progress.md) 与 [AVBD-V2-Progress.md](Refactor/AVBD-V2-Progress.md)。

- **七族统一充放气观感与交互验收**：除原有 Round v11 / Donut D20 v5 / Treble `.npz` 交接包外，现可直接导入 2026-12-27 统一交接包中的全部七族 GLB ZIP（`01-round`、`01-donut`、`01-treble`、`01-notes`、`01-bunny`、`01-rabbit-cookie`、`01-heart`）。重点核对：
  1. 无阻碍充气（`D → P → Normal → MAX`）与放空（`MAX → Normal → P → D`）全过程圆润饱满、晶莹顺滑，无顶部凹陷、无雪人双球、无放空拉丝；
  2. `Notes` 在 `D → Normal` 区间颈部笔直利落、无过早鼓包（lump），仅在 `Normal → MAX` 与其他族一致地平滑展开颈部；
  3. 顶着固定板/道具继续充气时颈部自由同步拉长撑宽，撤板后同步变短变细回弹，全程不自动暂停、不冻结气量；
  4. 腔内道具（方块、球体、`torus.usdz`）放空包裹、拖动折返与回充 0 穿模、0 换侧；拖动松手最后一段位移连贯，固定道具松手后无异常滑移；
  5. 同一作用点同向持续调力时场景保持推进，停止单只气泵时其他自由物体照常下落/运动；
  6. 旧 v24 `.bbproj` 项目（含旧 Round 缩减网格项目如[三球同场充放气.bbproj](Refactor/Evidence.md#v24三球场景)、`Round-自由环形道具.bbproj`）无损打开并升级保存为 v25，水晶材质壁厚与写实静帧 Tier-2 精修正常，HDR/HEIC/EXIF/PSD/VRM/Quick Look 无回归。
- **已知非阻塞艺术项**：`Bunny` 静态 MAX 姿态主体相对 Normal 略有拉长变形（属静态资产形态微调，非物理阻塞项，待后续有 Blender 环境时低成本调整）。

---

历史重构前基线版本为[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-021802.DgI3MX/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-021802.DgI3MX/BalloonBox-0.1.0-macOS-arm64-20261227-021802.DgI3MX.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261227-021802.DgI3MX/build-receipt.txt>)。产品源提交`8f4580f`，版本0.1.0，适用于Apple Silicon及macOS 26以上。本机临时签名，应用、Quick Look扩展严格验签及ZIP解包回读均通过。[离屏实测范围](Fold-2026-12-26.md)

## 1. 水晶乳胶选择与三族观感

先看[四态对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/material/清透粉与原三色对照.html>)和[清透粉同场项目](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/ClearPink.bbproj>)。对照页可拖动分界线，切换排空、松弛、正常和最大四态。左侧沿用原透粉、透蓝、透黄，右侧统一为「清透粉」。打开项目后可直接在「摄影」的「选中物体的摄影材质」切换新旧预设。重点看背景细节、膜面的明暗和卷边颜色。[材质依据及本机适配](Crystal-2026-12-26.md)

原三色的高光可另看[同场成片](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/light/key3fill1_3/crystal-three-families.png>)及[带预览示例项目](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/原三色-调整高光.bbproj>)。这组示例使用主光相对强度3、补光强度倍率1.3，补光配比不变；用户可调整或还原初估。原背景附件未修改，SDR导出映射有变化，全局默认未改变。

初估对照：[三族同场成片](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/acceptance/crystal/output3/crystal-three-families.png>)及[同场项目](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/原三色-初始估光.bbproj>)。背景为生成的窗框照片，气球为真实渲染。旧项目如有气球缺件，在「场景文件」选择「从文件夹恢复原件…」，选中[原件文件夹](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/originals/>)即可批量恢复。也可以逐个重新关联[Round v11](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/originals/BalloonBox-Round-v11-OPEN-Physics-Handoff-20261204.zip>)、[Donut D20 v5](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/originals/BalloonBox-Donut-D20-v5-OPEN-Physics-Supplement-20261204.zip>)和[Treble](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/originals/BalloonBox-Treble-OPEN-Physics-Supplement-20261204.zip>)交接包。实物参考：[充气商品图](https://i.ebayimg.com/images/g/ZGAAAOSwLgZnxyce/s-l1600.webp)、[未充气商品图](https://i.ebayimg.com/images/g/YrwAAOSwZvhnxyWG/s-l1600.webp)。

四态图：[排空](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/cycle/output/crystal-deflated.png>)、[松弛](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/cycle/output/crystal-puffed.png>)、[正常](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/cycle/output/crystal-normal.png>)、[最大](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/cycle/output/crystal-max.png>)。

1. 选中一只气球，在顶部「摄影」菜单的「选中物体的摄影材质」依次选择「水晶乳胶（透粉）」「水晶乳胶（透黄）」「水晶乳胶（透蓝）」和「水晶乳胶（清透粉）」。再选其他气球重复操作，确认每次变化只作用于当前选中的气球。
2. 在3D场景和轻量摄影预览中查看四种预设，再打开「写实静帧」检查水晶乳胶在场景摄影中的透光、反射和颜色。
3. 分别操作Round v11、Donut和Treble的「排空」「松弛」「正常」「最大」状态。D/P不拉伸时微透至近不透，正常与最大状态清透；整体应清澈、不模糊、透明鲜亮且有颜色。形状、卷口和受光高光均按实际成片判断。
4. 在同场项目开启「使用照片估光」，选择「主光（照片估光）」，将「主光相对强度」设为3、「补光强度倍率」设为1.3并点「应用」，查看高光和背景的相对亮度，与上方原始成片对照；这组数值是当前样例的同场实测建议。可点「还原初估」比较初始估光。
5. 在不同气球间切换选中项，使用⌘Z撤回、⌘⇧Z重做，再保存并重新打开项目，确认每只气球的材质选择和画面仍对应原对象。另打开一份以前保存的项目，确认能按项目原有外观打开并可为选中的气球单独切换材质。

## 2. HEIC、HDR、景深锁屏和Photoshop

使用[D84全尺寸HEIC](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/evidence/photo/d84-r2/d84-full-resolution.heic>)和[四层PSD](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/evidence/photo/d84-r2/d84-layered.psd>)进行设备验收。

1. 在支持HDR的显示器上从BalloonBox打开HEIC摄影，切换「HDR渲染」，确认高光显示随开关变化。
2. 将HEIC传到iPhone，在「照片」中设为锁屏并开启景深效果；确认前景能遮住部分时间，气球位于预期景深层。
3. 在Photoshop打开PSD，查看背景、气球图层及深度层；编辑或关闭蒙版，确认图层可继续编辑且画面关系正确。

## 3. 充放气、接触和形状

跨机器验收使用[v24三球原件和同包预览](Refactor/Evidence.md#v24三球场景)。先检查[项目版本校验](Scene-Document.md#充放气气球的连续物理存档)。打开副本后确认三份12月4日原包均已关联，续算并另存为v25，再重开检查保存帧和三种取景。

在原机可直接打开[三球同场充放气](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/三球同场充放气.bbproj>)，点「继续物理」。从左到右，Round充气、Donut放气、Treble充气，初始速率分别为每秒2、1、2升。把Round改为每秒5升，点「保持当前气量」，核对Round的当前气量与目标气量相同。撤回后再拖动目标气量反向放气。留意另两只气球是否持续按各自速率变化。项目保存了三种取景，附[项目预览](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/58d947d/三球同场.png>)。

直接打开本机样例[Round](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/Round-自由环形道具.bbproj>)、[Donut](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/Donut-自由环形道具.bbproj>)、[Treble](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/samples/本机验收/Treble-自由环形道具.bbproj>)。三份项目都已放入自由环形道具，保存到放空至正常区间的35%，默认选中道具。选中气球可查看气体体积和道具在腔内占用的体积。打开后点「继续物理」，立即横拖约20毫米再折返。要看局部，选择「环形道具近景」。要充到最大，切到「完整充放气」并选中气球。样例从本机读取模型原件，Finder预览可用上方带预览图的摄影项目检查。

用三族交接包从「添加对象」选择「导入充放气气球（Round v11、Donut、Treble）…」。逐族运行「排空」至「最大」再放气，观察各阶段的整体轮廓、颈部、卷口与眼部；再用固定物体挡住气球继续充气，移动物体观察接触、倒开和恢复过程。D到P、P到正常、正常到最大各段连贯，无突跳或异常形态；实际操作与画面跟手自然。可对照[三族逐帧位移](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/neck26/逐帧位移.html>)查看12升附近和起充时的变化。

用[放空与回充剖面](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/resolved23/放空与回充剖面.html>)查看环形道具、方块和球体的实测膜面。环形道具可以对比固定和自由状态。用Treble放空后先静置1秒，再回充至正常，观察折层分开和继续运动的过程。另在部分充气时保存，重开后立即拖动腔内道具，观察起步、折返和快速松手。可参考[贴地横拖对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/floor28/贴地横拖对照.html>)，对比Treble中环形道具横移20毫米时的接触。可在工作区把小道具拖过气嘴，观察净腔容积随进入的部分变化。也可把两只气球相邻放置后同时充气，观察接触处是否平顺。

重开Treble自由环样例，横拖后稍放气，再回充至「正常」。留意接近地板的一小块膜面在离地时是否突然弹动。[逐帧位移对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/curvature/横拖后显示位移-tri65.html>)可切换回充和到达目标后的2秒，重点看回充第73帧和保持第56帧。

用[眼孔与上环对照](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/late/surface21/眼孔与上环对照.html>)查看Treble从正常气量到最大气量的五个运行状态，重点比较眼孔右侧尖角和上环褶痕。

用Treble对照[板边充气侧视](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/treble-review/Treble对比.html)，重点看上部在15至18升之间从板的侧边绕出时是否连续。侧视图可按气量拖动。

分别在三族OPEN气球上选点施力，观察持续受力时形变和静置表现；调整参数后分别取消和应用，撤回、重做并保存重开，再清除施力；旋转气球后重新选点，观察选点位置、反馈和操作是否直观。

在Round v11与50mm外部固定球保持接触时，按住拖动并在同一次按住期间来回换向，观察新膜是否继续随输入更新，松手后是否收敛。记录屏幕上的接触、换向和松手恢复过程；离屏66次换向回放不能替代上屏验收。

## 4. VRM人物观感

[工作区贴图变换](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/world/vrm-workspace/README.md)已用棋盘图核对。

导入带MToon材质和法线贴图的VRM人物，在3D工作区和摄影中查看贴图颜色、表面细节、阴影、边缘光和MatCap效果；播放动作并观察人物姿势和发束。确认材质呈现自然，人物外观与文件本身一致。

## 5. Finder、窗口操作、保存与恢复

- 在Finder用Quick Look预览项目，并通过「打开方式」或双击打开；将项目、照片和模型拖入工作区，确认处理顺序和当前项目状态符合预期。
- 从上方当前发行版启动BalloonBox，在真实窗口拖动顶部中央短条，确认能移动窗口。
- 在工作区窗口中分别按`⌘W`和`⌘H`，确认窗口隐藏、场景渲染停止；从Dock打开BalloonBox，或在「窗口」菜单选择「显示工作区」，确认窗口和渲染恢复。还可在充气过程中隐藏窗口，隔几秒重新显示，观察气量从隐藏处继续。再用手动暂停的项目做一次，确认保留暂停状态。
- 在真实菜单中核对「场景文件」「摄影」「工作区设置…」的快捷键；在3D视口、场景层级、深度编辑画布和文字框间切换焦点，检查同一按键按速查表作用。若曾设置自定义导航键，确认旧绑定仍优先且菜单不显示被占用的按键。
- 在摄影灯光列表分别选中主光和补光行，按住Delete／⌫，确认按住期间的重复键事件留在对应灯控，不影响场景中的选中物体；文字输入框聚焦时仍照常输入和删除文字。
- 按`⌘N`新建项目，添加一个可识别的物体后退出并重新启动BalloonBox，确认自动恢复上次打开的临时项目和编辑。再对有未保存更改的项目按`⌘N`，逐一操作原生新建确认弹窗中的「保存」「不保存」「取消」：取消保留当前项目，不保存经确认后新建并替换当前临时项目，保存则按普通项目流程先存成正式文件。
- 按`⌘S`将临时项目保存为正式文件，另用`⇧⌘S`保存副本；打开正式项目并作未保存更改后重启，确认恢复该项目最近的编辑。
- 保存和另存项目，查看gzip压缩与内嵌背景原图；在外接exFAT盘或SMB共享上保存并重新打开。
- 在照片导出面板检查「携带背景照片的拍摄信息（EXIF）」选项，确认导出时的选择与输出文件一致。EXIF属于照片导出，不属于项目保存。
- 开启VoiceOver检查场景、选中对象、滑块和浮动栏的朗读顺序与焦点环。用触控板双指环绕、Shift平移、捏合缩放，再用Mouse 4核对与中键对应的导航行为。
- 编辑场景、环绕视角、接触气球和拖动照片中物体，确认整体操作顺滑。

验收时记录所用App版本、打开的项目或交接包、操作步骤和实际画面；需要修正的项目注明具体气球、状态、视图或设备，并附截图或成片。
