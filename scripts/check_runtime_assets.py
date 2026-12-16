#!/usr/bin/env python3
"""Verify a source, exported or staged Jax Buffer asset tree using only Python 3."""
import argparse
import hashlib
import json
import math
import re
import struct
import wave
from pathlib import Path

MANIFEST = "runtime_assets_manifest.json"
SCHEMA = "schemas/runtime_assets_manifest.schema.json"
DEFAULT_ROOT = Path(__file__).resolve().parents[1] / "assets"
CATALOGS = ("intent_catalog", "choreographies", "thinking_theater")
VECTORS = "schemas/test_vectors/catalog_contract_vectors.json"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read_json(path):
    def unique(pairs):
        result = dict(pairs)
        require(len(result) == len(pairs), f"{path}: duplicate JSON key")
        return result

    return json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique)


def validate_schema(node, rule, location="$", definitions=None):
    # Exact subset used by the shipped draft 2020-12 schema. Never silently skip
    # a new constraint on machines without third-party JSON Schema packages.
    if definitions is None:
        definitions = rule.get("$defs", {})
    if "$ref" in rule:
        ref = rule["$ref"]
        require(len(rule) == 1 and re.fullmatch(r"#/\$defs/\w+", ref), f"{location}: invalid schema ref")
        rule = definitions[ref.split("/")[-1]]
    allowed = {"$schema", "$defs", "title", "type", "const", "enum", "required", "properties",
               "additionalProperties", "items", "uniqueItems", "minItems", "maxItems", "pattern",
               "minLength", "maxLength", "minimum", "maximum"}
    require(not rule.keys() - allowed, f"{location}: unsupported schema keyword")
    kind = {"object": dict, "integer": int, "string": str, "array": list,
            "number": (int, float), "boolean": bool}[rule["type"]]
    require(type(node) in (kind if isinstance(kind, tuple) else (kind,)), f"{location}: expected {rule['type']}")
    if "enum" in rule:
        require(node in rule["enum"], f"{location}: invalid choice {node!r}")
    if "const" in rule:
        require(node == rule["const"], f"{location}: expected {rule['const']}")
    if kind is dict:
        missing = set(rule.get("required", [])) - node.keys()
        require(not missing, f"{location}: missing {sorted(missing)}")
        for key, value in node.items():
            sub = rule.get("properties", {}).get(key, rule.get("additionalProperties"))
            require(isinstance(sub, dict), f"{location}: unexpected key {key}")
            validate_schema(value, sub, f"{location}.{key}", definitions)
    elif kind is list:
        require(rule.get("minItems", 0) <= len(node) <= rule.get("maxItems", math.inf),
                f"{location}: invalid entry count")
        for i, value in enumerate(node):
            validate_schema(value, rule["items"], f"{location}[{i}]", definitions)
        if rule.get("uniqueItems"):
            require(len(set(node)) == len(node), f"{location}: duplicate entry")
    elif kind is str:
        require(rule.get("minLength", 0) <= len(node) <= rule.get("maxLength", math.inf)
                and ("pattern" not in rule or re.fullmatch(rule["pattern"], node)), f"{location}: invalid value")
    elif kind is not bool:
        require(math.isfinite(node) and rule.get("minimum", -math.inf) <= node <= rule.get("maximum", math.inf),
                f"{location}: out of bounds")


def chunks(data, start, end, *, riff):
    """Bounded RIFF (padded) or ISO BMFF (size includes header) chunks."""
    while start < end:
        require(start + 8 <= end, "truncated chunk header")
        if riff:
            tag, size = struct.unpack_from("<4sI", data, start)
            start += 8
            stop = start + size
            next_start = stop + (size & 1)
        else:
            size, tag = struct.unpack_from(">I4s", data, start)
            stop = next_start = start + size
            start += 8
        require(start <= stop and next_start <= end, f"invalid {tag!r} chunk length")
        yield tag, data[start:stop]
        start = next_start


def webp(data):
    require(data[:4] == b"RIFF" and data[8:12] == b"WEBP"
            and int.from_bytes(data[4:8], "little") + 8 == len(data), "invalid WebP container")
    width = height = count = 0
    animation = header = image = False
    for tag, chunk in chunks(data, 12, len(data), riff=True):
        if tag == b"VP8X":
            require(len(chunk) == 10 and not width, "invalid VP8X")
            width = 1 + int.from_bytes(chunk[4:7], "little")
            height = 1 + int.from_bytes(chunk[7:10], "little")
            animation = bool(chunk[0] & 2)
        elif tag == b"ANIM":
            require(animation and not header and len(chunk) == 6, "invalid ANIM")
            header = True
        elif tag == b"ANMF":
            require(header and len(chunk) >= 24 and chunk[15] == 3,
                    f"frame {count}: expected independent disposeBackground + noBlend")
            x, y, w, h, ms = (int.from_bytes(chunk[i:i+3], "little") for i in range(0, 15, 3))
            require(2*x + w < width and 2*y + h < height and ms > 0,
                    f"frame {count}: invalid rectangle or duration")
            sub = [t for t, c in chunks(chunk, 16, len(chunk), riff=True) if c]
            require(sub in ([b"ALPH", b"VP8 "], [b"VP8 "], [b"VP8L"]), f"frame {count}: invalid image")
            count += 1
        elif tag in (b"VP8 ", b"VP8L"):
            require(not animation and len(chunk) > 4, "invalid still image")
            image = True
    require(count or image, "empty WebP")
    return count, width, height


def audio_info(data):
    def child(parent, name):
        values = [v for t, v in chunks(parent, 0, len(parent), riff=False) if t == name]
        require(len(values) == 1, f"missing or ambiguous {name!r}")
        return values[0]

    media = child(child(child(data, b"moov"), b"trak"), b"mdia")
    header = child(media, b"mdhd")
    require(header[0] == 0, "unsupported media time header")
    timescale, duration = struct.unpack_from(">II", header, 12)
    table = child(child(media, b"minf"), b"stbl")
    desc = child(table, b"stsd")
    require(struct.unpack_from(">I", desc, 4)[0] == 1, "multiple audio formats")
    codec = bytes(desc[12:16])
    channels = struct.unpack_from(">H", desc, 32)[0]
    rate = struct.unpack_from(">I", desc, 40)[0] >> 16
    times = child(table, b"stts")
    require(len(times) == 8 + 8 * struct.unpack_from(">I", times, 4)[0], "bad sample table")
    samples = sum(n * step for n, step in struct.iter_unpack(">II", times[8:]))
    require(timescale == rate and duration == samples and samples > 0, "inconsistent audio sample count")
    return codec, channels, rate, samples


def descendants(node):
    yield node
    if isinstance(node, (dict, list)):
        for value in node.values() if isinstance(node, dict) else node:
            yield from descendants(value)


def validate_catalogs(manifest, docs, images, music):
    base = "packs/builtin/default_naiwa/"
    require(set(manifest["catalogs"]) == {base + key + ".json" for key in CATALOGS},
            "invalid catalog inventory")
    require(VECTORS in manifest["testVectors"] and docs[VECTORS]["schemaVersion"] == 1
            and docs[VECTORS]["cases"] and docs[VECTORS]["thinking"], "missing catalog test vectors")
    for key in CATALOGS:
        schema_name = f"schemas/{key}.schema.json"
        name = base + key + ".json"
        schema = docs[schema_name]
        require(schema_name in manifest["schemas"] and schema.get("type") == "object"
                and schema.get("$schema") == "https://json-schema.org/draft/2020-12/schema"
                and schema.get("additionalProperties") is False and schema.get("required"),
                f"missing or invalid schema {schema_name}")
        validate_schema(docs[name], schema, name)

    def indexed(entries, field):
        result = {entry[field]: entry for entry in entries}
        require(len(result) == len(entries), f"duplicate {field}")
        return result

    doc = docs[base + "intent_catalog.json"]
    script = docs[base + "choreographies.json"]
    recipes = docs[base + "forms/adult_naiwa.json"]["intents"]
    audio = docs[base + "pack.json"]["audioFiles"]
    intents = indexed(doc["intents"], "intentId")
    poses = indexed(script["choreographies"], "intentId")
    require(recipes.keys() == intents.keys() and doc["reservedPose"]["intentId"] not in recipes,
            "intent_catalog.json does not match adult_naiwa recipes")
    plugins = {key for name in manifest["requiredPlugins"]
               for key in docs[f"packs/plugins/{name}/forms/adult_naiwa.json"]["intents"]}
    require(all(key.startswith("plugin.") and key in plugins for key in doc["pluginTitles"]),
            "unknown plugin title")
    clocked = manifest["audioClockedIntents"]
    require([k for k, item in intents.items() if item["group"] == "dance"] == clocked,
            "dance menu order or audio clock mismatch")
    require(poses.keys() == {key for key, item in intents.items() if item["group"] in
                            ("chinRest", "martial", "tsundere")}, "choreography/menu mismatch")
    for key, item in intents.items():
        recipe = recipes[key]
        require(key == recipe["intentId"] and "pose" in recipe["channels"], f"{key}: invalid intentId/channels")
        require((item["group"] == "water") == (key == "action.offer_water"), f"{key}: water group")
        require(item.get("clipAsset") == recipe.get("clipAsset"), f"{key}: clip mismatch")
        if "clipAsset" in item:
            require(base + "images/" + item["clipAsset"] in images, f"{key}: missing clip")
        if item["group"] != "other":
            require(not recipe["looping"] and recipe["frameRate"] == 60 and "clipAsset" in item,
                    f"{key}: expected one-shot 60fps recipe")
        sync = item.get("audioSync")
        require((sync or {}).get("audioKey") == recipe.get("audioKey")
                and ((sync or {}).get("mode") == "audioClocked") == (key in clocked),
                f"{key}: audio key or mode mismatch")
        if sync:
            require(sync["audioKey"] == key and key in audio, f"{key}: unknown audio")
            codec, channels, rate, samples = music[base + audio[key]]
            require(sync["sampleRate"] == rate and recipe["frameRate"] == 60 and channels == 2,
                    f"{key}: invalid audio clock")
            if key in clocked:
                require(codec == b"alac" and sync["samplesPerFrame"] == 800
                        and samples == recipe["clipFrameCount"] * 800, f"{key}: invalid ALAC sync")
            else:
                require(codec == b"mp4a" and "samplesPerFrame" not in sync, f"{key}: invalid AAC sync")

    # Keep the independent kernel ceiling separate from the editable AI lists.
    autonomous = {"idle.front", "sit.ledge", "peek.edge", "walk.normal", "walk.strut", "dance.hip",
                  "action.rain_walk", "emotion.happy", "emotion.laugh", "emotion.grievance", "sleep.prone"}
    require("idle.front" in doc["independentAI"] and set(doc["independentAI"]) <= autonomous & intents.keys(),
            "unauthorized independentAI intent")
    require(set(doc["directChatExtras"]) <= (set(clocked) | poses.keys() | {"action.offer_water", "crash.dizzy"})
            & intents.keys(), "unauthorized directChatExtras intent")
    for key in doc["pokeCounterIntents"]:
        require(key in poses and poses[key].get("pokeLine"), f"{key}: unknown poke counter or missing line")
    for key, pose in poses.items():
        require(key.startswith("pose.") and intents[key].get("tooltip"), f"{key}: invalid pose")
        stages = pose["stages"]
        require([s["id"] for s in stages] == ["entry", "peak", "exit"], f"{key}: expected entry/peak/exit")
        start = 0
        for stage in stages:
            require(stage["startFrame"] == start <= stage["endFrame"], f"{key}: non-contiguous frames")
            start = stage["endFrame"] + 1
            if "foleyCue" in stage:
                stem = re.sub(r"([A-Z])", r"_\1", stage["foleyCue"]).lower()
                require(base + f"audio/foley/clay_{stem}.wav" in manifest["nativeAssets"],
                        f"{key}: undeclared foley")
        require(start == recipes[key]["clipFrameCount"] and stages[1]["holdAtEndSeconds"] > 0,
                f"{key}: incomplete frames or missing peak hold")
        preludes = pose.get("preludes", [])
        require(not preludes or "sourceContains" not in preludes[-1], f"{key}: missing default prelude")
        for line in stages + preludes:
            require((line["bubbleStyle"] == "thought") == ("mood" in line), f"{key}: invalid mood")
    for key, routine in indexed(script["routines"], "actionId").items():
        require(set(routine["pool"]) <= poses.keys(), f"{key}: unknown pose")
        for link in routine["followUps"]:
            target = link["intentId"]
            require(("fromIntent" not in link or link["fromIntent"] in routine["pool"])
                    and target != link.get("fromIntent") and target in intents
                    and (target in poses or target == "sleep.prone")
                    and link.get("minEnergy", 0) <= link.get("maxEnergy", 100), f"{key}: invalid follow-up")



def validate(root):
    require(root.is_dir() and not root.is_symlink(), f"invalid asset root {root}")
    files = {}
    for path in root.rglob("*"):
        require(not path.is_symlink(), f"link forbidden: {path}")
        if path.is_dir() or path.name == ".DS_Store":
            continue
        require(path.is_file() and path.stat().st_size, f"empty or invalid file: {path}")
        files[path.relative_to(root).as_posix()] = path

    manifest = read_json(files.pop(MANIFEST))
    schema = read_json(files[SCHEMA])
    require(schema.get("$schema") == "https://json-schema.org/draft/2020-12/schema"
            and schema.get("type") == "object", "invalid manifest schema")
    validate_schema(manifest, schema)
    require(manifest["schemaVersion"] == 1 and SCHEMA in manifest["schemas"], "unknown manifest version")
    require("default_naiwa" in manifest["builtinPacks"], "missing default_naiwa")
    require({"buffer_charge", "mini_game", "wellness_reminder"} <= set(manifest["requiredPlugins"]),
            "missing required plugin")
    expected = set(manifest["sha256"])
    require(expected == files.keys(), f"inventory mismatch: missing {sorted(expected - files.keys())}, "
                                      f"unlisted {sorted(files.keys() - expected)}")
    declared = set(manifest["icons"].values()) | set(manifest["schemas"]) | set(manifest["nativeAssets"])
    declared.update(manifest["catalogs"])
    declared.update(manifest["testVectors"])
    declared.add("icons/windows/README.md")
    require(declared <= files.keys(), f"missing declared files: {sorted(declared - files.keys())}")

    images, music, json_files = {}, {}, {}
    mismatches = []
    for name, path in files.items():
        data = path.read_bytes()
        if hashlib.sha256(data).hexdigest() != manifest["sha256"][name]:
            mismatches.append(name)
        try:
            if path.suffix == ".webp":
                images[name] = webp(memoryview(data))
            elif path.suffix == ".m4a":
                music[name] = audio_info(memoryview(data))
            elif path.suffix == ".wav":
                with wave.open(str(path), "rb") as wav:
                    require(wav.getnchannels() == 1 and wav.getframerate() in (22050, 44100)
                            and wav.getnframes() > 0, "invalid mono sound effect")
            elif path.suffix == ".png":
                require(data.startswith(b"\x89PNG\r\n\x1a\n") and data[12:16] == b"IHDR", "invalid PNG")
                if name == manifest["icons"]["brand"]:
                    require(struct.unpack_from(">II", data, 16) == (512, 512), "invalid brand size")
            elif path.suffix == ".icns":
                require(data[:4] == b"icns" and int.from_bytes(data[4:8], "big") == len(data), "invalid ICNS")
            elif path.suffix == ".json":
                json_files[name] = read_json(path)
                require(isinstance(json_files[name], dict), "expected JSON object")
        except (ValueError, IndexError, EOFError, wave.Error, struct.error) as error:
            raise ValueError(f"{name}: {error}") from error

    clocked = set(manifest["audioClockedIntents"])
    checked = set()
    for group, prefix, names in (("builtin", "builtin", manifest["builtinPacks"]),
                                 ("plugins", "plugin", manifest["requiredPlugins"])):
        for name in names:
            base = f"packs/{group}/{name}/"
            pack = json_files[base + "pack.json"]
            require(pack["packId"] == f"{prefix}.{name}" and pack["schemaVersion"] == 1, f"{base}: invalid pack")
            declared.add(base + "pack.json")
            if group == "plugins":
                declared.add(base + "dialogue.json")
            else:
                declared.update(base + f"themes/{t}.json" for t in ("morning_cream", "midnight_frog"))
            audio = pack["audioFiles"]
            declared.update(base + file for file in audio.values())
            form_path = base + "forms/adult_naiwa.json"
            form = json_files[form_path]
            declared.add(form_path)
            require(form["formId"] == "adult_naiwa", f"{base}: invalid form")
            for value in descendants(form):
                if isinstance(value, str) and value.endswith((".webp", ".png")):
                    declared.add(base + "images/" + value)
                if not isinstance(value, dict):
                    continue
                clips = value.get("clipAssets") or ([value["clipAsset"]] if "clipAsset" in value else [])
                if clips:
                    count = sum(images[base + "images/" + clip][0] for clip in clips)
                    require(count > 0 and count == value["clipFrameCount"], f"{clips}: frame count mismatch")
                    for patch in value.get("clipVariantPatches", []):
                        require(images[base + "images/" + patch][0] == count, f"{patch}: variant count mismatch")
            if name != "default_naiwa":
                continue
            for key in clocked:
                recipe = form["intents"][key]
                require(recipe["audioKey"] == key and recipe["frameRate"] == 60, f"{key}: invalid 60fps recipe")
                count, w, h = images[base + "images/" + recipe["clipAsset"]]
                require((w, h) == ((768, 768) if key == "dance.mvp" else (384, 384)), f"{key}: unexpected canvas")
                require(music[base + audio[key]] == (b"alac", 2, 48000, count * 800),
                        f"{key}: expected stereo ALAC 48kHz, {count * 800} samples")
                checked.add(base + audio[key])
            for key in ("dance.hip", "action.rain_walk", "emotion.laugh"):
                require(form["intents"][key]["audioKey"] == key and music[base + audio[key]][:3] == (b"mp4a", 2, 44100),
                        f"{key}: invalid AAC mapping")
                checked.add(base + audio[key])

    validate_catalogs(manifest, json_files, images, music)
    require("dance.mvp" in clocked and checked == music.keys(), "incomplete music coverage")
    require(declared == files.keys(), f"missing or unreferenced assets: {sorted(declared ^ files.keys())}")
    require(not mismatches, f"SHA-256 mismatch: {sorted(mismatches)}")
    frames = sum(v[0] for v in images.values())
    print(f"Runtime assets OK: {len(files)} listed files, {len(images)} WebP, {frames} independent ANMF, "
          f"{len(clocked)} stereo ALAC 48kHz/60fps tracks, {len(CATALOGS)} validated catalogs")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--assets-dir", type=Path, default=DEFAULT_ROOT)
    parser.add_argument("--print-root", action="store_true", help="Print the build input directory")
    args = parser.parse_args()
    if args.print_root:
        print(args.assets_dir)
    else:
        try:
            validate(args.assets_dir)
        except (OSError, ValueError, KeyError, TypeError, AttributeError, OverflowError, re.error) as error:
            raise SystemExit(f"Runtime asset validation failed: {error}") from error
