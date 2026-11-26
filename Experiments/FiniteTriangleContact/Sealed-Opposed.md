# Donut双压具试验

## 相向封闭气室

封闭试验取自`d68d829`，复用`e2f0071`的双压具基础和`ba960bf`的共享气室。实验入口使用经过核验的Donut P r866、固定中心和两块固定的相向USDZ压具。两块压具分别作用于分离的局部膜区，共用一个封闭气室。模型按等温恒定气量从腔体容积计算统一表压，驱动内外膜扩张。气嘴切口保留原几何。

- 可通过离屏入口启用，也可打开该入口生成的实验项目。试验期间两块指定压具保持固定，可以手动移开。关闭该气球的局部试验膜后可按普通道具操作。
- 封闭双压具检查点使用V8。普通自由道具沿用V7，原照片深度沿用V5或V6。独立试验采用现有暂停和穿模判定，历史先恢复两块局部变形和气室，再核对摆位。
- 本轮验收范围为同一Donut、两块相向固定压具、逐块释放、V8保存重开首步与V4旧档读取。开放双压具用于离屏诊断。缺件重关联、额外自由物体与V8实验同档属于后续验证范围。

### 签名应用离屏复跑

使用`Donut_P_r866_Open_Static.usdz`、同一对照夹具的`WidePad_r866.usdz`和`OpposedPadPoses.json`，以及单压具真实旧档`sealed-hold.balloonbox.json`。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-donut-sealed-opposed-check \
  "$donut" "$fixture/WidePad_r866.usdz" "$fixture/OpposedPadPoses.json" \
  "$run/sealed" "$legacy_project"
```

`donut-sealed-opposed.json`记录各阶段的表压、独立容积积分及恢复余量。`sealed-opposed-rebound.balloonbox.json`保存两块压具均已移清、膜仍在回弹的真实状态。

2026-11-26签名离屏复跑通过。双侧局部位移各约110微米，表压从双侧持压的2.1289帕降为单侧持压的1.0644帕，两侧撤离并稳定后回到0。独立体积积分使用427,006个三角面，512个气嘴切口顶点保持原位。以4.166667毫秒的步进余量保存后，操作历史恢复与保存时一致，重开后的第一物理步与不中断演算完全一致。复跑同时读入了真实V4单压具封闭存档。同一签名版还用原4毫米圆头杆复验V7续算与固定历史。

有已保存的回弹项目和同次签名回执时，可直接重开并推进剩余半步。此命令对照实际气室、两侧位移与独立积分体积。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-donut-sealed-resume-check \
  "$sealed_run/sealed-opposed-rebound.balloonbox.json" \
  "$sealed_run/donut-sealed-opposed.json" "$run/sealed-resume"
```

合流签名应用使用原V8回弹项目复跑。原件、对象和检查点一致，推进剩余4.166667毫秒后，气室、两侧位移、独立积分体积和步进余量均与原签名回执一致。

## 近距开放撤压

100度斜置的两块固定压具在同一原Donut上分开试压。候选膜区重叠时，应用保留上一步有效膜面。移开一块后，该侧继续回弹，另一侧保持有效支撑。开放轨迹的两种撤压顺序分别取证。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-donut-noncoaxial-check \
  "$donut" "$oblique_fixture/WidePad_r866.usdz" "$oblique_fixture/ObliquePoses.json" \
  "$run/noncoaxial" "$oblique_fixture/candidate-y-100-both-orders-native-waypoints.json"
```

合流签名应用中，两种顺序分别出现519和497个共享候选顶点，实际提交的共享顶点始终为0。撤去斜侧后保留742个受位移影响的顶点，先撤正侧则保留736个，两边撤清后均回到0。独立环孔射线始终0相交，壳体对照始终4相交。`donut-noncoaxial.json`记录样点和摆位。实测范围为上述开放轨迹与两种撤压顺序，封闭气室采用相向夹具单独验证。
