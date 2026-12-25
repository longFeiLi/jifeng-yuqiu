"""Verify the target inputs, group structure and bundled chart before building."""
import json
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
project = json.loads(subprocess.check_output([
    "plutil", "-convert", "json", "-o", "-", str(root / "Rally.xcodeproj/project.pbxproj")
]))
objects = project["objects"]
main = objects[project["rootObject"]]
paths = {}


def walk(key, folder):
    node = objects[key]
    full = folder / node.get("path", "")
    assert key not in paths, f"Repeated group or file {full}"
    paths[key] = full
    if node.get("sourceTree") != "BUILT_PRODUCTS_DIR":
        assert full.exists(), full
    for child in node.get("children", []):
        walk(child, full)


walk(main["mainGroup"], root)
for key in main["targets"]:
    target = objects[key]
    files = {paths[objects[item]["fileRef"]] for phase in target["buildPhases"]
             for item in objects[phase]["files"]}
    phone = target["name"] == "RallyTarget"
    assert ((root / "iPhone/Rotation") in files) == phone
    source = root / ("iPhone" if phone else "AppleWatch")
    assert {f for f in files if f.suffix == ".swift"} == set(source.glob("*.swift")) | set((root / "Shared").glob("*.swift"))
    assert ((root / "iPhone/Charts") in files) == phone
    for cfg in objects[target["buildConfigurationList"]]["buildConfigurations"]:
        settings = objects[cfg]["buildSettings"]
        for setting in ["INFOPLIST_FILE", "CODE_SIGN_ENTITLEMENTS"]:
            if setting in settings:
                assert (root / settings[setting]).is_file()
    print("PASS:", target["name"], sorted(f.name for f in files))
