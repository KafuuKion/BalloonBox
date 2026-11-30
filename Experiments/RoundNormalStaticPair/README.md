# Round Normal 开口与 v34 绑口静态同场

在 BalloonBox 的「场景文件 → 打开项目…」选择 `Round-Normal-Open-and-v34.balloonbox.json`。项目保存在 `/private/tmp/balloonbox-round-static-pair/out/`。场景已暂停，左边是正式 Round Normal 开口件的 Apple USDZ，右边是历史 v34 绑口件。两件均以原始米尺度导入，固定几何中心。选中层级里的一件，可在检查器输入位置和角度，也可使用视口的移动及旋转把手。

从工具栏「取景」切换整形并排、下缘并排或两个近摄。从「摄影 → 显示场景摄影」拍当前构图。整形机位正视两件的完整外轮廓。下缘机位从同一低角度比较颈部。两个近摄采用相同的焦段和拍摄距离，分别显示开口件的嘴缘及内侧、绑口件的结部及尾端。全部机位的米制距离、角度和等效焦距见 [recipe.json](recipe.json)。

## 原件和复建

| 左侧开口 | 右侧绑口 |
| --- | --- |
| 正式 GLB `f1136bac05f8bffc562c236f238e28acd723de248d08a587a8a5bb9ee1f2a755` 的原有 Apple USDZ `c66bedd4` | 历史 v34 原有 USDZ `5e1aaf79` |
| `/private/tmp/bb-h-preview-cpu.LE7BDxbL/Round_Normal_Open_Static.usdz` | `/private/tmp/bb-round-v34-lvdbYB/Round-Normal-v34-tied.usdz` |
| `MouthAnchor`，局部 +Y 向内 | `TailHanger`，其子节点是 `Geometry`，无 `MouthAnchor` |
| 303.134 × 382.398 × 303.134 mm | 303.555 × 391.398 × 303.555 mm |

[同源开口回放和验收范围](../../Docs/Round-Normal-Static-USDZ.md) · [本次回执](receipt.json)

可用两份原生保存重新生成。脚本取出与完整 SHA-256 匹配的气球记录和本机书签，写入双件摆位与四个机位。若原文件换了路径，用「重新关联…」选择相同 SHA-256 的 USDZ，或先在 BalloonBox 分别重新导入并保存两个单件项目，再运行脚本。

```sh
python3 Experiments/RoundNormalStaticPair/compose.py \
  /private/tmp/bb-round-normal-h-native-product.JMmbW40t/Round-Normal-H-Reopened.balloonbox.json \
  /private/tmp/bb-round-v34-visible.2DaLvNdb/Round-v34-static.balloonbox.json \
  /private/tmp/Round-Normal-rebuilt.balloonbox.json
```

## 本机验证

原签包 `b235dbc` 的无窗口静态导入入口重新验过开口件。复用同一构建的 Swift 对象文件、资源和 App 标识，在临时目录只链接并签名一个无窗口回放。回放使用产品的项目读取、原件书签恢复、摆位和摄影路径。受限命令行无 Metal，原签包与回放均在可访问 Metal 的本机进程运行。旧 v34 工程使用原书签冷重开，保留 v34 原 UUID、姿态、尾挂节点和实际网格。双件首次冷重开无缺件，整形 PNG 和写出时逐字节一致。复建版也由独立进程重开对照四个取景。

在固定整形机位先选左件，旋转到 `(18°, 27°, 13°)`，左半幅改变 54,297 像素，右半幅改变 0 像素。再选右件，旋转到 `(-13°, -31°, -18°)`，右半幅改变 69,861 像素，左半幅改变 0 像素。两次旋转后的项目再经独立进程重开，恢复选择、角度和机位，摄影 PNG 逐字节一致。

实测覆盖离屏轻量摄影和项目摆位。可见窗口上的菜单与手柄、写实光学、挂绳和物理尚未验收。PNG、工程实例和两份 USDZ 均留在临时目录。
