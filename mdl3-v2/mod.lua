-- HD2-Addon: mods/astla/target_overlay_2
-- Target Overlay 2.16.0 (Pure PUC Lua 5.1 + MDL3.gui + HD2Data, ZERO FFI, ZERO memory reads)
--
-- Features:
--   * Full-map 3D unit scanning for outposts, stalker lairs, side objectives,
--     super credits, medals, and black boxes.
--   * Vanilla minimap physics: 3 zoom tiers (Full / 1.5x / 3.0x), 0.35s easing,
--     independent X/Y square viewport clamp, rounded-square cursor clamp, RMB pan.
--   * Automatic map radius detection via 10m annulus unit-density falloff.
--   * Authoritative open/close via avatar_helldiver wrist-pad animation (standing,
--     crouching, and prone stances).
--   * Smart cleanup: spawner destruction events, wreck mesh detection, 35m side-objective
--     proximity handoff, and 3-tier adaptive redraw throttling.

local VERSION = '2.16.0'
local IS_PACKED_ADDON = false -- set to true by build.py when packing .patch_0
local SHOW_DEBUG = false -- runtime toggle controlled by Mod Options Menu (debug_mode, default false)

local CONFIG_FILENAME = 'TargetOverlay2.cfg'
local CONFIG_PATH = nil
local SCAN_LOG_PATH = nil
local NEARBY_LOG_PATH = nil
local PERF_LOG_PATH = nil
local SILO_EXP_LOG_PATH = nil
do
    local ok_g, appdata = pcall(function()
        if type(os) == 'table' and type(os.getenv) == 'function' then
            return os.getenv('LOCALAPPDATA') or ''
        end
        return ''
    end)
    appdata = (ok_g and type(appdata) == 'string') and appdata or ''
    if appdata ~= '' then
        CONFIG_PATH = appdata .. '\\MDL\\Helldivers2\\' .. CONFIG_FILENAME
        SCAN_LOG_PATH = appdata .. '\\MDL\\Helldivers2\\Mods\\TargetOverlay2\\last_scan.log'
        NEARBY_LOG_PATH = appdata .. '\\MDL\\Helldivers2\\Mods\\TargetOverlay2\\nearby_f9.log'
        PERF_LOG_PATH = appdata .. '\\MDL\\Helldivers2\\Mods\\TargetOverlay2\\perf_' .. VERSION .. '.log'
        SILO_EXP_LOG_PATH = appdata .. '\\MDL\\Helldivers2\\Mods\\TargetOverlay2\\silo_exp.log'
    end
end
local PLAYER_HASH = '4d1c334d294dfa97'
local MIN_WORLD_UNITS = 100
local SCAN_INTERVAL = 2.0
local WALK_REDRAW_INTERVAL = 1.0 / 15.0 -- 15 Hz throttle while walking on zoomed map (0 Hz when static/full map; full FPS during zoom/pan)
local OUTPOST_CLUSTER_RADIUS = 3.0 -- per-spawner exact mode (dedup overlapping parts within 3m; v2.4.3 used 65.0)

local NODE_INTERACT = 'e4a4586d'
local NODE_BLACKBOX = '3c9e8cfd'

-- Exact 1080p MDL3.gui reference geometry (verified against native minimap presenter 0x18a7ea4..0x18a7fe6)
local MAP_OFFSET_RIGHT = 248.0
local MAP_CY = 816.0
local MAP_RADIUS = 224.0        -- native 448.0 * 0.5 when hud_map_position == 0 (bottom-right)
local MAP_RADIUS_CENTER = 324.0 -- native 648.0 * 0.5 when hud_map_position == 1 (centered large)
local MAP_HUD_DX_PER_SCALE = 25.5   -- 34.0 / 1440 * 1080
local MAP_HUD_DY_PER_SCALE = 47.25  -- 63.0 / 1440 * 1080
local MAP_WORLD_HALF = 399.36
local MAP_360_HALF = 359.64
local MAP_CITY_HALF = 350.00
local MAP_333_HALF = 333.00
local MAP_300_HALF = 301.41
local MAP_280_HALF = 281.99
local MAP_225_HALF = 225.28 -- exact midpoint of N1 variants: 215.04m (Commando, frac=0.20) & 235.52m (Standard N1, frac=0.22)
local MAP_150_HALF = 126.98 -- verified live Eradicate/Horde radius (d_2d70=0.114 -> 0.124*1024 = 126.98m)
-- Verified high-frequency Mega-City street/building hashes (absent on wilderness maps)
local CITY_SIGNATURE_HASHES = {
    '68d8727c38c686ab',
    '719aca24bd2a9da6',
    '36888c650deea732',
    '92d3e9abc49ae50c',
}
-- Universal playable-area 1-mesh gameplay prop (strictly bounded inside playable circle across factions)
local PLAYABLE_RULER_HASH = 'be100e137a1b7672'
-- Super Destroyer hologram table center anchor:
-- Native world_pose scale is 6.6000 (unzoomed Drop-Zone) and 11.0000 (zoomed Loadout / SOS, exact 5/3x).
local SHIP_HOLO_ANCHOR_HASH = '4bacf7ef893546f9'
local SHIP_HOLO_BASE_SCALE = 6.6
local SHIP_HOLO_LOADOUT_ZOOM = 11.0 / 6.6

-- Exact 3 vanilla zoom scales & 2-stage pan pipeline (mouse_smoothing_frames + pan_speed ramp)
local ZOOM_SCALES = {0.560897, 1.500000, 3.000000}
local ZOOM_ANIM_TIME = 0.35
local MAP_OPEN_DELAY = 0.22          -- wait for vanilla minimap pop-open animation (~0.22s) before showing markers
local MOUSE_VEL_DIVISOR = 100.0      -- native 0x12fab7f: v = (raw_delta * mouse_sens) / (dt * 100.0)
local MOUSE_SMOOTH_FRAMES = 3        -- native 0x11ed58c: 3-frame EMA (alpha=1/3) when Mouse Smoothing ON, 0 when OFF
local PAN_SMOOTH_TAU = 0.022         -- visual cursor smoothing
local PAN_RAMP_ACCEL = 3000.0        -- native 0x18ac7bf: +0x150 pan_speed accel (px/s^2)
local PAN_RAMP_MAX = 500.0           -- native 0x18ac7f0: +0x150 pan_speed cap (px/s)

local TARGETS = {
    -- Pickups & Mission Items (black box, ICBM launch codes briefcase, intel/coordinates, SSSD)
    {'credit', 'credit', 'bd6f4de16b9aedcd'},
    {'medal', 'medal', '773c4184e4bad0df'},
    -- Wild supply crates (discoverables only; excludes player-called Resupply Hellpods)
    {'ammo_box_discoverable_01', 'ammo', '79ccffd281e3f3a9'},
    {'health_pack_discoverable_01', 'stim', 'b4ca4c5b922f7965'},
    {'grenade_box_discoverable_01', 'grenade', '97af34fbf093409c'},
    {'blackbox', 'blackbox', '3de2415ea33b6897'},
    {'briefcase', 'blackbox', '90001feac563d6a1'},
    {'generic_intel', 'blackbox', 'f48e9dec9cc20d8a'},
    {'cy_coordinates', 'blackbox', 'aebfa791c98b904e'},
    {'generic_intel_bunker', 'blackbox', '9867d9ec6ac7e680'},
    {'carry_data', 'blackbox', 'f41432892465c5fd'},
    {'cy_carry_data', 'blackbox', '9e0e5e86a44c62a1'},
    {'cyborg_carry_data', 'blackbox', '3e993c23a25e6b88'},
    -- Destroy-class main/hostile objective structures (ammo stockpile, fuel silo, bio-processor, network tower dish)
    {'cy_ammunition_stockpile', 'destroy', '61d99052540f61a3'},
    {'cy_ammunition_stockpile_01', 'destroy', 'b8fe3a0fe1a58465'},
    {'cy_uranium_silo', 'destroy', '415fb8f8013cc896'},
    {'cy_bio_processor', 'destroy', 'd7abb6b791e48e16'},
    {'cy_network_tower_dish', 'destroy', 'dbeec18f32bd0f0d'},
    -- Bug outposts & side objectives
    {'bug_spawner_hunter', 'outpost', 'bc2af8548c6d5e06'},
    {'bug_spawner_bile_titan', 'outpost', '3a2cef12ed32a088'},
    {'bug_spawner_large_01', 'outpost', 'd6a27adb179ad4ff'},
    {'bug_spawner_medium_01', 'outpost', 'a83587cbff25c79e'},
    {'bug_spawner_small_01', 'outpost', '2e454bd4d24eb04a'},
    {'bug_spawner_warrior', 'outpost', '8c31b749759cbd61'},
    {'bug_spawner_scavenger', 'outpost', '8901f188db366b4b'},
    {'bug_spawner_hiveguard', 'outpost', '36cc8ead2bb18d78'},
    {'bug_spawner_boomer', 'outpost', 'f78bf0ff5c62140d'},
    {'bug_spawner_spitter', 'outpost', '9b58c95349d051f9'},
    {'bug_spawner_prowler', 'outpost', '97dd3178e9f0ab70'},
    {'bug_spawner_base', 'outpost', '0df874e208040d2f'},
    {'colony_bug_spawner_01', 'outpost', '4caa534edab20521'},
    {'bug_spawner_stalker', 'stalker', '4776a1cf3f19a13b'},
    {'bug_spawner_shrieker', 'objective', '095686275a113614'},
    {'bug_fog_generator', 'objective', 'aa28caf964d05500'},
    {'bug_fog_generator_large', 'objective', 'e02e6bd34b606a85'},
    {'bug_stratagem_blocker', 'objective', '7bdaa1bb44c3ee1c'},
    -- Bot outposts & side objectives
    {'cyborg_spawner_factory', 'outpost', 'a57ae2a703c02899'},
    {'cyborg_factory_standard', 'outpost', '4fb8eb356ac8553e'},
    {'cyborg_factory_assault', 'outpost', '22cc0ed4ceb9cb68'},
    {'cyborg_factory_base', 'outpost', 'f0b98fb953b13960'},
    {'cyborg_factory_phalanx', 'outpost', 'a1a7b76b29088843'},
    {'cyborg_factory_airborne', 'outpost', '5158e582fbeb26bd'},
    {'cyborg_factory_static', 'outpost', '5c9fb9272608b8dc'},
    {'colony_cyborg_spawner', 'outpost', 'a2a86454f67fbc47'},
    {'cyborg_spawner_jammer', 'objective', '30f2dee2333f227a'},
    {'cyborg_command_bunker', 'objective', '6e499c5c95b019fc'},
    {'cyborg_turret_mortar', 'objective', 'ff5cc825b9571052'},
    {'cyborg_tank_turret_mortar', 'objective', '6293d7ab6e681855'},
    {'cy_detector_tower', 'objective', '2670e0047b2eb409'},
    {'cyborg_gunship_spawner', 'objective', 'a8ae6952b375ef6c'},
    {'cy_orbital_cannon', 'objective', '6838d8c197cc9c78'},
    {'cy_stratagem_blocker', 'objective', '23c85e970fb46685'},
    {'cy_jammer_base', 'objective', 'cdb573e646581547'},
    {'cy_jammer_terminal', 'objective', '68bfac3c8a03bb83'},
    {'cy_hack_turrets', 'objective', 'e1ad3fb42ecd1b80'},
    {'cy_hack_turrets_terminal', 'objective', '01a88312c8889d5f'},
    {'cy_hack_turrets_dropoff', 'objective', '317b2c0e4d10e293'},
    -- Illuminate outposts & side objectives
    {'il_spawner', 'outpost', '01fe503dcd17847b'},
    {'il_spawner_01', 'outpost', '7842b212984b7120'},
    {'il_encounter_ship_landed', 'outpost', 'f5f3207ca1b3a5d6'},
    {'il_stratagem_scrambler', 'objective', '1445df29152c9be2'},
    -- Common side objectives
    {'radar_station_terminal', 'objective', '542a14ba4d755f4e'},
    {'gen_radar_terminal', 'objective', 'e41334adbeaf0d12'},
    {'colony_relay_crank', 'objective', 'ea014a7f47052935'},
    {'automated_artillery', 'objective', '4b33e6db50c42a20'},
    {'seaf_drop_off', 'objective', 'a3d5f183f8a2b768'},
    {'sam_site', 'objective', 'a1bdb3a13e3633dd'},
    {'idle_sam_site', 'objective', '1312b769f47256d9'},
    {'sam_site_terminal', 'objective', 'f1c4856cc0eaf603'},
    {'escape_pod', 'objective', '019f988fa225dd1c'},
    {'escape_pod_heatshield', 'objective', 'd8bc006f5c4b3e74'},
    {'investigate_upload_data', 'objective', 'dcca6bbe5b981d1d'},
    {'upload_data_interact', 'objective', '888536ae851dca05'},
    {'truth_transmitter_terminal', 'objective', '12447e81db664a05'},
    {'seaf_gun_terminal', 'objective', 'c2f0cc038e724374'},
    {'research_station_destroy', 'objective', 'f08ae61266335a40'},
}

local COLORS = {
    outpost   = {255, 55, 65, 240},
    stalker   = {255, 45, 95, 250},
    destroy   = {255, 65, 65, 245},
    objective = {255, 255, 255, 240},
    credit    = {0, 230, 255, 255},
    medal     = {255, 195, 50, 245},
    blackbox  = {255, 230, 60, 245},
    ammo      = {255, 234, 128, 235},
    stim      = {90, 255, 160, 240},
    grenade   = {165, 225, 75, 235},
    player    = {80, 255, 130, 255},
    outline   = {10, 14, 20, 210},
}

local OPTION_SPECS = {
    -- 01 必填：同步游戏设置（置顶）
    {key = 'mouse_sens', id = 'astla.target_overlay.mouse_sens', type = 'slider', min = 1, max = 200, step = 1, default = 50,
        section = 'Target Overlay',
        label = '[必填] 鼠标灵敏度（x100）',
        description = '必填：对应游戏鼠标灵敏度乘100（如0.07填7，默认0.50填50）。'},
    {key = 'map_sens', id = 'astla.target_overlay.map_sens', type = 'slider', min = 10, max = 200, step = 5, default = 100,
        section = 'Target Overlay',
        label = '[必填] 鼠标地图灵敏度（%）',
        description = '必填：对应游戏鼠标地图灵敏度（1.00填100）。'},
    {key = 'mouse_smooth', id = 'astla.target_overlay.mouse_smooth', type = 'toggle', default = true,
        section = 'Target Overlay',
        label = '[必填] 鼠标平滑（同步游戏设置）',
        description = '必填：对应游戏内鼠标平滑开关（开=3帧指数平滑，关=原始输入）。'},
    {key = 'hud_curve', id = 'astla.target_overlay.hud_curve', type = 'slider', min = 0, max = 100, step = 5, default = 0,
        section = 'Target Overlay',
        label = 'HUD 弧度（%，启动自动读取）',
        description = '对应游戏HUD弧度（0~100%）。打开游戏时自动读取游戏设置，也可手动微调。'},
    {key = 'hud_scale', id = 'astla.target_overlay.hud_scale', type = 'slider', min = 75, max = 125, step = 1, default = 100,
        section = 'Target Overlay',
        label = 'HUD 缩放（%，启动自动读取）',
        description = '对应游戏HUD缩放（75~125%，默认100）。打开游戏时自动读取游戏设置。'},
    {key = 'hud_offset', id = 'astla.target_overlay.hud_offset', type = 'slider', min = 0, max = 100, step = 5, default = 0,
        section = 'Target Overlay',
        label = 'HUD 边距偏移（%，超宽屏自动读取）',
        description = '对应超宽屏HUD左右收拢偏移（0~100%，16:9屏幕无效）。打开游戏时自动读取游戏设置。'},
    -- 02 标记开关
    {key = 'outposts', id = 'astla.target_overlay.outposts', type = 'toggle', default = true,
        section = '02 标记开关', gap = true,
        label = '标记虫巢',
        description = '红色六边形标记虫穴/构筑者/飞碟；追踪虫巢用红星。'},
    {key = 'objectives', id = 'astla.target_overlay.objectives', type = 'toggle', default = true,
        section = '02 标记开关',
        label = '标记支线',
        description = '白色方块标记未发现的支线，靠近后自动隐藏。'},
    {key = 'credits', id = 'astla.target_overlay.credits', type = 'toggle', default = true,
        section = '02 标记开关',
        label = '标记蓝币',
        description = '蓝色三角标记超级货币，拾取后自动移除。'},
    {key = 'black_boxes', id = 'astla.target_overlay.black_boxes', type = 'toggle', default = true,
        section = '02 标记开关',
        label = '标记任务物品',
        description = '黄色斜方块标记黑匣子、情报坐标、导弹发射密码、SSSD硬盘等任务物品。'},
    {key = 'destroy_targets', id = 'astla.target_overlay.destroy_targets', type = 'toggle', default = true,
        section = '02 标记开关',
        label = '标记摧毁类目标',
        description = '红色瞄准镜标记库存弹药、燃料储备、生物处理器、传输网络天线等摧毁类设施，炸毁后自动移除。'},
    {key = 'medals', id = 'astla.target_overlay.medals', type = 'toggle', default = false,
        section = '02 标记开关',
        label = '标记勋章',
        description = '金色圆圈标记勋章（Medal），默认关闭。'},
    {key = 'ammo_boxes', id = 'astla.target_overlay.ammo_boxes', type = 'toggle', default = false,
        section = '02 标记开关',
        label = '标记野生弹药盒',
        description = '暖金色三发子弹图标标记地图上的野生弹药盒（不含呼叫补给舱），默认关闭。'},
    {key = 'stim_boxes', id = 'astla.target_overlay.stim_boxes', type = 'toggle', default = false,
        section = '02 标记开关',
        label = '标记野生治疗针盒',
        description = '医疗绿色小十字标记地图上的野生治疗针盒（Stim Crate），默认关闭。'},
    {key = 'grenade_boxes', id = 'astla.target_overlay.grenade_boxes', type = 'toggle', default = false,
        section = '02 标记开关',
        label = '标记野生手雷盒',
        description = '橄榄绿色手雷图标标记地图上的野生手雷盒（Grenade Box），默认关闭。'},
    -- 03 进阶与调试
    {key = 'per_spawner', id = 'astla.target_overlay.per_spawner', type = 'toggle', default = true,
        section = '03 进阶与调试', gap = true,
        label = '逐个标记构筑者/虫穴',
        description = '开：逐个小六边形；关：合并为整片大六边形。'},
    {key = 'discover_radius', id = 'astla.target_overlay.discover_radius', type = 'slider', min = 10, max = 80, step = 5, default = 35,
        section = '03 进阶与调试',
        label = '支线靠近隐藏距离（米）',
        description = '靠近支线此距离内自动隐藏白框（默认35米）。'},
    {key = 'debug_mode', id = 'astla.target_overlay.debug_mode', type = 'toggle', default = false,
        section = '03 进阶与调试',
        label = '调试模式',
        description = '显示校准十字/状态栏，并启用F9抓取与扫描日志。'},
}

local OPTION_SPEC_BY_KEY = {}
for i = 1, #OPTION_SPECS do
    local s = OPTION_SPECS[i]
    OPTION_SPEC_BY_KEY[s.key] = s
end

local function default_options()
    local opts = { hud_map_center = false }
    for _, s in ipairs(OPTION_SPECS) do opts[s.key] = s.default end
    return opts
end

local state = {
    enabled = false,
    frame = 0,
    options = default_options(),
    disk_options = nil,
    config_path = CONFIG_PATH,
    config_active_path = nil,
    config_generation = 0,
    config_dirty = false,
    options_menu = nil,
    option_links = {},
    accum = 0,
    world_half = MAP_WORLD_HALF,
    manual_size = false,
    size_detected = false,
    holo_accum = 0,
    holo_norm_r = nil,
    holo_exact_max_r = nil,
    holo_cnt = 0,
    holo_zoomed = false,
    holo_est_half = nil,
    world_est_half = nil,
    mission_time = 0,
    zoom_tier = 2, -- vanilla starts at Medium (1.500000) on fresh mission
    scale = ZOOM_SCALES[2],
    zoom_from = ZOOM_SCALES[2],
    zoom_to = ZOOM_SCALES[2],
    zoom_t = 1.0,
    pan_active = false,
    cursor_x = 0,
    cursor_y = 0,
    cursor_target_x = 0,
    cursor_target_y = 0,
    center_rel_x = 0,
    center_rel_y = 0,
    cur_rel_x = 0,
    cur_rel_y = 0,
    last_open_px = nil,
    last_open_py = nil,
    rmb_was_down = false,
    pan_speed = 0,
    mouse_ema_x = 0,
    mouse_ema_y = 0,
    in_mission = false,
    map_open = false,
    map_open_age = 0,
    map_shown = false,
    esc_open = false,
    prev_wrist_open = false,
    prev_raw_wrist_open = false,
    prev_cur_x = nil,
    prev_cur_y = nil,
    markers = {},
    destroyed_units = {},
    destroyed_spots = {},
    silo_spots = {},
    discovered_objs = {},
    initial_obj_meshes = {},
    subs = {},
    last_log_sig = '',
    draw_accum = 0,
    last_cx_w = nil,
    last_cy_w = nil,
    last_sc = nil,
    dirty = true,
    canvas = nil,
    gui_failed = false,
    mouse_inited = false,
    m_wheel_idx = nil,
    m_delta_idx = nil,
    m_cursor_idx = nil,
    m_rmb_idx = nil,
    key_lbracket = nil,
    key_rbracket = nil,
    key_zero = nil,
    key_f9 = nil,
    key_esc = nil,
    key_tab = nil,
    map_binds = nil,
    game_hud_synced = false,
    veh_map_open = false,
}

local function current_map_radius()
    if state.options and state.options.hud_map_center then
        return MAP_RADIUS_CENTER
    end
    return MAP_RADIUS
end

local function current_cursor_disc_radius()
    return current_map_radius() - 24.0
end

local function sync_min_scale()
    if not (state.world_half and state.world_half > 0) then return end
    local min_sc = current_map_radius() / state.world_half
    if state.zoom_tier == 1 then
        state.scale = min_sc
        state.zoom_to = min_sc
        state.zoom_t = 1.0
    elseif (state.scale or 0) < min_sc then
        state.scale = min_sc
        state.zoom_to = math.max(state.zoom_to or min_sc, min_sc)
        state.zoom_t = 1.0
    end
end

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function smoothstep(t)
    t = clamp(t, 0, 1)
    -- Exact native quintic smootherstep: t^3 * (6t^2 - 15t + 10)
    return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
end

local function v3_xyz_raw(V3, v)
    return V3.x(v), V3.y(v), V3.z(v)
end

local function v3_xyz(sr, v)
    if v == nil then return nil end
    local V3 = sr and sr.Vector3
    if type(V3) ~= 'table' then return nil end
    local ok, x, y, z = pcall(v3_xyz_raw, V3, v)
    if not ok or type(x) ~= 'number' or type(y) ~= 'number' then return nil end
    return x, y, (type(z) == 'number' and z or 0)
end

local function read_xy(pos)
    return pos.x, pos.y
end

-- NOTE: Stingray IdString64 / IdString32 are allocated from a per-frame temporary pool and
-- MUST NOT be cached across frames (cached handles become invalid on the next frame).
local function get_id64(sr, hex)
    local I64 = sr and sr.IdString64
    if type(I64) ~= 'table' or type(I64.from_hex) ~= 'function' then return nil end
    local ok, id = pcall(I64.from_hex, hex)
    return (ok and id ~= nil) and id or nil
end

local function get_id32(sr, hex)
    local I32 = sr and sr.IdString32
    if type(I32) ~= 'table' or type(I32.from_hex) ~= 'function' then return nil end
    local ok, id = pcall(I32.from_hex, hex)
    return (ok and id ~= nil) and id or nil
end

local function is_placeholder(x, y)
    return math.abs(x) < 2.0 and math.abs(y) < 2.0
end

local function is_valid_xy(x, y)
    if type(x) ~= 'number' or type(y) ~= 'number' then return false end
    if x ~= x or y ~= y then return false end -- NaN guard
    if math.abs(x) >= 1000.0 or math.abs(y) >= 1000.0 then return false end
    return not is_placeholder(x, y)
end

local function node_pos(sr, unit, hex_id)
    local nid = get_id32(sr, hex_id)
    if nid == nil then return nil end
    local ok_h, has = pcall(sr.Unit.has_node, unit, nid)
    if not ok_h or not has then return nil end
    local ok_n, idx = pcall(sr.Unit.node, unit, nid)
    if not ok_n or idx == nil then return nil end
    local ok_p, p = pcall(sr.Unit.world_position, unit, idx)
    if not ok_p or p == nil then return nil end
    return v3_xyz(sr, p)
end

local function unit_pos(sr, unit, label)
    if label == 'credit' or label == 'medal' then
        local x, y, z = node_pos(sr, unit, NODE_INTERACT)
        if is_valid_xy(x, y) then return x, y, z end
    elseif label == 'blackbox' then
        local x, y, z = node_pos(sr, unit, NODE_BLACKBOX)
        if is_valid_xy(x, y) then return x, y, z end
    end
    -- Stingray Lua node indices are 1-based; try node 1 first to avoid 0-index garbage coords (e.g. 1e27)
    local ok1, p1 = pcall(sr.Unit.world_position, unit, 1)
    if ok1 and p1 ~= nil then
        local x, y, z = v3_xyz(sr, p1)
        if is_valid_xy(x, y) then return x, y, z end
    end
    local xi, yi, zi = node_pos(sr, unit, NODE_INTERACT)
    if is_valid_xy(xi, yi) then return xi, yi, zi end
    local ok0, p0 = pcall(sr.Unit.world_position, unit, 0)
    if ok0 and p0 ~= nil then
        local x, y, z = v3_xyz(sr, p0)
        if is_valid_xy(x, y) then return x, y, z end
    end
    return nil
end

local function mission_meta_hub()
    local D = rawget(_G, 'HD2Data')
    if type(D) ~= 'table' or type(D.mission) ~= 'function' then return nil end
    local ok, m = pcall(D.mission)
    if ok and type(m) == 'table' then return m end
    return nil
end

local function is_in_mission_hub()
    local m = mission_meta_hub()
    if m and type(m.in_mission) == 'boolean' then
        return m.in_mission
    end
    return nil
end

local CAMERA_HASH = '465f4895f3dc98d1'

local function get_main_camera_pose(sr, world)
    if type(sr) ~= 'table' or world == nil then return nil end
    -- Prefer World.debug_camera_pose (O(1), returns last rendered camera Matrix4x4)
    if type(sr.World) == 'table' and type(sr.World.debug_camera_pose) == 'function' then
        local ok, pose = pcall(sr.World.debug_camera_pose, world)
        if ok and pose ~= nil then return pose end
    end
    -- Fallback: query main camera unit resource 465f4895f3dc98d1
    if type(sr.World) == 'table' and type(sr.World.units_by_resource) == 'function'
        and type(sr.Unit) == 'table' and type(sr.Unit.world_pose) == 'function' then
        local id64 = get_id64(sr, CAMERA_HASH)
        if id64 ~= nil then
            local ok_u, list = pcall(sr.World.units_by_resource, world, id64)
            if ok_u and type(list) == 'table' then
                for _, cu in pairs(list) do
                    local ok_a, alive = pcall(sr.Unit.alive, cu)
                    if ok_a and alive then
                        local ok_n, n = pcall(sr.Unit.num_scene_graph_items, cu)
                        if ok_n and type(n) == 'number' and n >= 1 then
                            local ok_p, pose = pcall(sr.Unit.world_pose, cu, 1)
                            if ok_p and pose ~= nil then return pose end
                        end
                    end
                end
            end
        end
    end
    return nil
end

local function find_local_player_by_camera(sr, world)
    if type(sr) ~= 'table' or world == nil or type(sr.Matrix4x4) ~= 'table'
        or type(sr.Matrix4x4.translation) ~= 'function' or type(sr.Matrix4x4.forward) ~= 'function' then
        return nil
    end
    local pose = get_main_camera_pose(sr, world)
    if pose == nil then return nil end
    local ok_t, tr = pcall(sr.Matrix4x4.translation, pose)
    local ok_f, fw = pcall(sr.Matrix4x4.forward, pose)
    if not (ok_t and tr ~= nil and ok_f and fw ~= nil) then return nil end
    local cx, cy, cz = v3_xyz(sr, tr)
    local fx, fy = v3_xyz(sr, fw)
    if cx == nil or cy == nil or fx == nil or fy == nil then return nil end
    local flen = math.sqrt(fx * fx + fy * fy)
    if flen > 1e-4 then fx, fy = fx / flen, fy / flen else fx, fy = 0, 1 end

    local id64 = get_id64(sr, PLAYER_HASH)
    if id64 == nil then return nil end
    local ok_u, list = pcall(sr.World.units_by_resource, world, id64)
    if not ok_u or type(list) ~= 'table' then return nil end

    local best_u, best_x, best_y, best_uid, best_score, best_dist = nil, nil, nil, nil, 1e9, 0
    for _, u in pairs(list) do
        local ok_a, alive = pcall(sr.Unit.alive, u)
        if ok_a and alive then
            local ux, uy = unit_pos(sr, u, 'player')
            if ux ~= nil and uy ~= nil then
                local dx, dy = ux - cx, uy - cy
                local d2 = dx * dx + dy * dy
                local proj = dx * fx + dy * fy
                -- First-person (~0m), third-person (1.5..5m ahead), vehicles (up to ~10m ahead)
                if d2 <= 144.0 and proj >= -1.5 then
                    local dist = math.sqrt(d2)
                    local lat = math.abs(dx * fy - dy * fx)
                    local score = dist + lat * 2.0
                    if score < best_score then
                        best_score = score
                        best_dist = dist
                        best_u = u
                        best_x, best_y = ux, uy
                        if type(sr.Unit.id) == 'function' then
                            local ok_uid, uid = pcall(sr.Unit.id, u)
                            best_uid = (ok_uid and type(uid) == 'number' and uid > 0) and uid or nil
                        end
                    end
                end
            end
        end
    end
    if best_u == nil then return nil end
    return {
        x = best_x,
        y = best_y,
        unit = best_uid,
        unit_obj = best_u,
        alive = true,
        from_cam = true,
        cam_x = cx,
        cam_y = cy,
        cam_z = cz or 0,
        cam_dist = best_dist,
    }
end

local function player_info(sr, world)
    local D = rawget(_G, 'HD2Data')
    if type(D) == 'table' and type(D.ready) == 'function' and type(D.player) == 'function' then
        local ok_r, r = pcall(D.ready)
        if ok_r and r then
            local ok_p, pl = pcall(D.player)
            if ok_p and type(pl) == 'table' then
                local px, py = nil, nil
                if pl.position ~= nil then
                    local ok_xy, x, y = pcall(read_xy, pl.position)
                    if ok_xy and type(x) == 'number' and type(y) == 'number' then px, py = x, y end
                end
                local uid = (type(pl.unit) == 'number' and pl.unit > 0) and pl.unit or nil
                if px ~= nil and py ~= nil then
                    return {
                        x = px,
                        y = py,
                        unit = uid,
                        alive = (pl.alive ~= false),
                    }
                end
            end
        end
    end
    -- Zero-HD2Data fallback: lock onto the avatar_helldiver directly in front of the main camera.
    if sr ~= nil and world ~= nil then
        local ok_c, cam_pl = pcall(find_local_player_by_camera, sr, world)
        if ok_c and cam_pl ~= nil then return cam_pl end
    end
    return nil
end

-- Zero-table-allocation unpack of Unit.animation_get_state (0-based layers L0..L27; pcall prepends ok).
local function eval_wrist_layers(ok, _0,_1,_2,_3,_4,_5,_6,_7,_8, l9, l10, l11, _12, l13, _14,_15,_16,_17,_18,_19,_20,_21,_22,_23,_24,_25,_26, l27)
    if not ok then return false, false end
    -- Standing/crouching: L11=3(opening)/5(open), L27=5
    -- Prone:              L11=6(opening)/8(open), L27=5
    -- First frame of close (any stance): L27 drops 5 -> 2 immediately.
    local wrist_open = (l27 == 5) and (l11 == 5 or l11 == 8 or l11 == 3 or l11 == 6)
    -- Layer 13 is the dedicated Vehicle/Emplacement animation layer in avatar_helldiver.state_machine:
    --   3   = default_state (StateType_Empty, fresh spawn before entering any vehicle)
    --   36  = vehicle_exit_done (StateType_Empty, on-foot after exiting a vehicle)
    --   103 = dead (StateType_Ragdoll)
    --   all other active states = FRV / Exosuit / Tank / LAV / Manned Turret / AT Emplacement.
    local in_vehicle = (l9 == 294 and l10 == 688 and l13 ~= nil and l13 ~= 3 and l13 ~= 36 and l13 ~= 103)
    return wrist_open, in_vehicle
end

local function check_wrist_pad(sr, u)
    local ok_h, has_sm = pcall(sr.Unit.has_animation_state_machine, u)
    if not ok_h or not has_sm then return false, false end
    return eval_wrist_layers(pcall(sr.Unit.animation_get_state, u))
end

local function is_minimap_open(sr, world, pl)
    if pl ~= nil and not pl.alive then
        state.local_player_unit = nil
        return false, false
    end
    if pl ~= nil and pl.unit_obj ~= nil then
        local ok_a, alive = pcall(sr.Unit.alive, pl.unit_obj)
        if ok_a and alive then
            state.local_player_unit = pl.unit_obj
            return check_wrist_pad(sr, pl.unit_obj)
        end
    end

    local want_uid = pl and pl.unit or nil
    local px, py = pl and pl.x or nil, pl and pl.y or nil

    -- Fast path: reuse cached local player unit if still alive and matching UID / proximity
    local cached_u = state.local_player_unit
    if cached_u ~= nil then
        local ok_a, alive = pcall(sr.Unit.alive, cached_u)
        if ok_a and alive then
            local valid = false
            if want_uid ~= nil and type(sr.Unit.id) == 'function' then
                local ok_uid, uid = pcall(sr.Unit.id, cached_u)
                valid = (ok_uid and uid == want_uid)
            elseif px ~= nil and py ~= nil then
                local x, y = unit_pos(sr, cached_u, 'player')
                if x ~= nil and y ~= nil then
                    local dx, dy = x - px, y - py
                    valid = (dx * dx + dy * dy < 25.0)
                end
            else
                valid = true
            end
            if valid then
                return check_wrist_pad(sr, cached_u)
            end
        end
        state.local_player_unit = nil
    end

    local id64 = get_id64(sr, PLAYER_HASH)
    if id64 == nil then return false, false end
    local ok_u, list = pcall(sr.World.units_by_resource, world, id64)
    if not ok_u or type(list) ~= 'table' then return false, false end

    local best_u, best_d2 = nil, 25.0 -- within 5m of local player position
    local all_alive = {}

    for _, u in pairs(list) do
        local ok_a, alive = pcall(sr.Unit.alive, u)
        if ok_a and alive then
            all_alive[#all_alive + 1] = u
            if want_uid ~= nil and type(sr.Unit.id) == 'function' then
                local ok_uid, uid = pcall(sr.Unit.id, u)
                if ok_uid and uid == want_uid then
                    state.local_player_unit = u
                    return check_wrist_pad(sr, u)
                end
            end
            if px ~= nil and py ~= nil then
                local x, y = unit_pos(sr, u, 'player')
                if x ~= nil and y ~= nil then
                    local dx, dy = x - px, y - py
                    local d2 = dx * dx + dy * dy
                    if d2 < best_d2 then
                        best_d2 = d2
                        best_u = u
                    end
                end
            end
        end
    end

    -- Lock strictly onto the single closest avatar_helldiver within 5m of local player's position.
    -- NEVER fall back to `all_alive` when local player position is known (prevents Hellpod teammate bleed).
    if best_u ~= nil then
        state.local_player_unit = best_u
        return check_wrist_pad(sr, best_u)
    end
    if px == nil and py == nil and #all_alive == 1 then
        state.local_player_unit = all_alive[1]
        return check_wrist_pad(sr, all_alive[1])
    end
    return false, false
end

local function cluster_points(points, link_dist)
    local r2 = link_dist * link_dist
    local n = #points
    local visited = {}
    local out = {}
    for i = 1, n do
        if not visited[i] then
            visited[i] = true
            local queue = {i}
            local head = 1
            local sx, sy, cnt = 0, 0, 0
            local kind = points[i].kind
            while head <= #queue do
                local cur = queue[head]
                head = head + 1
                local p = points[cur]
                sx = sx + p.x
                sy = sy + p.y
                cnt = cnt + 1
                for j = 1, n do
                    if not visited[j] then
                        local q = points[j]
                        local dx, dy = p.x - q.x, p.y - q.y
                        if dx * dx + dy * dy <= r2 then
                            visited[j] = true
                            queue[#queue + 1] = j
                        end
                    end
                end
            end
            out[#out + 1] = {x = sx / cnt, y = sy / cnt, kind = kind, count = cnt}
        end
    end
    return out
end

local STRUCTURE_KEYWORDS = {
    'spawner', 'factory', 'fabricator', 'bughole', 'hole', 'stalker',
    'shrieker', 'fog_generator', 'spore', 'jammer', 'blocker', 'scrambler',
    'mortar', 'turret', 'detector', 'gunship', 'bunker', 'cannon', 'monolith',
    'warp_ship', 'dropship', 'bio_processor', 'aa_', 'anti_air',
    'silo', 'uranium', 'fuel', 'stockpile', 'ammunition', 'dish', 'network_tower',
}

local function is_structure_event_name(name)
    if type(name) ~= 'string' or name == '' then return false end
    local low = string.lower(name)
    for i = 1, #STRUCTURE_KEYWORDS do
        if string.find(low, STRUCTURE_KEYWORDS[i], 1, true) then return true end
    end
    return false
end

local function extract_event_xy(e)
    if type(e) ~= 'table' then return nil, nil end
    local p = e.position
    if p ~= nil then
        local ok, x, y = pcall(read_xy, p)
        if ok and type(x) == 'number' and type(y) == 'number' then return x, y end
    end
    if type(e.x) == 'number' and type(e.y) == 'number' then return e.x, e.y end
    return nil, nil
end

local function record_destroyed(e, is_bughole)
    if type(e) ~= 'table' then return end
    local changed = false
    local uid = e.unit_id or e.unit
    if type(uid) == 'number' and uid > 0 then
        state.destroyed_units[uid] = true
        changed = true
    end
    if is_bughole or is_structure_event_name(e.name) or is_structure_event_name(e.type) then
        local x, y = extract_event_xy(e)
        if x ~= nil and y ~= nil then
            state.destroyed_spots[#state.destroyed_spots + 1] = {
                x = x, y = y,
                r2 = is_bughole and 64.0 or 100.0, -- 8m for bughole, 10m for fabricator/structure
            }
            changed = true
        end
    end
    if changed then
        state.accum = SCAN_INTERVAL -- trigger immediate rescan on next frame
    end
end

-- Fuel silo (cy_uranium_silo) swaps unit visibility groups ('whole' -> 'destroyed') without
-- toggling Mesh.visibility or firing entity_died, while emitting a sourceless level-0 Explosion
-- at its exact game_mesh center (d ~= 0.0m, source_type == nil). Match that to clear the marker.
local function record_explosion(e)
    if type(e) ~= 'table' then return end
    local silos = state.silo_spots
    if type(silos) ~= 'table' or #silos == 0 then return end
    local ex, ey = extract_event_xy(e)
    if ex == nil or ey == nil then return end
    -- Any silo/destroy-target self-destruction blast fires at exact center (d <= 0.05m) with
    -- source_type == nil and source_id == nil; owner_name may be nil, 'avatar_helldiver', or an enemy.
    local is_sourceless = (e.source_type == nil and e.source_id == nil)
    local dbg = SHOW_DEBUG or (state.options ~= nil and state.options.debug_mode == true)
    local matched = false
    for i = 1, #silos do
        local s = silos[i]
        local dx, dy = ex - s.x, ey - s.y
        local d2 = dx * dx + dy * dy
        if is_sourceless and d2 <= 0.0025 then -- <= 0.05m (exact 0.00m center; solid collision blocks external blasts)
            state.destroyed_spots[#state.destroyed_spots + 1] = {
                x = s.x, y = s.y,
                r2 = 2.25, -- 1.5m radius (clears only this target's own marker)
            }
            matched = true
        end
        if dbg and SILO_EXP_LOG_PATH and d2 <= 25.0 and type(io) == 'table' and type(io.open) == 'function' then
            local ok_f, fh = pcall(io.open, SILO_EXP_LOG_PATH, 'a')
            if ok_f and fh then
                local ts = (type(os) == 'table' and type(os.date) == 'function') and os.date('%H:%M:%S') or '00:00:00'
                fh:write(string.format('%s | d=%.2fm hit=%s | exp=(%.1f,%.1f) target=(%.1f,%.1f) | src_type=%s src_id=%s owner=%s name=%s radius=%s\n',
                    ts, math.sqrt(d2), tostring(is_sourceless and d2 <= 0.0025),
                    ex, ey, s.x, s.y,
                    tostring(e.source_type), tostring(e.source_id), tostring(e.owner_name),
                    tostring(e.name or e.type), tostring(e.radius)))
                fh:close()
            end
        end
    end
    if matched then
        state.accum = SCAN_INTERVAL -- trigger immediate rescan on next frame
    end
end

local function is_unit_destroyed(sr, u, x, y, kind, uid)
    if kind == 'credit' or kind == 'medal' or kind == 'blackbox' then return false end
    if uid == nil and type(sr.Unit.id) == 'function' then
        local ok_id, idv = pcall(sr.Unit.id, u)
        if ok_id and type(idv) == 'number' then uid = idv end
    end
    if type(uid) == 'number' and state.destroyed_units[uid] then
        return true
    end
    local spots = state.destroyed_spots
    for i = 1, #spots do
        local s = spots[i]
        local dx, dy = x - s.x, y - s.y
        if dx * dx + dy * dy <= s.r2 then
            return true
        end
    end
    return false
end

local function unsubscribe_hub()
    for i = 1, #state.subs do
        local sub = state.subs[i]
        if type(sub) == 'table' and type(sub.unsubscribe) == 'function' then
            pcall(function() sub:unsubscribe() end)
        elseif type(sub) == 'function' then
            pcall(sub)
        end
    end
    state.subs = {}
end

local function subscribe_hub()
    unsubscribe_hub()
    local D = rawget(_G, 'HD2Data')
    if type(D) ~= 'table' or type(D.on) ~= 'function' then return end
    local ok1, s1 = pcall(D.on, 'bughole_destroyed', function(e) pcall(record_destroyed, e, true) end)
    if ok1 and s1 ~= nil then state.subs[#state.subs + 1] = s1 end
    local ok2, s2 = pcall(D.on, 'entity_died', function(e) pcall(record_destroyed, e, false) end)
    if ok2 and s2 ~= nil then state.subs[#state.subs + 1] = s2 end
    local ok4, s4 = pcall(D.on, 'explosion', function(e) pcall(record_explosion, e) end)
    if ok4 and s4 ~= nil then state.subs[#state.subs + 1] = s4 end
    local ok3, s3 = pcall(D.on, 'mission_started', function(e)
        if type(e) == 'table' and type(e.mode) == 'string' then
            state.mission_mode = e.mode
        end
    end)
    if ok3 and s3 ~= nil then state.subs[#state.subs + 1] = s3 end
end

-- Exact destroyed-state (rubble/wreck) Mesh.name IdString32 hashes extracted directly from
-- game .unit archives & live logs. Immune to mesh-index reordering across game patches, and
-- enables instant SOS-join recognition of already-destroyed outposts & side objectives.
local GENERIC_RUBBLE_HASHES = {
    [1718780993] = true,  -- g_rubble
    [-582206135] = true,  -- g_rubble_LOD1
    [57605601]   = true,  -- g_rubble_LOD2
    [582338729]  = true,  -- g_rubble_LOD3
    [258540151]  = true,  -- g_rubble_LOD4
}
local CYBORG_FACTORY_RUBBLE_HASHES = {
    [1781640891] = true,  -- 0x6a31aebb (rubble LOD0)
    [1913931745] = true,  -- 0x721447e1 (rubble LOD1)
    [1280031658] = true,  -- 0x4c4bbbaa (rubble LOD2)
    [1490802358] = true,  -- 0x58dbd6b6 (rubble LOD3)
    [-2044831735] = true, -- 0x861e5809 (rubble LOD4)
}
local IL_SPAWNER_RUBBLE_HASHES = {
    [197465432]   = true, -- il_spawner_rubble
    [-1968986100] = true, -- il_spawner_rubble_LOD1
    [1002416749]  = true, -- il_spawner_rubble_LOD2
    [-162945492]  = true, -- il_spawner_rubble_LOD3
    [1739543051]  = true, -- il_spawner_rubble_LOD4
}
local DESTROYED_MESH_HASHES = {
    -- cyborg_gunship_spawner_rubble (+ LOD1..LOD5 & live-verified rubble_shadow)
    cyborg_gunship_spawner   = { [1317450050] = true, [-1195265751] = true, [1308264657] = true, [1930958619] = true, [-705296457] = true, [721038704] = true, [1273607727] = true, [-202806836] = true },
    -- cy_detector_tower_rubble (+ LOD1..LOD4 & live-verified rubble_shadow LOD1..2)
    cy_detector_tower        = { [-728091500] = true, [769311590] = true, [-2051215644] = true, [-1248042706] = true, [226397355] = true, [1301022039] = true, [-1501243529] = true },
    -- cyborg_strategem_blocker_base rubble (live-verified destroyed jammer meshes)
    cy_jammer_base           = { [829991945] = true, [1500769678] = true, [-1762313761] = true, [828283547] = true, [1186524104] = true, [1375922293] = true },
    -- Bot fabricators (shared 5-LOD rubble)
    cyborg_spawner_factory   = CYBORG_FACTORY_RUBBLE_HASHES,
    cyborg_factory_static    = CYBORG_FACTORY_RUBBLE_HASHES,
    cyborg_factory_standard  = CYBORG_FACTORY_RUBBLE_HASHES,
    cyborg_factory_assault   = CYBORG_FACTORY_RUBBLE_HASHES,
    cyborg_factory_base      = CYBORG_FACTORY_RUBBLE_HASHES,
    cyborg_factory_phalanx   = CYBORG_FACTORY_RUBBLE_HASHES,
    cyborg_factory_airborne  = CYBORG_FACTORY_RUBBLE_HASHES,
    -- g_colony_cyborg_spawner_rubble (+ LOD1..LOD4)
    colony_cyborg_spawner    = { [-446574182] = true, [-1098170473] = true, [527309817] = true, [947361252] = true, [-830492959] = true },
    -- g_bug_spawner_large_01_rubble (+ LOD1..LOD4)
    bug_spawner_large_01     = { [-561984569] = true, [1697425206] = true, [1727759838] = true, [311441596] = true, [-53442013] = true },
    -- g_colony_bug_spawner_01_rubble (+ LOD1..LOD4)
    colony_bug_spawner_01    = { [423574132] = true, [-263094089] = true, [1513646515] = true, [1113147900] = true, [-1415832920] = true },
    -- Illuminate spawners (il_spawner / il_spawner_01 / il_encounter_ship_landed)
    il_spawner               = IL_SPAWNER_RUBBLE_HASHES,
    il_spawner_01            = IL_SPAWNER_RUBBLE_HASHES,
    il_encounter_ship_landed = { [1598015127] = true, [-550106180] = true, [-1047088564] = true, [2032464804] = true, [676556460] = true },
    -- Shared g_rubble (+ LOD1..LOD4; excludes shadow meshes which may stay visible while intact)
    -- Note: cy_uranium_silo uses SwapVisibilityGroups('whole' -> 'destroyed') and is tracked via explosion events.
    bug_spawner_medium_01    = GENERIC_RUBBLE_HASHES,
    bug_spawner_small_01     = GENERIC_RUBBLE_HASHES,
    bug_spawner_shrieker     = GENERIC_RUBBLE_HASHES,
    bug_fog_generator        = GENERIC_RUBBLE_HASHES,
    bug_fog_generator_large  = GENERIC_RUBBLE_HASHES,
    cyborg_command_bunker    = GENERIC_RUBBLE_HASHES,
    cy_orbital_cannon        = GENERIC_RUBBLE_HASHES,
    -- g_research_station_rubble (+ LOD1..LOD4)
    research_station_destroy = { [-1145528713] = true, [-581818123] = true, [656717257] = true, [692143269] = true, [1521024880] = true },
    -- Bio-processor rubble_01 (+ LOD1..LOD3)
    cy_bio_processor         = { [452566699] = true, [-712360877] = true, [-937429166] = true, [-2044165995] = true },
    -- Note: cy_network_tower_dish debris meshes (g_cy_network_tower_dish_debris/1) keep Mesh.visibility == true
    -- via visibility groups while intact (same as cy_uranium_silo), so do NOT list them here; tracked via
    -- Unit.alive, entity_died, mesh baseline diff, and sourceless explosion matching.
}

-- Static animation state-machine L0 completion/destruction thresholds (SOS-safe, credited to Objective Tracker).
local DESTROYED_ANIM_MIN_L0 = {
    cyborg_spawner_factory = 3,
    cy_jammer_base         = 2,
    colony_relay_crank     = 4,
    sam_site               = 4,
}

local function mesh_set_changed_heavily(base_set, cur_set)
    local base_cnt, kept = 0, 0
    for k, _ in pairs(base_set) do
        base_cnt = base_cnt + 1
        if cur_set[k] then kept = kept + 1 end
    end
    if base_cnt < 2 then return false end
    -- Trigger only when >= 50% of initial intact meshes disappeared (ignores minor door/light toggles)
    return (kept / base_cnt) <= 0.5
end

local function inspect_unit_meshes(sr, u, label, x, y, hide_when_invisible, cached_uid)
    local anim_min = DESTROYED_ANIM_MIN_L0[label]
    if anim_min ~= nil and type(sr.Unit.has_animation_state_machine) == 'function'
        and type(sr.Unit.animation_get_state) == 'function' then
        local ok_sm, has_sm = pcall(sr.Unit.has_animation_state_machine, u)
        if ok_sm and has_sm == true then
            local ok_st, l0 = pcall(sr.Unit.animation_get_state, u)
            if ok_st and type(l0) == 'number' and l0 >= anim_min then
                return '', true
            end
        end
    end
    if type(sr.Unit.num_meshes) ~= 'function' or type(sr.Unit.mesh) ~= 'function' then return '', false end
    if type(sr.Mesh) ~= 'table' or type(sr.Mesh.visibility) ~= 'function' then return '', false end
    local ok_nm, nm = pcall(sr.Unit.num_meshes, u)
    if not ok_nm or type(nm) ~= 'number' or nm < 1 then return '', false end
    local dead_map = DESTROYED_MESH_HASHES[label]
    local vis = {}
    local cur_set = {}
    local cur_cnt = 0
    local is_wreck = false
    local lim = math.min(nm, 24)
    for mi = 1, lim do
        local ok_m, m = pcall(sr.Unit.mesh, u, mi)
        local ok_v, v = false, nil
        if ok_m and m ~= nil then
            ok_v, v = pcall(sr.Mesh.visibility, m)
        end
        if ok_v and v then
            local mn_val = nil
            if type(sr.Mesh.name) == 'function' then
                local ok_mn, mn = pcall(sr.Mesh.name, m)
                if ok_mn and mn ~= nil then mn_val = mn end
            end
            if dead_map and mn_val ~= nil and (dead_map[mn_val] or dead_map[tonumber(mn_val)]) then
                is_wreck = true
            end
            local key_str = (mn_val ~= nil) and tostring(mn_val) or ('#' .. tostring(mi))
            vis[#vis + 1] = key_str
            if not cur_set[key_str] then
                cur_set[key_str] = true
                cur_cnt = cur_cnt + 1
            end
        end
    end
    if hide_when_invisible and cur_cnt == 0 then
        return '', true
    end

    -- Generic auto-detect: compare against initial visible mesh baseline recorded after mission load
    if not is_wreck and cur_cnt >= 1 and (state.mission_time or 0) >= 3.0 then
        local uid = cached_uid
        if uid == nil and type(sr.Unit.id) == 'function' then
            local ok_id, idv = pcall(sr.Unit.id, u)
            if ok_id and type(idv) == 'number' and idv > 0 then uid = idv end
        end
        local ukey = nil
        if type(uid) == 'number' and uid > 0 then
            ukey = 'u:' .. tostring(uid)
        elseif x ~= nil and y ~= nil then
            ukey = string.format('%s:%d:%d', tostring(label), math.floor(x / 4), math.floor(y / 4))
        end
        if ukey then
            local base = state.initial_obj_meshes[ukey]
            if base == nil then
                if cur_cnt >= 2 then
                    state.initial_obj_meshes[ukey] = cur_set
                end
            elseif mesh_set_changed_heavily(base, cur_set) then
                is_wreck = true
                if type(uid) == 'number' and uid > 0 then
                    state.destroyed_units[uid] = true
                end
            end
        end
    end

    return table.concat(vis, ','), is_wreck
end

-- Side objective proximity discovery radius (default 35m, configurable in Mod Options Menu):
-- Once any Helldiver comes within this radius of an 'objective' (white square), the vanilla game
-- reveals its official blue map icon permanently, so our white square steps aside cleanly.
-- Outposts, Stalker Lairs, and pickups are NEVER hidden by proximity.
local OBJECTIVE_DISCOVER_RADIUS = 35.0

local function collect_player_positions(sr, world)
    local pts = {}
    local D = rawget(_G, 'HD2Data')
    if type(D) == 'table' and type(D.players) == 'function' then
        local ok, plist = pcall(D.players)
        if ok and type(plist) == 'table' then
            for _, p in pairs(plist) do
                if type(p) == 'table' and p.position ~= nil then
                    local ok_xy, px, py = pcall(read_xy, p.position)
                    if ok_xy and type(px) == 'number' and type(py) == 'number' then
                        pts[#pts + 1] = {x = px, y = py}
                    end
                end
            end
        end
    end
    if #pts == 0 then
        local pl = player_info(sr, world)
        if pl and pl.x ~= nil and pl.y ~= nil then
            pts[1] = {x = pl.x, y = pl.y}
        end
    end
    return pts
end

local function any_player_near(x, y, radius_m, sr, world, cached_players)
    if x == nil or y == nil then return false end
    local r2 = radius_m * radius_m
    if type(cached_players) == 'table' then
        for i = 1, #cached_players do
            local p = cached_players[i]
            local dx, dy = p.x - x, p.y - y
            if dx * dx + dy * dy <= r2 then return true end
        end
        return false
    end
    local D = rawget(_G, 'HD2Data')
    if type(D) == 'table' and type(D.players) == 'function' then
        local ok, plist = pcall(D.players)
        if ok and type(plist) == 'table' then
            local checked = false
            for _, p in pairs(plist) do
                if type(p) == 'table' and p.position ~= nil then
                    local ok_xy, px, py = pcall(read_xy, p.position)
                    if ok_xy and type(px) == 'number' and type(py) == 'number' then
                        checked = true
                        local dx, dy = px - x, py - y
                        if dx * dx + dy * dy <= r2 then return true end
                    end
                end
            end
            if checked then return false end
        end
    end
    local pl = player_info(sr, world)
    if pl and pl.x ~= nil and pl.y ~= nil then
        local dx, dy = pl.x - x, pl.y - y
        return (dx * dx + dy * dy <= r2)
    end
    return false
end

local function is_objective_discovered(x, y, sr, world, cached_players)
    local r2 = 30.0 * 30.0
    local disc = state.discovered_objs
    for i = 1, #disc do
        local d = disc[i]
        local dx, dy = x - d.x, y - d.y
        if dx * dx + dy * dy <= r2 then return true end
    end
    local radius = (state.options and type(state.options.discover_radius) == 'number')
        and state.options.discover_radius or OBJECTIVE_DISCOVER_RADIUS
    if any_player_near(x, y, radius, sr, world, cached_players) then
        disc[#disc + 1] = {x = x, y = y}
        return true
    end
    return false
end

local function option_spec_by_key(key)
    return OPTION_SPEC_BY_KEY[key]
end

local function build_config_paths()
    local cp = state.config_path
    -- Explicit empty string disables disk I/O (used by pure-memory unit tests).
    if cp == '' then return {} end
    -- Explicit custom path (e.g. unit test tempdir) uses only that path.
    if type(cp) == 'string' and cp ~= CONFIG_PATH then
        return { cp }
    end
    local paths, seen = {}, {}
    local function add_env(env_name, tail)
        if type(os) ~= 'table' or type(os.getenv) ~= 'function' then return end
        local ok, base = pcall(os.getenv, env_name)
        if not ok or type(base) ~= 'string' or base == '' then return end
        local clean = base:gsub('\\', '/'):gsub('/+$', '')
        local full = clean .. tail .. '/' .. CONFIG_FILENAME
        if not seen[full] then
            paths[#paths + 1] = full
            seen[full] = true
        end
    end
    -- 6-tier fallback: Arrowhead/Helldivers2 (guaranteed to exist for all HD2 players) first,
    -- followed by legacy MDL/Helldivers2, PROGRAMDATA, and Temp directories.
    add_env('APPDATA', '/Arrowhead/Helldivers2')
    add_env('LOCALAPPDATA', '/MDL/Helldivers2')
    add_env('PROGRAMDATA', '/MDL/Helldivers2')
    add_env('PROGRAMDATA', '/MDL3')
    add_env('LOCALAPPDATA', '/Temp')
    add_env('TEMP', '')
    return paths
end

local function read_raw_file(path)
    if type(io) ~= 'table' or type(io.open) ~= 'function' then return nil end
    local ok_f, f = pcall(io.open, path, 'rb')
    if not ok_f or not f then return nil end
    local ok_r, body = pcall(f.read, f, '*a')
    local ok_c, closed = pcall(f.close, f)
    if ok_r and ok_c and closed ~= false and type(body) == 'string' then
        return body
    end
    return nil
end

local function write_verified_file(path, body)
    if type(io) ~= 'table' or type(io.open) ~= 'function' then return false end
    local ok_f, f = pcall(io.open, path, 'wb')
    if not ok_f or not f then return false end
    local ok_w, res_w = pcall(f.write, f, body)
    local ok_fl, res_fl = pcall(f.flush, f)
    local ok_c, res_c = pcall(f.close, f)
    if not (ok_w and res_w and ok_fl and res_fl ~= false and ok_c and res_c ~= false) then
        return false
    end
    return read_raw_file(path) == body
end

local function parse_options_body(body)
    if type(body) ~= 'string' or body == '' then return nil, nil end
    local loaded = {}
    local count = 0
    local gen_start, gen_end = nil, nil
    for line in string.gmatch(body, '[^\r\n]+') do
        local k, v = string.match(line, '^%s*([%w_]+)%s*=%s*(.-)%s*$')
        if k and v then
            if k == 'generation' then
                gen_start = tonumber(v)
            elseif k == 'end_generation' then
                gen_end = tonumber(v)
            else
                local spec = option_spec_by_key(k)
                if spec then
                    if spec.type == 'slider' then
                        local num = tonumber(v)
                        if num ~= nil and num == num and num >= (spec.min or 1) and num <= (spec.max or 100) then
                            loaded[k] = num
                            count = count + 1
                        end
                    else
                        if v == 'true' or v == '1' then
                            loaded[k] = true
                            count = count + 1
                        elseif v == 'false' or v == '0' then
                            loaded[k] = false
                            count = count + 1
                        end
                    end
                end
            end
        end
    end
    if count == 0 then return nil, nil end
    if gen_start ~= nil or gen_end ~= nil then
        -- Versioned format: require matching header/footer generation to reject truncated writes.
        if type(gen_start) ~= 'number' or gen_start < 1 or gen_start ~= gen_end then
            return nil, nil
        end
        return gen_start, loaded
    end
    -- Legacy v2.15.5 and earlier format (no generation marker): accept as generation 0.
    return 0, loaded
end

local function load_options_from_disk()
    local best_gen = -1
    local best_loaded = {}
    local best_path = nil
    local paths = build_config_paths()
    for _, base in ipairs(paths) do
        for _, path in ipairs({ base, base .. '.pending' }) do
            local gen, loaded = parse_options_body(read_raw_file(path))
            if gen ~= nil and gen > best_gen then
                best_gen = gen
                best_loaded = loaded
                best_path = path
            end
        end
    end
    if best_gen >= 0 then
        state.config_generation = best_gen
        state.config_active_path = best_path
    else
        state.config_generation = 0
        state.config_active_path = nil
    end
    return best_loaded
end

local function save_options_to_disk()
    if type(state.options) ~= 'table' then return false end
    local paths = build_config_paths()
    if #paths == 0 then
        state.config_dirty = false
        return false
    end
    local next_gen = (state.config_generation or 0) + 1
    local lines = { 'generation=' .. tostring(next_gen) }
    for _, spec in ipairs(OPTION_SPECS) do
        local val = state.options[spec.key]
        if val ~= nil then
            lines[#lines + 1] = spec.key .. '=' .. tostring(val)
        end
    end
    lines[#lines + 1] = 'end_generation=' .. tostring(next_gen)
    local body = table.concat(lines, '\n') .. '\n'
    -- Rotate between primary and .pending so a crash mid-write never corrupts the last good copy.
    for _, base in ipairs(paths) do
        local target = (base == state.config_active_path) and (base .. '.pending') or base
        if write_verified_file(target, body) then
            state.config_generation = next_gen
            state.config_active_path = target
            state.config_dirty = false
            return true
        end
    end
    state.config_dirty = true
    return false
end

local function valid_option_value(spec, value)
    if spec.type == 'slider' then
        return type(value) == 'number' and value == value
            and value >= (spec.min or 1) and value <= (spec.max or 100)
    end
    return type(value) == 'boolean'
end

local function menu_step(menu)
    if state.config_dirty then
        save_options_to_disk()
    end
    if type(menu) ~= 'table' or menu.api ~= 1 or type(menu.register_option) ~= 'function'
        or type(menu.get) ~= 'function' or type(menu.on_change) ~= 'function' then
        return
    end
    if state.disk_options == nil then
        state.disk_options = load_options_from_disk()
        for k, v in pairs(state.disk_options) do
            state.options[k] = v
        end
    end
    if state.options_menu ~= menu then
        state.options_menu = menu
        state.option_links = {}
    end
    local function apply(spec, value, persist)
        if not valid_option_value(spec, value) then return end
        if state.options[spec.key] ~= value then
            state.options[spec.key] = value
            state.accum = SCAN_INTERVAL
            state.dirty = true
            if persist then
                if state.disk_options then state.disk_options[spec.key] = value end
                save_options_to_disk()
            end
        end
    end
    local synced_from_menu = false
    for _, spec in ipairs(OPTION_SPECS) do
        local link = state.option_links[spec.id]
        if link == nil then
            state.option_links[spec.id] = false
            local disk_val = state.disk_options and state.disk_options[spec.key]
            local reg_default = (disk_val ~= nil) and disk_val or spec.default
            local cfg = {
                type = spec.type or 'toggle',
                mod = (IS_PACKED_ADDON and spec.section) or 'Target Overlay',
                label = spec.label,
                description = spec.description,
                default = reg_default,
                gap = spec.gap,
            }
            if spec.type == 'slider' then
                cfg.min = spec.min or 1
                cfg.max = spec.max or 100
                cfg.step = spec.step or 1
            end
            local ok, res = pcall(menu.register_option, spec.id, cfg)
            local exists = (ok and res == true)
            if not exists then
                local ok_g, cur = pcall(menu.get, spec.id)
                if ok_g and cur ~= nil then exists = true end
            end
            if exists then
                local entry = {
                    observed = nil,
                    syncing = false,
                    pending_sync = false,
                    sync_attempts = 0,
                }
                local opt = spec
                local initializing = true
                pcall(menu.on_change, spec.id, function(v)
                    if initializing or entry.syncing then return end
                    if valid_option_value(opt, v) then
                        entry.observed = v
                        entry.pending_sync = false
                        apply(opt, v, true)
                    end
                end)
                initializing = false
                state.option_links[spec.id] = entry

                -- Reconcile ModOptionsMenu with persistent TargetOverlay2.cfg:
                -- TargetOverlay2.cfg is authoritative whenever present.
                local ok_g, cur = pcall(menu.get, spec.id)
                if disk_val ~= nil then
                    apply(spec, disk_val, false)
                    if (not ok_g) or cur ~= disk_val then
                        if type(menu.set) == 'function' then
                            entry.syncing = true
                            pcall(menu.set, spec.id, disk_val)
                            entry.syncing = false
                            ok_g, cur = pcall(menu.get, spec.id)
                        end
                        if (not ok_g) or cur ~= disk_val then
                            entry.pending_sync = true
                            entry.sync_attempts = 1
                        end
                    end
                    entry.observed = (ok_g and valid_option_value(spec, cur)) and cur or nil
                elseif ok_g and valid_option_value(spec, cur) then
                    entry.observed = cur
                    apply(spec, cur, false)
                    if cur ~= spec.default then
                        synced_from_menu = true
                    end
                end
            end
        elseif type(link) == 'table' then
            -- Retry syncing saved disk value into host menu up to 3 times if menu.set was deferred.
            if link.pending_sync and type(menu.set) == 'function' then
                local target_val = state.options[spec.key]
                link.syncing = true
                pcall(menu.set, spec.id, target_val)
                link.syncing = false
                local ok_s, cur_s = pcall(menu.get, spec.id)
                if ok_s and valid_option_value(spec, cur_s) then
                    link.observed = cur_s
                end
                link.sync_attempts = (link.sync_attempts or 0) + 1
                if link.observed == target_val or link.sync_attempts >= 3 then
                    link.pending_sync = false
                end
            end
            -- Differential poll: ONLY treat menu.get() as a user edit when it changed since
            -- the last observed host value. Never let an unchanged host default clobber disk!
            local ok, val = pcall(menu.get, spec.id)
            if ok and valid_option_value(spec, val) then
                if link.observed == nil then
                    link.observed = val
                elseif val ~= link.observed then
                    link.observed = val
                    link.pending_sync = false
                    apply(spec, val, true)
                end
            end
        end
    end
    if synced_from_menu then
        save_options_to_disk()
    end
end

local function is_debug_enabled()
    if SHOW_DEBUG then return true end
    return state.options ~= nil and state.options.debug_mode == true
end

local function write_scan_log(raw_hits, sr, world)
    if not is_debug_enabled() or not SCAN_LOG_PATH or #raw_hits == 0 then return end
    local vis_sig = {}
    for i = 1, #raw_hits do
        if raw_hits[i].vis and raw_hits[i].vis ~= '' then
            vis_sig[#vis_sig + 1] = raw_hits[i].vis
        end
    end
    local sig = string.format('%d|%.0f|%d|%d|%d|%s', #raw_hits, state.world_half or 0, #state.destroyed_spots, state.zoom_tier or 0, state.pan_active and 1 or 0, table.concat(vis_sig, ';'))
    if sig == state.last_log_sig then return end
    state.last_log_sig = sig
    local f = io.open(SCAN_LOG_PATH, 'w')
    if not f then return end
    local pl = player_info(sr, world)
    local px, py = pl and pl.x or 0, pl and pl.y or 0
    local m = mission_meta_hub()
    local m_info = ''
    if m then
        local parts = {}
        for k, v in pairs(m) do
            if type(v) == 'string' or type(v) == 'number' or type(v) == 'boolean' then
                parts[#parts + 1] = tostring(k) .. '=' .. tostring(v)
            end
        end
        table.sort(parts)
        m_info = ' | m={' .. table.concat(parts, ',') .. '}'
    end
    f:write(string.format('# TargetOverlay %s | ts=%s | half=%.2f(e%d,rc%d,gp%d/%d,hn=%.3f/%d/%s) mode=%s | T%d(sc=%.3f) pan=%s | pl=(%.1f,%.1f) cur=(%.1f,%.1f) | hits=%d%s\n',
        VERSION, os.date('%Y-%m-%d %H:%M:%S'), state.world_half or 0, state.last_edge or 0, state.ruler_cnt or 0,
        math.floor((state.gp6_max or 0) + 0.5), state.gp6_cnt or 0,
        state.holo_norm_r or 0, state.holo_cnt or 0, state.holo_zoomed and 'Z' or 'U',
        tostring(state.mission_mode or '?'),
        state.zoom_tier or 0, state.scale or 0, tostring(state.pan_active),
        px, py, state.cursor_x or 0, state.cursor_y or 0, #raw_hits, m_info))
    for i = 1, #raw_hits do
        local h = raw_hits[i]
        local extra = (h.vis and h.vis ~= '') and (' vis=[' .. h.vis .. ']') or ''
        f:write(string.format('%-10s %-28s x=%7.1f y=%7.1f%s\n', h.kind, h.label, h.x, h.y, extra))
    end
    f:close()
end

-- Stalker Lair co-occurrence fingerprint hashes (verified across 4 live F9 dumps):
-- A bug_spawner_large_01 within 40m of BOTH a bug_web AND 20c0a84619a68f1d is promoted to 'stalker' star.
local STALKER_WEB_HASHES = {'da1a74183f3a6288', 'f48022eda756f0a5', 'fa977209d5cdb6bb', 'e80b9c315b36b3d9'}
local STALKER_CORE_HASH = '20c0a84619a68f1d'
-- Main-objective SSSD / Black Box dropoff slots:
-- 1) colony_relay_crank within 30m of a dropoff slot is a Main Objective, not a LIDAR side objective.
-- 2) SSSD/blackbox within 2.5m of any dropoff slot has already been inserted and should be hidden.
local DROPOFF_SLOT_HASHES = {
    'e6d3a961347be4e3', -- content/objectives/obj_common/dropoff/dropoff_01
    '6ef13a2eaca2f67a', -- content/objectives/obj_cyborgs/cyborg_dropoff/cyborg_dropoff_01
    '646f5aebdff603cb', -- content/objectives/obj_common/entities/il_collect_black_box/il_delivery_dropoff_blackbox
    '317b2c0e4d10e293', -- content/objectives/obj_cyborgs/cyborg_hack_turrets/cy_obj_asset_hack_turrets_dropoff
    'bb2570afa4c767d8', -- content/objectives/obj_common/upload_data/delivery_drop_off_upload
    '534000f7801ea508', -- content/objectives/obj_common/collect_data/collect_data_drop_off
    '245f7d8792cd23e5', -- content/objectives/obj_common/military_uplink/military_uplink_drop_off
    'f8e53685c00d926a', -- content/objectives/obj_common/gen_delivery_drop_off
    '4c182656063f121a', -- content/objectives/obj_cyborgs/cyborg_airbase_control_tower/control_tower_delivery_drop_off
    'b129d3311a58ea88', -- colony/city upload relay SSSD dropoff slot (live F9 verified, d=0.2m from carry_data)
}

local function collect_resource_xy(sr, world, hex_list)
    local pts = {}
    for _, hex in ipairs(hex_list) do
        local id64 = get_id64(sr, hex)
        if id64 ~= nil then
            local ok_u, list = pcall(sr.World.units_by_resource, world, id64)
            if ok_u and type(list) == 'table' then
                for _, u in pairs(list) do
                    local ok_a, alive = pcall(sr.Unit.alive, u)
                    if ok_a and alive then
                        local x, y = unit_pos(sr, u, 'prop')
                        if x ~= nil then
                            pts[#pts + 1] = {x = x, y = y}
                        end
                    end
                end
            end
        end
    end
    return pts
end

local function has_point_near(pts, x, y, r2)
    for i = 1, #pts do
        local dx, dy = pts[i].x - x, pts[i].y - y
        if dx * dx + dy * dy <= r2 then return true end
    end
    return false
end

local function kind_enabled(kind)
    local o = state.options
    if not o then return true end
    if kind == 'outpost' or kind == 'stalker' then return o.outposts ~= false end
    if kind == 'objective' then return o.objectives ~= false end
    if kind == 'credit' then return o.credits ~= false end
    if kind == 'blackbox' then return o.black_boxes ~= false end
    if kind == 'destroy' then return o.destroy_targets ~= false end
    if kind == 'medal' then return o.medals == true end
    if kind == 'ammo' then return o.ammo_boxes == true end
    if kind == 'stim' then return o.stim_boxes == true end
    if kind == 'grenade' then return o.grenade_boxes == true end
    return true
end

local function scan_targets(sr, world)
    local raw_outposts = {}
    local raw_objectives = {}
    local raw_destroy = {}
    local raw_silos = {}
    local raw_blackboxes = {}
    local raw_ammo, raw_stim, raw_grenade = {}, {}, {}
    local raw_hits = {}
    local markers = {}

    local has_large_bug = false
    local has_colony_relay = false
    local cached_players = kind_enabled('objective') and collect_player_positions(sr, world) or nil
    local has_unit_id = (type(sr.Unit.id) == 'function')
    for _, spec in ipairs(TARGETS) do
        local label, kind, hex = spec[1], spec[2], spec[3]
        if kind_enabled(kind) then
            local id64 = get_id64(sr, hex)
            if id64 ~= nil then
                local ok_u, list = pcall(sr.World.units_by_resource, world, id64)
                if ok_u and type(list) == 'table' then
                    for _, u in pairs(list) do
                        local ok_a, alive = pcall(sr.Unit.alive, u)
                        if ok_a and alive then
                            local x, y = unit_pos(sr, u, kind)
                            if x ~= nil then
                                local uid = nil
                                if has_unit_id and kind ~= 'credit' and kind ~= 'medal' then
                                    local ok_id, idv = pcall(sr.Unit.id, u)
                                    if ok_id and type(idv) == 'number' and idv > 0 then uid = idv end
                                end
                                if not is_unit_destroyed(sr, u, x, y, kind, uid) then
                                    local vis, is_done = '', false
                                    if kind == 'objective' then
                                        if is_objective_discovered(x, y, sr, world, cached_players) then
                                            is_done = true
                                        else
                                            vis, is_done = inspect_unit_meshes(sr, u, label, x, y, false, uid)
                                        end
                                    elseif kind == 'outpost' and (DESTROYED_MESH_HASHES[label] ~= nil
                                        or DESTROYED_ANIM_MIN_L0[label] ~= nil
                                        or is_debug_enabled()) then
                                        vis, is_done = inspect_unit_meshes(sr, u, label, x, y, false, uid)
                                    elseif kind == 'blackbox' or kind == 'destroy' or kind == 'ammo' or kind == 'stim' or kind == 'grenade' then
                                        vis, is_done = inspect_unit_meshes(sr, u, label, x, y, true, uid)
                                    end
                                    if not is_done then
                                        raw_hits[#raw_hits + 1] = {label = label, kind = kind, x = x, y = y, vis = vis}
                                        if kind == 'outpost' then
                                            if label == 'bug_spawner_large_01' then has_large_bug = true end
                                            raw_outposts[#raw_outposts + 1] = {x = x, y = y, kind = 'outpost', label = label}
                                        elseif kind == 'objective' then
                                            if label == 'colony_relay_crank' then
                                                has_colony_relay = true
                                            end
                                            raw_objectives[#raw_objectives + 1] = {x = x, y = y, kind = 'objective', label = label}
                                        elseif kind == 'destroy' then
                                            raw_destroy[#raw_destroy + 1] = {x = x, y = y, kind = 'destroy', label = label}
                                            raw_silos[#raw_silos + 1] = {x = x, y = y}
                                        elseif kind == 'blackbox' then
                                            raw_blackboxes[#raw_blackboxes + 1] = {x = x, y = y, kind = 'blackbox', label = label}
                                        elseif kind == 'ammo' then
                                            raw_ammo[#raw_ammo + 1] = {x = x, y = y, kind = 'ammo', label = label}
                                        elseif kind == 'stim' then
                                            raw_stim[#raw_stim + 1] = {x = x, y = y, kind = 'stim', label = label}
                                        elseif kind == 'grenade' then
                                            raw_grenade[#raw_grenade + 1] = {x = x, y = y, kind = 'grenade', label = label}
                                        else
                                            markers[#markers + 1] = {x = x, y = y, kind = kind}
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    -- Collect drop-off slots once if needed for either colony_relay exclusion or inserted SSSD filtering
    local dropoffs = nil
    if has_colony_relay or #raw_blackboxes > 0 then
        dropoffs = collect_resource_xy(sr, world, DROPOFF_SLOT_HASHES)
    end

    -- Exclude main-objective upload relay stations (colony_relay co-located with a dropoff slot within 30m)
    if has_colony_relay and dropoffs and #dropoffs > 0 then
        local kept_obj = {}
        for _, p in ipairs(raw_objectives) do
            if p.label == 'colony_relay_crank'
                and has_point_near(dropoffs, p.x, p.y, 900.0) then
                -- Main objective upload relay; skip side-objective white square
            else
                kept_obj[#kept_obj + 1] = p
            end
        end
        raw_objectives = kept_obj
    end

    -- Hide inserted SSSD / Black Box mission items co-located with a dropoff slot (within 2.5m)
    if #raw_blackboxes > 0 then
        for _, p in ipairs(raw_blackboxes) do
            if not (dropoffs and #dropoffs > 0 and has_point_near(dropoffs, p.x, p.y, 6.25)) then
                markers[#markers + 1] = {x = p.x, y = p.y, kind = 'blackbox'}
            end
        end
    end

    -- Promote bug_spawner_large_01 to 'stalker' star when co-located with Stalker Lair props
    if has_large_bug and kind_enabled('stalker') then
        local webs = collect_resource_xy(sr, world, STALKER_WEB_HASHES)
        local cores = collect_resource_xy(sr, world, {STALKER_CORE_HASH})
        if #webs > 0 and #cores > 0 then
            local kept_outposts = {}
            for _, p in ipairs(raw_outposts) do
                if p.label == 'bug_spawner_large_01'
                    and has_point_near(webs, p.x, p.y, 1600.0)
                    and has_point_near(cores, p.x, p.y, 1600.0) then
                    markers[#markers + 1] = {x = p.x, y = p.y, kind = 'stalker'}
                    raw_hits[#raw_hits + 1] = {label = 'stalker_lair_promoted', kind = 'stalker', x = p.x, y = p.y}
                else
                    kept_outposts[#kept_outposts + 1] = p
                end
            end
            raw_outposts = kept_outposts
        end
    end

    pcall(write_scan_log, raw_hits, sr, world)

    local cluster_r = (state.options and state.options.per_spawner == false) and 65.0 or OUTPOST_CLUSTER_RADIUS
    for _, cl in ipairs(cluster_points(raw_outposts, cluster_r)) do
        markers[#markers + 1] = cl
    end
    for _, cl in ipairs(cluster_points(raw_objectives, 30.0)) do
        markers[#markers + 1] = cl
    end
    for _, cl in ipairs(cluster_points(raw_destroy, 8.0)) do
        markers[#markers + 1] = cl
    end
    for _, cl in ipairs(cluster_points(raw_ammo, 5.0)) do
        markers[#markers + 1] = cl
    end
    for _, cl in ipairs(cluster_points(raw_stim, 5.0)) do
        markers[#markers + 1] = cl
    end
    for _, cl in ipairs(cluster_points(raw_grenade, 5.0)) do
        markers[#markers + 1] = cl
    end

    state.silo_spots = raw_silos
    state.markers = markers
    -- Self-correcting map-radius floor (ONLY for SOS joins with NO War Table exact_max_r):
    -- Never let coarse tier jumps override any continuous War Table measurement!
    if (not state.manual_size) and state.size_detected and (state.holo_exact_max_r == nil) and #markers > 0 then
        local max_tr2 = 0
        for i = 1, #markers do
            local mk = markers[i]
            local r2 = mk.x * mk.x + mk.y * mk.y
            if r2 > max_tr2 then max_tr2 = r2 end
        end
        local max_tr = math.sqrt(max_tr2)
        local need_half = state.world_half
        if max_tr > 350.0 and need_half < MAP_WORLD_HALF then need_half = MAP_WORLD_HALF
        elseif max_tr > 300.0 and need_half < MAP_333_HALF then need_half = MAP_333_HALF
        elseif max_tr > 275.0 and need_half < MAP_300_HALF then need_half = MAP_300_HALF
        elseif max_tr > 215.0 and need_half < MAP_280_HALF then need_half = MAP_280_HALF
        end
        if need_half > state.world_half then
            state.world_half = need_half
            sync_min_scale()
        end
    end
    state.dirty = true
end

-- Automatic map size detector via 10m annulus area-normalized unit density
-- with linear threshold-crossing interpolation (halves quantization error).
local function classify_map_size_hist(bins, step_m)
    step_m = step_m or 10
    local max_b = math.floor(460 / step_m) - 1
    local dens = {}
    for b = 0, max_b do
        dens[b] = (bins[b] or 0) / (2 * b + 1)
    end
    -- Robust interior baseline: 75th percentile across 40m..280m (immune to empty lakes/pits at map center)
    local b_lo = math.floor(40 / step_m)
    local b_hi = math.min(max_b, math.floor(280 / step_m) - 1)
    local core = {}
    for b = b_lo, b_hi do core[#core + 1] = dens[b] or 0 end
    table.sort(core)
    local base = core[math.max(1, math.floor(#core * 0.75 + 0.5))] or 0
    if base <= 0.5 then return MAP_WORLD_HALF, 0 end

    -- Outer out-of-bounds background noise floor (420m..460m)
    local bg_lo = math.floor(420 / step_m)
    local bg_list = {}
    for b = bg_lo, max_b do bg_list[#bg_list + 1] = dens[b] or 0 end
    table.sort(bg_list)
    local bg = (#bg_list > 0) and (bg_list[math.floor((#bg_list + 1) / 2)] or 0) or 0
    if bg >= base * 0.5 then bg = 0 end

    local thresh = bg + 0.35 * (base - bg)
    local edge = 160
    local min_b = math.floor(100 / step_m)
    for b = max_b, min_b, -1 do
        if dens[b] >= thresh then
            local r_hi = (b + 1) * step_m
            if b < max_b and dens[b + 1] < thresh and dens[b] > dens[b + 1] then
                local frac = (dens[b] - thresh) / (dens[b] - dens[b + 1])
                edge = (b + 0.5 + frac) * step_m
            else
                edge = r_hi
            end
            break
        end
    end
    if edge < 200 then
        return MAP_150_HALF, edge
    elseif edge < 245 then
        return MAP_225_HALF, edge
    elseif edge < 265 then
        return MAP_280_HALF, edge
    elseif edge < 285 then
        return MAP_300_HALF, edge
    elseif edge < 315 then
        return MAP_333_HALF, edge
    elseif edge < 355 then
        return MAP_360_HALF, edge
    else
        return MAP_WORLD_HALF, edge
    end
end

local function is_mega_city_world(sr, world)
    if not sr.IdString64 or type(sr.IdString64.from_hex) ~= 'function'
        or type(sr.World.units_by_resource) ~= 'function' then
        return false
    end
    -- Require high density (>=150 units across >=3 city hashes) so 400m Colony maps
    -- with 1-2 small town blocks are never misclassified as 350m Mega-Cities.
    local hits = 0
    for _, hex in ipairs(CITY_SIGNATURE_HASHES) do
        local id64 = get_id64(sr, hex)
        if id64 ~= nil then
            local ok_u, list = pcall(sr.World.units_by_resource, world, id64)
            if ok_u and type(list) == 'table' then
                local n = 0
                for _ in pairs(list) do
                    n = n + 1
                    if n >= 150 then break end
                end
                if n >= 150 then hits = hits + 1 end
            end
        end
    end
    return hits >= 3
end

local function holo_max_r_to_half(max_r_norm)
    -- Exact native War Table hard-clip formula (0x014012b7..0x01401339 & 0x018ab630):
    --   War Table clips hologram terrain/building props at r_uv < 0.5 * d_2d70;
    --   anchor scale is 6.6 -> unzoomed r_max = 3.3 * d_2d70;
    --   minimap half-width is (d_2d70 + 0.01) * 1024.0.
    if type(max_r_norm) ~= 'number' or max_r_norm < 0.25 or max_r_norm > 1.45 then return nil end
    local half = (max_r_norm / 3.3 + 0.01) * 1024.0
    if half < 120.0 then half = 120.0 elseif half > 460.0 then half = 460.0 end
    return half
end

local function classify_holo_radius(norm_r)
    -- Verified against live Super Destroyer hologram dumps (linear scale ~355 m/m):
    --   150m Eradicate -> 0.320m | N1 Small (225m) -> 0.635m (225/0.635 = 354.8) |
    --   360m Colony    -> 1.030m (366/1.030 = 355.3) | 400m Wilderness -> 1.205m (unzoomed) / 1.208m (zoomed).
    -- Note: 350m Mega-City is detected authoritatively by is_mega_city_world().
    if type(norm_r) ~= 'number' or norm_r <= 0.10 then return nil end
    if norm_r < 0.48 then return MAP_150_HALF
    elseif norm_r < 0.78 then return MAP_225_HALF
    elseif norm_r < 0.90 then return MAP_280_HALF
    elseif norm_r < 0.99 then return MAP_300_HALF
    elseif norm_r < 1.05 then return MAP_333_HALF
    elseif norm_r < 1.15 then return MAP_360_HALF
    else return MAP_WORLD_HALF end
end

local function scan_ship_hologram(sr, world)
    if not sr.IdString64 or type(sr.IdString64.from_hex) ~= 'function'
        or type(sr.World.units_by_resource) ~= 'function'
        or type(sr.World.units) ~= 'function'
        or type(sr.Unit.num_scene_graph_items) ~= 'function' then
        return
    end
    local id64 = get_id64(sr, SHIP_HOLO_ANCHOR_HASH)
    if id64 == nil then return end
    local ok_a, anchors = pcall(sr.World.units_by_resource, world, id64)
    if not ok_a or type(anchors) ~= 'table' then return end
    local anchor_u, ax, ay, az = nil, nil, nil, nil
    for _, u in pairs(anchors) do
        local ok_al, alive = pcall(sr.Unit.alive, u)
        if ok_al and alive then
            local ok_n, ncnt = pcall(sr.Unit.num_scene_graph_items, u)
            if ok_n and type(ncnt) == 'number' and ncnt >= 1 then
                local ok_p, p = pcall(sr.Unit.world_position, u, 1)
                if ok_p and p ~= nil then
                    local x, y, z = v3_xyz(sr, p)
                    if x ~= nil then anchor_u, ax, ay, az = u, x, y, z; break end
                end
            end
        end
    end
    if ax == nil then return end

    -- Read exact instantaneous zoom multiplier from anchor world_pose scale (6.6 -> 1.0x, 11.0 -> 5/3x)
    local pose_zoom = nil
    if anchor_u ~= nil and type(sr.Unit.world_pose) == 'function'
        and type(sr.Matrix4x4) == 'table' and type(sr.Matrix4x4.scale) == 'function' then
        local ok_wp, pose = pcall(sr.Unit.world_pose, anchor_u, 1)
        if ok_wp and pose ~= nil then
            local ok_sc, sv = pcall(sr.Matrix4x4.scale, pose)
            if ok_sc and sv ~= nil then
                local sx = v3_xyz(sr, sv)
                if type(sx) == 'number' and sx > 1.0 and sx < 30.0 then
                    pose_zoom = sx / SHIP_HOLO_BASE_SCALE
                end
            end
        end
    end

    -- Settled-state detector (no hardcoded planet-altitude thresholds):
    -- Wait until anchor height az > 19.8 stays within +-0.005m for 2 consecutive ticks.
    if az < 19.8 then
        state.holo_prev_az = az
        state.holo_stable_ticks = 0
        return
    end
    if state.holo_prev_az ~= nil and math.abs(az - state.holo_prev_az) < 0.005 then
        state.holo_stable_ticks = (state.holo_stable_ticks or 0) + 1
    else
        state.holo_prev_az = az
        state.holo_stable_ticks = 0
        return
    end
    if state.holo_stable_ticks < 2 then return end

    local ok_wu, wunits = pcall(sr.World.units, world)
    if not ok_wu or type(wunits) ~= 'table' then return end
    local U_alive = sr.Unit.alive
    local U_nsgi = sr.Unit.num_scene_graph_items
    local U_wpos = sr.Unit.world_position
    local U_rname = sr.Unit.resource_name
    local V3 = sr.Vector3
    local has_res_name = (type(U_rname) == 'function')
    local rads = {}
    local by_res = {}
    local lim = math.min(#wunits, 12000)
    for i = 1, lim do
        local u = wunits[i]
        if u ~= anchor_u then
            local ok_al, alive = pcall(U_alive, u)
            if ok_al and alive then
                local ok_n, ncnt = pcall(U_nsgi, u)
                if ok_n and type(ncnt) == 'number' and ncnt >= 1 then
                    local ok_p, p = pcall(U_wpos, u, 1)
                    if ok_p and p ~= nil then
                        local ok_v, x, y, z = pcall(v3_xyz_raw, V3, p)
                        if ok_v and type(x) == 'number' and type(y) == 'number' then
                            local dz = (type(z) == 'number' and z or 0) - az
                            if math.abs(dz) < 0.25
                                and not (math.abs(x) < 0.02 and math.abs(y - 15.50) < 0.02) then
                                local dx, dy = x - ax, y - ay
                                local d2 = dx * dx + dy * dy
                                if d2 >= 0.0025 and d2 <= 7.84 then
                                    local r = math.sqrt(d2)
                                    rads[#rads + 1] = r
                                    -- Exact hologram prop filter: real hologram rocks/buildings sit flat
                                    -- on the disc (|dz| <= 0.12), while bridge/Hellpod/player clutter sits
                                    -- at |dz| >= 0.23 or cnt == 1.
                                    if has_res_name and math.abs(dz) <= 0.12 then
                                        local ok_r, rn = pcall(U_rname, u)
                                        if ok_r and rn ~= nil then
                                            local rk = tostring(rn)
                                            local g = by_res[rk]
                                            if not g then
                                                g = { cnt = 0, max_r = r }
                                                by_res[rk] = g
                                            end
                                            g.cnt = g.cnt + 1
                                            if r > g.max_r then g.max_r = r end
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    local cnt = #rads
    if cnt >= 20 then
        table.sort(rads)
        -- Trim the farthest max(8, 4%) outlier units so fixed ship-bridge consoles/railings
        -- and Hellpod/player gear can never inflate the hologram radius.
        local trim = math.max(8, math.floor(cnt * 0.04))
        local idx = math.max(1, cnt - trim)
        local span_r = rads[idx]
        -- Exact zoom factor: prefer live anchor world_pose scale (6.6 -> 1.0x, 11.0 -> 5/3x),
        -- falling back to relative settled height when world_pose is unavailable.
        local zoomed = false
        local zoom = 1.0
        if pose_zoom ~= nil then
            zoom = pose_zoom
            zoomed = (pose_zoom > 1.15)
        else
            if state.holo_min_az ~= nil and az >= state.holo_min_az + 0.12 then
                zoomed = true
            elseif span_r > 1.45 then
                zoomed = true
            else
                if state.holo_min_az == nil or az < state.holo_min_az then
                    state.holo_min_az = az
                end
            end
            zoom = zoomed and SHIP_HOLO_LOADOUT_ZOOM or 1.0
        end
        local norm_r = span_r / zoom
        -- Compute exact continuous max_r from flat hologram prop groups (cnt >= 4, r_norm <= 1.45)
        local exact_max_r, exact_cnt = 0, 0
        for _, g in pairs(by_res) do
            if g.cnt >= 4 then
                local rn = g.max_r / zoom
                if rn >= 0.25 and rn <= 1.45 then
                    exact_cnt = exact_cnt + g.cnt
                    if rn > exact_max_r then exact_max_r = rn end
                end
            end
        end
        if exact_cnt < 15 then exact_max_r = nil end
        if is_debug_enabled() and SCAN_LOG_PATH then
            local sig = string.format('%.2f:%.3f:%.2f:%s', az, exact_max_r or norm_r, zoom, zoomed and 'Z' or 'U')
            if sig ~= state.last_holo_log_sig then
                state.last_holo_log_sig = sig
                local hpath = string.gsub(SCAN_LOG_PATH, 'last_scan%.log$', 'ship_holo.log')
                local ok_f, f = pcall(io.open, hpath, 'a')
                if ok_f and f then
                    f:write(string.format('%s | az=%.3f zoom=%.3f exact=%.3f(%d) r96=%.3f norm=%.3f cnt=%d tag=%s\n',
                        os.date('%H:%M:%S'), az, zoom, exact_max_r or 0, exact_cnt, span_r, norm_r, cnt, zoomed and 'Z' or 'U'))
                    f:close()
                end
            end
        end
        if norm_r >= 0.15 and norm_r <= 1.60 then
            -- Never let a zoomed Loadout reading overwrite a clean unzoomed Drop-Zone reading for the same mission.
            if (not zoomed) or state.holo_norm_r == nil or state.holo_zoomed then
                state.holo_norm_r = norm_r
                state.holo_exact_max_r = exact_max_r
                state.holo_cnt = cnt
                state.holo_zoomed = zoomed
            end
        end
    end
end

local function detect_map_size_from_world(sr, world)
    if state.manual_size then return end
    local function apply_half(half, edge)
        state.last_edge = math.floor((edge or 0) + 0.5)
        if type(half) == 'number' and half > 100 then
            state.world_half = half
            -- Match native 0x18ab68c (maxss scale, min_sc): on 127m Eradicate maps min_sc=1.764 > 1.50 (T2)!
            sync_min_scale()
            state.dirty = true
        end
    end

    -- Evaluate zoom-normalized ship hologram pre-detection (works on Drop-Zone AND Loadout/SOS):
    -- Prefer exact continuous max_r from flat hologram prop groups (|dz| <= 0.12, cnt >= 4),
    -- falling back to bucketed r96 classification if resource_name filtering had too few hits.
    local holo_half, holo_edge = nil, nil
    if type(state.holo_exact_max_r) == 'number' and state.holo_exact_max_r >= 0.25 then
        holo_half = holo_max_r_to_half(state.holo_exact_max_r)
        holo_edge = math.floor(state.holo_exact_max_r * 100 + 0.5)
    elseif type(state.holo_norm_r) == 'number' and state.holo_norm_r > 0.15 then
        holo_half = classify_holo_radius(state.holo_norm_r)
        holo_edge = math.floor(state.holo_norm_r * 100 + 0.5)
    end
    state.holo_est_half = holo_half

    -- Evaluate in-mission world detector (Horde/Blitz -> Mega-City -> Ruler -> 10m Annulus Density)
    local world_half_est, world_edge = nil, 0
    local m = mission_meta_hub()
    local mode = state.mission_mode or (m and type(m.mode) == 'string' and m.mode) or nil
    local diff = (m and tonumber(m.difficulty)) or nil
    if mode == 'Horde' then
        world_half_est, world_edge = MAP_150_HALF, 150
    elseif mode == 'Blitz' then
        world_half_est, world_edge = MAP_300_HALF, 300
    elseif diff == 1 then
        world_half_est, world_edge = MAP_225_HALF, 225
    elseif is_mega_city_world(sr, world) then
        world_half_est, world_edge = MAP_CITY_HALF, 350
    end

    if world_half_est == nil and type(sr.World.units_by_resource) == 'function' then
        local id64 = get_id64(sr, PLAYABLE_RULER_HASH)
        if id64 ~= nil then
            local ok_u, list = pcall(sr.World.units_by_resource, world, id64)
            if ok_u and type(list) == 'table' then
                local cnt, max_r2 = 0, 0
                for _, u in pairs(list) do
                    local ok_a, alive = pcall(sr.Unit.alive, u)
                    if ok_a and alive then
                        local x, y = unit_pos(sr, u, 'ruler')
                        if x ~= nil then
                            local r2 = x * x + y * y
                            if r2 >= 1.0 and r2 < 211600.0 then
                                cnt = cnt + 1
                                if r2 > max_r2 then max_r2 = r2 end
                            end
                        end
                    end
                end
                local max_r = math.sqrt(max_r2)
                state.ruler_cnt = cnt
                if cnt >= 5 then
                    -- Playable-area ruler props stop ~25-40m inside the map edge:
                    --   225m small  -> max_r < 215
                    --   301m Blitz  -> max_r 215..284 (live sample: W:282 on 304m map)
                    --   360m Colony -> max_r 285..349 (live samples: W:301 on 360-366m Colony maps)
                    --   400m Normal -> max_r >= 350   (live samples: W:399 on 400m maps)
                    local half
                    if max_r < 215 then half = MAP_225_HALF
                    elseif max_r < 255 then half = MAP_280_HALF
                    elseif max_r < 285 then half = MAP_300_HALF
                    elseif max_r < 350 then half = MAP_360_HALF
                    else half = MAP_WORLD_HALF end
                    world_half_est, world_edge = half, max_r
                end
            end
        end
    end

    if world_half_est == nil and type(sr.World.units) == 'function'
        and type(sr.Unit.num_scene_graph_items) == 'function' then
        local ok_wu, wunits = pcall(sr.World.units, world)
        if ok_wu and type(wunits) == 'table' and #wunits >= 200 then
            local step_m = 10
            local max_b = math.floor(460 / step_m) - 1
            local bins = {}
            for b = 0, max_b do bins[b] = 0 end
            local U_alive = sr.Unit.alive
            local U_nsgi = sr.Unit.num_scene_graph_items
            local U_wpos = sr.Unit.world_position
            local V3 = sr.Vector3
            local gp6_max2, gp6_cnt = 0, 0
            local lim = math.min(#wunits, 45000)
            for i = 1, lim do
                local u = wunits[i]
                local ok_a, alive = pcall(U_alive, u)
                if ok_a and alive then
                    local ok_n, cnt = pcall(U_nsgi, u)
                    if ok_n and type(cnt) == 'number' and cnt >= 1 then
                        local ok_p, p = pcall(U_wpos, u, 1)
                        if ok_p and p ~= nil then
                            local ok_v, x, y = pcall(v3_xyz_raw, V3, p)
                            if ok_v and type(x) == 'number' and type(y) == 'number' then
                                local r2 = x * x + y * y
                                if r2 >= 1.0 and r2 < 211600.0 then
                                    local r = math.sqrt(r2)
                                    local b = math.floor(r / step_m)
                                    if b >= 0 and b <= max_b then
                                        bins[b] = bins[b] + 1
                                    end
                                    if cnt >= 6 and r2 >= 225.0 and r2 < 168100.0 then
                                        gp6_cnt = gp6_cnt + 1
                                        if r2 > gp6_max2 then gp6_max2 = r2 end
                                    end
                                end
                            end
                        end
                    end
                end
            end
            state.gp6_max = math.sqrt(gp6_max2)
            state.gp6_cnt = gp6_cnt
            world_half_est, world_edge = classify_map_size_hist(bins, step_m)
        end
    end
    state.world_est_half = world_half_est

    -- Final selection:
    -- 1. Authoritative Horde (127m)
    -- 2. Exact continuous War Table hard-clip measurement (state.holo_exact_max_r -> <0.5% error across all sizes,
    --    including POI-expanded maps like 233m and 418m!). Because War Table props are strictly clipped INSIDE
    --    r <= 3.3 * d_2d70, exact_max_r is a strict lower bound: on very sparse tables (e.g. icy N1 with cnt=52),
    --    no prop reaches the outer rim, so clamp upward against known lower bounds (diff==1 -> >=225m, or sparse table < W).
    -- 3. Legacy bucketed fallbacks (Mega-City 350m, small-map r96, in-world ruler W)
    if mode == 'Horde' then
        apply_half(world_half_est, world_edge)
    elseif holo_half ~= nil and state.holo_exact_max_r ~= nil then
        local chosen_half, chosen_edge = holo_half, holo_edge
        if diff == 1 and chosen_half < MAP_225_HALF then
            chosen_half, chosen_edge = MAP_225_HALF, world_edge
        elseif (diff == 1 or world_half_est == MAP_225_HALF) and chosen_half > 216.0 and chosen_half < 235.52 then
            -- holo_exact_max_r is a strict lower bound: >216m cannot be 215.04m Commando N1, so snap to 235.52m Standard N1.
            chosen_half = 235.52
        elseif chosen_half > 392.0 and chosen_half < MAP_WORLD_HALF then
            -- Snap standard 400m maps whose outermost War Table prop stopped a few meters short of 399.36m.
            chosen_half = MAP_WORLD_HALF
        elseif world_half_est ~= nil and (state.holo_cnt or 0) < 60 and chosen_half < world_half_est - 20.0 then
            chosen_half, chosen_edge = world_half_est, world_edge
        end
        apply_half(chosen_half, chosen_edge)
    elseif world_half_est == MAP_CITY_HALF then
        apply_half(world_half_est, world_edge)
    elseif holo_half ~= nil and (state.holo_norm_r or 0) < 0.78 then
        apply_half(holo_half, holo_edge)
    elseif world_half_est ~= nil then
        apply_half(world_half_est, world_edge)
    elseif holo_half ~= nil then
        apply_half(holo_half, holo_edge)
    end
end

local function compute_minimap_geometry(sw, sh)
    sw = (type(sw) == 'number' and sw > 0) and sw or 1920.0
    sh = (type(sh) == 'number' and sh > 0) and sh or 1080.0
    -- Native HUD scales by min(W/1920, H/1080) while MDL3.gui reference units scale by H/1080.
    -- On narrow aspects (< 16:9, e.g. 16:10 2560x1600 / 1680x1050), native HUD shrinks by k = sw / (sh * 16/9).
    local ref_w = sh * (16.0 / 9.0)
    local k = (sw < ref_w) and (sw / ref_w) or 1.0
    local r = current_map_radius() * k
    if state.options and state.options.hud_map_center then
        -- Native 0x18a7f72: anchor (0.5, 0.5), offset (0, 0), diameter 648px (radius 324px @ 1080p)
        return sw * 0.5, sh * 0.5, r, k
    end
    -- Native 0x12f5e7b: hud_offset pulls ultrawide HUD sides inward toward centered 16:9 (1920px)
    local hud_off = clamp(((state.options and tonumber(state.options.hud_offset)) or 0) / 100.0, 0.0, 1.0)
    local extra_w = math.max(0.0, sw - ref_w)
    local inset_x = hud_off * extra_w * 0.5
    -- Native 0x1030f2d: hud_scale in [0.75, 1.25] (default 1.0) shifts bottom-right anchor slightly
    local hs = clamp(((state.options and tonumber(state.options.hud_scale)) or 100) / 100.0, 0.75, 1.25)
    local ds = hs - 1.0
    local cx = sw - inset_x - (MAP_OFFSET_RIGHT + ds * MAP_HUD_DX_PER_SCALE) * k
    local cy = sh - ((1080.0 - MAP_CY) + ds * MAP_HUD_DY_PER_SCALE) * k
    return cx, cy, r, k
end

local function parse_game_hud_settings(text)
    if type(text) ~= 'string' or text == '' then return nil end
    local found = {}
    local any = false
    for k, v in text:gmatch('([%w_]+)%s*=%s*([%-%d%.]+)') do
        local num = tonumber(v)
        if num ~= nil and num == num then
            if k == 'hud_curve' then
                found.hud_curve = math.floor(clamp(num, 0.0, 1.0) * 20.0 + 0.5) * 5
                any = true
            elseif k == 'hud_scale' then
                found.hud_scale = math.floor(clamp(num, 0.75, 1.25) * 100.0 + 0.5)
                any = true
            elseif k == 'hud_offset' then
                found.hud_offset = math.floor(clamp(num, 0.0, 1.0) * 20.0 + 0.5) * 5
                any = true
            elseif k == 'hud_map_position' then
                found.hud_map_center = (math.floor(num + 0.5) == 1)
                any = true
            end
        end
    end
    return any and found or nil
end

local function sync_game_hud_settings_once(sr)
    if state.game_hud_synced then return end
    if type(os) ~= 'table' or type(os.getenv) ~= 'function' then
        state.game_hud_synced = true
        return
    end
    local ok_e, appdata = pcall(os.getenv, 'APPDATA')
    if not ok_e or type(appdata) ~= 'string' or appdata == '' then
        state.game_hud_synced = true
        return
    end
    local peer = nil
    if type(sr) == 'table' and type(sr.Network) == 'table' and type(sr.Network.peer_id) == 'function' then
        local ok_p, p = pcall(sr.Network.peer_id)
        if ok_p and p ~= nil and tostring(p) ~= '' then peer = tostring(p) end
    end
    if not peer then return end
    state.game_hud_synced = true
    local base = appdata:gsub('\\', '/'):gsub('/+$', '')
    local path = base .. '/Arrowhead/Helldivers2/saves/' .. peer .. '_user_settings.config'
    local parsed = parse_game_hud_settings(read_raw_file(path))
    if not parsed then return end
    local menu = state.options_menu
    for k, val in pairs(parsed) do
        state.options[k] = val
        if state.disk_options then state.disk_options[k] = val end
        local spec = option_spec_by_key(k)
        if spec and menu and type(menu.set) == 'function' then
            local link = state.option_links and state.option_links[spec.id]
            if type(link) == 'table' then
                link.syncing = true
                pcall(menu.set, spec.id, val)
                link.syncing = false
                link.observed = val
                link.pending_sync = false
            end
        end
    end
    sync_min_scale()
    state.dirty = true
end

local function target_scale_for_tier(tier)
    local min_sc = current_map_radius() / state.world_half
    if tier == 1 then
        return min_sc
    end
    local sc = ZOOM_SCALES[tier] or ZOOM_SCALES[2]
    return math.max(min_sc, sc)
end

local function start_zoom_to(tier)
    state.zoom_tier = tier
    state.zoom_from = state.scale
    state.zoom_to = target_scale_for_tier(tier)
    state.zoom_t = 0.0
    state.dirty = true
end

-- Rounded-square cursor clamp (verified across T1/T2):
-- Cursor stays inside a disc of radius (map_r - 24)/scale centered on the clamped map center [-max_c, +max_c]^2.
local function clamp_cursor_world(nx, ny, sc, world_half)
    local wh = world_half or state.world_half
    local max_c = math.max(0, wh - current_map_radius() / sc)
    local ccx = clamp(nx, -max_c, max_c)
    local ccy = clamp(ny, -max_c, max_c)
    local r_disc = current_cursor_disc_radius() / sc
    local ox, oy = nx - ccx, ny - ccy
    local orad2 = ox * ox + oy * oy
    if orad2 > r_disc * r_disc and orad2 > 1e-6 then
        local inv = r_disc / math.sqrt(orad2)
        ox = ox * inv
        oy = oy * inv
    end
    return ccx + ox, ccy + oy
end

-- Native 0x18ab5c0 follow-player clamp:
-- While not panned, native stores map_center and cursor as offsets relative to the live player
-- position, clamping map_center into [-max_c, +max_c] and pulling cursor within r_disc of map_center.
-- Because the clamped offset persists when the player walks back inward (e.g. returning from the
-- traitor/out-of-bounds zone) until panning or zooming resets map_center = cursor (0x18ac888),
-- mirroring this state eliminates the border/traitor-zone return offset.
local function step_follow_player_clamp(px_world, py_world)
    if state.pan_active or px_world == nil or py_world == nil then return end
    local sc = state.scale
    if type(sc) ~= 'number' or sc <= 0 then return end
    local cx_r = state.center_rel_x or 0
    local cy_r = state.center_rel_y or 0
    local ux_r = state.cur_rel_x or 0
    local uy_r = state.cur_rel_y or 0
    if (state.zoom_t or 1.0) < 1.0 then
        cx_r, cy_r = ux_r, uy_r
    end
    local dx = ux_r - cx_r
    local dy = uy_r - cy_r
    local d2 = dx * dx + dy * dy
    local r_disc = current_cursor_disc_radius() / sc
    if d2 > r_disc * r_disc and d2 > 1e-6 then
        local inv = r_disc / math.sqrt(d2)
        ux_r = cx_r + dx * inv
        uy_r = cy_r + dy * inv
    end
    local max_c = math.max(0, state.world_half - current_map_radius() / sc)
    cx_r = clamp(px_world + cx_r, -max_c, max_c) - px_world
    cy_r = clamp(py_world + cy_r, -max_c, max_c) - py_world
    state.center_rel_x = cx_r
    state.center_rel_y = cy_r
    state.cur_rel_x = ux_r
    state.cur_rel_y = uy_r
end

-- Independent X/Y square viewport clamp:
-- max_c = max(0, world_half - map_r / scale)
local function compute_map_center(px_world, py_world)
    local sc = state.scale
    local view_half = current_map_radius() / sc
    local max_c = math.max(0, state.world_half - view_half)
    if max_c <= 0.001 then
        return 0, 0, sc
    end
    local tx, ty
    if state.pan_active then
        tx, ty = state.cursor_x, state.cursor_y
    else
        tx = (px_world or 0) + (state.center_rel_x or 0)
        ty = (py_world or 0) + (state.center_rel_y or 0)
    end
    return clamp(tx, -max_c, max_c), clamp(ty, -max_c, max_c), sc
end

local MOUSE_BIND_ALIASES = {
    MouseButtonLeft = { 'left' },
    MouseButtonRight = { 'right' },
    MouseButtonMiddle = { 'middle' },
    MouseButton4 = { 'extra_1', 'x1', 'mouse 4', 'button4' },
    MouseButton5 = { 'extra_2', 'x2', 'mouse 5', 'button5' },
}

local PAD_BIND_ALIASES = {
    XboxBack          = { 'back', 'view', 'select' },
    Back              = { 'back', 'view', 'select' },
    View              = { 'back', 'view', 'select' },
    Touchpad          = { 'touch', 'touchpad', 'back', 'select' },
    TouchPad          = { 'touch', 'touchpad', 'back', 'select' },
    Touch             = { 'touch', 'touchpad', 'back', 'select' },
    XboxStart         = { 'start', 'options' },
    Start             = { 'start', 'options' },
    Options           = { 'start', 'options' },
    XboxUp            = { 'd_up', 'up' },
    DUp               = { 'd_up', 'up' },
    XboxDown          = { 'd_down', 'down' },
    DDown             = { 'd_down', 'down' },
    XboxLeft          = { 'd_left', 'left' },
    DLeft             = { 'd_left', 'left' },
    XboxRight         = { 'd_right', 'right' },
    DRight            = { 'd_right', 'right' },
    XboxRightShoulder = { 'right_shoulder', 'r1' },
    R1                = { 'right_shoulder', 'r1' },
    XboxLeftShoulder  = { 'left_shoulder', 'l1' },
    L1                = { 'left_shoulder', 'l1' },
    XboxA             = { 'a', 'cross' },
    Cross             = { 'a', 'cross' },
    XboxB             = { 'b', 'circle' },
    Circle            = { 'b', 'circle' },
    XboxX             = { 'x', 'square' },
    Square            = { 'x', 'square' },
    XboxY             = { 'y', 'triangle' },
    Triangle          = { 'y', 'triangle' },
    XboxLeftThumb     = { 'left_thumb', 'l3' },
    L3                = { 'left_thumb', 'l3' },
    XboxRightThumb    = { 'right_thumb', 'r3' },
    R3                = { 'right_thumb', 'r3' },
}

local PAD_NAMES = { 'Pad1', 'Pad2', 'Pad3', 'Pad4' }

local function active_pad(sr)
    if type(sr) ~= 'table' then return nil end
    for i = 1, #PAD_NAMES do
        local P = sr[PAD_NAMES[i]]
        if type(P) == 'table' and type(P.button) == 'function' then
            if type(P.active) ~= 'function' then
                return P
            end
            local ok, act = pcall(P.active)
            if ok and act == true then return P end
        end
    end
    return nil
end

local function pad_resolve_btn(P, aliases)
    if type(P) ~= 'table' or type(P.button_index) ~= 'function' then return nil end
    for _, name in ipairs(aliases) do
        local ok, idx = pcall(P.button_index, name)
        if ok and idx ~= nil then return idx end
    end
    return nil
end

local function ensure_pad_indices(P)
    if type(P) ~= 'table' then return nil end
    if state.pad_ref == P and state.pad_idx ~= nil then return state.pad_idx end
    state.pad_ref = P
    state.pad_prev = {}
    state.pad_idx = {
        d_up     = pad_resolve_btn(P, { 'd_up', 'up' }),
        d_down   = pad_resolve_btn(P, { 'd_down', 'down' }),
        d_left   = pad_resolve_btn(P, { 'd_left', 'left' }),
        d_right  = pad_resolve_btn(P, { 'd_right', 'right' }),
        zoom_in  = pad_resolve_btn(P, { 'right_shoulder', 'r1' }),
        zoom_out = pad_resolve_btn(P, { 'left_shoulder', 'l1' }),
        start    = pad_resolve_btn(P, { 'start', 'options', 'menu' }),
        cancel   = pad_resolve_btn(P, { 'b', 'circle' }),
    }
    return state.pad_idx
end

local function pad_btn_down(P, idx)
    if P == nil or idx == nil or type(P.button) ~= 'function' then return false end
    local ok, v = pcall(P.button, idx)
    return ok and type(v) == 'number' and v > 0.5
end

local function pad_btn_pressed(P, idx, key)
    if P == nil or idx == nil then return false end
    local down = pad_btn_down(P, idx)
    local prev = state.pad_prev and state.pad_prev[key] == true
    if state.pad_prev then state.pad_prev[key] = down end
    if type(P.pressed) == 'function' then
        local ok, pv = pcall(P.pressed, idx)
        if ok and pv == true then return true end
    end
    return down and not prev
end

local function steam_id64_to_account(id64)
    if type(id64) ~= 'string' or #id64 < 10 or #id64 > 20 then return nil end
    local hi = tonumber(id64:sub(1, -10))
    local lo = tonumber(id64:sub(-9))
    if not hi or not lo then return nil end
    local acc = (hi - 76561197) * 1e9 + (lo - 960265728)
    if acc > 0 and acc < 4294967296 then
        return string.format('%.0f', acc)
    end
    return nil
end

local function parse_map_keybinds(text)
    local out = {}
    if type(text) == 'string' and text ~= '' then
        local clean = text:gsub('//[^\r\n]*', '')
        for _, body in clean:gmatch('([%w_]+)%s*=%s*(%b{})') do
            for name, arr in body:sub(2, -2):gmatch('([%w_]+)%s*=%s*(%b[])') do
                if name == 'Map' then
                    for entry in arr:sub(2, -2):gmatch('%b{}') do
                        local f = {}
                        for k, v in entry:gmatch('([%w_]+)%s*=%s*"([^"]*)"') do f[k] = v end
                        for k, v in entry:gmatch('([%w_]+)%s*=%s*([^%s"{}%[%]]+)') do
                            if f[k] == nil then f[k] = v end
                        end
                        if (f.device_type == 'Keyboard' or f.device_type == 'Mouse'
                            or f.device_type == 'PadXBOX' or f.device_type == 'PadDS')
                            and type(f.input) == 'string' and f.input ~= '' then
                            local dev = 'key'
                            if f.device_type == 'Mouse' then dev = 'mouse'
                            elseif f.device_type == 'PadXBOX' or f.device_type == 'PadDS' then dev = 'pad' end
                            out[#out + 1] = {
                                dev = dev,
                                input = f.input,
                                trigger = f.trigger or 'Press',
                            }
                        end
                    end
                end
            end
        end
    end
    if #out == 0 then
        out[1] = { dev = 'key', input = 'tab', trigger = 'Press' }
    end
    return out
end

local function find_input_settings_text(sr)
    local function get_env(name)
        if type(os) ~= 'table' or type(os.getenv) ~= 'function' then return nil end
        local ok, v = pcall(os.getenv, name)
        if ok and type(v) == 'string' and v ~= '' then return v end
        return nil
    end
    local cands = {}
    local appdata = get_env('APPDATA')
    if appdata then
        local base = appdata:gsub('\\', '/'):gsub('/+$', '')
        if type(sr) == 'table' and type(sr.Network) == 'table' and type(sr.Network.peer_id) == 'function' then
            local ok_p, peer = pcall(sr.Network.peer_id)
            if ok_p and peer ~= nil and tostring(peer) ~= '' then
                cands[#cands + 1] = base .. '/Arrowhead/Helldivers2/saves/' .. tostring(peer) .. '_input_settings.config'
            end
        end
        cands[#cands + 1] = base .. '/Arrowhead/Helldivers2/input_settings.config'
    end
    local seen = {}
    local roots = {
        { get_env('SteamPath'), '' },
        { get_env('ProgramFiles(x86)'), '/Steam' },
        { get_env('ProgramFiles'), '/Steam' },
        { 'D:/Steam', '' },
        { 'E:/Steam', '' },
    }
    for _, r in ipairs(roots) do
        if type(r[1]) == 'string' and r[1] ~= '' then
            local root = r[1]:gsub('\\', '/'):gsub('/+$', '') .. r[2]
            local key = root:lower()
            if not seen[key] then
                seen[key] = true
                local vdf = read_raw_file(root .. '/config/loginusers.vdf')
                if vdf then
                    local recent, others = {}, {}
                    for id64, body in vdf:gmatch('"(7656%d+)"%s*(%b{})') do
                        local acc = steam_id64_to_account(id64)
                        if acc then
                            if body:match('"MostRecent"%s*"1"') then
                                recent[#recent + 1] = acc
                            else
                                others[#others + 1] = acc
                            end
                        end
                    end
                    for _, acc in ipairs(others) do recent[#recent + 1] = acc end
                    for i = 1, math.min(#recent, 8) do
                        cands[#cands + 1] = root .. '/userdata/' .. recent[i] .. '/553850/remote/input_settings.config'
                    end
                end
            end
        end
    end
    for _, path in ipairs(cands) do
        local text = read_raw_file(path)
        if text then return text end
    end
    return nil
end

local function resolve_map_binds(sr)
    local raw_binds = parse_map_keybinds(find_input_settings_text(sr))
    local resolved = {}
    local K = sr and sr.Keyboard
    local M = sr and sr.Mouse
    local P = active_pad(sr) or (type(sr) == 'table' and sr.Pad1) or nil
    local has_pad_bind = false
    for _, b in ipairs(raw_binds) do
        if b.dev == 'key' and type(K) == 'table' and type(K.button_index) == 'function' then
            local ok, idx = pcall(K.button_index, b.input)
            if (not ok or not idx) and type(b.input) == 'string' then
                ok, idx = pcall(K.button_index, b.input:lower())
            end
            if ok and idx then
                resolved[#resolved + 1] = {
                    dev = 'key', idx = idx, trigger = b.trigger or 'Press',
                    label = string.upper(b.input), was_down = false,
                }
            end
        elseif b.dev == 'mouse' and type(M) == 'table' and type(M.button_index) == 'function' then
            local aliases = MOUSE_BIND_ALIASES[b.input] or { b.input:lower() }
            for _, alias in ipairs(aliases) do
                local ok, idx = pcall(M.button_index, alias)
                if ok and idx then
                    resolved[#resolved + 1] = {
                        dev = 'mouse', idx = idx, trigger = b.trigger or 'Press',
                        label = string.upper(b.input), was_down = false,
                    }
                    break
                end
            end
        elseif b.dev == 'pad' then
            local aliases = PAD_BIND_ALIASES[b.input] or { b.input:lower() }
            local idx = pad_resolve_btn(P, aliases)
            if idx ~= nil then
                resolved[#resolved + 1] = {
                    dev = 'pad', idx = idx, aliases = aliases, trigger = b.trigger or 'Tap',
                    label = string.upper(b.input), was_down = false,
                }
                has_pad_bind = true
            end
        end
    end
    if #resolved == 0 and state.key_tab then
        resolved[1] = { dev = 'key', idx = state.key_tab, trigger = 'Press', label = 'TAB', was_down = false }
    end
    if not has_pad_bind then
        local def_aliases = { 'back', 'touch', 'touchpad', 'view', 'select' }
        local def_idx = pad_resolve_btn(P, def_aliases)
        resolved[#resolved + 1] = {
            dev = 'pad', idx = def_idx, aliases = def_aliases, trigger = 'Tap',
            label = 'BACK', was_down = false,
        }
    end
    state.map_binds = resolved
end

local function poll_vehicle_map_binds(sr, pad)
    local binds = state.map_binds
    if type(binds) ~= 'table' or #binds == 0 then return end
    local K = sr and sr.Keyboard
    local M = sr and sr.Mouse
    local P = (pad ~= nil) and pad or active_pad(sr)
    local hold_changed = false
    local hold_val = false
    local edge_pressed = false
    for i = 1, #binds do
        local b = binds[i]
        local down = false
        local pressed = false
        if b.dev == 'key' and type(K) == 'table' then
            if type(K.button) == 'function' then
                local ok_d, dv = pcall(K.button, b.idx)
                if ok_d and type(dv) == 'number' and dv > 0.5 then down = true end
            end
            if type(K.pressed) == 'function' then
                local ok_p, pv = pcall(K.pressed, b.idx)
                if ok_p and pv then pressed = true end
            elseif down and not b.was_down then
                pressed = true
            end
        elseif b.dev == 'mouse' and type(M) == 'table' and type(M.button) == 'function' then
            local ok_d, dv = pcall(M.button, b.idx)
            if ok_d and type(dv) == 'number' and dv > 0.5 then down = true end
            if down and not b.was_down then pressed = true end
        elseif b.dev == 'pad' and P ~= nil then
            local idx = b.idx
            if idx == nil and b.aliases then
                idx = pad_resolve_btn(P, b.aliases)
                b.idx = idx
            end
            if idx ~= nil then
                down = pad_btn_down(P, idx)
                if type(P.pressed) == 'function' then
                    local ok_p, pv = pcall(P.pressed, idx)
                    if ok_p and pv == true then pressed = true end
                end
                if (not pressed) and down and not b.was_down then pressed = true end
            end
        end
        local was_down = (b.was_down == true)
        b.was_down = down
        if b.trigger == 'Hold' then
            if down ~= was_down then
                hold_changed = true
                hold_val = down
            end
        elseif pressed then
            edge_pressed = true
        end
    end
    if hold_changed then
        state.veh_map_open = hold_val
    elseif edge_pressed then
        state.veh_map_open = not state.veh_map_open
    end
end

local function init_inputs(sr)
    if state.mouse_inited then return end
    state.mouse_inited = true
    local M = sr and sr.Mouse
    if type(M) == 'table' then
        if type(M.axis_index) == 'function' then
            local ok_w, wi = pcall(M.axis_index, 'wheel')
            local ok_m, mi = pcall(M.axis_index, 'mouse')
            local ok_c, ci = pcall(M.axis_index, 'cursor')
            state.m_wheel_idx = (ok_w and wi) or nil
            state.m_delta_idx = (ok_m and mi) or nil
            state.m_cursor_idx = (ok_c and ci) or nil
        end
        if type(M.button_index) == 'function' then
            local ok_r, ri = pcall(M.button_index, 'right')
            state.m_rmb_idx = (ok_r and ri) or nil
        end
    end
    local K = sr and sr.Keyboard
    if type(K) == 'table' and type(K.button_index) == 'function' then
        local ok1, k1 = pcall(K.button_index, '[')
        local ok2, k2 = pcall(K.button_index, ']')
        local ok3, k3 = pcall(K.button_index, '0')
        local ok4, k4 = pcall(K.button_index, 'f9')
        local ok5, k5 = pcall(K.button_index, 'esc')
        if not ok5 or not k5 then
            ok5, k5 = pcall(K.button_index, 'escape')
        end
        local ok6, k6 = pcall(K.button_index, 'tab')
        state.key_lbracket = (ok1 and k1) or false
        state.key_rbracket = (ok2 and k2) or false
        state.key_zero = (ok3 and k3) or false
        state.key_f9 = (ok4 and k4) or false
        state.key_esc = (ok5 and k5) or false
        state.key_tab = (ok6 and k6) or false
    end
    pcall(resolve_map_binds, sr)
end

local function update_esc_menu_state(sr, wrist_open, pad)
    local K = sr and sr.Keyboard
    local menu_toggle = false
    if state.key_esc and type(K) == 'table' and type(K.pressed) == 'function' then
        local ok, p = pcall(K.pressed, state.key_esc)
        if ok and p then menu_toggle = true end
    end
    local P = (pad ~= nil) and pad or active_pad(sr)
    local pidx = P and ensure_pad_indices(P) or nil
    local pad_start = (P and pidx) and pad_btn_pressed(P, pidx.start, 'start') or false
    local pad_cancel = (P and pidx) and pad_btn_pressed(P, pidx.cancel, 'cancel') or false
    if pad_start then menu_toggle = true end

    if menu_toggle then
        if state.esc_open then
            state.esc_open = false
        elseif wrist_open then
            state.esc_open = true
        end
        state.prev_cur_x, state.prev_cur_y = nil, nil
    elseif state.esc_open and pad_cancel then
        -- Gamepad B / Circle acts as Back/Close in HD2 pause menu
        state.esc_open = false
        state.prev_cur_x, state.prev_cur_y = nil, nil
    end
    -- Auto-recover if player closed ESC menu via RMB / mouse click instead of pressing ESC:
    -- 1) RMB pressed while in ESC menu (RMB acts as Back/Close in HD2 ESC menu)
    if state.esc_open and state.m_rmb_idx ~= nil then
        local M = sr and sr.Mouse
        if type(M) == 'table' and type(M.pressed) == 'function' then
            local ok_r, rp = pcall(M.pressed, state.m_rmb_idx)
            if ok_r and rp then
                state.esc_open = false
                state.prev_cur_x, state.prev_cur_y = nil, nil
            end
        end
    end
    -- 2) Wristpad lowered (transitioned true -> false) while back in gameplay
    if state.esc_open and state.prev_wrist_open and (not wrist_open) then
        state.esc_open = false
        state.prev_cur_x, state.prev_cur_y = nil, nil
    end
    state.prev_wrist_open = wrist_open and true or false
    -- 3) Mouse moved (raw delta > 2) while OS cursor stayed frozen (locked in-game, not in menu)
    if state.esc_open and state.m_cursor_idx ~= nil and state.m_delta_idx ~= nil then
        local M = sr and sr.Mouse
        if type(M) == 'table' and type(M.axis) == 'function' then
            local ok_c, cv = pcall(M.axis, state.m_cursor_idx)
            local ok_m, mv = pcall(M.axis, state.m_delta_idx)
            if ok_c and cv ~= nil and ok_m and mv ~= nil then
                local cx, cy = v3_xyz(sr, cv)
                local dx, dy = v3_xyz(sr, mv)
                if cx ~= nil and dx ~= nil then
                    if state.prev_cur_x ~= nil
                        and (math.abs(dx) > 2.0 or math.abs(dy) > 2.0)
                        and math.abs(cx - state.prev_cur_x) < 0.01
                        and math.abs(cy - state.prev_cur_y) < 0.01 then
                        state.esc_open = false
                    end
                    state.prev_cur_x, state.prev_cur_y = cx, cy
                end
            end
        end
    end
end

local function dump_nearby_units(sr, world, px, py)
    if not NEARBY_LOG_PATH or px == nil or py == nil then return end
    if type(sr.World.units) ~= 'function' or type(sr.Unit.num_scene_graph_items) ~= 'function' then return end
    local ok_wu, wunits = pcall(sr.World.units, world)
    if not ok_wu or type(wunits) ~= 'table' then return end
    local near = {}
    local lim = math.min(#wunits, 45000)
    for i = 1, lim do
        local u = wunits[i]
        local ok_a, alive = pcall(sr.Unit.alive, u)
        if ok_a and alive then
            local ok_sg, sg = pcall(sr.Unit.num_scene_graph_items, u)
            if ok_sg and type(sg) == 'number' and sg >= 1 then
                local ok_p, p = pcall(sr.Unit.world_position, u, 1)
                if ok_p and p ~= nil then
                    local x, y = v3_xyz(sr, p)
                    if x ~= nil then
                        local dx, dy = x - px, y - py
                        local d2 = dx * dx + dy * dy
                        if d2 > 0.25 and d2 <= 625.0 then -- 0.5m .. 25m
                            local nm = ''
                            if type(sr.Unit.debug_name) == 'function' then
                                local ok_dn, dn = pcall(sr.Unit.debug_name, u)
                                if ok_dn and dn ~= nil then nm = tostring(dn) end
                            end
                            local uid = 0
                            if type(sr.Unit.id) == 'function' then
                                local ok_id, idv = pcall(sr.Unit.id, u)
                                if ok_id and type(idv) == 'number' then uid = idv end
                            end
                            local nmesh = 0
                            if type(sr.Unit.num_meshes) == 'function' then
                                local ok_nm, nmv = pcall(sr.Unit.num_meshes, u)
                                if ok_nm and type(nmv) == 'number' then nmesh = nmv end
                            end
                            near[#near + 1] = {
                                d = math.sqrt(d2), x = x, y = y,
                                uid = uid, nmesh = nmesh,
                                s = tostring(u), dn = nm,
                            }
                        end
                    end
                end
            end
        end
    end
    table.sort(near, function(a, b) return a.d < b.d end)
    local f = io.open(NEARBY_LOG_PATH, 'a')
    if not f then return end
    f:write(string.format('=== F9 Nearby Dump | ts=%s | pl=(%.1f,%.1f) | total=%d ===\n',
        os.date('%Y-%m-%d %H:%M:%S'), px, py, #near))
    -- Also dump local player's animation state layers & camera fallback match
    pcall(function()
        local cam_pl = find_local_player_by_camera(sr, world)
        if cam_pl then
            local err_m = (px and py) and math.sqrt((cam_pl.x - px)^2 + (cam_pl.y - py)^2) or -1
            f:write(string.format('  [CAM_FALLBACK] cam=(%.1f,%.1f,%.1f) dist=%.2fm -> matched uid=%s pos=(%.1f,%.1f) vs HD2Data err=%.2fm\n',
                cam_pl.cam_x or 0, cam_pl.cam_y or 0, cam_pl.cam_z or 0, cam_pl.cam_dist or 0,
                tostring(cam_pl.unit), cam_pl.x, cam_pl.y, err_m))
        else
            f:write('  [CAM_FALLBACK] no match\n')
        end
        local pid64 = get_id64(sr, PLAYER_HASH)
        if pid64 ~= nil then
            local ok_ul, plist = pcall(sr.World.units_by_resource, world, pid64)
            if ok_ul and type(plist) == 'table' then
                local pl_now = player_info(sr, world)
                for _, pu in pairs(plist) do
                    local ok_al, alive = pcall(sr.Unit.alive, pu)
                    if ok_al and alive then
                        local ux, uy = unit_pos(sr, pu, 'player')
                        local d = (ux and uy) and math.sqrt((ux - px)^2 + (uy - py)^2) or 999
                        if d < 15.0 then
                            local res = {pcall(sr.Unit.animation_get_state, pu)}
                            local parts = {}
                            if res[1] then
                                for k = 2, #res do
                                    parts[#parts + 1] = string.format('L%d=%s', k - 2, tostring(res[k]))
                                end
                            end
                            f:write(string.format('  [PLAYER_ANIM d=%.1fm uid=%s] %s\n',
                                d, tostring(pl_now and pl_now.unit), table.concat(parts, ' ')))
                        end
                    end
                end
            end
        end
    end)
    local seen = {}
    local shown = 0
    for i = 1, #near do
        local it = near[i]
        if not seen[it.s] then
            seen[it.s] = true
            shown = shown + 1
            f:write(string.format('  %5.1fm | uid=%-9d meshes=%-2d | (%.1f,%.1f) | str=%s | dn=%s\n',
                it.d, it.uid, it.nmesh, it.x, it.y, it.s, it.dn))
            if shown >= 80 then break end
        end
    end
    f:flush()
    f:close()
end

-- Kept for offline unit test verification of steady-state pan gain formula.
local function effective_pan_gain(sc)
    -- Steady-state exact engine gain at pan_speed = 500: (500 / 100) * mouse_sens * map_sens / sc
    local ms = ((state.options and tonumber(state.options.mouse_sens)) or 50) / 100.0
    local mps = ((state.options and tonumber(state.options.map_sens)) or 100) / 100.0
    return (PAN_RAMP_MAX / MOUSE_VEL_DIVISOR) * ms * mps / sc
end

local function update_mouse_ema(dx, dy, dt)
    -- Exact native PC mouse pipeline (0x12fab5a..0x12fad88):
    -- 1) vx = (dx * mouse_sens) / (dt * 100.0)
    -- 2) If Mouse Smoothing ON (N=3): EMA with alpha = 1/3; if OFF (N=0): pass-through.
    -- 3) Flush sub-float32 values (< 1e-38) to 0 to match native ucomiss xmm, 0.0f.
    local ms = ((state.options and tonumber(state.options.mouse_sens)) or 50) / 100.0
    local denom = (type(dt) == 'number' and dt > 1e-6) and (dt * MOUSE_VEL_DIVISOR) or 1.0
    local vx = (dx * ms) / denom
    local vy = (dy * ms) / denom
    if state.options and state.options.mouse_smooth then
        local alpha = 1.0 / MOUSE_SMOOTH_FRAMES
        local keep = 1.0 - alpha
        local ex = alpha * vx + keep * (state.mouse_ema_x or 0)
        local ey = alpha * vy + keep * (state.mouse_ema_y or 0)
        if math.abs(ex) < 1e-38 then ex = 0 end
        if math.abs(ey) < 1e-38 then ey = 0 end
        state.mouse_ema_x = ex
        state.mouse_ema_y = ey
        return ex, ey
    end
    state.mouse_ema_x = 0
    state.mouse_ema_y = 0
    return vx, vy
end

local function step_global_mouse_ema(sr, step)
    -- Native 0x12f9ea0 updates the mouse velocity EMA every frame globally (even when minimap is closed).
    init_inputs(sr)
    local raw_dx, raw_dy = 0, 0
    local M = sr and sr.Mouse
    if type(M) == 'table' and state.m_delta_idx ~= nil and type(M.axis) == 'function' then
        local ok, v = pcall(M.axis, state.m_delta_idx)
        if ok and v ~= nil then
            local dx, dy = v3_xyz(sr, v)
            if dx ~= nil and dy ~= nil then
                raw_dx, raw_dy = dx, dy
            end
        end
    end
    return update_mouse_ema(raw_dx, raw_dy, step)
end

local function poll_map_inputs(sr, px_world, py_world, step, sm_vx, sm_vy, pad)
    step = step or 0.016
    init_inputs(sr)
    local changed = false
    local M = sr and sr.Mouse
    local P = (pad ~= nil) and pad or active_pad(sr)
    local pidx = P and ensure_pad_indices(P) or nil

    -- 1. Zoom (Mouse wheel OR Gamepad RB/R1 zoom in, LB/L1 zoom out)
    -- Vanilla ignores zoom input while a zoom transition animation is in progress.
    local zoom_dir = 0
    if state.zoom_t >= 1.0 then
        if type(M) == 'table' and state.m_wheel_idx ~= nil and type(M.axis) == 'function' then
            local ok, v = pcall(M.axis, state.m_wheel_idx)
            if ok and v ~= nil then
                local _, wy = v3_xyz(sr, v)
                if wy ~= nil and wy > 0.5 then zoom_dir = 1
                elseif wy ~= nil and wy < -0.5 then zoom_dir = -1 end
            end
        end
        if P and pidx then
            -- Native Map.ZoomIn/ZoomOut uses Hold trigger: holding RB/LB steps continuously
            -- through tiers as each 0.35s zoom animation completes (zoom_t >= 1.0).
            local p_in = pad_btn_down(P, pidx.zoom_in)
            local p_out = pad_btn_down(P, pidx.zoom_out)
            if zoom_dir == 0 then
                if p_in and not p_out then zoom_dir = 1
                elseif p_out and not p_in then zoom_dir = -1 end
            end
        end
        if zoom_dir ~= 0 then
            local next_tier = clamp(state.zoom_tier + zoom_dir, 1, #ZOOM_SCALES)
            if next_tier ~= state.zoom_tier then
                start_zoom_to(next_tier)
                changed = true
            end
        end
    end

    -- 2. Fallback EMA step if caller didn't pre-compute it (e.g. unit tests)
    if type(M) == 'table' and (sm_vx == nil or sm_vy == nil) then
        sm_vx, sm_vy = step_global_mouse_ema(sr, step)
    end
    sm_vx, sm_vy = sm_vx or 0, sm_vy or 0

    -- 3. Cursor panning: Mouse RMB OR Gamepad D-Pad (shared native 0x18ac5a0 3000/500 integrator)
    local rmb = false
    if type(M) == 'table' and state.m_rmb_idx ~= nil and type(M.button) == 'function' then
        local ok, val = pcall(M.button, state.m_rmb_idx)
        if ok and type(val) == 'number' and val > 0.5 then rmb = true end
    end
    local rmb_held = (rmb and state.rmb_was_down == true)

    local pad_x, pad_y = 0, 0
    if P and pidx then
        if pad_btn_down(P, pidx.d_right) then pad_x = pad_x + 1 end
        if pad_btn_down(P, pidx.d_left)  then pad_x = pad_x - 1 end
        if pad_btn_down(P, pidx.d_down)  then pad_y = pad_y + 1 end
        if pad_btn_down(P, pidx.d_up)    then pad_y = pad_y - 1 end
    end
    local pad_panning = (pad_x ~= 0 or pad_y ~= 0)

    if (rmb_held or pad_panning) and not state.pan_active then
        state.cursor_x = (px_world or 0) + (state.cur_rel_x or 0)
        state.cursor_y = (py_world or 0) + (state.cur_rel_y or 0)
        state.cursor_target_x = state.cursor_x
        state.cursor_target_y = state.cursor_y
        state.pan_active = true
        changed = true
    end

    local mps = ((state.options and tonumber(state.options.map_sens)) or 100) / 100.0
    local in_x, in_y = 0, 0
    if rmb_held then
        in_x = sm_vx * mps
        in_y = sm_vy * mps
    elseif pad_panning then
        -- Native 0x18abf73 -> 0x18ac5a0: D-Pad digital +/-1 feeds directly into pan_speed (max 500 px/s, no 1/sqrt(2))
        in_x = pad_x
        in_y = pad_y
    end
    local has_input = (math.abs(in_x) > 1e-38 or math.abs(in_y) > 1e-38)
    if (not has_input) and state.zoom_t >= 1.0 then
        state.pan_speed = 0
    else
        state.pan_speed = math.min(PAN_RAMP_MAX, (state.pan_speed or 0) + PAN_RAMP_ACCEL * step)
        if has_input then
            local sc = state.scale
            local nx = state.cursor_target_x + (state.pan_speed * in_x * step) / sc
            local ny = state.cursor_target_y - (state.pan_speed * in_y * step) / sc
            nx, ny = clamp_cursor_world(nx, ny, sc, state.world_half)
            state.cursor_target_x = nx
            state.cursor_target_y = ny
            changed = true
        end
    end
    state.rmb_was_down = rmb

    -- 3. Fine-tune map radius ([ = -5m, ] = +5m, 0 = reset to auto-detected)
    local K = sr and sr.Keyboard
    if type(K) == 'table' and type(K.pressed) == 'function' then
        if state.key_lbracket then
            local ok, p = pcall(K.pressed, state.key_lbracket)
            if ok and p then
                state.manual_size = true
                state.world_half = clamp(state.world_half - 5.0, 120.0, 450.0)
                local target_sc = target_scale_for_tier(state.zoom_tier)
                if state.zoom_tier == 1 or state.scale ~= target_sc then
                    state.scale = target_sc
                    state.zoom_to = target_sc
                    state.zoom_t = 1.0
                end
                changed = true
            end
        end
        if state.key_rbracket then
            local ok, p = pcall(K.pressed, state.key_rbracket)
            if ok and p then
                state.manual_size = true
                state.world_half = clamp(state.world_half + 5.0, 120.0, 450.0)
                local target_sc = target_scale_for_tier(state.zoom_tier)
                if state.zoom_tier == 1 or state.scale ~= target_sc then
                    state.scale = target_sc
                    state.zoom_to = target_sc
                    state.zoom_t = 1.0
                end
                changed = true
            end
        end
        if state.key_zero then
            local ok, p = pcall(K.pressed, state.key_zero)
            if ok and p then
                state.manual_size = false
                state.size_detected = false
                state.mission_time = 2.0
                state.zoom_tier = 1
                state.scale = target_scale_for_tier(1)
                state.zoom_to = state.scale
                state.zoom_t = 1.0
                state.pan_active = false
                state.cursor_x, state.cursor_y = 0, 0
                state.cursor_target_x, state.cursor_target_y = 0, 0
                changed = true
            end
        end
    end

    if changed then state.dirty = true end
end

local AMMO_OFFSETS = {-3.6, 0.0, 3.6}
local RING_MEDAL_OUT = {segments = 16, ring = 3.8}
local RING_MEDAL_IN = {segments = 16, ring = 2.0}
local RING_DESTROY_OUT = {segments = 20, ring = 3.6}
local RING_DESTROY_IN = {segments = 20, ring = 1.9}
local CIRC_GRENADE = {segments = 14}
local DEBUG_CURSOR_COL = {0, 229, 255, 255}
local DEBUG_TEXT_OPTS = {size = 13, color = {180, 235, 255, 220}}
local DEBUG_PERF_TEXT_OPTS = {size = 12, color = {255, 230, 140, 220}}

local function draw_polygon(c, cx, cy, r, sides, angle_offset, width, color)
    local step_a = (math.pi * 2) / sides
    local x0 = cx + math.cos(angle_offset) * r
    local y0 = cy + math.sin(angle_offset) * r
    local px, py = x0, y0
    for i = 1, sides - 1 do
        local a = angle_offset + i * step_a
        local nx = cx + math.cos(a) * r
        local ny = cy + math.sin(a) * r
        c:line(px, py, nx, ny, width, color)
        px, py = nx, ny
    end
    c:line(px, py, x0, y0, width, color)
end

local function draw_star(c, cx, cy, r_out, r_in, points, angle_offset, width, color)
    local total = points * 2
    local step_a = (math.pi * 2) / total
    local x0 = cx + math.cos(angle_offset) * r_out
    local y0 = cy + math.sin(angle_offset) * r_out
    local px, py = x0, y0
    for i = 1, total - 1 do
        local a = angle_offset + i * step_a
        local r = (i % 2 == 0) and r_out or r_in
        local nx = cx + math.cos(a) * r
        local ny = cy + math.sin(a) * r
        c:line(px, py, nx, ny, width, color)
        px, py = nx, ny
    end
    c:line(px, py, x0, y0, width, color)
end

local function draw_marker(c, px, py, kind)
    local col = COLORS[kind] or COLORS.objective
    local out = COLORS.outline
    if kind == 'outpost' then
        local per = (not state.options) or (state.options.per_spawner ~= false)
        if per then
            draw_polygon(c, px, py, 5.5, 6, 0, 2.6, out)
            draw_polygon(c, px, py, 5.5, 6, 0, 1.6, col)
        else
            draw_polygon(c, px, py, 10, 6, 0, 4, out)
            draw_polygon(c, px, py, 10, 6, 0, 2.2, col)
        end
    elseif kind == 'stalker' then
        draw_star(c, px, py, 10.5, 2.8, 8, 0, 3.0, out)
        draw_star(c, px, py, 10.5, 2.8, 8, 0, 1.5, col)
    elseif kind == 'objective' then
        c:frame(px - 10, py - 10, 20, 20, 3.5, out)
        c:frame(px - 9, py - 9, 18, 18, 2.0, col)
    elseif kind == 'credit' then
        draw_polygon(c, px, py, 10, 3, -math.pi / 2, 4.4, out)
        draw_polygon(c, px, py, 10, 3, -math.pi / 2, 2.5, col)
    elseif kind == 'medal' then
        c:circle(px, py, 8, out, RING_MEDAL_OUT)
        c:circle(px, py, 8, col, RING_MEDAL_IN)
    elseif kind == 'blackbox' then
        draw_polygon(c, px, py, 10, 4, 0, 4, out)
        draw_polygon(c, px, py, 10, 4, 0, 2.2, col)
    elseif kind == 'destroy' then
        -- Red scope crosshair: circle + 4 outer reticle ticks (open center for map clarity)
        c:circle(px, py, 8.2, out, RING_DESTROY_OUT)
        c:line(px - 11.5, py, px - 4.2, py, 3.4, out)
        c:line(px + 4.2, py, px + 11.5, py, 3.4, out)
        c:line(px, py - 11.5, px, py - 4.2, 3.4, out)
        c:line(px, py + 4.2, px, py + 11.5, 3.4, out)
        c:circle(px, py, 8.2, col, RING_DESTROY_IN)
        c:line(px - 11.0, py, px - 4.5, py, 1.8, col)
        c:line(px + 4.5, py, px + 11.0, py, 1.8, col)
        c:line(px, py - 11.0, px, py - 4.5, 1.8, col)
        c:line(px, py + 4.5, px, py + 11.0, 1.8, col)
    elseif kind == 'ammo' then
        -- Three parallel vertical bullets (|||) matching the native ammo crate emblem
        for i = 1, #AMMO_OFFSETS do
            local ox = AMMO_OFFSETS[i]
            c:line(px + ox, py - 4.8, px + ox, py + 4.8, 3.4, out)
        end
        for i = 1, #AMMO_OFFSETS do
            local ox = AMMO_OFFSETS[i]
            c:line(px + ox, py - 3.8, px + ox, py + 3.8, 1.8, col)
        end
    elseif kind == 'stim' then
        -- Medical green cross (+)
        c:line(px - 5.5, py, px + 5.5, py, 3.6, out)
        c:line(px, py - 5.5, px, py + 5.5, 3.6, out)
        c:line(px - 4.5, py, px + 4.5, py, 2.0, col)
        c:line(px, py - 4.5, px, py + 4.5, 2.0, col)
    elseif kind == 'grenade' then
        -- Compact grenade silhouette: round body + short fuse neck & T-cap
        c:circle(px, py + 1.2, 4.4, out, CIRC_GRENADE)
        c:line(px, py - 2.2, px, py - 4.0, 3.6, out)
        c:line(px - 2.6, py - 3.9, px + 3.0, py - 3.9, 3.0, out)
        c:circle(px, py + 1.2, 3.3, col, CIRC_GRENADE)
        c:line(px, py - 2.0, px, py - 3.7, 2.0, col)
        c:line(px - 1.9, py - 3.9, px + 2.3, py - 3.9, 1.5, col)
    elseif kind == 'player' then
        c:line(px - 6, py, px + 6, py, 2, col)
        c:line(px, py - 6, px, py + 6, 2, col)
    end
end

local function ensure_canvas()
    if state.gui_failed then return nil end
    if state.canvas ~= nil then return state.canvas end
    local mdl = rawget(_G, 'MDL3') or rawget(_G, 'MDL')
    if type(mdl) ~= 'table' or type(mdl.gui) ~= 'table' then return nil end
    local g = mdl.gui
    if type(g.api) ~= 'number' or g.api < 1 or type(g.canvas) ~= 'function' then return nil end
    local ok, c = pcall(g.canvas, {layer = 70, units = 'reference'})
    if not ok or not c then
        state.gui_failed = true
        return nil
    end
    state.canvas = c
    return c
end

local function clear_overlay()
    if state.canvas ~= nil then
        pcall(function() state.canvas:clear() end)
    end
end

-- Vertical HUD contraction fitted to native icons at curve 0 / 0.5 / 1 (verified in v1.1.9-1.3.7).
-- Strength 0.15 matches the native parameter setter; X is unchanged.
local function hud_warp(x, y, sw, sh, curve_pct)
    local amount = (curve_pct or 0) * 0.01
    if amount <= 0 then return x, y end
    local nx = 2.0 * x / sw - 1.0
    local factor = 1.0 - 0.15 * amount * (1.0 - nx * nx)
    local half_h = sh * 0.5
    return x, half_h + (y - half_h) * factor
end

local function draw_overlay_inner(c, px_world, py_world, sw, sh, cx, cy, r, r2, cx_w, cy_w, sc, sc_draw, curve_pct)
    c:begin()
    local markers = state.markers
    for i = 1, #markers do
        local m = markers[i]
        local sx = cx + (m.x - cx_w) * sc_draw
        local sy = cy - (m.y - cy_w) * sc_draw
        local dx, dy = sx - cx, sy - cy
        if dx * dx + dy * dy <= r2 then
            local wx, wy = hud_warp(sx, sy, sw, sh, curve_pct)
            draw_marker(c, wx, wy, m.kind)
        end
    end
    if is_debug_enabled() then
        if px_world ~= nil and py_world ~= nil then
            local sx = cx + (px_world - cx_w) * sc_draw
            local sy = cy - (py_world - cy_w) * sc_draw
            local dx, dy = sx - cx, sy - cy
            if dx * dx + dy * dy <= r2 then
                local wx, wy = hud_warp(sx, sy, sw, sh, curve_pct)
                draw_marker(c, wx, wy, 'player')
            end
        end
        if state.pan_active then
            local csx = cx + (state.cursor_x - cx_w) * sc_draw
            local csy = cy - (state.cursor_y - cy_w) * sc_draw
            local cdx, cdy = csx - cx, csy - cy
            if cdx * cdx + cdy * cdy <= r2 then
                local wx, wy = hud_warp(csx, csy, sw, sh, curve_pct)
                draw_polygon(c, wx, wy, 10, 4, 0, 2.0, DEBUG_CURSOR_COL)
                c:line(wx - 6, wy, wx + 6, wy, 1.5, DEBUG_CURSOR_COL)
                c:line(wx, wy - 6, wx, wy + 6, 1.5, DEBUG_CURSOR_COL)
            end
        end
        local d_str = ''
        if state.pan_active and px_world ~= nil and py_world ~= nil then
            d_str = string.format(' d=(%+.0f,%+.0f)', state.cursor_x - px_world, state.cursor_y - py_world)
        end
        local ms = (state.options and tonumber(state.options.mouse_sens)) or 50
        local hc = (state.options and tonumber(state.options.hud_curve)) or 0
        local h_str = state.holo_est_half and string.format('%.0f', state.holo_est_half) or '-'
        local w_str = state.world_est_half and string.format('%.0f', state.world_est_half) or '-'
        local info = string.format('%.0fm(H:%s/W:%s e%d) T%d(%.2f) s%d c%d%s',
            state.world_half, h_str, w_str, state.last_edge or 0, state.zoom_tier, sc, ms, hc, d_str)
        c:text(info, cx - 135, cy + r + 8, DEBUG_TEXT_OPTS)
        if state.perf_hud_line and state.perf_hud_line ~= '' then
            c:text(state.perf_hud_line, cx - 135, cy + r + 23, DEBUG_PERF_TEXT_OPTS)
        end
    end
    c:finish()
end

-- Lightweight debug-mode performance profiler (zero overhead when debug_mode is OFF).
local PERF_WINDOW_SEC = 5.0

local function perf_clock()
    if type(os) == 'table' and type(os.clock) == 'function' then
        local ok, t = pcall(os.clock)
        if ok and type(t) == 'number' then return t end
    end
    return nil
end

local function perf_gc_kb()
    if type(collectgarbage) == 'function' then
        local ok, kb = pcall(collectgarbage, 'count')
        if ok and type(kb) == 'number' then return kb end
    end
    return nil
end

local function perf_new_bucket()
    return {
        dt_sum = 0, frames = 0,
        upd_ms = 0, upd_max = 0, alloc_kb = 0,
        scan_ms = 0, scan_max = 0, scan_cnt = 0,
        draw_ms = 0, draw_max = 0, draw_cnt = 0,
        holo_ms = 0, holo_max = 0, holo_cnt = 0,
        size_ms = 0, size_cnt = 0,
    }
end

local function perf_reset_all()
    state.perf_win = perf_new_bucket()
    state.perf_tot = perf_new_bucket()
    state.perf_hud_line = ''
end

local function perf_add(b, field_ms, field_max, field_cnt, ms)
    if not b then return end
    b[field_ms] = b[field_ms] + ms
    if ms > b[field_max] then b[field_max] = ms end
    if field_cnt then b[field_cnt] = b[field_cnt] + 1 end
end

local function perf_record_span(kind, t0)
    if t0 == nil then return end
    local t1 = perf_clock()
    if t1 == nil then return end
    local ms = (t1 - t0) * 1000.0
    if ms < 0 then ms = 0 end
    local w, tot = state.perf_win, state.perf_tot
    if kind == 'scan' then
        perf_add(w, 'scan_ms', 'scan_max', 'scan_cnt', ms)
        perf_add(tot, 'scan_ms', 'scan_max', 'scan_cnt', ms)
    elseif kind == 'draw' then
        perf_add(w, 'draw_ms', 'draw_max', 'draw_cnt', ms)
        perf_add(tot, 'draw_ms', 'draw_max', 'draw_cnt', ms)
    elseif kind == 'holo' then
        perf_add(w, 'holo_ms', 'holo_max', 'holo_cnt', ms)
        perf_add(tot, 'holo_ms', 'holo_max', 'holo_cnt', ms)
    elseif kind == 'size' then
        if w then w.size_ms = ms; w.size_cnt = w.size_cnt + 1 end
        if tot then tot.size_ms = ms; tot.size_cnt = tot.size_cnt + 1 end
    end
end

local function perf_format_line(tag, b, is_mission)
    local f = (b.frames > 0) and b.frames or 1
    local dur = (b.dt_sum > 0.001) and b.dt_sum or 1.0
    local u_avg = b.upd_ms / f
    local kb_f = b.alloc_kb / f
    local kb_s = b.alloc_kb / dur
    local sc_avg = (b.scan_cnt > 0) and (b.scan_ms / b.scan_cnt) or 0
    local dr_avg = (b.draw_cnt > 0) and (b.draw_ms / b.draw_cnt) or 0
    local dr_hz = b.draw_cnt / dur
    local ho_avg = (b.holo_cnt > 0) and (b.holo_ms / b.holo_cnt) or 0
    return string.format(
        '%s | v=%s %s | frames=%d (%.1fs) | upd=%.3f/%.2fms alloc=%.2fKB/f(%.0fKB/s) | scan=%.2f/%.2fms(n=%d) | draw=%.2f/%.2fms(%.1fHz,n=%d) | size=%.2fms | holo=%.2f/%.2fms(n=%d) | mk=%d',
        tag, VERSION, is_mission and 'MISSION' or 'SHIP',
        b.frames, b.dt_sum,
        u_avg, b.upd_max, kb_f, kb_s,
        sc_avg, b.scan_max, b.scan_cnt,
        dr_avg, b.draw_max, dr_hz, b.draw_cnt,
        b.size_ms,
        ho_avg, b.holo_max, b.holo_cnt,
        #(state.markers or {})
    )
end

local function perf_flush(tag, b, is_mission)
    if not b or b.frames <= 0 then return end
    local f = b.frames
    local dur = (b.dt_sum > 0.001) and b.dt_sum or 1.0
    local sc_avg = (b.scan_cnt > 0) and (b.scan_ms / b.scan_cnt) or 0
    local dr_avg = (b.draw_cnt > 0) and (b.draw_ms / b.draw_cnt) or 0
    state.perf_hud_line = string.format(
        'perf %s | u:%.2f/%.1fms +%.1fKB/f | sc:%.2f dr:%.2f(%.0fHz) sz:%.1f',
        VERSION, b.upd_ms / f, b.upd_max, b.alloc_kb / f, sc_avg, dr_avg, b.draw_cnt / dur, b.size_ms
    )
    if PERF_LOG_PATH and type(io) == 'table' and type(io.open) == 'function' then
        local ok_f, fh = pcall(io.open, PERF_LOG_PATH, 'a')
        if ok_f and fh then
            local ts = (type(os) == 'table' and type(os.date) == 'function') and os.date('%H:%M:%S') or '00:00:00'
            fh:write(ts .. ' | ' .. perf_format_line(tag, b, is_mission) .. '\n')
            fh:close()
        end
    end
end

local function perf_finish_frame(t0, kb0, dt_step, is_mission)
    if t0 == nil then return end
    local t1 = perf_clock()
    if t1 == nil then return end
    local ms = (t1 - t0) * 1000.0
    if ms < 0 then ms = 0 end
    local dkb = 0
    if kb0 ~= nil then
        local kb1 = perf_gc_kb()
        if kb1 ~= nil and kb1 > kb0 then dkb = kb1 - kb0 end
    end
    local w = state.perf_win
    local tot = state.perf_tot
    if not w or not tot then perf_reset_all(); w, tot = state.perf_win, state.perf_tot end
    w.frames = w.frames + 1
    w.dt_sum = w.dt_sum + dt_step
    w.upd_ms = w.upd_ms + ms
    if ms > w.upd_max then w.upd_max = ms end
    w.alloc_kb = w.alloc_kb + dkb
    tot.frames = tot.frames + 1
    tot.dt_sum = tot.dt_sum + dt_step
    tot.upd_ms = tot.upd_ms + ms
    if ms > tot.upd_max then tot.upd_max = ms end
    tot.alloc_kb = tot.alloc_kb + dkb
    if w.dt_sum >= PERF_WINDOW_SEC then
        pcall(perf_flush, 'WIN', w, is_mission)
        state.perf_win = perf_new_bucket()
        state.perf_win.size_ms = tot.size_ms
    end
end

local function draw_overlay(px_world, py_world)
    local c = ensure_canvas()
    if not c then return end

    local sw, sh = 1920, 1080
    if type(c.screen) == 'function' then
        local ok_s, scr = pcall(c.screen, c)
        if ok_s and type(scr) == 'table' then
            if type(scr.w) == 'number' and scr.w > 0 then sw = scr.w end
            if type(scr.h) == 'number' and scr.h > 0 then sh = scr.h end
        end
    end
    local cx, cy, r, k = compute_minimap_geometry(sw, sh)
    k = k or 1.0
    local r2 = (r - 8 * k) * (r - 8 * k)
    local cx_w, cy_w, sc = compute_map_center(px_world, py_world)
    local sc_draw = sc * k
    local curve_pct = (state.options and tonumber(state.options.hud_curve)) or 0

    pcall(draw_overlay_inner, c, px_world, py_world, sw, sh, cx, cy, r, r2, cx_w, cy_w, sc, sc_draw, curve_pct)
end

local function cleanup()
    if is_debug_enabled() and state.perf_tot and state.perf_tot.frames > 0 then
        pcall(perf_flush, 'SUMMARY_EXIT', state.perf_tot, state.in_mission)
    end
    if state.config_dirty then
        pcall(save_options_to_disk)
    end
    state.enabled = false
    state.map_open = false
    unsubscribe_hub()
    if state.canvas ~= nil then
        pcall(function() state.canvas:destroy() end)
        state.canvas = nil
    end
end

local mod = {
    name = 'Target Overlay ' .. VERSION,
    version = VERSION,
    -- Exposed for offline unit testing
    _compute_map_center = compute_map_center,
    _step_follow_player_clamp = step_follow_player_clamp,
    _clamp_cursor_world = clamp_cursor_world,
    _cluster_points = cluster_points,
    _classify_map_size_hist = classify_map_size_hist,
    _classify_holo_radius = classify_holo_radius,
    _holo_max_r_to_half = holo_max_r_to_half,
    _record_destroyed = record_destroyed,
    _record_explosion = record_explosion,
    _is_unit_destroyed = is_unit_destroyed,
    _inspect_unit_meshes = inspect_unit_meshes,
    _is_objective_discovered = is_objective_discovered,
    _menu_step = menu_step,
    _kind_enabled = kind_enabled,
    _hud_warp = hud_warp,
    _effective_pan_gain = effective_pan_gain,
    _update_mouse_ema = update_mouse_ema,
    _parse_map_keybinds = parse_map_keybinds,
    _resolve_map_binds = resolve_map_binds,
    _poll_vehicle_map_binds = poll_vehicle_map_binds,
    _poll_map_inputs = poll_map_inputs,
    _update_esc_menu_state = update_esc_menu_state,
    _parse_game_hud_settings = parse_game_hud_settings,
    _compute_minimap_geometry = compute_minimap_geometry,
    _state = state,
}

local function reset_mission_state()
    state.accum = SCAN_INTERVAL
    state.size_detected = false
    state.mission_time = 0
    state.manual_size = false
    state.world_half = MAP_WORLD_HALF
    state.last_edge = 0
    state.holo_est_half = nil
    state.world_est_half = nil
    -- Vanilla resets minimap zoom to Medium (tier 2 = 1.5) on every new mission
    state.zoom_tier = 2
    state.scale = ZOOM_SCALES[2]
    state.zoom_from = ZOOM_SCALES[2]
    state.zoom_to = ZOOM_SCALES[2]
    state.zoom_t = 1.0
    state.pan_active = false
    state.pan_speed = 0
    state.cursor_x, state.cursor_y = 0, 0
    state.cursor_target_x, state.cursor_target_y = 0, 0
    state.center_rel_x, state.center_rel_y = 0, 0
    state.cur_rel_x, state.cur_rel_y = 0, 0
    state.last_open_px, state.last_open_py = nil, nil
    state.rmb_was_down = false
    state.local_player_unit = nil
    state.markers = {}
    state.destroyed_units = {}
    state.destroyed_spots = {}
    state.silo_spots = {}
    state.discovered_objs = {}
    state.initial_obj_meshes = {}
    state.last_log_sig = ''
    state.dirty = true
end

function mod.on_enable()
    state.enabled = true
    state.frame = 0
    state.options = default_options()
    state.disk_options = load_options_from_disk()
    for k, v in pairs(state.disk_options) do
        state.options[k] = v
    end
    state.options_menu = nil
    state.option_links = {}
    state.map_open = false
    state.in_mission = false
    state.mission_mode = nil
    state.gui_failed = false
    state.mouse_inited = false
    reset_mission_state()
    perf_reset_all()
    subscribe_hub()
end

function mod.on_update(ctx, dt)
    if not state.enabled then return end
    local prof_on = is_debug_enabled()
    local prof_t0 = prof_on and perf_clock() or nil
    local prof_kb0 = prof_on and perf_gc_kb() or nil
    local prof_dt = (type(dt) == 'number' and dt > 0 and dt < 1) and dt or 0.016
    state.frame = state.frame + 1
    if state.frame == 1 or state.frame % 30 == 0 then
        pcall(menu_step, rawget(_G, 'ModOptionsMenu'))
    end
    local sr = rawget(_G, 'stingray') or rawget(_G, 's3d')
    if type(sr) ~= 'table' or type(sr.Application) ~= 'table' or type(sr.World) ~= 'table' then return end
    if (not state.game_hud_synced) and (state.frame == 1 or state.frame % 30 == 0) then
        pcall(sync_game_hud_settings_once, sr)
    end
    local ok_w, world = pcall(sr.Application.main_world)
    if not ok_w or world == nil then return end
    local ok_n, n = pcall(sr.World.num_units, world)
    local hub_in = is_in_mission_hub()
    if not ok_n or type(n) ~= 'number' or n < MIN_WORLD_UNITS or hub_in == false then
        if state.map_open then
            state.map_open = false
            clear_overlay()
        end
        if state.in_mission then
            if prof_on and state.perf_tot and state.perf_tot.frames > 0 then
                pcall(perf_flush, 'SUMMARY_MISSION', state.perf_tot, true)
                perf_reset_all()
            end
            state.mission_mode = nil
            state.markers = {}
            state.silo_spots = {}
            state.holo_norm_r = nil
            state.holo_exact_max_r = nil
            state.holo_cnt = 0
            state.holo_zoomed = false
            state.holo_prev_az = nil
            state.holo_stable_ticks = 0
            state.holo_min_az = nil
        end
        state.in_mission = false
        state.esc_open = false
        state.veh_map_open = false
        state.prev_wrist_open = false
        state.prev_raw_wrist_open = false
        state.prev_cur_x, state.prev_cur_y = nil, nil
        state.size_detected = false
        state.mission_time = 0
        local ship_step = (type(dt) == 'number' and dt > 0 and dt < 1) and dt or 0.016
        local holo_interval = (state.holo_norm_r == nil) and 0.10 or (state.holo_zoomed and 0.50 or 1.0)
        state.holo_accum = (state.holo_accum or 0) + ship_step
        if state.holo_accum >= holo_interval then
            state.holo_accum = 0
            local ht0 = prof_on and perf_clock() or nil
            pcall(scan_ship_hologram, sr, world)
            if prof_on then perf_record_span('holo', ht0) end
        end
        if prof_on then perf_finish_frame(prof_t0, prof_kb0, prof_dt, false) end
        return
    end
    if not state.in_mission then
        if prof_on and state.perf_tot and state.perf_tot.frames > 0 then
            pcall(perf_flush, 'SUMMARY_SHIP', state.perf_tot, false)
            perf_reset_all()
        end
        state.in_mission = true
        reset_mission_state()
    end

    local step = (type(dt) == 'number' and dt > 0 and dt < 1) and dt or 0.016
    state.mission_time = state.mission_time + step
    if not state.size_detected and state.mission_time >= 2.0 then
        state.size_detected = true
        local szt0 = prof_on and perf_clock() or nil
        pcall(detect_map_size_from_world, sr, world)
        if prof_on then perf_record_span('size', szt0) end
    end
    state.accum = state.accum + step
    if state.accum >= SCAN_INTERVAL then
        state.accum = 0
        local sct0 = prof_on and perf_clock() or nil
        pcall(scan_targets, sr, world)
        if prof_on then perf_record_span('scan', sct0) end
    end

    if state.zoom_t < 1.0 then
        state.zoom_t = math.min(1.0, state.zoom_t + step / ZOOM_ANIM_TIME)
        local k = smoothstep(state.zoom_t)
        state.scale = state.zoom_from + (state.zoom_to - state.zoom_from) * k
        state.dirty = true
    end

    local pl = player_info(sr, world)
    local px, py = pl and pl.x or nil, pl and pl.y or nil

    -- F9 hotkey (only active when Debug Mode is enabled): dump nearby units within 25m to nearby_f9.log
    init_inputs(sr)
    if is_debug_enabled() and state.key_f9 and type(sr.Keyboard) == 'table' and type(sr.Keyboard.pressed) == 'function' then
        local ok_f9, pressed_f9 = pcall(sr.Keyboard.pressed, state.key_f9)
        if ok_f9 and pressed_f9 then
            pcall(dump_nearby_units, sr, world, px, py)
        end
    end

    local pad = active_pad(sr)
    local wrist_open, in_vehicle = is_minimap_open(sr, world, pl)
    if wrist_open or not in_vehicle or (pl ~= nil and not pl.alive) then
        -- Whenever wrist-pad animation is active, the player is on foot -> never latch veh_map_open.
        state.veh_map_open = false
    elseif (not state.prev_raw_wrist_open) and (not state.esc_open) then
        -- Support custom Map keybinds (keyboard or mouse buttons, Press/Tap/Hold) from input_settings.config.
        poll_vehicle_map_binds(sr, pad)
    end
    state.prev_raw_wrist_open = wrist_open
    local open = wrist_open or (in_vehicle and state.veh_map_open)
    update_esc_menu_state(sr, open, pad)
    if state.esc_open then
        open = false
        state.veh_map_open = false
    end

    -- Always update global mouse velocity EMA every mission frame (matches native 0x12f9ea0)
    local sm_vx, sm_vy = step_global_mouse_ema(sr, step)

    if open then
        if not state.map_open then
            -- Vanilla behavior: zoom tier preserved, pan resets to player on reopen
            state.map_open = true
            state.map_open_age = 0
            state.map_shown = false
            state.pan_active = false
            state.pan_speed = 0
            state.center_rel_x, state.center_rel_y = 0, 0
            state.cur_rel_x, state.cur_rel_y = 0, 0
            -- Native open_map (0x18ac910 -> 0x18acc50) calls clamp (0x18ab5c0) BEFORE updating
            -- [rdi+0x120] (player_pos), using the stale player position from when the map was
            -- last open. Mirroring that exact call eliminates the traitor-zone reopen offset.
            if state.last_open_px ~= nil and state.last_open_py ~= nil then
                step_follow_player_clamp(state.last_open_px, state.last_open_py)
            end
            state.rmb_was_down = false
            state.last_cx_w, state.last_cy_w, state.last_sc = nil, nil, nil
            state.draw_accum = WALK_REDRAW_INTERVAL
            state.dirty = true
        end
        state.map_open_age = (state.map_open_age or 0) + step
        poll_map_inputs(sr, px, py, step, sm_vx, sm_vy, pad)
        if not state.pan_active then
            if px ~= nil and py ~= nil then
                state.last_open_px = px
                state.last_open_py = py
            end
            step_follow_player_clamp(px, py)
        end
        if state.pan_active then
            local tx, ty = clamp_cursor_world(state.cursor_target_x, state.cursor_target_y, state.scale, state.world_half)
            state.cursor_target_x, state.cursor_target_y = tx, ty
            local alpha = 1.0 - math.exp(-step / PAN_SMOOTH_TAU)
            local ddx = tx - state.cursor_x
            local ddy = ty - state.cursor_y
            if math.abs(ddx) > 0.02 or math.abs(ddy) > 0.02 then
                state.cursor_x = state.cursor_x + ddx * alpha
                state.cursor_y = state.cursor_y + ddy * alpha
                state.dirty = true
            else
                state.cursor_x, state.cursor_y = tx, ty
            end
        end
        if state.map_open_age >= MAP_OPEN_DELAY then
            state.draw_accum = state.draw_accum + step
            local cx_w, cy_w, sc = compute_map_center(px, py)
            local view_changed = (state.last_cx_w == nil)
                or math.abs(cx_w - state.last_cx_w) > 0.15
                or math.abs(cy_w - state.last_cy_w) > 0.15
                or math.abs(sc - state.last_sc) > 0.0005
            local need_now = (not state.map_shown) or state.dirty
                or (view_changed and (state.zoom_t < 1.0 or state.rmb_was_down or state.draw_accum >= WALK_REDRAW_INTERVAL))
            if need_now then
                state.map_shown = true
                state.dirty = false
                state.draw_accum = 0
                state.last_cx_w, state.last_cy_w, state.last_sc = cx_w, cy_w, sc
                local drt0 = prof_on and perf_clock() or nil
                draw_overlay(px, py)
                if prof_on then perf_record_span('draw', drt0) end
            end
        end
    elseif state.map_open then
        state.map_open = false
        state.map_open_age = 0
        state.map_shown = false
        state.pan_active = false
        state.pan_speed = 0
        state.center_rel_x, state.center_rel_y = 0, 0
        state.cur_rel_x, state.cur_rel_y = 0, 0
        state.rmb_was_down = false
        state.last_cx_w, state.last_cy_w, state.last_sc = nil, nil, nil
        clear_overlay()
    end
    if prof_on then perf_finish_frame(prof_t0, prof_kb0, prof_dt, true) end
end

function mod.on_disable() cleanup() end
function mod.on_shutdown() cleanup() end

return mod
