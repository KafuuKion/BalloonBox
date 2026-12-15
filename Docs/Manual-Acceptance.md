# 人工验收

本页是唯一人工验收入口。继续完成物理与发行工作，全部结束后再集中进行人工和设备验收。

当前本机发行版：[BalloonBox.app](</tmp/bbx15-lifecheck/output/20261215-135754-44752/BalloonBox.app>)　[发行ZIP](</tmp/bbx15-lifecheck/output/20261215-135754-44752/BalloonBox-0.1.0-macOS-arm64-20261215-135754-44752.zip>)。回执已核严格签名和ZIP回读；产品App尚未启动。此版含BX-62至BX-65和水晶材质主树改动；本机物理仍停在交接点。水晶渲染、恢复流程和快捷键分别已有离屏或模拟窗口证据，实际窗口、原生菜单和设备表现以下面步骤验收。

## 1. 水晶乳胶选择与三族观感

先看[Round、Donut、Treble三款同场成片](</tmp/bbx15-crystal-proof/showcase/revision2/output/crystal-three-families.png>)，再用当前发行版打开[可重开的同场项目](</tmp/bbx15-crystal-proof/showcase/revision2/output/crystal-three-families.bbprojgz>)。项目背景已内嵌。如提示重新关联气球原件，使用保留的[Round v11](</tmp/bbx12-verify/originals/BalloonBox-Round-v11-OPEN-Physics-Handoff-20261204.zip>)、[Donut D20 v5](</tmp/bbx12-verify/originals/BalloonBox-Donut-D20-v5-OPEN-Physics-Supplement-20261204.zip>)和[Treble](</tmp/bbx12-verify/originals/BalloonBox-Treble-OPEN-Physics-Supplement-20261204.zip>)交接包。

![Round、Donut和Treble同场成片](/tmp/bbx15-crystal-proof/showcase/revision2/output/crystal-three-families.png)

另可对照Donut D84 Normal摄影图：[透粉](</tmp/bbx15-crystal-proof/revision3/donut/D84/donut-N-pink.png>)、[透蓝](</tmp/bbx15-crystal-proof/revision3/donut/D84/donut-N-blue.png>)、[透黄](</tmp/bbx15-crystal-proof/revision3/donut/D84/donut-N-yellow.png>)。

原实物观感参照：[充气商品图](https://i.ebayimg.com/images/g/ZGAAAOSwLgZnxyce/s-l1600.webp)、[未充气商品图](https://i.ebayimg.com/images/g/YrwAAOSwZvhnxyWG/s-l1600.webp)。图片来源和原GLB归档见[材质参考记录](</tmp/bbx15-crystal-refs/README.md>)。

1. 选中一只气球，在顶部「摄影」菜单的「选中物体的摄影材质」依次选择「水晶乳胶（透粉）」「水晶乳胶（透黄）」和「水晶乳胶（透蓝）」。再选其他气球重复操作，确认每次变化只作用于当前选中的气球。
2. 在3D场景和轻量摄影预览中查看三种颜色，再打开「写实静帧」检查水晶乳胶在场景摄影中的透光、反射和颜色。
3. 分别操作Round v11、Donut和Treble的「排空」「松弛」「正常」「最大」状态。D/P不拉伸时微透至近不透，正常与最大状态清透；整体应清澈、不模糊、透明鲜亮且有颜色。形状、卷口和受光高光均按实际成片判断。
4. 在不同气球间切换选中项，使用⌘Z撤回、⌘⇧Z重做，再保存并重新打开项目，确认每只气球的材质选择和画面仍对应原对象。另打开一份以前保存的项目，确认能按项目原有外观打开并可为选中的气球单独切换材质。

## 2. HEIC、HDR、景深锁屏和Photoshop

使用[HDR与深度HEIC](</tmp/bbx15-photo/current/latex/exif-on.heic>)及[分层PSD](</tmp/bbx15-photo/current/latex/composition.psd>)。这组是红色乳胶旧样例，用来验锁屏、HDR和Photoshop，不用于判定水晶乳胶颜色。

1. 在支持HDR的显示器上从BalloonBox打开HEIC摄影，切换「HDR渲染」，确认高光显示随开关变化。
2. 将HEIC传到iPhone，在「照片」中设为锁屏并开启景深效果；确认前景能遮住部分时间，气球位于预期景深层。
3. 在Photoshop打开PSD，查看背景、气球图层及深度层；编辑或关闭蒙版，确认图层可继续编辑且画面关系正确。

## 3. 充放气、接触和形状

物理候选完成并更新最终发行版后，用三族交接包从「添加对象」选择「导入充放气气球（Round v11、Donut、Treble）…」。逐族运行「排空」至「最大」再放气，观察各阶段的整体轮廓、颈部、卷口与眼部；再用固定物体挡住气球继续充气，移动物体观察接触、倒开和恢复过程。D到P、P到正常、正常到最大各段连贯，无突跳或异常形态；实际操作与画面跟手自然。

## 4. VRM人物观感

导入带MToon材质和法线贴图的VRM人物，在3D工作区和摄影中查看贴图颜色、表面细节、阴影、边缘光和MatCap效果；播放动作并观察人物姿势和发束。确认材质呈现自然，人物外观与文件本身一致。

## 5. Finder、窗口操作、保存与恢复

- 在Finder用Quick Look预览项目，并通过「打开方式」或双击打开；将项目、照片和模型拖入工作区，确认处理顺序和当前项目状态符合预期。
- 从上方当前发行版启动BalloonBox，在真实窗口拖动顶部中央短条，确认能移动窗口。
- 在工作区窗口中分别按`⌘W`和`⌘H`，确认窗口隐藏、场景渲染停止；从Dock打开BalloonBox，或在「窗口」菜单选择「显示工作区」，确认窗口和渲染恢复。
- 在真实菜单中核对「场景文件」「摄影」「工作区设置…」的快捷键；在3D视口、场景层级、深度编辑画布和文字框间切换焦点，检查同一按键按速查表作用。若曾设置自定义导航键，确认旧绑定仍优先且菜单不显示被占用的按键。
- 按`⌘N`新建项目，添加一个可识别的物体后退出并重新启动BalloonBox，确认自动恢复上次打开的临时项目和编辑。再对有未保存更改的项目按`⌘N`，逐一操作原生新建确认弹窗中的「保存」「不保存」「取消」：取消保留当前项目，不保存经确认后新建并替换当前临时项目，保存则按普通项目流程先存成正式文件。
- 按`⌘S`将临时项目保存为正式文件，另用`⇧⌘S`保存副本；打开正式项目并作未保存更改后重启，确认恢复该项目最近的编辑。
- 保存和另存项目，查看gzip压缩与内嵌背景原图；在外接exFAT盘或SMB共享上保存并重新打开。
- 在照片导出面板检查「携带背景照片的拍摄信息（EXIF）」选项，确认导出时的选择与输出文件一致。EXIF属于照片导出，不属于项目保存。
- 开启VoiceOver检查场景、选中对象、滑块和浮动栏的朗读顺序与焦点环。用触控板双指环绕、Shift平移、捏合缩放，再用Mouse 4核对与中键对应的导航行为。
- 编辑场景、环绕视角、接触气球和拖动照片中物体，确认整体操作顺滑。

验收时记录所用App版本、打开的项目或交接包、操作步骤和实际画面；需要修正的项目注明具体气球、状态、视图或设备，并附截图或成片。
