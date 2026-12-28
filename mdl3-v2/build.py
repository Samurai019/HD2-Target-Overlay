"""Release packager for Target Overlay 2.x (MDL3 Pure PUC Lua 5.1 edition).

Performs static safety checks (zero FFI, zero blacklisted Stingray APIs) and
produces a ready-to-install ZIP archive in mdl3-v2/dist/.
"""
from pathlib import Path
import re
import zipfile

V2_ROOT = Path(__file__).resolve().parent
SRC = V2_ROOT / 'mod.lua'
DIST = V2_ROOT / 'dist'

FORBIDDEN_TOKENS = (
    "require('ffi')",
    'require("ffi")',
    'ReadProcessMemory',
    'World.has_data',
    'World.get_data',
    'World.unit_by_name',
    'World.unit_by_id',
    'Unit.has_mesh',
    'Unit.box',
)

README_TEXT = """Target Overlay {version} (MDL3 纯 Lua 5.1 版)
================================================
纯 PUC Lua 5.1 + MDL3.gui + HD2Data，零 FFI，零内存读取。

【安装方法】
1. 确保已安装 MDL3 (3.6+) 与 HD2 Data Hub (0.7.5+)。
2. 将压缩包内的 TargetOverlay2 文件夹解压到：
   %LOCALAPPDATA%\\MDL\\Helldivers2\\Mods\\
   最终路径应为：
   %LOCALAPPDATA%\\MDL\\Helldivers2\\Mods\\TargetOverlay2\\mod.lua
3. 启动游戏后按 ESC -> MDL3 -> 实时 LUA MOD 中勾选启用 Target Overlay 即可。

【主要功能】
- 全图实时标记：虫穴 / 机器人构筑者 / 光能者飞船（红六边形）、追踪虫巢穴（红八角星）、
  未发现支线任务（白方块）、超级货币（亮青蓝三角）、黑匣子（黄斜方块）、勋章（金圆圈）。
- 原版小地图体验同步：站/蹲/趴全姿态开关自动跟随、三档缩放、右键拖动、边缘卡死、
  自动识别不同地图尺寸（400m / 360m / 333m / 300m / 280m / 150m）。
- 智能动态清理：摧毁虫穴/构筑者/废墟建筑自动移除；任意潜兵靠近支线 35 米内自动隐藏白框，
  让位给原版官方蓝色图标。
- 三档按需重绘性能优化：全图/静止 0 Hz，走动 15 Hz，缩放/拖动满帧丝滑。
- ESC -> MDL3 -> MOD 设置 -> Target Overlay 内可自定义全部开关与调试模式（默认关闭）。

【快捷键与建议设置】
- [ / ] ：全图下手动微调地图半径（每次 ±5 米）
- 0     ：重置为自动识别的地图半径
- 推荐游戏设置：鼠标地图灵敏度 1.00，鼠标平滑 开启，鼠标加速 0.00。
"""


def main():
    code = SRC.read_text(encoding='utf-8')
    if not code.startswith('-- HD2-Addon:'):
        raise SystemExit('ERROR: mod.lua must start with -- HD2-Addon:')
    for tok in FORBIDDEN_TOKENS:
        if tok in code:
            raise SystemExit(f'ERROR: forbidden token found in {SRC.name}: {tok}')

    m = re.search(r"local\s+VERSION\s*=\s*'([^']+)'", code)
    if not m:
        raise SystemExit('ERROR: VERSION constant not found')
    version = m.group(1)

    DIST.mkdir(parents=True, exist_ok=True)
    out_zip = DIST / f'Target-Overlay-{version}-MDL3.zip'
    with zipfile.ZipFile(out_zip, 'w', compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr('TargetOverlay2/mod.lua', code.encode('utf-8'))
        zf.writestr('README.txt', README_TEXT.format(version=version).encode('utf-8'))
    print(f'Built {out_zip} ({out_zip.stat().st_size} bytes)')


if __name__ == '__main__':
    main()
