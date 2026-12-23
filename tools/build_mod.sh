#!/usr/bin/env bash
set -euo pipefail

MOD_NAME="FS22_AutoDirector"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build"
ZIP_PATH="${BUILD_DIR}/${MOD_NAME}.zip"

echo "==> [1/5] Validating XML files..."
for xml in "${ROOT_DIR}/modDesc.xml" "${ROOT_DIR}"/l10n/*.xml "${ROOT_DIR}"/gui/*.xml; do
    xmllint --noout "${xml}"
    echo "    OK: ${xml#${ROOT_DIR}/}"
done

echo "==> [2/5] Running Lua syntax / structural checks..."
if command -v luac >/dev/null 2>&1; then
    for lua_file in $(find "${ROOT_DIR}/scripts" -name "*.lua" | sort); do
        luac -p "${lua_file}"
        echo "    OK (luac): ${lua_file#${ROOT_DIR}/}"
    done
else
    python3 - "${ROOT_DIR}" <<'PY'
import pathlib, re, sys

root = pathlib.Path(sys.argv[1])
lua_files = sorted((root / "scripts").rglob("*.lua"))

for path in lua_files:
    text = path.read_text(encoding="utf-8")
    cleaned = re.sub(r"--\[\[.*?\]\]", "", text, flags=re.S)
    cleaned = re.sub(r"--[^\n]*", "", cleaned)
    cleaned = re.sub(r'"(?:\\.|[^"\\])*"', '""', cleaned)
    cleaned = re.sub(r"'(?:\\.|[^'\\])*'", "''", cleaned)

    parens = cleaned.count("(") - cleaned.count(")")
    braces = cleaned.count("{") - cleaned.count("}")
    brackets = cleaned.count("[") - cleaned.count("]")
    if parens != 0 or braces != 0 or brackets != 0:
        raise SystemExit(f"Delimiter mismatch in {path}: ()={parens} {{}}={braces} []={brackets}")

    tokens = re.findall(r"\b(?:function|if|for|while|repeat|do|then|end|until|elseif)\b", cleaned)
    stack = []
    prev_kw = None
    for tok in tokens:
        if tok in ("function", "if", "for", "while", "repeat"):
            stack.append(tok)
        elif tok == "do":
            if prev_kw not in ("for", "while"):
                stack.append("do")
        elif tok == "end":
            if not stack or stack[-1] == "repeat":
                raise SystemExit(f"Unexpected 'end' in {path} (stack={stack})")
            stack.pop()
        elif tok == "until":
            if not stack or stack[-1] != "repeat":
                raise SystemExit(f"Unexpected 'until' in {path} (stack={stack})")
            stack.pop()
        prev_kw = tok
    if stack:
        raise SystemExit(f"Unclosed block(s) in {path}: {stack}")
    print(f"    OK (static): {path.relative_to(root)}")
PY
fi

echo "==> [3/5] Checking modDesc.xml, l10n, GUI profiles/controls, and network stream symmetry..."
python3 - "${ROOT_DIR}" <<'PY'
import pathlib, re, sys, xml.etree.ElementTree as ET

root = pathlib.Path(sys.argv[1])
mod_desc = ET.parse(root / "modDesc.xml").getroot()

dv = mod_desc.attrib.get("descVersion")
assert dv == "80", f"Expected descVersion 80, got {dv}"
icon = mod_desc.findtext("iconFilename")
assert icon and (root / icon).is_file(), f"Missing iconFilename: {icon}"
source_files = [sf.attrib["filename"] for sf in mod_desc.findall(".//extraSourceFiles/sourceFile")]
for fn in source_files:
    assert (root / fn).is_file(), f"Missing sourceFile: {fn}"

# l10n symmetry
br = {e.attrib["k"] for e in ET.parse(root / "l10n/l10n_br.xml").findall(".//e")}
en = {e.attrib["k"] for e in ET.parse(root / "l10n/l10n_en.xml").findall(".//e")}
assert br == en, f"l10n mismatch: br-en={br-en} en-br={en-br}"

# GUI profiles & screen cross-checks
profiles_xml = ET.parse(root / "gui/guiProfiles.xml").getroot()
defined_profiles = set()
for p in profiles_xml.findall(".//Profile"):
    defined_profiles.add(p.attrib["name"])
    for child in p:
        assert child.tag == "Value" and "name" in child.attrib and "value" in child.attrib, \
            f"Invalid guiProfiles child <{child.tag}> in profile {p.attrib['name']} (FS22 requires <Value name=... value=.../>)"
gui_xml = ET.parse(root / "gui/DirectorScreen.xml").getroot()
screen_lua = (root / "scripts/gui/DirectorScreen.lua").read_text(encoding="utf-8")

used_profiles = {el.attrib["profile"] for el in gui_xml.iter() if "profile" in el.attrib}
missing_profiles = sorted(used_profiles - defined_profiles)
assert not missing_profiles, f"Undefined GUI profiles: {missing_profiles}"

onclicks = {el.attrib["onClick"] for el in gui_xml.iter() if "onClick" in el.attrib}
missing_cb = [cb for cb in sorted(onclicks) if f"function ADDirectorScreen:{cb}(" not in screen_lua]
assert not missing_cb, f"Missing onClick callbacks: {missing_cb}"

xml_ids = {el.attrib["id"] for el in gui_xml.iter() if "id" in el.attrib}
m = re.search(r"ADDirectorScreen\.CONTROLS\s*=\s*\{(.*?)\}", screen_lua, flags=re.S)
ctrl_ids = set(re.findall(r'"([^"]+)"', m.group(1)))
missing_ids = sorted(ctrl_ids - xml_ids)
assert not missing_ids, f"Missing XML ids for CONTROLS: {missing_ids}"

l10n_refs = set()
for el in gui_xml.iter():
    for v in el.attrib.values():
        if v.startswith("$l10n_"):
            l10n_refs.add(v[len("$l10n_"):])
missing_l10n = sorted(l10n_refs - br)
assert not missing_l10n, f"Missing l10n keys referenced by GUI: {missing_l10n}"

# Verify all static getText("ad_*") keys used across all Lua scripts exist in l10n
lua_l10n_refs = set()
for p in (root / "scripts").rglob("*.lua"):
    txt = p.read_text(encoding="utf-8")
    for k in re.findall(r'(?:getText|formatText)\(\s*"(ad_[a-zA-Z0-9_]+)"(?!\s*\.\.)', txt):
        lua_l10n_refs.add(k)
missing_lua_l10n = sorted(lua_l10n_refs - br)
assert not missing_lua_l10n, f"Missing l10n keys referenced by Lua: {missing_lua_l10n}"

# Verify all dynamic enum l10n keys exist (STATE, CYCLE, SELL, MODE, ROLES)
const_lua = (root / "scripts/core/Constants.lua").read_text(encoding="utf-8")
for block, prefix in [
    ("STATE_NAMES", "ad_state_"),
    ("CYCLE_NAMES", "ad_cycle_"),
    ("SELL_NAMES", "ad_sell_"),
    ("MODE_NAMES", "ad_mode_"),
    ("ROLES", "ad_role_"),
]:
    mb = re.search(rf"{block}\s*=\s*\{{(.*?)\}}", const_lua, flags=re.S)
    assert mb, f"Could not find {block}"
    for val in re.findall(r'"([A-Z0-9_]+)"', mb.group(1)):
        key = prefix + val
        assert key in br, f"Missing dynamic l10n key: {key}"

# Network stream symmetry in DirectorEvents.lua
events_lua = (root / "scripts/net/DirectorEvents.lua").read_text(encoding="utf-8")
writes = re.findall(r"streamWrite([A-Za-z0-9]+)\(", events_lua)
reads = re.findall(r"streamRead([A-Za-z0-9]+)\(", events_lua)
assert writes == reads, f"Stream symmetry mismatch!\nwrites={writes}\nreads={reads}"

# Dedicated server safety check: ensure g_client is never dereferenced without nil guard
for p in (root / "scripts").rglob("*.lua"):
    txt = p.read_text(encoding="utf-8")
    for idx, line in enumerate(txt.splitlines(), 1):
        if "g_client:" in line:
            ctx = "\n".join(txt.splitlines()[max(0, idx-3):idx])
            assert "g_client ~= nil" in ctx, f"Unguarded g_client in {p.relative_to(root)}:{idx}"

print(f"    OK: descVersion={dv}, {len(source_files)} scripts, {len(br)} l10n keys, {len(used_profiles)} GUI profiles, {len(onclicks)} callbacks, {len(ctrl_ids)} controls, {len(writes)} symmetric stream fields")
PY

echo "==> [4/5] Packaging ${ZIP_PATH}..."
mkdir -p "${BUILD_DIR}"
rm -f "${ZIP_PATH}"
(
    cd "${ROOT_DIR}"
    zip -r -q "${ZIP_PATH}" modDesc.xml icon_autoDirector.png l10n gui scripts
)

echo "==> [5/5] Verifying ZIP archive structure..."
unzip -l "${ZIP_PATH}" | awk '{print $4}' | grep -qx "modDesc.xml" || {
    echo "ERROR: modDesc.xml not found at zip root!"
    exit 1
}

echo "==> Build complete: ${ZIP_PATH} ($(du -h "${ZIP_PATH}" | awk '{print $1}'))"
