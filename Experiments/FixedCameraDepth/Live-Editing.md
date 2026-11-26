# 摄影摆姿即时反馈草稿

隔离分支`codex/live-edit-feedback-v019`基于主线`29374c4`。从`live-edit-feedback.patch`与`offscreen-action-check.patch`接入，需求沿用现行v0.19的BX-30和BB-D17。本分支已做Swift语法和静态检查，60 fps是前台验收目标。

拖动手腕、脚踝和膝部时使用已显示的照片机位和深度绘制控点与引导线。表情与动作时点滑块也在交互期间暂缓整帧出图，动作结束后按现有任务机制更新。视口导航、面板宽度和其他操作沿用各自的历史边界。摄影保存仍从冻结请求生成完整质量PNG或HDR HEIC。

## 待实测

- 在同一D84 V5项目中拖腕、脚踝和膝部，拉表情与动作时点滑块。分别记录屏幕呈现间隔、指针到控点反馈、松手到合成更新的耗时。
- 核对取消、失焦、换照片、操作中撤回及重新拖动。用导航、面板宽度和D84扣除选区验证画面与历史操作连续可用。
- 从新画面保存PNG和HDR HEIC，对照同构图标准出片的颜色、可见深度与HDR信息。原有离屏入口另含摄影任务门控和未提交姿势检查。

```sh
"$app/Contents/MacOS/BalloonBox" --offscreen-preview-quality-check "$d84_project" "$run/live-edit"
```
