#!/usr/bin/env python3
"""Stop unreferenced production media or missing assets from shipping in Jax Buffer."""
import json
import re
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "Sources" / "JaxBufferApp"
RESOURCES = APP / "Resources"


def strings(node):
    if isinstance(node, str):
        yield node
    elif isinstance(node, dict):
        for value in node.values():
            yield from strings(value)
    elif isinstance(node, list):
        for value in node:
            yield from strings(value)


def validate(pack):
    manifest = json.loads((pack / "pack.json").read_text())
    expected = set(manifest.get("audioFiles", {}).values())
    root = APP.parents[1]
    for form in (pack / "forms").glob("*.json"):
        for value in strings(json.loads(form.read_text())):
            if value.endswith(".webp"):
                expected.add("images/" + value)

    if pack.name == "default_naiwa":
        # Some clips and 3D prop assets are referenced directly in native Swift sources.
        for source in (
            APP / "NativeHost" / "StageAdapters.swift",
            APP / "NativeHost" / "PetAutonomyController.swift",
            APP / "NativeHost" / "NativeAudioPlayer.swift",
            APP / "Capabilities" / "BufferChargeCapabilityModule.swift",
            APP / "Capabilities" / "WellnessReminderCapabilityModule.swift",
            root / "Packages" / "PetCore" / "Sources" / "PetCore" / "DigitalHuman" / "FeedingAdapters.swift",
        ):
            code = source.read_text()
            for asset in re.findall(r'"(clips/[^"]+?\.webp|props/[^"]+?\.png|audio/foley/[^"]+?\.wav)"', code):
                expected.add("images/" + asset if asset.startswith(("clips/", "props/")) else asset)
    else:
        # Plugin packs may also reference dedicated VFX overlays via `plugin://<pack.name>/...` URIs in Swift.
        pattern = re.compile(
            r'"plugin://' + re.escape(pack.name) + r'/(clips/[^"]+?\.webp|props/[^"]+?\.png|audio/[^"]+?\.wav)"'
        )
        for source in (
            APP / "NativeHost" / "LayeredPetView.swift",
            APP / "Capabilities" / "BufferChargeCapabilityModule.swift",
        ):
            if source.exists():
                for asset in pattern.findall(source.read_text()):
                    expected.add("images/" + asset if asset.startswith(("clips/", "props/")) else asset)

    actual = {p.relative_to(pack).as_posix() for p in pack.rglob("*")
              if p.is_file() and p.suffix != ".json" and p.name != ".DS_Store"}
    for path in sorted(actual - expected):
        yield f"{pack.name}: unreferenced or non-runtime file {path}"
    for path in sorted(expected - actual):
        yield f"{pack.name}: missing asset {path}"


if __name__ == "__main__":
    packs = [RESOURCES / "BuiltInPacks" / "default_naiwa"]
    packs.extend(p.parent for p in (RESOURCES / "PluginPacks").glob("*/pack.json"))
    errors = [error for pack in packs for error in validate(pack)]
    if errors:
        raise SystemExit("\n".join(errors))
