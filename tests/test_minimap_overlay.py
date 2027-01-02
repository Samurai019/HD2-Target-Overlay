import unittest
from pathlib import Path
from lupa.luajit21 import LuaRuntime

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / 'mdl3-v2/mod.lua').read_bytes()


class MinimapOverlayTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(encoding=None, unpack_returned_tuples=True)
        self.mod = self.lua.execute(b'return assert(loadstring(...))()', SOURCE)

    def test_square_edge_clamp_matches_vanilla_trace(self):
        st = self.mod[b'_state']
        compute = self.mod[b'_compute_map_center']

        # 1. Full map (scale=0.560897): center locked to (0, 0) regardless of player pos
        st[b'scale'] = 0.560897
        st[b'pan_active'] = False
        cx, cy, sc = compute(-172.54, 138.23)
        self.assertAlmostEqual(cx, 0.0, places=2)
        self.assertAlmostEqual(cy, 0.0, places=2)

        # 2. Mid-transition (scale=0.835057, orig=(-172.54, 138.23))
        #    Observed center = orig - pan = (-131.12, +131.11)
        st[b'scale'] = 0.835057
        cx, cy, _ = compute(-172.54, 138.23)
        self.assertAlmostEqual(cx, -130.82, delta=1.0)
        self.assertAlmostEqual(cy, 130.82, delta=1.0)

        # 3. Close zoom pan east to edge (scale=3.0, cursor_x=+391.36, cursor_y=+98.0)
        #    Observed map center X clamped at +324.69 while Y stays unclamped
        st[b'scale'] = 3.0
        st[b'pan_active'] = True
        st[b'cursor_x'] = 391.36
        st[b'cursor_y'] = 98.0
        cx, cy, _ = compute(-172.54, 138.23)
        self.assertAlmostEqual(cx, 323.97, delta=1.0)
        self.assertAlmostEqual(cy, 98.0, delta=0.01)

        # 4. Blitz 300m map medium zoom (world_half=301.41, scale=1.5, orig=(-183.32,-159.68))
        #    Observed center = orig - pan = (-152.75, -152.75)
        st[b'world_half'] = 301.41
        st[b'scale'] = 1.5
        st[b'pan_active'] = False
        cx, cy, _ = compute(-183.32, -159.68)
        self.assertAlmostEqual(cx, -152.41, delta=1.0)
        self.assertAlmostEqual(cy, -152.41, delta=1.0)

    def test_connected_components_merges_fortress_keeps_separate_outposts(self):
        cluster = self.mod[b'_cluster_points']
        pts = self.lua.table_from([
            # Giant Bot Fortress chain (120m across, spaced ~45m apart)
            self.lua.table_from({b'x': -200.0, b'y': 100.0, b'kind': b'outpost'}),
            self.lua.table_from({b'x': -160.0, b'y': 120.0, b'kind': b'outpost'}),
            self.lua.table_from({b'x': -120.0, b'y': 100.0, b'kind': b'outpost'}),
            # Separate outpost 150m away
            self.lua.table_from({b'x': 50.0, b'y': 100.0, b'kind': b'outpost'}),
        ])
        res = list(cluster(pts, 65.0).values())
        self.assertEqual(len(res), 2)
        counts = sorted(int(c[b'count']) for c in res)
        self.assertEqual(counts, [1, 3])

    def test_classify_map_size_hist_live_samples(self):
        classify = self.mod[b'_classify_map_size_hist']
        samples = [
            # (expected_world_half, 23-bin 20m radial counts from live probe_v2.log)
            (126.98, [108,286,347,164,270,405,671,643,507,110,72,71,76,65,52,39,46,45,38,22,16,10,11]),
            (359.64, [60,250,458,506,569,681,610,639,820,1025,1063,1066,1249,1332,1103,800,558,271,209,211,47,5,0]),
            (399.36, [43,82,139,438,596,332,435,727,893,831,690,718,967,1235,1478,1377,1621,899,502,276,151,31,9]),
            (399.36, [108,144,199,378,316,545,711,853,931,1079,1070,1120,1409,1654,1329,1404,1394,1170,1072,892,693,452,322]),
        ]
        for expected, counts in samples:
            tbl = self.lua.table_from({i: c for i, c in enumerate(counts)})
            half, _ = classify(tbl, 20)
            self.assertAlmostEqual(float(half), expected, places=1)

    def test_classify_holo_radius_live_samples(self):
        classify_holo = self.mod[b'_classify_holo_radius']
        self.assertAlmostEqual(float(classify_holo(0.320)), 126.98, places=1)
        self.assertAlmostEqual(float(classify_holo(0.502)), 225.28, places=1)
        self.assertAlmostEqual(float(classify_holo(0.635)), 225.28, places=1)
        self.assertAlmostEqual(float(classify_holo(0.869)), 281.99, places=1)
        self.assertAlmostEqual(float(classify_holo(0.930)), 301.41, places=1)
        self.assertAlmostEqual(float(classify_holo(1.020)), 333.00, places=1)
        self.assertAlmostEqual(float(classify_holo(1.095)), 359.64, places=1)
        self.assertAlmostEqual(float(classify_holo(1.205)), 399.36, places=1)
        self.assertAlmostEqual(float(classify_holo(2.045 / 1.70)), 399.36, places=1)
        self.assertIsNone(classify_holo(0.0))

    def test_holo_max_r_to_half_exact_continuous(self):
        exact = self.mod[b'_holo_max_r_to_half']
        # Live verified readings: N10 400m -> 1.253 (399.05m), POI-expanded 418m -> 1.315 (418.29m), N1 Colony 282m -> 0.871 (280.51m)
        self.assertAlmostEqual(float(exact(1.253)), 399.05, delta=0.5)
        self.assertAlmostEqual(float(exact(1.315)), 418.29, delta=0.5)
        self.assertAlmostEqual(float(exact(0.871)), 280.51, delta=0.5)
        self.assertAlmostEqual(float(exact(0.376)), 126.92, delta=0.5)
        self.assertIsNone(exact(0.0))
        self.assertIsNone(exact(1.50))

    def test_clamp_cursor_world_rounded_square(self):
        clamp_cur = self.mod[b'_clamp_cursor_world']
        # 301.41m Blitz Full map (scale=0.743174): pure disc r = 200.0 / 0.743174 = 269.12m
        cx, cy = clamp_cur(500.0, 0.0, 0.743174, 301.41)
        self.assertAlmostEqual(float(cx), 269.12, delta=0.1)
        self.assertAlmostEqual(float(cy), 0.0, delta=0.1)
        # 301.41m Blitz Medium (scale=1.5): rounded square east=285.41m, NE=(246.36, 246.36)
        cx, cy = clamp_cur(500.0, 0.0, 1.5, 301.41)
        self.assertAlmostEqual(float(cx), 285.41, delta=0.2)
        cx, cy = clamp_cur(500.0, 500.0, 1.5, 301.41)
        self.assertAlmostEqual(float(cx), 246.36, delta=0.2)
        self.assertAlmostEqual(float(cy), 246.36, delta=0.2)

    def test_destroyed_event_filtering(self):
        rec = self.mod[b'_record_destroyed']
        is_dead = self.mod[b'_is_unit_destroyed']
        st = self.mod[b'_state']
        st[b'destroyed_units'] = self.lua.table_from({})
        st[b'destroyed_spots'] = self.lua.table_from({})

        mock_sr = self.lua.eval('{ Unit = { id = function(u) return u end } }')
        # 1. Ordinary trooper dying 2m from a fabricator must NOT hide the fabricator
        rec(self.lua.eval('{ unit_id = 999, name = "cyborg_trooper", position = { x = 102.0, y = 50.0 } }'), False)
        self.assertFalse(bool(is_dead(mock_sr, 1001, 100.0, 50.0, 'outpost')))

        # 2. Fabricator dying hides that fabricator by unit_id AND by 10m position
        rec(self.lua.eval('{ unit_id = 1001, name = "cyborg_spawner_factory", position = { x = 100.0, y = 50.0 } }'), False)
        self.assertTrue(bool(is_dead(mock_sr, 1001, 100.0, 50.0, 'outpost')))
        self.assertTrue(bool(is_dead(mock_sr, 1002, 103.0, 52.0, 'outpost')))
        # Pickups nearby are never hidden
        self.assertFalse(bool(is_dead(mock_sr, 1003, 100.0, 50.0, b'credit')))

        # 3. Bughole destroyed hides matching bughole within 8m
        rec(self.lua.eval('{ unit_id = 2001, position = { x = -80.0, y = 40.0 } }'), True)
        self.assertTrue(bool(is_dead(mock_sr, 2002, -82.0, 41.0, 'outpost')))

    def test_inspect_unit_meshes_gunship_wreck(self):
        inspect = self.mod[b'_inspect_unit_meshes']
        intact_sr = self.lua.eval('''{
            Unit = {
                num_meshes = function() return 2 end,
                mesh = function(_, i) return i == 1 and {v=true, n=1602008936} or {v=true, n=835809559} end,
            },
            Mesh = {
                visibility = function(m) return m.v end,
                name = function(m) return m.n end,
            },
        }''')
        wreck_sr = self.lua.eval('''{
            Unit = {
                num_meshes = function() return 2 end,
                mesh = function(_, i) return i == 1 and {v=true, n=1273607727} or {v=true, n=-202806836} end,
            },
            Mesh = {
                visibility = function(m) return m.v end,
                name = function(m) return m.n end,
            },
        }''')
        _, is_wreck_intact = inspect(intact_sr, 1, b'cyborg_gunship_spawner')
        _, is_wreck_dead = inspect(wreck_sr, 1, b'cyborg_gunship_spawner')
        self.assertFalse(bool(is_wreck_intact))
        self.assertTrue(bool(is_wreck_dead))

    def test_generic_mesh_change_auto_hides_objective(self):
        inspect = self.mod[b'_inspect_unit_meshes']
        st = self.mod[b'_state']
        st[b'initial_obj_meshes'] = self.lua.table_from({})
        st[b'destroyed_units'] = self.lua.table_from({})
        st[b'mission_time'] = 10.0

        def make_sr(names):
            tbl_items = ','.join(f'{{v=true, n={n}}}' for n in names)
            return self.lua.eval(f'''{{
                Unit = {{
                    id = function(u) return u end,
                    num_meshes = function() return {len(names)} end,
                    mesh = function(_, i) local arr = {{{tbl_items}}}; return arr[i] end,
                }},
                Mesh = {{
                    visibility = function(m) return m.v end,
                    name = function(m) return m.n end,
                }},
            }}''')

        # 1. Record intact baseline for an unknown future objective (4 meshes)
        _, dead1 = inspect(make_sr([101, 102, 103, 104]), 777, b'unknown_jammer', 10.0, 20.0)
        self.assertFalse(bool(dead1))
        # 2. Minor toggle (1 of 4 meshes changed, 75% kept) -> still alive
        _, dead2 = inspect(make_sr([101, 102, 103, 999]), 777, b'unknown_jammer', 10.0, 20.0)
        self.assertFalse(bool(dead2))
        # 3. Destroyed wreck swap (>=50% initial meshes gone) -> auto hidden!
        _, dead3 = inspect(make_sr([501, 502, 503, 504]), 777, b'unknown_jammer', 10.0, 20.0)
        self.assertTrue(bool(dead3))
        self.assertTrue(bool(st[b'destroyed_units'][777]))

    def test_objective_proximity_discovery(self):
        is_disc = self.mod[b'_is_objective_discovered']
        st = self.mod[b'_state']
        st[b'discovered_objs'] = self.lua.table_from({})
        st[b'options'][b'discover_radius'] = 35

        # Player at 40m (> 35m) -> not discovered yet
        self.lua.execute('HD2Data = { players = function() return { { position = { x = 160, y = 0 } } } end }')
        self.assertFalse(bool(is_disc(200.0, 0.0)))

        # Player enters within 35m (at 30m) -> discovered!
        self.lua.execute('HD2Data = { players = function() return { { position = { x = 170, y = 0 } } } end }')
        self.assertTrue(bool(is_disc(200.0, 0.0)))

        # Player walks back away -> stays discovered (vanilla blue icon stays revealed)
        self.lua.execute('HD2Data = { players = function() return { { position = { x = 0, y = 0 } } } end }')
        self.assertTrue(bool(is_disc(200.0, 0.0)))
        self.lua.execute('HD2Data = nil')

    def test_mod_options_menu_registration_and_toggles(self):
        import tempfile
        menu_step = self.mod[b'_menu_step']
        kind_enabled = self.mod[b'_kind_enabled']
        st = self.mod[b'_state']
        with tempfile.TemporaryDirectory() as td:
            cfg_path = str(Path(td) / 'TargetOverlay2.cfg')
            st[b'config_path'] = cfg_path.encode('utf-8')
            st[b'disk_options'] = None
            st[b'options_menu'] = None

            menu = self.lua.eval('''(function()
                local vals, cbs, reg = {}, {}, {}
                return {
                    api = 1,
                    reg = reg,
                    register_option = function(id, cfg)
                        reg[id] = cfg
                        if vals[id] == nil then vals[id] = cfg.default end
                        return true
                    end,
                    on_change = function(id, fn) cbs[id] = fn; return true end,
                    get = function(id) return vals[id] end,
                    set = function(id, v) vals[id] = v; return true end,
                    trigger = function(id, v) vals[id] = v; if cbs[id] then cbs[id](v) end end,
                }
            end)()''')
            menu_step(menu)
            # Check defaults match legacy mod + new 35m slider
            self.assertTrue(bool(kind_enabled(b'outpost')))
            self.assertTrue(bool(kind_enabled(b'objective')))
            self.assertTrue(bool(kind_enabled(b'credit')))
            self.assertTrue(bool(kind_enabled(b'blackbox')))
            self.assertTrue(bool(kind_enabled(b'destroy')))
            self.assertFalse(bool(kind_enabled(b'medal')))
            self.assertFalse(bool(kind_enabled(b'ammo')))
            self.assertFalse(bool(kind_enabled(b'stim')))
            self.assertFalse(bool(kind_enabled(b'grenade')))
            self.assertEqual(int(st[b'options'][b'discover_radius']), 35)
            self.assertFalse(bool(st[b'options'][b'debug_mode']))
            # Trigger live toggle changes -> persisted to TargetOverlay2.cfg
            menu[b'trigger'](b'astla.target_overlay.medals', True)
            menu[b'trigger'](b'astla.target_overlay.credits', False)
            menu[b'trigger'](b'astla.target_overlay.discover_radius', 25)
            menu[b'trigger'](b'astla.target_overlay.mouse_sens', 12)
            menu[b'trigger'](b'astla.target_overlay.debug_mode', True)
            self.assertTrue(bool(kind_enabled(b'medal')))
            self.assertFalse(bool(kind_enabled(b'credit')))
            self.assertEqual(int(st[b'options'][b'discover_radius']), 25)
            self.assertTrue(bool(st[b'options'][b'debug_mode']))
            self.assertTrue(Path(cfg_path).exists())

            # Simulate fresh game launch where ModOptionsMenu forgot everything (defaults only):
            # TargetOverlay2.cfg must restore saved values and push them into menu.set()!
            st[b'disk_options'] = None
            st[b'options_menu'] = None
            st[b'options'][b'mouse_sens'] = 50
            st[b'options'][b'medals'] = False
            fresh_menu = self.lua.eval('''(function()
                local vals, cbs = {}, {}
                return {
                    api = 1,
                    register_option = function(id, cfg)
                        vals[id] = cfg.default
                        return true
                    end,
                    on_change = function(id, fn) cbs[id] = fn; return true end,
                    get = function(id) return vals[id] end,
                    set = function(id, v) vals[id] = v; return true end,
                }
            end)()''')
            menu_step(fresh_menu)
            self.assertEqual(int(st[b'options'][b'mouse_sens']), 12)
            self.assertEqual(int(fresh_menu[b'get'](b'astla.target_overlay.mouse_sens')), 12)
            self.assertTrue(bool(st[b'options'][b'medals']))
            self.assertTrue(bool(fresh_menu[b'get'](b'astla.target_overlay.medals')))
            self.assertFalse(bool(st[b'options'][b'credits']))
            self.assertEqual(int(st[b'options'][b'discover_radius']), 25)
            st[b'config_path'] = None

    def test_sensitivity_hud_curve_and_hot_reload_sync(self):
        st = self.mod[b'_state']
        pan_gain = self.mod[b'_effective_pan_gain']
        hud_warp = self.mod[b'_hud_warp']
        menu_step = self.mod[b'_menu_step']

        # Exact native steady-state gain: (500 / 100) * (mouse_sens / 100) * (map_sens / 100) / sc
        st[b'options'][b'mouse_sens'] = 7
        st[b'options'][b'map_sens'] = 100
        self.assertAlmostEqual(float(pan_gain(1.0)), 0.350, places=5)
        st[b'options'][b'mouse_sens'] = 14
        self.assertAlmostEqual(float(pan_gain(1.0)), 0.700, places=5)
        st[b'options'][b'map_sens'] = 50
        self.assertAlmostEqual(float(pan_gain(1.0)), 0.350, places=5)

        # Native 3-frame EMA (Mouse Smoothing ON) vs pass-through (OFF)
        ema = self.mod[b'_update_mouse_ema']
        st[b'options'][b'mouse_sens'] = 50
        st[b'options'][b'mouse_smooth'] = False
        vx_off, vy_off = ema(10.0, 0.0, 0.01)
        # (10 * 0.50) / (0.01 * 100.0) = 5.0
        self.assertAlmostEqual(float(vx_off), 5.0, places=5)
        self.assertAlmostEqual(float(vy_off), 0.0, places=5)
        st[b'options'][b'mouse_smooth'] = True
        st[b'mouse_ema_x'] = 0.0
        st[b'mouse_ema_y'] = 0.0
        vx1, _ = ema(10.0, 0.0, 0.01)
        vx2, _ = ema(0.0, 0.0, 0.01)
        # Frame 1: (1/3)*5.0 = 5/3; Frame 2: (2/3)*(5/3) = 10/9 (stays non-zero on sparse slow frames!)
        self.assertAlmostEqual(float(vx1), 5.0 / 3.0, places=5)
        self.assertAlmostEqual(float(vx2), 10.0 / 9.0, places=5)

        # HUD vertical contraction (0% identity, 100% contracts toward vertical center)
        x0, y0 = hud_warp(1672.0, 816.0, 1920.0, 1080.0, 0)
        x1, y1 = hud_warp(1672.0, 816.0, 1920.0, 1080.0, 100)
        self.assertEqual((float(x0), float(y0)), (1672.0, 816.0))
        self.assertEqual(float(x1), 1672.0)
        self.assertLess(float(y1), 816.0)
        self.assertGreater(float(y1), 790.0)

        # Hot-reload re-binds when ModOptionsMenu.register_option returns false ('already registered')
        st[b'config_path'] = b''
        st[b'disk_options'] = None
        reload_menu = self.lua.eval('''(function()
            local vals = { ['astla.target_overlay.mouse_sens'] = 14, ['astla.target_overlay.hud_curve'] = 50 }
            local cbs = {}
            return {
                api = 1,
                register_option = function(id, cfg) return false, 'already registered' end,
                on_change = function(id, fn) cbs[id] = fn; return true end,
                get = function(id) return vals[id] end,
                set = function(id, v) vals[id] = v end,
                trigger = function(id, v) vals[id] = v; if cbs[id] then cbs[id](v) end end,
            }
        end)()''')
        menu_step(reload_menu)
        self.assertEqual(int(st[b'options'][b'mouse_sens']), 14)
        self.assertEqual(int(st[b'options'][b'hud_curve']), 50)
        reload_menu[b'trigger'](b'astla.target_overlay.mouse_sens', 7)
        self.assertEqual(int(st[b'options'][b'mouse_sens']), 7)

        # Persistent TargetOverlay2.cfg (e.g. hud_curve=0) overrides stale non-default MDL3 value (50)
        import tempfile, os
        with tempfile.NamedTemporaryFile('w', delete=False, suffix='.cfg', encoding='utf-8') as tf:
            tf.write('mouse_sens=7\nhud_curve=0\n')
            tmp_cfg = tf.name
        try:
            st[b'config_path'] = tmp_cfg.encode('utf-8')
            st[b'disk_options'] = None
            st[b'options_menu'] = None
            menu_step(reload_menu)
            self.assertEqual(int(st[b'options'][b'hud_curve']), 0)
            self.assertEqual(int(reload_menu[b'get'](b'astla.target_overlay.hud_curve')), 0)
        finally:
            os.unlink(tmp_cfg)

    def test_resilient_config_persistence_and_no_clobber(self):
        import tempfile
        menu_step = self.mod[b'_menu_step']
        st = self.mod[b'_state']
        with tempfile.TemporaryDirectory() as td:
            cfg_path = Path(td) / 'TargetOverlay2.cfg'
            pending_path = Path(td) / 'TargetOverlay2.cfg.pending'
            # 1. Seed legacy v2.15.5 format (no generation markers)
            cfg_path.write_text('discover_radius=25\nmedals=true\n', encoding='utf-8')
            st[b'config_path'] = str(cfg_path).encode('utf-8')
            st[b'disk_options'] = None
            st[b'options_menu'] = None

            # Host menu WITHOUT menu.set() and stubbornly returning 35 on get():
            # Differential poll must NOT clobber saved discover_radius=25 back to 35!
            stubborn_menu = self.lua.eval('''(function()
                local reg, cbs = {}, {}
                return {
                    api = 1,
                    reg = reg,
                    register_option = function(id, cfg) reg[id] = cfg; return true end,
                    on_change = function(id, fn) cbs[id] = fn; return true end,
                    get = function(id)
                        if id == 'astla.target_overlay.discover_radius' then return 35 end
                        if id == 'astla.target_overlay.medals' then return false end
                        return reg[id] and reg[id].default
                    end,
                }
            end)()''')
            menu_step(stubborn_menu)
            # Pre-populated default must carry the disk value directly into register_option
            self.assertEqual(int(stubborn_menu[b'reg'][b'astla.target_overlay.discover_radius'][b'default']), 25)
            self.assertTrue(bool(stubborn_menu[b'reg'][b'astla.target_overlay.medals'][b'default']))
            # Multiple subsequent polls must never overwrite saved disk value with stubborn 35
            for _ in range(5):
                menu_step(stubborn_menu)
            self.assertEqual(int(st[b'options'][b'discover_radius']), 25)
            self.assertTrue(bool(st[b'options'][b'medals']))

            # 2. Dual-file rotation & truncated-write fallback
            good_menu = self.lua.eval('''(function()
                local vals, cbs = {}, {}
                return {
                    api = 1,
                    register_option = function(id, cfg) vals[id] = cfg.default; return true end,
                    on_change = function(id, fn) cbs[id] = fn; return true end,
                    get = function(id) return vals[id] end,
                    set = function(id, v) vals[id] = v; return true end,
                    trigger = function(id, v) vals[id] = v; if cbs[id] then cbs[id](v) end end,
                }
            end)()''')
            st[b'options_menu'] = None
            menu_step(good_menu)
            # Save #1 (gen=1) -> writes .pending (since active_path was cfg_path)
            good_menu[b'trigger'](b'astla.target_overlay.discover_radius', 30)
            self.assertTrue(pending_path.exists())
            self.assertIn('generation=1', pending_path.read_text(encoding='utf-8'))
            self.assertIn('end_generation=1', pending_path.read_text(encoding='utf-8'))
            # Save #2 (gen=2) -> rotates back to cfg_path
            good_menu[b'trigger'](b'astla.target_overlay.discover_radius', 20)
            self.assertIn('generation=2', cfg_path.read_text(encoding='utf-8'))
            # Corrupt gen=2 (truncate footer) -> reload must safely recover gen=1 (30)!
            cfg_path.write_text('generation=2\ndiscover_radius=20\n', encoding='utf-8')
            st[b'disk_options'] = None
            st[b'options_menu'] = None
            menu_step(good_menu)
            self.assertEqual(int(st[b'options'][b'discover_radius']), 30)
            st[b'config_path'] = None

    def test_custom_map_keybind_parsing(self):
        parse_binds = self.mod[b'_parse_map_keybinds']
        # 1. Default when file is missing or only has top-level Map = { ZoomIn = [...] }
        cfg_default = b'// comment\nMap = {\n\tZoomIn = [ { trigger = "Hold" device_type = "PadDS" input = "R1" } ]\n}\n'
        b0 = parse_binds(cfg_default)
        self.assertEqual(b0[1][b'dev'], b'key')
        self.assertEqual(b0[1][b'input'], b'tab')
        self.assertEqual(b0[1][b'trigger'], b'Press')

        # 2. Custom keyboard keybind with Hold trigger + PadDS TouchPad entry both parsed
        cfg_key = b'''
        Avatar = {
            Map = [
                { trigger = "Press" device_type = "PadDS" input = "TouchPad" }
                { trigger = "Hold" device_type = "Keyboard" input = "m" }
            ]
        }
        '''
        b1 = parse_binds(cfg_key)
        self.assertEqual(b1[1][b'dev'], b'pad')
        self.assertEqual(b1[1][b'input'], b'TouchPad')
        self.assertEqual(b1[2][b'dev'], b'key')
        self.assertEqual(b1[2][b'input'], b'm')
        self.assertEqual(b1[2][b'trigger'], b'Hold')

        # 3. Custom mouse side button keybind
        cfg_mouse = b'General = { Map = [ { trigger = "Tap" device_type = "Mouse" input = "MouseButton4" } ] }'
        b2 = parse_binds(cfg_mouse)
        self.assertEqual(b2[1][b'dev'], b'mouse')
        self.assertEqual(b2[1][b'input'], b'MouseButton4')
        self.assertEqual(b2[1][b'trigger'], b'Tap')

    def test_hud_geometry_and_game_settings_parsing(self):
        parse_hud = self.mod[b'_parse_game_hud_settings']
        geom = self.mod[b'_compute_minimap_geometry']
        st = self.mod[b'_state']

        cfg = b'hud_curve = 0.5\nhud_scale = 0.85\nhud_offset = 1\nhud_map_position = 1\n'
        parsed = parse_hud(cfg)
        self.assertEqual(int(parsed[b'hud_curve']), 50)
        self.assertEqual(int(parsed[b'hud_scale']), 85)
        self.assertEqual(int(parsed[b'hud_offset']), 100)
        self.assertTrue(bool(parsed[b'hud_map_center']))

        # 1. Default 16:9 bottom-right (hud_scale=100, hud_offset=0, center=false)
        st[b'options'][b'hud_map_center'] = False
        st[b'options'][b'hud_scale'] = 100
        st[b'options'][b'hud_offset'] = 0
        cx, cy, r, k = geom(1920.0, 1080.0)
        self.assertAlmostEqual(float(cx), 1672.0, places=3)
        self.assertAlmostEqual(float(cy), 816.0, places=3)
        self.assertAlmostEqual(float(r), 224.0, places=3)
        self.assertAlmostEqual(float(k), 1.0, places=4)

        # 2. Ultrawide 21:9 (sw=2520) with hud_offset=100 pulls right edge inward by 300px
        st[b'options'][b'hud_offset'] = 100
        cx_uw, cy_uw, r_uw, k_uw = geom(2520.0, 1080.0)
        self.assertAlmostEqual(float(cx_uw), 2520.0 - 300.0 - 248.0, places=3)
        self.assertAlmostEqual(float(cy_uw), 816.0, places=3)
        self.assertAlmostEqual(float(r_uw), 224.0, places=3)
        self.assertAlmostEqual(float(k_uw), 1.0, places=4)

        # 3. Centered large map mode (hud_map_position == 1): (sw/2, sh/2), radius 324px
        st[b'options'][b'hud_map_center'] = True
        cx_c, cy_c, r_c, k_c = geom(2520.0, 1080.0)
        self.assertAlmostEqual(float(cx_c), 1260.0, places=3)
        self.assertAlmostEqual(float(cy_c), 540.0, places=3)
        self.assertAlmostEqual(float(r_c), 324.0, places=3)
        self.assertAlmostEqual(float(k_c), 1.0, places=4)

        # 4. Narrow aspect 16:10 (2560x1600 / 1680x1050 -> sw=1728, sh=1080): k = 0.90
        st[b'options'][b'hud_map_center'] = False
        st[b'options'][b'hud_offset'] = 0
        cx_1610, cy_1610, r_1610, k_1610 = geom(1728.0, 1080.0)
        self.assertAlmostEqual(float(k_1610), 0.9, places=4)
        self.assertAlmostEqual(float(cx_1610), 1728.0 - 248.0 * 0.9, places=3)
        self.assertAlmostEqual(float(cy_1610), 1080.0 - 264.0 * 0.9, places=3)
        self.assertAlmostEqual(float(r_1610), 224.0 * 0.9, places=3)

        # 5. Narrow aspect 4:3 (sw=1440, sh=1080): k = 0.75
        cx_43, cy_43, r_43, k_43 = geom(1440.0, 1080.0)
        self.assertAlmostEqual(float(k_43), 0.75, places=4)
        self.assertAlmostEqual(float(cx_43), 1440.0 - 248.0 * 0.75, places=3)
        self.assertAlmostEqual(float(cy_43), 1080.0 - 264.0 * 0.75, places=3)
        self.assertAlmostEqual(float(r_43), 224.0 * 0.75, places=3)

        # Restore defaults
        st[b'options'][b'hud_map_center'] = False
        st[b'options'][b'hud_scale'] = 100
        st[b'options'][b'hud_offset'] = 0

    def test_static_dead_masks_and_anim_thresholds(self):
        inspect = self.mod[b'_inspect_unit_meshes']
        st = self.mod[b'_state']
        st[b'mission_time'] = 0.5  # fresh SOS join (before 3s dynamic baseline)

        def make_sr(mesh_hashes, l0=0):
            tbl = self.lua.table_from(mesh_hashes)
            return self.lua.eval('''(function(hashes, l0)
                return {
                    Unit = {
                        has_animation_state_machine = function() return true end,
                        animation_get_state = function() return l0 end,
                        num_meshes = function() return #hashes end,
                        mesh = function(_, i) return i end,
                    },
                    Mesh = {
                        visibility = function() return true end,
                        name = function(i) return hashes[i] end,
                    },
                }
            end)''')(tbl, l0)

        # 1. Colony large fabricator exact rubble Mesh.name hash -> instant SOS recognition
        _, dead1 = inspect(make_sr([-446574182]), 1, b'colony_cyborg_spawner', 10.0, 20.0, False)
        _, live1 = inspect(make_sr([1221816315]), 2, b'colony_cyborg_spawner', 10.0, 20.0, False)
        self.assertTrue(bool(dead1))
        self.assertFalse(bool(live1))

        # 2. Standard bot fabricator animation L0 >= 3 -> instant SOS recognition
        _, dead2 = inspect(make_sr([1111], 3), 3, b'cyborg_spawner_factory', 10.0, 20.0, False)
        _, live2 = inspect(make_sr([1111], 1), 4, b'cyborg_spawner_factory', 10.0, 20.0, False)
        self.assertTrue(bool(dead2))
        self.assertFalse(bool(live2))

        # 3. Illuminate warp ship & bug nest exact rubble Mesh.name hashes
        _, dead3 = inspect(make_sr([1598015127]), 5, b'il_encounter_ship_landed', 10.0, 20.0, False)
        _, dead4 = inspect(make_sr([1718780993]), 6, b'bug_spawner_medium_01', 10.0, 20.0, False)
        _, dead5 = inspect(make_sr([-561984569]), 7, b'bug_spawner_large_01', 10.0, 20.0, False)
        _, dead6 = inspect(make_sr([829991945]), 8, b'cy_jammer_base', 10.0, 20.0, False)
        _, dead7 = inspect(make_sr([452566699]), 9, b'cy_bio_processor', 10.0, 20.0, True)
        _, live_silo = inspect(make_sr([1718780993]), 10, b'cy_uranium_silo', 10.0, 20.0, True)
        self.assertTrue(bool(dead3))
        self.assertTrue(bool(dead4))
        self.assertTrue(bool(dead5))
        self.assertTrue(bool(dead6))
        self.assertTrue(bool(dead7))
        self.assertFalse(bool(live_silo))

    def test_silo_explosion_event_filtering(self):
        rec_exp = self.mod[b'_record_explosion']
        is_dead = self.mod[b'_is_unit_destroyed']
        st = self.mod[b'_state']
        st[b'destroyed_units'] = self.lua.table_from({})
        st[b'destroyed_spots'] = self.lua.table_from({})
        st[b'silo_spots'] = self.lua.table_from([
            self.lua.table_from({b'x': 149.8, b'y': 117.8}),
            self.lua.table_from({b'x': 123.7, b'y': 84.2}),
        ])
        st[b'accum'] = 0.0
        sr = self.lua.eval('{ Unit = { id = function() return 0 end } }')

        # 1. Weapon/stratagem explosion (has source_type) at exact silo pos -> ignored
        rec_exp(self.lua.eval('{ source_type = 12345, position = { x = 149.8, y = 117.8, z = 4.5 } }'))
        self.assertFalse(bool(is_dead(sr, 1, 149.8, 117.8, b'destroy')))
        self.assertEqual(float(st[b'accum']), 0.0)

        # 2. Sourceless explosion 5m / 1m / 0.20m away -> ignored (must be <= 0.05m exact center)
        rec_exp(self.lua.eval('{ position = { x = 154.8, y = 117.8, z = 4.5 } }'))
        rec_exp(self.lua.eval('{ position = { x = 150.8, y = 117.8, z = 4.5 } }'))
        rec_exp(self.lua.eval('{ position = { x = 150.0, y = 117.8, z = 4.5 } }'))
        self.assertFalse(bool(is_dead(sr, 1, 149.8, 117.8, b'destroy')))

        # 2b. Weapon/structure blast at silo center with source_id -> ignored
        rec_exp(self.lua.eval('{ source_id = 788, position = { x = 149.8, y = 117.8, z = 4.7 } }'))
        self.assertFalse(bool(is_dead(sr, 1, 149.8, 117.8, b'destroy')))

        # 3. Sourceless silo level-0 destruction explosion at silo center (any owner_name)
        rec_exp(self.lua.eval('{ position = { x = 149.8, y = 117.8, z = 4.5 } }'))
        self.assertTrue(bool(is_dead(sr, 1, 149.8, 117.8, b'destroy')))
        self.assertFalse(bool(is_dead(sr, 2, 123.7, 84.2, b'destroy')))
        self.assertGreaterEqual(float(st[b'accum']), 2.0)

        # 4. Player- or enemy-triggered silo self-destruction blast (nil source_type/source_id, d=0.00m)
        st[b'accum'] = 0.0
        rec_exp(self.lua.eval('{ owner_name = "tank_turret_rocketlauncher", position = { x = 123.7, y = 84.2, z = 4.5 } }'))
        self.assertTrue(bool(is_dead(sr, 2, 123.7, 84.2, b'destroy')))
        self.assertGreaterEqual(float(st[b'accum']), 2.0)

    def test_gamepad_zoom_dpad_pan_and_vehicle_map_bind(self):
        parse_binds = self.mod[b'_parse_map_keybinds']
        poll_inputs = self.mod[b'_poll_map_inputs']
        poll_veh = self.mod[b'_poll_vehicle_map_binds']
        st = self.mod[b'_state']

        # 1. parse_map_keybinds parses PadXBOX and PadDS entries
        cfg = b'''Avatar = {
            Map = [
                { device_type = "PadXBOX" input = "XboxBack" trigger = "Tap" }
                { device_type = "PadDS" input = "Touchpad" trigger = "Tap" }
                { device_type = "Keyboard" input = "tab" trigger = "Press" }
            ]
        }'''
        binds = list(parse_binds(cfg).values())
        devs = [b[b'dev'] for b in binds]
        self.assertEqual(devs, [b'pad', b'pad', b'key'])

        # 2. Build mock Xbox Pad1 matching live F9 button indices
        pad_sr = self.lua.eval('''(function()
            local btns = {}
            local pressed_map = {}
            local map = { d_up=0, d_down=1, d_left=2, d_right=3, start=4, back=5,
                          left_shoulder=8, right_shoulder=9, b=13 }
            local pad = {
                active = function() return true end,
                button_index = function(n) return map[n] end,
                button = function(i) return btns[i] or 0 end,
                pressed = function(i) return pressed_map[i] == true end,
                _set = function(i, v, p) btns[i] = v; pressed_map[i] = p end,
            }
            return { Pad1 = pad }
        end)()''')
        pad = pad_sr[b'Pad1']

        # Reset zoom & pan state
        st[b'zoom_tier'] = 2
        st[b'scale'] = 1.5
        st[b'zoom_t'] = 1.0
        st[b'pan_active'] = False
        st[b'pan_speed'] = 0.0
        st[b'world_half'] = 399.36
        st[b'mouse_inited'] = True

        # RB (9) zooms in: T2 -> T3
        pad[b'_set'](9, 1.0, True)
        poll_inputs(pad_sr, 0.0, 0.0, 0.016, 0.0, 0.0)
        self.assertEqual(int(st[b'zoom_tier']), 3)
        pad[b'_set'](9, 0.0, False)
        st[b'zoom_t'] = 1.0
        st[b'scale'] = 3.0

        # Holding LB (8) continuously zooms out T3 -> T2 -> T1 as each animation completes
        pad[b'_set'](8, 1.0, False)
        poll_inputs(pad_sr, 0.0, 0.0, 0.016, 0.0, 0.0)
        self.assertEqual(int(st[b'zoom_tier']), 2)
        st[b'zoom_t'] = 1.0
        st[b'scale'] = 1.5
        poll_inputs(pad_sr, 0.0, 0.0, 0.016, 0.0, 0.0)
        self.assertEqual(int(st[b'zoom_tier']), 1)
        pad[b'_set'](8, 0.0, False)
        st[b'zoom_tier'] = 2
        st[b'zoom_t'] = 1.0
        st[b'scale'] = 1.5

        # D-Pad Right (3) + Up (0) pans East (+X) and North (+Y) without RMB
        pad[b'_set'](3, 1.0, False)
        pad[b'_set'](0, 1.0, False)
        for _ in range(15):
            poll_inputs(pad_sr, 10.0, 20.0, 0.016, 0.0, 0.0)
        self.assertTrue(bool(st[b'pan_active']))
        self.assertGreater(float(st[b'cursor_target_x']), 10.0)
        self.assertGreater(float(st[b'cursor_target_y']), 20.0)
        self.assertAlmostEqual(float(st[b'pan_speed']), 500.0, delta=1.0)
        pad[b'_set'](3, 0.0, False)
        pad[b'_set'](0, 0.0, False)

        # 3. Vehicle map toggle via Pad1 Back (5)
        st[b'veh_map_open'] = False
        st[b'map_binds'] = self.lua.table_from([
            self.lua.table_from({b'dev': b'pad', b'idx': 5, b'trigger': b'Tap', b'was_down': False}),
        ])
        pad[b'_set'](5, 1.0, True)
        poll_veh(pad_sr)
        self.assertTrue(bool(st[b'veh_map_open']))
        pad[b'_set'](5, 0.0, False)
        poll_veh(pad_sr)
        pad[b'_set'](5, 1.0, True)
        poll_veh(pad_sr)
        self.assertFalse(bool(st[b'veh_map_open']))
        pad[b'_set'](5, 0.0, False)

        # 4. Pause menu toggle via Pad1 Start (4) and close via B (13)
        upd_esc = self.mod[b'_update_esc_menu_state']
        st[b'esc_open'] = False
        st[b'prev_wrist_open'] = False
        # Pressing Start while map is closed does not set esc_open
        pad[b'_set'](4, 1.0, True)
        upd_esc(pad_sr, False)
        self.assertFalse(bool(st[b'esc_open']))
        pad[b'_set'](4, 0.0, False)
        upd_esc(pad_sr, True)
        # Pressing Start while map is open hides overlay (esc_open = true)
        pad[b'_set'](4, 1.0, True)
        upd_esc(pad_sr, True)
        self.assertTrue(bool(st[b'esc_open']))
        pad[b'_set'](4, 0.0, False)
        upd_esc(pad_sr, True)
        # Pressing Start again resumes overlay (esc_open = false)
        pad[b'_set'](4, 1.0, True)
        upd_esc(pad_sr, True)
        self.assertFalse(bool(st[b'esc_open']))
        pad[b'_set'](4, 0.0, False)
        upd_esc(pad_sr, True)
        # Pressing Start then B (13) also closes esc_open
        pad[b'_set'](4, 1.0, True)
        upd_esc(pad_sr, True)
        self.assertTrue(bool(st[b'esc_open']))
        pad[b'_set'](4, 0.0, False)
        upd_esc(pad_sr, True)
        pad[b'_set'](13, 1.0, True)
        upd_esc(pad_sr, True)
        self.assertFalse(bool(st[b'esc_open']))
        pad[b'_set'](13, 0.0, False)

    def test_follow_player_border_return_clamp(self):
        st = self.mod[b'_state']
        step_clamp = self.mod[b'_step_follow_player_clamp']
        center = self.mod[b'_compute_map_center']

        st[b'world_half'] = 400.0
        st[b'scale'] = 1.5
        st[b'zoom_t'] = 1.0
        st[b'pan_active'] = False
        st[b'center_rel_x'] = 0.0
        st[b'center_rel_y'] = 0.0
        st[b'cur_rel_x'] = 0.0
        st[b'cur_rel_y'] = 0.0

        # max_c = 400 - 224/1.5 = 250.6667
        max_c = 400.0 - 224.0 / 1.5
        # 1. Walk past max_c to x=300 -> center clamped to max_c, center_rel_x = max_c - 300
        step_clamp(300.0, 0.0)
        cx, cy, _ = center(300.0, 0.0)
        self.assertAlmostEqual(cx, max_c, places=2)
        self.assertAlmostEqual(float(st[b'center_rel_x']), max_c - 300.0, places=2)

        # 2. Walk back inward to x=200 without panning -> native keeps center_rel_x offset!
        step_clamp(200.0, 0.0)
        cx, cy, _ = center(200.0, 0.0)
        self.assertAlmostEqual(cx, 200.0 + (max_c - 300.0), places=2)
        self.assertAlmostEqual(float(st[b'cur_rel_x']), 0.0, places=2)

        # 3. Zooming snaps center_rel back to cur_rel (matching native 0x18ac888)
        st[b'zoom_t'] = 0.5
        step_clamp(200.0, 0.0)
        cx, cy, _ = center(200.0, 0.0)
        self.assertAlmostEqual(cx, 200.0, places=2)

        # 4. Reset state cleanly for subsequent tests
        st[b'zoom_t'] = 1.0
        st[b'center_rel_x'] = 0.0
        st[b'center_rel_y'] = 0.0
        st[b'cur_rel_x'] = 0.0
        st[b'cur_rel_y'] = 0.0

    def test_mod_manager_zip_package_format(self):
        import json, re, struct, zipfile
        mod_src = (ROOT / 'mdl3-v2' / 'mod.lua').read_bytes()
        m = re.search(rb"local\s+VERSION\s*=\s*'([^']+)'", mod_src)
        self.assertIsNotNone(m)
        version = m.group(1).decode('utf-8')
        zip_path = ROOT / 'mdl3-v2' / 'dist' / f'Target-Overlay-{version}-MDL3.zip'
        self.assertTrue(zip_path.exists(), f'Missing release zip: {zip_path}')
        with zipfile.ZipFile(zip_path, 'r') as zf:
            self.assertIsNone(zf.testzip())
            names = set(zf.namelist())
            for req in (
                'manifest.json',
                'Addon/9ba626afa44a3aa3.patch_0',
                'Addon/9ba626afa44a3aa3.patch_0.stream',
                'Addon/9ba626afa44a3aa3.patch_0.gpu_resources',
                'README.md',
            ):
                self.assertIn(req, names)
            manifest = json.loads(zf.read('manifest.json').decode('utf-8'))
            self.assertEqual(manifest['Version'], 1)
            self.assertNotEqual(manifest['Guid'], 'ad42316a-e57c-4aa6-a4ec-987ce39de584')
            self.assertEqual(manifest['Options'][0]['Include'], ['Addon'])
            patch = zf.read('Addon/9ba626afa44a3aa3.patch_0')
            magic, type_cnt, item_cnt = struct.unpack_from('<III', patch, 0)
            self.assertEqual((magic, type_cnt, item_cnt), (0xF0000011, 1, 1))
            src_len, ver = struct.unpack_from('<II', patch, 192)
            self.assertEqual(ver, 2)
            expected_src = mod_src.replace(b'local IS_PACKED_ADDON = false', b'local IS_PACKED_ADDON = true', 1)
            self.assertEqual(patch[200 : 200 + src_len], expected_src)

    def test_mission_mode_and_state_reset_across_missions(self):
        # Simulate finishing a Horde mission, returning to ship, then entering a new mission.
        self.lua.execute(
            b'''
            local mod = ...
            local st = mod._state
            st.config_path = ''
            mod.on_enable()
            _G.HD2Data = {
                mission = function() return { in_mission = true } end,
                ready = function() return false end,
            }
            local world = {}
            _G.stingray = {
                Application = { main_world = function() return world end },
                World = {
                    num_units = function() return 500 end,
                    units_by_resource = function() return {} end,
                },
                IdString64 = { from_hex = function(h) return h end },
                Unit = { alive = function() return false end },
            }
            -- Frame 1: enter Mission 1, simulate Horde mode + leftover markers/silos
            mod.on_update(nil, 0.016)
            st.mission_mode = 'Horde'
            st.silo_spots = { { x = 10, y = 20 } }
            st.markers = { { x = 10, y = 20, kind = 'destroy' } }
            st.holo_est_half = 127
            st.world_est_half = 127
            st.accum = 0.2

            -- Leave Mission 1 -> back on ship
            _G.HD2Data.mission = function() return { in_mission = false } end
            mod.on_update(nil, 0.016)
            assert(st.in_mission == false, 'expected in_mission=false on ship')
            assert(st.mission_mode == nil, 'mission_mode must be cleared when leaving mission')

            -- Enter Mission 2 -> stale markers/silos/estimates must be cleared & immediate scan armed
            _G.HD2Data.mission = function() return { in_mission = true } end
            st.accum = 0.1
            mod.on_update(nil, 0.016)
            assert(st.in_mission == true)
            assert(#st.silo_spots == 0, 'silo_spots must reset on new mission')
            assert(#st.markers == 0, 'markers must reset on new mission')
            assert(st.holo_est_half == nil and st.world_est_half == nil)
            ''',
            self.mod,
        )

    def test_zero_hd2data_objective_proximity_discovery(self):
        # Without HD2Data, is_objective_discovered must still work via camera-fallback player_info.
        near_hit, far_hit = self.lua.execute(
            b'''
            local mod = ...
            local st = mod._state
            st.config_path = ''
            mod.on_enable()
            _G.HD2Data = nil
            local p_unit = { id = 77 }
            local sr = {
                Vector3 = {
                    x = function(v) return v[1] end,
                    y = function(v) return v[2] end,
                    z = function(v) return v[3] end,
                },
                Matrix4x4 = {
                    translation = function() return { 100.0, 197.0, 2.0 } end,
                    forward = function() return { 0.0, 1.0, 0.0 } end,
                },
                World = {
                    debug_camera_pose = function() return {} end,
                    units_by_resource = function(_, id) return { p_unit } end,
                },
                IdString64 = { from_hex = function(h) return h end },
                Unit = {
                    alive = function() return true end,
                    world_position = function() return { 100.0, 200.0, 0.0 } end,
                    id = function() return 77 end,
                },
            }
            local far_d = mod._is_objective_discovered(180.0, 200.0, sr, {})
            local near_d = mod._is_objective_discovered(110.0, 200.0, sr, {})
            return near_d, far_d
            ''',
            self.mod,
        )
        self.assertTrue(near_hit)
        self.assertFalse(far_hit)

    def test_bracket_keys_enforce_min_scale_on_small_map_tier2(self):
        sc_after = self.lua.execute(
            b'''
            local mod = ...
            local st = mod._state
            st.config_path = ''
            mod.on_enable()
            st.world_half = 130.0
            st.zoom_tier = 2
            st.scale = 224.0 / 130.0
            st.zoom_to = st.scale
            st.zoom_t = 1.0
            local sr = {
                Keyboard = {
                    button_index = function(k) return k end,
                    pressed = function(k) return k == '[' end,
                },
            }
            mod._poll_map_inputs(sr, 0, 0, 0.016, 0, 0)
            return st.scale
            ''',
            self.mod,
        )
        self.assertAlmostEqual(sc_after, 224.0 / 125.0, places=4)

    def test_wrist_layers_unpack_and_vehicle_detection(self):
        open_stand, open_prone, closed, in_veh = self.lua.execute(
            b'''
            local mod = ...
            local st = mod._state
            st.config_path = ''
            mod.on_enable()
            local anim_l9, anim_l10, anim_l11, anim_l13, anim_l27 = 0, 0, 0, 3, 2
            local function make_layers()
                return 0,0,0,0,0,0,0,0,0, anim_l9, anim_l10, anim_l11, 0, anim_l13,
                       0,0,0,0,0,0,0,0,0,0,0,0,0, anim_l27
            end
            local p_unit = {}
            local world = {}
            _G.HD2Data = {
                mission = function() return { in_mission = true } end,
                ready = function() return true end,
                player = function() return { position = { x = 10, y = 20 }, unit = 1, alive = true } end,
            }
            _G.stingray = {
                Application = { main_world = function() return world end },
                World = {
                    num_units = function() return 500 end,
                    units_by_resource = function(_, id)
                        if id == '4d1c334d294dfa97' then return { p_unit } end
                        return {}
                    end,
                },
                IdString64 = { from_hex = function(h) return h end },
                Unit = {
                    alive = function() return true end,
                    id = function() return 1 end,
                    has_animation_state_machine = function() return true end,
                    animation_get_state = function() return make_layers() end,
                },
                Keyboard = {
                    button_index = function(k) return k end,
                    pressed = function(k) return k == 'tab' and anim_l13 == 50 end,
                    button = function() return 0 end,
                },
            }
            -- Standing wrist open (L11=5, L27=5)
            anim_l11, anim_l27 = 5, 5
            mod.on_update(nil, 0.016)
            local r_stand = st.map_open
            -- Prone wrist open (L11=8, L27=5)
            anim_l11, anim_l27 = 8, 5
            mod.on_update(nil, 0.016)
            local r_prone = st.map_open
            -- Closed (L27=2)
            anim_l27 = 2
            mod.on_update(nil, 0.016)
            local r_closed = st.map_open
            -- Vehicle mode (L9=294, L10=688, L13=50) + Tab toggle
            anim_l9, anim_l10, anim_l13, anim_l27 = 294, 688, 50, 2
            mod.on_update(nil, 0.016)
            local r_veh = st.map_open
            return r_stand, r_prone, r_closed, r_veh
            ''',
            self.mod,
        )
        self.assertTrue(open_stand)
        self.assertTrue(open_prone)
        self.assertFalse(closed)
        self.assertTrue(in_veh)

    def test_blackbox_kind_briefcase_uses_blackbox_node(self):
        mx, my = self.lua.execute(
            b'''
            local mod = ...
            local st = mod._state
            st.config_path = ''
            mod.on_enable()
            local briefcase_u = {}
            local world = {}
            _G.HD2Data = {
                mission = function() return { in_mission = true } end,
                ready = function() return false end,
            }
            _G.stingray = {
                Application = { main_world = function() return world end },
                World = {
                    num_units = function() return 500 end,
                    units_by_resource = function(_, id)
                        if id == '90001feac563d6a1' then return { briefcase_u } end
                        return {}
                    end,
                },
                IdString64 = { from_hex = function(h) return h end },
                IdString32 = { from_hex = function(h) return h end },
                Vector3 = {
                    x = function(v) return v[1] end,
                    y = function(v) return v[2] end,
                    z = function(v) return v[3] end,
                },
                Unit = {
                    alive = function() return true end,
                    has_node = function(_, nid) return nid == '3c9e8cfd' end,
                    node = function(_, nid) return 99 end,
                    world_position = function(_, idx)
                        if idx == 99 then return { 123.0, -45.0, 0.0 } end
                        return { 0.0, 0.0, 0.0 }
                    end,
                    num_meshes = function() return 1 end,
                    mesh = function() return {} end,
                },
                Mesh = {
                    visibility = function() return true end,
                    name = function() return 12345 end,
                },
            }
            mod.on_update(nil, 0.016)
            assert(#st.markers == 1, 'expected 1 briefcase marker')
            return st.markers[1].x, st.markers[1].y
            ''',
            self.mod,
        )
        self.assertAlmostEqual(mx, 123.0, places=2)
        self.assertAlmostEqual(my, -45.0, places=2)

    def test_network_tower_dish_intact_with_debris_mesh_is_not_hidden(self):
        # Intact cy_network_tower_dish may report debris meshes as Mesh.visibility==true via visibility groups.
        cnt, kind = self.lua.execute(
            b'''
            local mod = ...
            local st = mod._state
            st.config_path = ''
            mod.on_enable()
            local dish1, dish2 = { x = -80.0, y = -108.0 }, { x = -82.0, y = -109.0 }
            local world = {}
            _G.HD2Data = {
                mission = function() return { in_mission = true } end,
                ready = function() return false end,
            }
            _G.stingray = {
                Application = { main_world = function() return world end },
                World = {
                    num_units = function() return 500 end,
                    units_by_resource = function(_, id)
                        if id == 'dbeec18f32bd0f0d' then return { dish1, dish2 } end
                        return {}
                    end,
                },
                IdString64 = { from_hex = function(h) return h end },
                Vector3 = {
                    x = function(v) return v[1] end,
                    y = function(v) return v[2] end,
                    z = function(v) return v[3] end,
                },
                Unit = {
                    alive = function() return true end,
                    world_position = function(u) return { u.x, u.y, 0.0 } end,
                    num_meshes = function() return 2 end,
                    mesh = function(_, i) return i end,
                },
                Mesh = {
                    visibility = function() return true end,
                    name = function(m) return (m == 1) and -1837081731 or 989167889 end,
                },
            }
            mod.on_update(nil, 0.016)
            return #st.markers, (#st.markers > 0 and st.markers[1].kind or '')
            ''',
            self.mod,
        )
        self.assertEqual(cnt, 1)
        self.assertEqual(kind, b'destroy')

    def test_sssd_inserted_into_upload_dropoff_within_2_5m_is_hidden(self):
        # carry_data within 2.5m of delivery_drop_off_upload (bb2570afa4c767d8) or
        # colony upload dropoff (b129d3311a58ea88) must be hidden; distant carry_data stays visible.
        cnt, mx, my = self.lua.execute(
            b'''
            local mod = ...
            local st = mod._state
            st.config_path = ''
            mod.on_enable()
            local sssd_inserted1 = { x = -186.4, y = 11.5 }
            local sssd_inserted2 = { x = -65.6,  y = 61.4 }
            local sssd_free      = { x = 76.4,   y = -11.5 }
            local dropoff1       = { x = -185.0, y = 12.8 } -- ~1.91m from sssd_inserted1
            local dropoff2       = { x = -65.6,  y = 61.6 } -- 0.2m from sssd_inserted2 (live F9)
            local world = {}
            _G.HD2Data = {
                mission = function() return { in_mission = true } end,
                ready = function() return false end,
            }
            _G.stingray = {
                Application = { main_world = function() return world end },
                World = {
                    num_units = function() return 500 end,
                    units_by_resource = function(_, id)
                        if id == 'f41432892465c5fd' then return { sssd_inserted1, sssd_inserted2, sssd_free } end
                        if id == 'bb2570afa4c767d8' then return { dropoff1 } end
                        if id == 'b129d3311a58ea88' then return { dropoff2 } end
                        return {}
                    end,
                },
                IdString64 = { from_hex = function(h) return h end },
                Vector3 = {
                    x = function(v) return v[1] end,
                    y = function(v) return v[2] end,
                    z = function(v) return v[3] end,
                },
                Unit = {
                    alive = function() return true end,
                    world_position = function(u) return { u.x, u.y, 0.0 } end,
                    num_meshes = function() return 1 end,
                    mesh = function() return 1 end,
                },
                Mesh = {
                    visibility = function() return true end,
                    name = function() return 42 end,
                },
            }
            mod.on_update(nil, 0.016)
            return #st.markers, (#st.markers > 0 and st.markers[1].x or 0), (#st.markers > 0 and st.markers[1].y or 0)
            ''',
            self.mod,
        )
        self.assertEqual(cnt, 1)
        self.assertAlmostEqual(mx, 76.4, places=1)
        self.assertAlmostEqual(my, -11.5, places=1)


if __name__ == '__main__':
    unittest.main(verbosity=2)
