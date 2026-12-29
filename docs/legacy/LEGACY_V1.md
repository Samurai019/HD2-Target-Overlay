# HD2 Target Overlay — 历史旧版归档（v1.3.7 / LuaJIT FFI）

> **归档说明**：本文档为旧版 **v1.3.7**（适用于移除内置 LuaJIT / FFI 之前的旧版游戏构建 `1.8.46015.0` 与 Bingus Shared Loader）的历史归档说明。  
> 适用于当前游戏版本的最新版 **v2.x（MDL3 纯 Lua 5.1 版，零 FFI / 零内存读取）** 请返回 [仓库主页 README](../../README.md)。

---

《绝地潜兵 2》（Helldivers 2）小地图目标标记 mod。在原版小地图上叠加虫巢、哨站、支线任务、超级货币、勋章和主线黑匣子的位置，帮助玩家寻找目标。

覆盖层随小地图缩放和平移，仅在打开地图时显示，标记可显示在孢子迷雾上方。游戏数据访问为只读，不修改原版发现状态、任务进度、奖励或迷雾。

归档最终版本：**1.3.7**（移除 F7 开关；新增普通和临时刷新频率设置，普通为 1–60、临时为 1–120 次/秒，默认 5 和 60；开始关图时立即清理图标；目标仍每 2 秒刷新）。

## 功能

| 标记 | 目标 | 撤销条件 |
| --- | --- | --- |
| 红色空心六边形 | 计入原版据点统计的虫巢、机器人哨站、飞碟据点 | 所有据点清除后撤销，发现后继续保留 |
| 红色空心八角星 | 追踪虫巢穴支线 | 支线完成后撤销，发现后继续保留 |
| 白色空心正方形 | 尚未发现的支线任务 | 发现后撤销 |
| 蓝色空心三角形 | 已加载的超级货币模型 | 拾取并销毁模型后撤销 |
| 金色空心八边形与蓝色绶带奖章 | 已加载的勋章模型（默认关闭） | 拾取并销毁模型后撤销 |
| 黄色空心菱形 | 已加载的主线黑匣子模型 | 原版标记出现后撤销，也在模型卸载或销毁后撤销 |

## 环境要求（旧版）

- 已核对的游戏构建：**1.8.46015.0**。
- 必需：**Bingus Shared Loader v15 或更新版**。
- 可选：[Mod Options Menu](https://github.com/CowboyBingus/ModOptionsMenu)（需要 **Bingus Shared Loader v18 或更新版**）。

## 安装（旧版）

1. 下载 [Target-Overlay-1.3.7.zip](https://github.com/Samurai019/HD2-Target-Overlay/releases/download/v1.3.7/Target-Overlay-1.3.7.zip)。
2. 退出游戏，使用 mod 管理器导入该 ZIP。
3. 启用 Target Overlay 和 Bingus Shared Loader，部署后重新启动游戏。

## 源码与构建（旧版）

| 路径 | 内容 |
| --- | --- |
| `src/overlay.lua` | 旧版覆盖层、目标识别和菜单设置 |
| `build_overlay.py` | 生成旧版 Target Overlay 安装包 |
| `dist/` | 旧版安装包及生成的 Lua 文件 |
| [OVERLAY.md](OVERLAY.md) | 详细使用说明与旧版变更记录 |
| [HUD_CURVE_CALIBRATION.md](HUD_CURVE_CALIBRATION.md) | 旧版 HUD 弧度标定记录 |
| [FOG_DIAGNOSTIC.md](FOG_DIAGNOSTIC.md) | 旧版迷雾诊断记录 |
| [OUTPOST_DIAGNOSTIC.md](OUTPOST_DIAGNOSTIC.md) | 旧版据点诊断记录 |
| [DISPLAY_ONLY.md](DISPLAY_ONLY.md) | 早期只显示版本说明 |

```sh
python -m pip install lupa
python build_overlay.py
```
