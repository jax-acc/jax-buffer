import Foundation
import XCTest
@testable import PetCore

@MainActor
final class PluginPackLifecycleTests: XCTestCase {
  private let formId = "adult_naiwa"
  private let idle = "idle.front"
  private let walk = "walk.normal"
  private let drink = "plugin.demo.water"

  func testPluginLayerPreservesLivingIdleAndRespectsLayerPriority() {
    let registry = PackRegistry()
    let base = baseForm()
    registry.registerInMemoryPack(pack("base", form: base), layer: .builtIn)
    registry.registerInMemoryPluginPack(moduleId: "demo", manifest: pack("demo", form: pluginForm()))
    XCTAssertEqual(registry.forms[formId]?.livingIdle, base.livingIdle)
    XCTAssertNotNil(registry.forms[formId]?.livingIdle)

    func overlay(_ path: String) -> FormManifest {
      FormManifest(formId: formId, displayName: "", defaultIntentId: "",
                   intents: [drink: PerformanceRecipe(intentId: drink, visualAsset: path)])
    }
    registry.registerInMemoryPack(pack("external", form: overlay("external.png")), layer: .external)
    XCTAssertEqual(registry.forms[formId]?.intents[drink]?.visualAsset, "external.png")
    registry.registerInMemoryPack(pack("user", form: overlay("user.png")), layer: .userOverride)
    XCTAssertEqual(registry.forms[formId]?.intents[drink]?.visualAsset, "user.png")
    registry.unregisterPluginPack(moduleId: "demo")
    XCTAssertEqual(registry.forms[formId]?.intents[drink]?.visualAsset, "user.png")
    XCTAssertEqual(registry.forms[formId]?.livingIdle, base.livingIdle)
  }

  func testDirectoryMountResolutionReloadAndRemovalAreOwnerScoped() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? files.removeItem(at: root) }
    let demo = root.appendingPathComponent("demo")
    let other = root.appendingPathComponent("other")
    let base = root.appendingPathComponent("base")
    for (directory, content) in [(demo, "demo"), (other, "other"), (base, "base")] {
      let clip = directory.appendingPathComponent("images/clips/a.webp")
      let sound = directory.appendingPathComponent("sounds/a.wav")
      for url in [clip, sound] {
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
      }
    }
    try files.createSymbolicLink(
      at: demo.appendingPathComponent("escape.webp"), withDestinationURL: other.appendingPathComponent("images/clips/a.webp")
    )
    try Data("other".utf8).write(to: other.appendingPathComponent("images/clips/other-only.webp"))

    let registry = PackRegistry()
    registry.registerInMemoryPack(pack("base", form: baseForm()), layer: .builtIn, rootDirectory: base)
    registry.registerInMemoryPluginPack(
      moduleId: "other", manifest: CharacterPackManifest(
        packId: "plugin.other", displayName: "Other",
        dialogue: ["other.line": [.init(text: "other")]], audioFiles: ["other.cue": "a.wav"]
      ), rootDirectory: other
    )

    let packFile = demo.appendingPathComponent("pack.json")
    let encoder = JSONEncoder()
    func writeDemo(_ line: String) throws {
      try encoder.encode(CharacterPackManifest(
        packId: "plugin.demo", displayName: "Demo", forms: [formId: pluginForm()],
        dialogue: ["demo.line": [.init(text: line)]], audioFiles: ["demo.cue": "plugin://demo/a.wav"]
      )).write(to: packFile)
    }

    XCTAssertFalse(registry.registerPluginPack(moduleId: "demo", directory: demo))
    try Data("{}".utf8).write(to: packFile)
    XCTAssertFalse(registry.registerPluginPack(moduleId: "demo", directory: demo))
    try encoder.encode(pack("invalid", form: FormManifest(
      formId: formId, displayName: "", defaultIntentId: "",
      intents: [drink: PerformanceRecipe(intentId: drink, clipAsset: "plugin://demo/../escape.webp")]
    ))).write(to: packFile)
    XCTAssertFalse(registry.registerPluginPack(moduleId: "demo", directory: demo))
    XCTAssertFalse(registry.isPluginPackMounted(moduleId: "demo"))
    XCTAssertNil(registry.pluginPackRootDirectory(moduleId: "demo"))

    try writeDemo("mounted")
    XCTAssertTrue(registry.registerPluginPack(moduleId: "demo", directory: demo))
    XCTAssertEqual(registry.pluginOwnedIntentIds(moduleId: "demo", forFormId: formId), [drink, "plugin.demo.back"])
    let performance = try XCTUnwrap(registry.resolvePerformance(intentId: drink, forFormId: formId))
    XCTAssertEqual(performance.recipe.clipAsset, "plugin://demo/clips/a.webp")
    XCTAssertEqual(performance.resolvedText, "mounted")
    XCTAssertEqual(try performance.resolvedAudioURL.map { try String(contentsOf: $0, encoding: .utf8) }, "demo")
    XCTAssertEqual(registry.dialogueCatalog["demo.line"]?.first?.text, "mounted")
    let route = try XCTUnwrap(registry.resolveTransition(from: walk, to: drink, forFormId: formId))
    XCTAssertEqual(route.routedPath, [walk, idle, drink])
    XCTAssertEqual(route.resolvedSegments.last?.clipAsset, "plugin://demo/clips/a.webp")

    for owner in ["demo", "other"] {
      let clip = try XCTUnwrap(registry.resolveSafeVisualURL(named: "plugin://\(owner)/clips/a.webp"))
      XCTAssertEqual(try String(contentsOf: clip, encoding: .utf8), owner)
    }
    XCTAssertNil(registry.resolveSafeVisualURL(named: "plugin://demo/escape.webp"))
    XCTAssertNil(registry.resolveSafeVisualURL(named: "plugin://demo/clips/other-only.webp"))
    XCTAssertNil(registry.resolveSafeVisualURL(named: "plugin://missing/clips/a.webp"))
    XCTAssertNil(registry.resolveAudioURL(forKey: "plugin://missing/a.wav"))
    XCTAssertEqual(registry.prioritizedAssetDirectories, [other, demo, base])

    try writeDemo("reloaded")
    registry.reloadAll()
    XCTAssertTrue(registry.isPluginPackMounted(moduleId: "demo"))
    XCTAssertTrue(registry.isPluginPackMounted(moduleId: "other"))
    XCTAssertEqual(registry.pluginPackRootDirectory(moduleId: "other"), other)
    XCTAssertEqual(registry.dialogueCatalog["demo.line"]?.first?.text, "reloaded")

    registry.unregisterPluginPack(moduleId: "demo")
    XCTAssertNil(registry.forms[formId]?.intents[drink])
    XCTAssertNil(registry.forms[formId]?.fallbackIntents["plugin.demo.back"])
    XCTAssertNil(registry.resolveTransition(from: walk, to: drink, forFormId: formId))
    XCTAssertNil(registry.dialogueCatalog["demo.line"])
    XCTAssertNil(registry.audioFiles["demo.cue"])
    XCTAssertNil(registry.resolveSafeVisualURL(named: "plugin://demo/clips/a.webp"))
    XCTAssertNil(registry.resolveAudioURL(forKey: "plugin://demo/a.wav"))
    XCTAssertNotNil(registry.resolveSafeVisualURL(named: "plugin://other/clips/a.webp"))
    XCTAssertNotNil(registry.resolveAudioURL(forKey: "other.cue"))
    XCTAssertEqual(registry.forms[formId], baseForm())
  }

  func testPluginAssetURIsRejectTraversalAndEmptyComponents() {
    let valid = "plugin://wellness_reminder/clips/water_60.webp"
    XCTAssertTrue(PackPathSecurity.isSafeRelativePath(valid))
    XCTAssertEqual(PackPathSecurity.parsePluginAssetURI(valid)?.moduleId, "wellness_reminder")
    XCTAssertEqual(PackPathSecurity.parsePluginAssetURI(valid)?.relativePath, "clips/water_60.webp")
    XCTAssertNil(PackPathSecurity.resolveSafeURL(relativePath: valid, inside: URL(fileURLWithPath: "/tmp")))
    for invalid in [
      "plugin://../x", "plugin://./x", "plugin://a..b/x", "plugin://a/../b", "plugin://a/./b",
      "plugin://a//b", "plugin://a/b//c", "plugin:///a", "plugin://a/", "plugin://a",
      "plugin://a/%2e%2e/b", "plugin://a/c\\b", "plugin://a b/x", "plugin://a:b/x",
    ] {
      XCTAssertFalse(PackPathSecurity.isSafeRelativePath(invalid), invalid)
      XCTAssertNil(PackPathSecurity.parsePluginAssetURI(invalid), invalid)
    }
    XCTAssertTrue(PackPathSecurity.isSafeRelativePath("clips/water_60.webp"))
  }

  func testUnregisterRestoresShadowedScriptsDeterministically() {
    func script(_ intent: String, _ title: String) -> PetSceneScript {
      PetSceneScript(intentId: intent, displayName: title, playbackKind: .oneShot,
                     pokePolicy: .ignore, petRubPolicy: .ignore, qbePolicy: nil)
    }
    let base = script(idle, "base")
    let first = script(idle, "first plugin")
    let second = script(idle, "second plugin")
    let owned = script(drink, "plugin-only")
    var registry = PetSceneScriptRegistry(scripts: [base])
    registry.register([second], owner: "b")
    registry.register([first, owned], owner: "a")
    XCTAssertEqual(registry.script(for: idle), second)
    XCTAssertTrue(registry.hasRegisteredScript(for: drink))
    XCTAssertEqual(registry.ownedIntentIds(owner: "a"), [idle, drink])

    registry.unregisterScripts(owner: "b")
    XCTAssertEqual(registry.script(for: idle), first)
    registry.unregisterScripts(owner: "a")
    XCTAssertEqual(registry.script(for: idle), base)
    XCTAssertFalse(registry.hasRegisteredScript(for: drink))
    XCTAssertTrue(registry.ownedIntentIds(owner: "a").isEmpty)
  }

  private func baseForm() -> FormManifest {
    FormManifest(
      formId: formId, displayName: "Naiwa", defaultIntentId: idle,
      livingIdle: LivingIdleRigSpec(blinkAsset: "blink.webp", emotionAssets: ["calm": "calm.webp"]),
      intents: [idle: PerformanceRecipe(intentId: idle), walk: PerformanceRecipe(intentId: walk)],
      transitions: [.init(fromIntent: walk, toIntent: idle, viaFrames: ["stop.png"])]
    )
  }

  private func pluginForm() -> FormManifest {
    let clip = "plugin://demo/clips/a.webp"
    return FormManifest(
      formId: formId, displayName: "", defaultIntentId: "",
      intents: [drink: PerformanceRecipe(intentId: drink, clipAsset: clip, audioKey: "demo.cue", dialogueKey: "demo.line")],
      transitions: [.init(fromIntent: idle, toIntent: drink, segments: [.init(label: "drink", clipAsset: clip)])],
      fallbackIntents: ["plugin.demo.back": idle]
    )
  }

  private func pack(_ id: String, form: FormManifest) -> CharacterPackManifest {
    CharacterPackManifest(packId: id, displayName: id, forms: [formId: form])
  }
}
