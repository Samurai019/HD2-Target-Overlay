# HD2 Target Overlay

《绝地潜兵 2》（Helldivers 2）小地图目标标记 Mod。  
当前主线版本：**v2.16.0（MDL3 纯 Lua 5.1 版）** — **零 FFI、零内存读取**，完全基于原生 Stingray API + `MDL3.gui` + `HD2Data`，适配最新游戏版本。

- **最新版本下载**：[Target-Overlay-2.16.0-MDL3.zip](https://github.com/Samurai019/HD2-Target-Overlay/releases/latest)
- **全部发布记录**：[GitHub Releases](https://github.com/Samurai019/HD2-Target-Overlay/releases)

---

## 功能一览

| 标记 | 目标 | 自动移除逻辑 |
| --- | --- | --- |
| 红色空心六边形 | 虫穴、机器人构筑者、光能者飞船（支持逐个小六边形或整片大六边形） | 摧毁后自动移除 |
| 红色尖锐八角星 | 追踪虫巢穴（组合特征自动识别） | 洞口摧毁后自动移除 |
| 白色空心方块 | 未发现的支线任务（含干扰塔、激光雷达站、迫击炮、炮艇厂、侦测塔、逃生舱、大炮、防空阵地等） | 任意潜兵靠近 35m 内（可调）自动让位给原版图标；远程炸毁后通过废墟网格自动隐藏 |
| 亮青蓝空心三角 | 超级货币（Super Credits） | 拾取后自动移除 |
| 黄色空心斜方块 | 任务物品（黑匣子、导弹发射密码、情报/坐标物品、SSSD 硬盘） | 拾取 / 互动隐藏 / 卸载后自动移除 |
| 金色空心圆圈 | 勋章（Medal，默认关闭） | 拾取后自动移除 |

### 核心特性
- **零漂移原版小地图物理复刻**：精确复刻 3 档缩放（全图 / `1.5x` / `3.0x`）、`0.35s` 五次缓动、独立 X/Y 方形边缘限位、圆角正方形光标边界、全局每帧 3 帧鼠标平滑 EMA、右键按住时长与加速爬坡，高速甩动鼠标全程与原版光标锁死。
- **舰船全息地图桌连续精确测图 + 多级兜底**：基于引擎战情桌硬裁切公式 `((max_r / 3.3) + 0.01) × 1024`，自动过滤盘面全息山体/建筑并实时读取 `Unit.world_pose` 缩放比（`6.6 / 11.0`），无需分档直接连续精确还原任意地图半径（误差 < 0.5%，含 POI 外包络撑大的非标图）。
- **全姿态 & 全载具开关跟随与 ESC 菜单兼容**：步行态基于潜兵腕表动画状态机精确判断开/关（支持站姿、蹲姿、趴姿，冲刺/受击/开火首帧瞬隐）；驾驶载具（FRV 侦察车 / 机甲 / 坦克）自动切换至载具模式并支持 `Tab` 开关与离车/死亡/离局自动重置。
- **三档按需重绘优化**：全图/静止 0 Hz，走动 15 Hz，缩放/拖动满帧流畅。
- **独立持久化设置菜单**：集成于 `ESC → MDL3 → MOD 设置 → Target Overlay`，同步保存至 `%LOCALAPPDATA%\MDL\Helldivers2\TargetOverlay2.cfg`，重启不丢失。

---

## 环境要求

- **MDL3**（`3.6.0+`）
- **HD2 Data Hub**（`0.7.5+`）

---

## 安装方法

### 方式一：使用 Mod 管理器导入（推荐，支持 Arsenal / HD2ModManager）
1. 确保已在管理器中安装并启用 **MDL3 (`3.6.0+`)** 与 **HD2 Data Hub (`0.7.5+`)**。
2. 从 [Releases](https://github.com/Samurai019/HD2-Target-Overlay/releases/latest) 下载 `Target-Overlay-2.16.0-MDL3.zip`。
3. 直接将该 ZIP 导入 **Arsenal** 或 **HD2ModManager**，勾选 `Target Overlay 2.16.0`。
4. **部署顺序**：确保 **MDL3.6 位于最高优先级（最后部署）**，点击 Deploy 后启动游戏。
5. 若此前手动放过散装实时版 `Mods\TargetOverlay2\mod.lua`，请先移除或禁用，避免重复加载。

### 方式二：作为实时 LUA MOD 安装（开发者 / 热重载）
1. 将 [`mdl3-v2/mod.lua`](mdl3-v2/mod.lua) 复制到：
   ```text
   %LOCALAPPDATA%\MDL\Helldivers2\Mods\TargetOverlay2\mod.lua
   ```
2. 启动游戏，按 `ESC → MDL3`，在 **实时 LUA MOD** 中勾选启用 `Target Overlay`。

---

## 首次使用必读设置

进入 `ESC → MDL3 → MOD 设置 → Target Overlay`，将顶部 4 项 **[必填]** 设置与游戏内设置保持一致即可达到像素级零漂移：

1. **[必填] 鼠标灵敏度（x100）**：对应游戏内鼠标灵敏度乘 100（例如游戏里是 `0.07` 就填 `7`，默认 `0.50` 填 `50`）。
2. **[必填] 鼠标地图灵敏度（%）**：对应游戏内地图灵敏度百分比（默认 `1.00` 填 `100`）。
3. **[必填] 鼠标平滑（同步游戏设置）**：与游戏内“鼠标平滑”开关保持一致；建议关闭游戏内鼠标加速（设为 `0.00`）。
4. **[必填] HUD 弧度（%）**：对应游戏内 HUD 弧度（关闭填 `0`，半弧填 `50`，最大填 `100`）。

**辅助快捷键**：
- `[` / `]`：手动微调地图半径（每次 ±5 米）
- `0`：重置为自动识别的地图半径

---

## 常见问题

- **为什么没有显示所有超级货币 / 勋章？**  
  Mod 仅读取当前世界中已加载的模型，不会提前生成或定位远处尚未加载的拾取物。
- **拖拽小地图时出现轻微偏移怎么办？**  
  请检查 MOD 设置顶部的 4 项 `[必填]` 是否与游戏设置完全一致，并确认游戏内“鼠标加速”已设为 `0.00`。
- **更新后设置被重置了吗？**  
  所有设置独立保存在 `%LOCALAPPDATA%\MDL\Helldivers2\TargetOverlay2.cfg`，重启和升级均自动保留。

---

## 项目结构与本地构建

| 路径 | 说明 |
| --- | --- |
| [`mdl3-v2/mod.lua`](mdl3-v2/mod.lua) | **主线 v2.x 源码**（纯 Lua 5.1，零 FFI / 零内存读取） |
| [`mdl3-v2/build.py`](mdl3-v2/build.py) | 打包 Arsenal / HD2ModManager 标准 ZIP（`.patch_0` + `manifest.json`） |
| [`mdl3-v2/README.md`](mdl3-v2/README.md) | v2.x 详细开发与发版说明 |
| [`tests/`](tests/) | v2 主线离线单元测试与回归套件（27 项，旧版 v1 归档于 `tests/legacy/`） |
| [`docs/legacy/`](docs/legacy/) | 历史旧版 v1.3.7 文档与诊断记录归档 |

```powershell
# 打包当前版本 ZIP（自动读取 mod.lua 中的 VERSION）
python mdl3-v2/build.py

# 运行全套离线单元测试
python -m unittest discover -s tests
```

---

<details>
<summary><strong>历史旧版归档（v1.3.7 — 旧客户端 1.8.46015.0 / LuaJIT FFI）</strong></summary>

游戏官方移除内置 LuaJIT / FFI 之前的旧版 **Target Overlay 1.3.7**（基于 Bingus Shared Loader）已停止维护并归档：
- 归档说明与安装文档：[docs/legacy/LEGACY_V1.md](docs/legacy/LEGACY_V1.md)
- 归档下载：[Target-Overlay-1.3.7.zip](https://github.com/Samurai019/HD2-Target-Overlay/releases/tag/v1.3.7)
- 归档源码：`src/overlay.lua`、`build_overlay.py`、`dist/`

</details>
