"""Release packager for Target Overlay 2.x (MDL3 Pure PUC Lua 5.1 edition).

Performs static safety checks (zero FFI, zero blacklisted Stingray APIs),
validates Lua syntax, packs mod.lua into a Stingray 9ba626afa44a3aa3.patch_0
archive, and produces a mod-manager-importable ZIP (Arsenal & HD2ModManager,
Manifest v1) in mdl3-v2/dist/.
"""
import hashlib
import json
import re
import struct
import zipfile
from pathlib import Path

V2_ROOT = Path(__file__).resolve().parent
SRC = V2_ROOT / 'mod.lua'
README_SRC = V2_ROOT / 'README.md'
DIST = V2_ROOT / 'dist'

ARCHIVE_NAME = '9ba626afa44a3aa3.patch_0'
LUA_TYPE = 0xA14E8DFA2CD117E2
V2_GUID = 'f4c82b19-6a3d-4e91-b852-9d71e4c0a32b'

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


def resource_hash(name: str) -> int:
    """Seed-zero MurmurHash64A of a Stingray resource name."""
    data = name.encode('utf-8')
    mask, mix = (1 << 64) - 1, 0xC6A4A7935BD1E995
    value = (len(data) * mix) & mask
    end = (len(data) // 8) * 8
    for (word,) in struct.iter_unpack('<Q', data[:end]):
        word = (word * mix) & mask
        word ^= word >> 47
        value = ((value ^ ((word * mix) & mask)) * mix) & mask
    if data[end:]:
        value = ((value ^ int.from_bytes(data[end:], 'little')) * mix) & mask
    value ^= value >> 47
    value = (value * mix) & mask
    return value ^ (value >> 47)


def pack_lua_patch(addon_name: str, source: bytes) -> bytes:
    """Pack a single HD2-Addon Lua resource into a Stingray .patch_0 archive."""
    payload = struct.pack('<II', len(source), 2) + source
    offset = 192  # (72 header + 32*1 type row + 80*1 item row) aligned to 16
    total = (offset + len(payload) + 15) & ~15
    data = bytearray(total)
    struct.pack_into('<III20sQQ24s', data, 0, 0xF0000011, 1, 1, b'', total, 0, b'')
    struct.pack_into('<IIQIIII', data, 72, 0, 0, LUA_TYPE, 1, 0, 16, 16)
    struct.pack_into(
        '<7Q6I',
        data,
        104,
        resource_hash(addon_name),
        LUA_TYPE,
        offset,
        0,
        0,
        0,
        0,
        len(payload),
        0,
        0,
        16,
        16,
        0,
    )
    data[offset : offset + len(payload)] = payload
    return bytes(data)


def validate_lua_syntax(source: bytes) -> None:
    """Verify Lua 5.1 syntax using lupa if installed."""
    try:
        from lupa.luajit21 import LuaRuntime
    except ImportError:
        print('WARNING: lupa not installed; skipping Lua 5.1 syntax validation!')
        return
    lua = LuaRuntime(encoding=None)
    lua.execute(b'assert(loadstring(...))', source)


def build_package() -> Path:
    code = SRC.read_text(encoding='utf-8')
    first_line = code.splitlines()[0].strip() if code else ''
    if not first_line.startswith('-- HD2-Addon: '):
        raise SystemExit('ERROR: mod.lua first line must be "-- HD2-Addon: mods/..."')
    addon_name = first_line[len('-- HD2-Addon: ') :].strip()

    for tok in FORBIDDEN_TOKENS:
        if tok in code:
            raise SystemExit(f'ERROR: forbidden token found in {SRC.name}: {tok}')

    m = re.search(r"local\s+VERSION\s*=\s*'([^']+)'", code)
    if not m:
        raise SystemExit('ERROR: VERSION constant not found')
    version = m.group(1)

    packed_code = code.replace('local IS_PACKED_ADDON = false', 'local IS_PACKED_ADDON = true', 1)
    source = packed_code.encode('utf-8')
    validate_lua_syntax(source)
    patch_bytes = pack_lua_patch(addon_name, source)

    title = f'Target Overlay {version} (MDL3)'
    description = (
        'Pure PUC Lua 5.1 minimap target overlay for MDL3 (3.6+) + HD2 Data Hub (0.7.5+). '
        'Zero FFI, zero memory reads. Marks outposts, stalker lairs, undiscovered side objectives, '
        'super credits, black boxes, and optional medals with vanilla minimap zoom/pan physics '
        'and smart auto-cleanup. Place MDL3.6 at highest priority (last deployed).'
    )
    manifest = {
        'Version': 1,
        'Guid': V2_GUID,
        'Name': title,
        'Description': description,
        'Options': [
            {
                'Name': f'Target Overlay {version}',
                'Description': description,
                'Include': ['Addon'],
            }
        ],
    }

    DIST.mkdir(parents=True, exist_ok=True)
    out_zip = DIST / f'Target-Overlay-{version}-MDL3.zip'
    with zipfile.ZipFile(out_zip, 'w', compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr('manifest.json', json.dumps(manifest, indent=2, ensure_ascii=False).encode('utf-8'))
        zf.writestr(f'Addon/{ARCHIVE_NAME}', patch_bytes)
        zf.writestr(f'Addon/{ARCHIVE_NAME}.stream', b'')
        zf.writestr(f'Addon/{ARCHIVE_NAME}.gpu_resources', b'')
        if README_SRC.exists():
            zf.writestr('README.md', README_SRC.read_bytes())

    # Round-trip integrity verification
    with zipfile.ZipFile(out_zip, 'r') as zf:
        if zf.testzip() is not None:
            raise SystemExit('ERROR: zip integrity check failed')
        parsed = json.loads(zf.read('manifest.json').decode('utf-8'))
        assert parsed['Version'] == 1 and parsed['Guid'] == V2_GUID
        raw_patch = zf.read(f'Addon/{ARCHIVE_NAME}')
        src_len, ver = struct.unpack_from('<II', raw_patch, 192)
        assert ver == 2 and raw_patch[200 : 200 + src_len] == source

    sha = hashlib.sha256(out_zip.read_bytes()).hexdigest()
    print(f'Built {out_zip} ({out_zip.stat().st_size} bytes, addon={addon_name})')
    print(f'SHA256={sha}')
    return out_zip


def main():
    build_package()


if __name__ == '__main__':
    main()
