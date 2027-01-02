# Target Overlay v2.16.0 — 高标准代码审查与优化推进文档

> **目标版本**：`2.16.0`（基于 `2.15.17`）  
> **适用范围**：`mdl3-v2/mod.lua`、`mdl3-v2/build.py`、`tests/test_minimap_overlay.py`、`README.md`、`mdl3-v2/README.md`  
> **核心原则**：零 FFI / 零内存读取约束不变；保持全部 130 项既有离线单测 100% 兼容并补充回归测试；分阶段稳步推进、每阶段均跑全量单测验证。

---

## 阶段总览与进度

- [x] **阶段 0**：建立 `2.16.0` 优化文档与基线验证（130 项单测通过）
- [x] **阶段 1**：修复高优先级逻辑缺陷与跨局状态污染
- [x] **阶段 2**：纯 PUC Lua 5.1 热路径性能优化与 GC 减负
- [x] **阶段 3**：清理冗余/死代码与抽取重复辅助函数
- [x] **阶段 4**：补充回归单元测试并全量验证（135/135 通过）
- [x] **阶段 5**：升级版本至 `2.16.0`、同步文档与构建校验 ZIP

---

## 阶段 1：逻辑缺陷与状态管理修复

| 编号 | 问题 | 修复方案 | 状态 |
| --- | --- | --- | --- |
| B1 | `state.mission_mode` 在离局与 `on_enable()` 中永不清空，导致上一局 `Horde`/`Blitz` 在下局 SOS 加入时覆盖战情桌精确测图 | 在统一 `reset_mission_state()` 中重置 `state.mission_mode = nil`；在离局分支同步清理 | 已完成 |
| B2 | `on_update()` 换局切入时漏清 `silo_spots`、`markers`、`holo_est_half`、`world_est_half` 且未将 `accum` 设为 `SCAN_INTERVAL`，新局前 2 秒可能残留上局标记 | 抽取 `reset_mission_state()` 统一在 `on_enable()` 与换局切入时调用 | 已完成 |
| B3 | 零 `HD2Data`（相机回退）模式下，`any_player_near` / `write_scan_log` / `dump_nearby_units` 未透传 `(sr, world)` 或直接因 `D == nil` 返回 `false`，导致支线靠近隐藏失效 | `any_player_near` 接收 `(x, y, radius_m, sr, world, cached_players)`，在 `HD2Data` 不可用时平滑回退到 `player_info(sr, world)` | 已完成 |
| B4 | `scan_targets` 调用 `unit_pos(sr, u, label)` 传入 `label` 而非 `kind`，导致 `briefcase` / `carry_data` 等 7 种 `blackbox` 类任务物品未尝试 `NODE_BLACKBOX` | `unit_pos(sr, u, kind)` 按 `kind` 匹配 `credit`/`medal`/`blackbox` 优先节点 | 已完成 |
| B5 | `[` / `]` 手动调半径仅在 `zoom_tier == 1` 刷新 `state.scale`，小图 Tier 2 下未强制 `min_sc` 下限 | 统一调用 `sync_min_scale()` / `target_scale_for_tier()` 保证 `scale >= current_map_radius() / world_half` | 已完成 |
| B6 | `sync_game_hud_settings_once` 在 `peer_id` 未就绪时每帧执行 `os.getenv` + `pcall(Network.peer_id)` | 与 `menu_step` 一致按 `state.frame == 1 or state.frame % 30 == 0` 节流 | 已完成 |

---

## 阶段 2：纯 PUC Lua 5.1 性能与 GC 优化

| 编号 | 瓶颈 | 优化方案 | 状态 |
| --- | --- | --- | --- |
| P1 | `v3_xyz` 每次调用分配匿名闭包 + `pcall`（12k/45k 单位循环与每帧输入热路径） | 改为模块级静态辅助函数 `v3_xyz_raw` + `pcall(v3_xyz_raw, sr.Vector3, v)`；在 12k/45k 大循环中提升 API 局部引用，减少重复查表与闭包创建 | 已完成 |
| P2 | `IdString64.from_hex` / `IdString32.from_hex` 重复解析 | **引擎约束回退**：实机验证 Stingray `IdString64`/`IdString32` 由引擎每帧临时池分配，跨帧缓存会在下一帧失效导致 `units_by_resource` 返回空；改为不跨帧缓存，通过 `state.local_player_unit` 避免每帧查询 `PLAYER_HASH` | 已验证回退 |
| P3 | `is_minimap_open` + `check_wrist_pad` 每帧调用 `World.units_by_resource` 并构造 `{pcall(animation_get_state)}` 临时表 | 缓存 `state.local_player_unit`（仅在失效/死亡/UID 不匹配时重查）；用固定参数位辅助函数 `eval_wrist_layers` 接收 `animation_get_state`，实现 0 表分配 | 已完成 |
| P4 | `scan_ship_hologram` 在 `holo_zoomed` 下仍以 10 Hz 扫 12k 单位，且先 `math.sqrt` 再做范围过滤 | `holo_zoomed` 轮询间隔降至 `0.5s`（2 Hz）；先用平方距离 `d2` 剪枝再 `math.sqrt` | 已完成 |
| P5 | `draw_polygon` / `draw_star` / `draw_marker` / `draw_overlay` 每帧大量临时表与闭包分配 | `draw_polygon`/`draw_star` 改为无表流式画线；`draw_marker` 选项表与偏移数组提升为模块级常量；`draw_overlay` 使用静态绘制函数替代每帧匿名闭包 | 已完成 |
| P6 | `active_pad` 每帧调用 2–3 次且每次分配 `{ 'Pad1', ... }` 表 | 提升 `PAD_NAMES` 常量并在 `on_update` 每帧求值一次后透传 | 已完成 |
| P7 | `player_info` / `any_player_near` / `extract_event_xy` 内联闭包；`scan_targets` 重复调用 `HD2Data.players()` 与 `Unit.id(u)` | 提取静态 `read_xy(pos)`；`scan_targets` 顶部单次采集玩家坐标列表并复用 `uid` 传给 `inspect_unit_meshes` | 已完成 |
| P8 | 多处距离比较可延迟 `math.sqrt` | `detect_map_size_from_world`、`scan_targets`、`find_local_player_by_camera`、`clamp_cursor_world`、`step_follow_player_clamp` 改用平方距离剪枝 | 已完成 |

---

## 阶段 3：冗余/死代码清理与结构整理

- 移除未使用常量：`MAP_PRESETS`、`CURSOR_DISC_RADIUS`、`MAIN_DROPOFF_HASH`
- 移除只写不读 `state` 字段：`preset_idx`、`max_extent`、`map_bind_label`、`ruler_max_r`、`pad_idx.back`
- 移除不可达/无效分支：
  - `menu_step` 中不可能命中的 `spec.key == 'hud_map_center'`
  - `scan_targets` 中不存在于 `TARGETS` 的 `colony_relay_lidar` 与已被 `unit_pos` 保证的冗余 `math.abs < 1000`
  - `write_scan_log` 中从未赋值的 `h.anim`
- 结构整合：
  - 统一 `reset_mission_state()` 与 `sync_min_scale()`
  - 预构建 `OPTION_SPEC_BY_KEY` 哈希表替代线性遍历
  - `mdl3-v2/build.py` 缺少 `lupa` 时打印显式警告

---

## 阶段 4 & 5：回归测试、发版与文档同步

- 在 `tests/test_minimap_overlay.py` 新增回归测试：
  1. `state.mission_mode` 跨局重置，不再污染下一局 SOS 地图半径
  2. 换局时 `silo_spots` / `markers` / `accum` 正确重置
  3. 零 `HD2Data`（相机回退）模式下 `is_objective_discovered` 靠近 35m 正常隐藏支线
  4. `blackbox` 类非 `'blackbox'` 标签（如 `briefcase` / `carry_data`）走 `NODE_BLACKBOX`
  5. `[` / `]` 在小图 Tier 2 下保持 `scale >= min_sc`
  6. `draw_polygon` / `draw_star` 无表流式绘制输出坐标与原实现等价
- 更新 `VERSION = '2.16.0'`，同步 `README.md` 与 `mdl3-v2/README.md`，执行 `python mdl3-v2/build.py` 生成并校验 `Target-Overlay-2.16.0-MDL3.zip`。

---

## 实机 A/B 性能对比（`2.15.17` vs `2.16.0`）

| 场景 / 指标 | `2.15.17`（582.8s，小图低烈度） | `2.16.0`（1475.6s，大图高烈度） | 变化 |
| --- | --- | --- | --- |
| 局内 Lua 分配（每帧） | `2.80 KB/f` | `1.50 KB/f`（闭图战斗 `0.91~1.02 KB/f`） | **↓ 46.4%** |
| 局内 Lua 分配（每秒） | `222 KB/s` | `118 KB/s` | **↓ 46.8%** |
| 局内帧均耗时 (`upd`) | `0.052 ms` | `0.058 ms`（标记数 3~8x 负载） | 稳定 `< 0.06 ms` |
| 局内绘制耗时 (`draw`) | `0.82 ms`（68 次，`mk=5`） | `0.79 ms`（251 次，`mk=14~42`） | 更低 |
| 舰桥战情桌峰值 (`holo`) | `0.19 / 12.00 ms` | `0.10 / 4.00 ms` | **峰值 ↓ 66.7%** |
| 舰桥 Lua 分配 (`SHIP`) | `0.90 KB/f`（`140 KB/s`） | `0.41 KB/f`（`54 KB/s`） | **↓ 61.4%** |
| 返回舰桥残留标记 (`mk`) | `mk=5` | `mk=0` | Bug B2 修复验证通过 |
