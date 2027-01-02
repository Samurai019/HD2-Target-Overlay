# Target Overlay v2 (MDL3 纯 Lua 5.1 版)

面向《绝地潜兵 2》新版客户端（移除内置 LuaJIT / FFI 后）全新重写的 **Target Overlay v2.x**。
完全基于 **纯 PUC Lua 5.1 + MDL3.gui + HD2Data**，**零 FFI、零内存读取**，与旧版 `1.3.7`（根目录 `src/overlay.lua`）完全独立存放。

## 功能一览

| 标记 | 目标 | 自动移除逻辑 |
| --- | --- | --- |
| 红色空心六边形 | 虫穴、机器人构筑者、光能者飞船（支持逐个小六边形或整片大六边形） | 摧毁后自动移除 |
| 红色尖锐八角星 | 追踪虫巢穴（组合特征自动识别） | 洞口摧毁后自动移除 |
| 白色空心方块 | 未发现的支线任务（含干扰塔、激光雷达站、迫击炮、炮艇厂、侦测塔、逃生舱、大炮、防空阵地等） | 任意潜兵靠近 35m 内（可调）自动隐藏让位给原版图标；远程炸毁后通过废墟网格自动隐藏 |
| 亮青蓝空心三角 | 超级货币（Super Credits） | 拾取后自动移除 |
| 黄色空心斜方块 | 黑匣子 | 拾取/卸载后移除 |
| 金色空心圆圈 | 勋章（Medal，默认关闭） | 拾取后自动移除 |

### 核心特性
- **全姿态开关跟随**：通过潜兵腕表动画状态机精确判断小地图开/关（支持站姿、蹲姿、趴姿，冲刺/受击/开火/ESC 打断首帧瞬隐）。
- **原版小地图物理复刻**：3 档缩放（全图 / `1.5x` / `3.0x`）、`0.35s` 缓动与缩放动画期防连跳锁、独立 X/Y 方形边缘卡死、圆角正方形光标边界、右键平滑拖动，支持自定义 **鼠标灵敏度**、**鼠标地图灵敏度** 与 **HUD 弧度** 兼容。
- **四级自动地图尺寸识别**：结合 `HD2Data` 任务模式（歼灭 `149m` / 闪电战 `301m`）、大型城市图指纹（`350m`）、跨阵营通用可玩区尺子与抗空心 10m 环形密度兜底自动识别地图半径（400m / 360m / 350m / 333m / 301m / 282m / 149m）。
- **三档按需重绘优化**：全图/静止 0 Hz，走动 15 Hz，缩放/拖动满帧流畅。
- **原生 MOD 设置菜单**：ESC → MDL3 → MOD 设置 → `Target Overlay`，支持独立开关全部标记、切换逐个/整片模式、调节支线隐藏距离、鼠标灵敏度、鼠标地图灵敏度、HUD 弧度与调试模式（默认关闭），并支持实时热重载自动同步设置。

## 环境要求
- **MDL3** (`3.6.0+`)
- **HD2 Data Hub** (`0.7.5+`)

## 安装方法

### 方式一：使用 Mod 管理器导入（推荐，支持 Arsenal / HD2ModManager）
1. 确保已在管理器中安装并启用 **MDL3 (3.6.0+)** 与 **HD2 Data Hub (0.7.5+)**。
2. 从 [Releases](https://github.com/Samurai019/HD2-Target-Overlay/releases) 下载 `Target-Overlay-2.16.0-MDL3.zip`。
3. 直接将该 ZIP 导入 **Arsenal** 或 **HD2ModManager**，勾选 `Target Overlay 2.16.0` 选项。
4. **注意部署顺序**：请确保 **MDL3.6 位于最高优先级（最后部署）**，然后点击 Deploy 并启动游戏。
5. 若之前手动放过散装版 `Mods\TargetOverlay2\mod.lua`，请先删除或关闭，避免重复加载。

### 方式二：手动作为实时 LUA MOD 安装（开发者/热重载）
1. 将本仓库中的 `mdl3-v2/mod.lua` 复制到：
   ```text
   %LOCALAPPDATA%\MDL\Helldivers2\Mods\TargetOverlay2\mod.lua
   ```
   （若使用 MDL3.6 新版默认路径，也可放到 `C:\ProgramData\MDL\Helldivers2\Mods\TargetOverlay2\mod.lua`。）
2. 启动游戏，按 `ESC` → `MDL3` → 在 **实时 LUA MOD** 中勾选启用 `Target Overlay`。

## 快捷键与推荐设置
- `[` / `]`：手动微调地图半径（每次 ±5 米）
- `0`：重置为自动识别的地图半径
- **重要设置同步**：请进入 `ESC → MDL3 → MOD 设置 → Target Overlay`，将 **鼠标灵敏度（x100）**、**鼠标地图灵敏度（%）** 与 **HUD 弧度（%）** 调至与游戏内设置一致（例如游戏鼠标灵敏度 `0.07` 则填 `7`，默认 `0.50` 填 `50`）；建议开启鼠标平滑、鼠标加速设为 `0.00`。

## 本地打包与发布方式（Arsenal / HD2ModManager）

本目录的 [build.py](build.py) 会自动完成以下工作，生成可直接导入 **Arsenal** 与 **HD2ModManager** 的标准安装包：

1. **安全与语法检查**：校验 `mod.lua` 首行包含 `-- HD2-Addon: mods/astla/target_overlay_2`，拒绝任何 FFI / 内存读取 / 黑名单 API，并用 `lupa` 校验 Lua 5.1 语法。
2. **Stingray `.patch_0` 打包**：按官方 `gui_assets.py` / Stingray 归档格式（魔数 `0xF0000011`、Lua 资源类型 `0xA14E8DFA2CD117E2`、零种子 MurmurHash64A）将 `mod.lua` 封入 `Addon/9ba626afa44a3aa3.patch_0`，并生成配套空文件 `.stream` 与 `.gpu_resources`。
3. **Manifest v1 生成与自检**：写入独立 `Guid`（`f4c82b19-6a3d-4e91-b852-9d71e4c0a32b`，与旧版 v1.3.7 隔离）的 `manifest.json`（`"Include": ["Addon"]`），打包为 `mdl3-v2/dist/Target-Overlay-<VERSION>-MDL3.zip` 并做 ZIP 完整性与 Lua 字节往返校验。

### 每次发版标准步骤
```powershell
# 1. 修改 mdl3-v2/mod.lua 中的 VERSION，执行打包（自动读取 VERSION 生成对应 ZIP）
python mdl3-v2/build.py

# 2. 运行全套离线单元测试（含 ZIP 包结构与载荷往返校验）
python -m unittest discover -s tests

# 3. 提交推送并发布 GitHub Release
git add mdl3-v2/ tests/ README.md
git commit -m "release(v2): Target Overlay <VERSION>"
git push origin main
gh release create v<VERSION> mdl3-v2/dist/Target-Overlay-<VERSION>-MDL3.zip --title "Target Overlay v<VERSION> (MDL3)" --notes "..."
```

## 致谢（Credits）
- 感谢 **[Objective Tracker](https://www.nexusmods.com/helldivers2/mods/16913)** 项目分享的静态残骸 `Mesh.visibility` 位掩码与建筑动画状态机完成阈值参考，帮助本 Mod 在中途 SOS 加入时也能第一时间识别已摧毁的虫巢、构筑者、光能飞碟与敌方支线设施。
