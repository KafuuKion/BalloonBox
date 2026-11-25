# BalloonBox

面向Apple Silicon Mac的原生3D工作区。0.1提供场景层级、3D视口和检查器，支持布置气球与简单碰撞物体。

## 构建和初步验收

使用macOS 26和Swift 6.2或更新版本。以下命令在系统临时目录打包原生`.app`，执行临时签名、场景与网格自检，最后输出应用路径。

```sh
bash Scripts/build_app.sh
```

受管工具会话若限制SwiftPM创建嵌套沙盒，使用`bash Scripts/build_app.sh --disable-sandbox -Xswiftc -disable-sandbox`。

在能访问Metal的本机桌面会话中，用构建输出的应用路径执行以下命令。它在隐藏窗口模拟指针事件并生成实际RealityKit视口截图。

```sh
app="/path/to/BalloonBox.app"
"$app/Contents/MacOS/BalloonBox" --offscreen-check "${TMPDIR:-/tmp}/BalloonBox-offscreen.png"
```

## 现场验收清单

1. 在获准进行可见验收时打开应用。检查初始选中的气球、检查器的「固定几何中心」以及工具栏的「暂停物理」。
2. 暂停后，添加球体或方块并点选。用移动工具直接拖动物体，或拖动各轴手柄。切到旋转工具后沿各轴圆环拖动。检查器也可输入位置与角度。
3. 拖动背景环绕场景，滚动或捏合缩放。解除气球固定，确认暂停期间保留布置，继续后气球受重力和碰撞影响。重新固定后仍可移动气球。

场景的Y轴向上，位置单位为米，旋转输入单位为度。0.1使用模型包围盒中心作为枢轴。Heart P3使用轻量几何和预览材质，碰撞采用几何代理。当前开发状态和验收证据见[开发进展](Docs/Progress.md)。

## 需求文档

- [现行需求](Docs/BalloonBox-Requirements.md)记录当前产品要求。导入SHA-256 `53816d92033d1062c91ca8e11562bc9fd3b87d97ec2905ecd8431171d3e0b23e`。[Drive原件](https://drive.google.com/file/d/12HosPaETAOC7jWlMMnc-1ogYF8vJHq84/view)
- [变更历史](Docs/BalloonBox-Requirements-History.md)按轮次追加用户原话和变更。导入SHA-256 `5868d9b09cef5330d81eb8f49db36784069bdc632ba427d701a15c4430392029`。[Drive原件](https://drive.google.com/file/d/19y-fZbaFOwQciNeymvIhtrf5LEiwj3qQ/view)
